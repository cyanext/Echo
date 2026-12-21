package internal_test

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	echoassets "github.com/cyanext/echo"
	"github.com/cyanext/echo/internal/antigravity"
	"github.com/cyanext/echo/internal/claude"
	"github.com/cyanext/echo/internal/cli"
	"github.com/cyanext/echo/internal/codex"
	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/slim"
)

func compareJSON(t *testing.T, path string, got, want any) {
	t.Helper()
	switch w := want.(type) {
	case map[string]any:
		g, ok := got.(map[string]any)
		if !ok || len(g) != len(w) {
			t.Fatalf("%s 对象键集不符：\ngot:  %#v\nwant: %#v", path, got, want)
		}
		for k, wv := range w {
			gv, exists := g[k]
			if !exists {
				t.Fatalf("%s 缺少字段 %q", path, k)
			}
			compareJSON(t, path+"."+k, gv, wv)
		}
	case []any:
		g, ok := got.([]any)
		if !ok || len(g) != len(w) {
			t.Fatalf("%s 数组长度不符：got=%v want=%v", path, got, want)
		}
		for i := range w {
			compareJSON(t, path+"["+string(rune('0'+i%10))+"]", g[i], w[i])
		}
	default:
		if got != want {
			t.Fatalf("%s 值不符：\ngot:  %#v\nwant: %#v", path, got, want)
		}
	}
}

func stripDisplayExtensions(v any) any {
	switch x := v.(type) {
	case map[string]any:
		out := map[string]any{}
		for k, val := range x {
			if k == "line" {
				continue
			}
			if x["kind"] == "tool" {
				if (k == "isError" && val == false) || (k == "result" && val == nil) {
					continue
				}
			}
			if x["kind"] == "thinking" && k == "text" && val == "" {
				continue
			}
			if k == "meta" {
				if mm, ok := val.(map[string]any); ok {
					cleanMeta := map[string]any{}
					for mk, mv := range mm {
						if mk == "app" || mk == "size" || mk == "resume" || mk == "model" {
							continue
						}
						cleanMeta[mk] = stripDisplayExtensions(mv)
					}
					out[k] = cleanMeta
					continue
				}
			}
			out[k] = stripDisplayExtensions(val)
		}
		return out
	case []any:
		out := make([]any, len(x))
		for i, it := range x {
			out[i] = stripDisplayExtensions(it)
		}
		return out
	default:
		return x
	}
}

func TestGoldenFixturesAndSharedIndex(t *testing.T) {
	root := repoRoot(t)
	fixturesDir := filepath.Join(root, "testdata", "golden", "fixtures")
	expectedDir := filepath.Join(root, "testdata", "golden", "expected")

	reg := provider.NewRegistry(claude.New(), codex.New(), antigravity.New())
	now, _ := time.Parse(time.RFC3339, "2026-11-21T00:00:00Z")
	policy := slim.Policy{ToolUse: 30, ToolResult: 30, Thinking: 0, System: 0, Media: 0, Now: now}
	update := os.Getenv("ECHO_UPDATE_GOLDEN") == "1"

	// 1. 验证三组主黄金夹具（slim.jsonl + display.json + slim-display.json）
	for _, base := range []string{"claude-records", "claude-retention", "codex-sample"} {
		t.Run(base, func(t *testing.T) {
			src := filepath.Join(fixturesDir, base+".jsonl")
			tmpSlim := filepath.Join(t.TempDir(), base+".jsonl")
			p, err := reg.Detect(src)
			if err != nil || p == nil {
				t.Fatalf("未识别夹具 %s 的供应商：%v", base, err)
			}
			if _, err := slim.SlimFile(src, tmpSlim, policy, 0, slim.NewState(), slim.HookOf(p)); err != nil {
				t.Fatalf("SlimFile(%s) 失败：%v", base, err)
			}

			gotSlim, err := os.ReadFile(tmpSlim)
			if err != nil {
				t.Fatal(err)
			}
			slimExpPath := filepath.Join(expectedDir, base+".slim.jsonl")
			if update {
				_ = os.WriteFile(slimExpPath, gotSlim, 0o644)
			}
			wantSlim, err := os.ReadFile(slimExpPath)
			if err != nil {
				t.Fatal(err)
			}
			if string(gotSlim) != string(wantSlim) {
				t.Fatalf("%s.slim.jsonl 不符", base)
			}

			checkDisplay := func(inputPath, expFile string) {
				p, err := reg.Detect(inputPath)
				if err != nil {
					t.Fatal(err)
				}
				tr, err := p.ParseConversation(inputPath, "测试机")
				if err != nil {
					t.Fatalf("ParseConversation(%s) 失败：%v", expFile, err)
				}
				gotRaw, _ := json.Marshal(tr)
				var gotObj any
				_ = json.Unmarshal(gotRaw, &gotObj)
				gotNorm := stripDisplayExtensions(gotObj)
				expPath := filepath.Join(expectedDir, expFile)
				if update {
					pretty, _ := json.MarshalIndent(gotNorm, "", "  ")
					_ = os.WriteFile(expPath, append(pretty, '\n'), 0o644)
				}
				wantRaw, err := os.ReadFile(expPath)
				if err != nil {
					t.Fatal(err)
				}
				var wantObj any
				_ = json.Unmarshal(wantRaw, &wantObj)
				wantNorm := stripDisplayExtensions(wantObj)
				compareJSON(t, expFile, gotNorm, wantNorm)
			}
			checkDisplay(src, base+".display.json")
			checkDisplay(tmpSlim, base+".slim-display.json")
		})
	}

	// 2. 逐字节验证共享索引黄金夹具
	type sharedExpect struct {
		Lines int   `json:"lines"`
		Done  int64 `json:"done"`
		Rows  []struct {
			Line  int    `json:"line"`
			Kind  string `json:"kind"`
			Text  string `json:"text"`
			Peer  string `json:"peer"`
			Agent string `json:"agent"`
			Off   int64  `json:"off"`
			TS    string `json:"ts"`
		} `json:"rows"`
	}
	for _, tc := range []struct {
		name      string
		prov      provider.Provider
		inputFile string
		expFile   string
	}{
		{"shared-index-claude", claude.New(), "claude-records.jsonl", "claude-expected.json"},
		{"shared-index-antigravity", antigravity.New(), "antigravity-records.jsonl", "antigravity-expected.json"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			inPath := filepath.Join(fixturesDir, "shared-index", tc.inputFile)
			expRaw, err := os.ReadFile(filepath.Join(fixturesDir, "shared-index", tc.expFile))
			if err != nil {
				t.Fatal(err)
			}
			var want sharedExpect
			if err := json.Unmarshal(expRaw, &want); err != nil {
				t.Fatal(err)
			}
			rows, done, lines, rewind, err := tc.prov.ReadSharedChunk(inPath, 0, 0, -1, map[string]bool{})
			if err != nil || rewind {
				t.Fatalf("ReadSharedChunk 失败：rewind=%v err=%v", rewind, err)
			}
			if lines != want.Lines || done != want.Done || len(rows) != len(want.Rows) {
				t.Fatalf("汇总不符：got(lines=%d done=%d rows=%d) want(lines=%d done=%d rows=%d)",
					lines, done, len(rows), want.Lines, want.Done, len(want.Rows))
			}
			for i, w := range want.Rows {
				g := rows[i]
				if g.Line != w.Line || g.Off != w.Off || g.Kind != w.Kind || g.TS != w.TS || g.Peer != w.Peer || g.Agent != w.Agent || g.Text != w.Text {
					t.Fatalf("第 %d 条共享索引行不符：\ngot:  %+v\nwant: %+v", i, g, w)
				}
			}
		})
	}
}

func TestICloudPlaceholderFallbackAndClaudeIsOpenAndCliMvDryRun(t *testing.T) {
	dir := osutil.ResolvePath(t.TempDir())
	backupRoot := filepath.Join(dir, "backups")
	supportDir := filepath.Join(dir, "support")
	homeDir := filepath.Join(dir, "home")
	t.Setenv("HOME", homeDir)
	t.Setenv("USERPROFILE", homeDir)
	t.Setenv("APPDATA", filepath.Join(homeDir, "AppData", "Roaming"))
	t.Setenv("LOCALAPPDATA", filepath.Join(homeDir, "AppData", "Local"))

	// 1. iCloud .icloud 占位回退 SQLite cache 单测
	projBak := filepath.Join(backupRoot, "MacCloud", "claude", "projects", "-Users-demo-proj")
	_ = os.MkdirAll(projBak, 0o755)
	sid := "aaaaaaaa-1111-2222-3333-444444444444"
	realFile := filepath.Join(projBak, sid+".jsonl")
	_ = os.WriteFile(realFile, []byte(`{"type":"user","uuid":"u1","timestamp":"2026-12-01T00:00:00Z","cwd":"/Users/demo/proj","origin":{"kind":"human"},"message":{"role":"user","content":"云端驱逐前的重要会话"}}`+"\n"), 0o600)

	cp := &claude.Provider{HomeDir: homeDir}
	reg := provider.NewRegistry(cp, codex.New(), antigravity.New())

	db, err := index.Open(filepath.Join(supportDir, "索引.sqlite"), false)
	if err != nil {
		t.Fatal(err)
	}
	mc := index.NewMetaCache(db)

	// 首次扫描建立 SQLite meta 缓存
	first := reg.ScanAllBackupsCached(backupRoot, mc)
	if len(first) != 1 || first[0].Meta.Title != "云端驱逐前的重要会话" {
		t.Fatalf("首次扫描失败：%+v", first)
	}

	// 模拟 macOS iCloud 驱逐：删除原文件并留下 .<name>.icloud 占位文件
	_ = os.Remove(realFile)
	_ = os.WriteFile(filepath.Join(projBak, "."+sid+".jsonl.icloud"), []byte("icloud-stub"), 0o600)

	second := reg.ScanAllBackupsCached(backupRoot, mc)
	_ = db.Close()
	if len(second) != 1 || second[0].SessionID != sid || second[0].Meta.Title != "云端驱逐前的重要会话" {
		t.Fatalf(".icloud 占位文件应回退命中 SQLite 历史缓存而不丢会话，实际：%+v", second)
	}

	// 2. claude.IsSessionOpen 真实进程 PID 探测单测
	sessDir := filepath.Join(homeDir, ".claude", "sessions")
	_ = os.MkdirAll(sessDir, 0o700)
	liveSID := "bbbbbbbb-1111-2222-3333-444444444444"
	deadSID := "cccccccc-1111-2222-3333-444444444444"
	liveJSON, _ := json.Marshal(map[string]any{"sessionId": liveSID, "pid": os.Getpid()})
	deadJSON, _ := json.Marshal(map[string]any{"sessionId": deadSID, "pid": 99999999})
	_ = os.WriteFile(filepath.Join(sessDir, "live.json"), liveJSON, 0o600)
	_ = os.WriteFile(filepath.Join(sessDir, "dead.json"), deadJSON, 0o600)

	if !cp.IsSessionOpen(liveSID) {
		t.Fatalf("当前存活 PID 对应的会话应判定为 IsSessionOpen=true")
	}
	if cp.IsSessionOpen(deadSID) {
		t.Fatalf("不存在 PID 对应的会话应判定为 IsSessionOpen=false")
	}

	// 3. ech mv --dry-run 真正只预览不改盘 + ech install-skill 真实嵌入测试
	oldProj := filepath.Join(dir, "work", "old-proj")
	newProj := filepath.Join(dir, "work", "new-proj")
	_ = os.MkdirAll(oldProj, 0o755)
	encOld := claude.ProjectDirName(oldProj)
	origProjDir := filepath.Join(cp.OriginDir(), encOld)
	_ = os.MkdirAll(filepath.Join(origProjDir, "memory"), 0o755)
	_ = os.WriteFile(filepath.Join(origProjDir, "memory", "MEMORY.md"), []byte("# 记忆"), 0o600)
	mvSID := "dddddddd-1111-2222-3333-444444444444"
	origSessFile := filepath.Join(origProjDir, mvSID+".jsonl")
	_ = os.WriteFile(origSessFile, []byte(`{"type":"user","uuid":"u1","timestamp":"2026-12-02T00:00:00Z","cwd":`+strconv.Quote(oldProj)+`,"origin":{"kind":"human"},"message":{"role":"user","content":"测试移动预览"}}`+"\n"), 0o600)
	oldTime := time.Now().Add(-10 * time.Minute)
	_ = os.Chtimes(origSessFile, oldTime, oldTime)

	cfgPath := config.Path(supportDir)
	cfg := config.Default()
	cfg.BackupDir = backupRoot
	cfg.ComputerName = "TestMac"
	_ = config.Save(cfgPath, cfg)

	var outBuf, errBuf bytes.Buffer
	app := &cli.App{
		Version:      "0.22.0",
		SupportDir:   supportDir,
		ConfigPath:   cfgPath,
		Registry:     reg,
		SkillContent: echoassets.SkillMarkdown("0.22.0"),
		Stdout:       &outBuf,
		Stderr:       &errBuf,
	}
	code := app.Run([]string{"mv", oldProj, newProj, "--dry-run"})
	if code != 0 {
		t.Fatalf("ech mv --dry-run 失败：code=%d stderr=%s", code, errBuf.String())
	}
	if _, err := os.Stat(oldProj); err != nil {
		t.Fatalf("--dry-run 绝不能移动原目录：%v", err)
	}
	if _, err := os.Stat(newProj); !os.IsNotExist(err) {
		t.Fatalf("--dry-run 绝不能创建新目录")
	}
	if _, err := os.Stat(origSessFile); err != nil {
		t.Fatalf("--dry-run 绝不能移动原会话文件：%v", err)
	}
	if !strings.Contains(outBuf.String(), "将迁移 1 个会话，1 份项目记忆") {
		t.Fatalf("--dry-run 预览输出不符合预期：%s", outBuf.String())
	}

	// 验证 install-skill 写入的是完整真实 SKILL.md（> 50 行，绝非 4 行假文本）
	outBuf.Reset()
	if code := app.Run([]string{"install-skill"}); code != 0 {
		t.Fatalf("ech install-skill 失败：%s", errBuf.String())
	}
	installedSkill, err := os.ReadFile(filepath.Join(cp.SkillDir(), "SKILL.md"))
	if err != nil {
		t.Fatalf("未写入 Claude SKILL.md：%v", err)
	}
	if bytes.Count(installedSkill, []byte{'\n'}) < 60 || strings.Contains(string(installedSkill), "{{VERSION}}") || !strings.Contains(string(installedSkill), `version: "0.22.0"`) {
		t.Fatalf("安装的 SKILL.md 不完整或未替换版本号：\n%s", string(installedSkill))
	}
}
