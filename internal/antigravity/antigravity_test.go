package antigravity

import (
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	_ "modernc.org/sqlite"

	"github.com/cyanext/echo/internal/provider"
)

func buildPBStringField(fn int, s string) []byte {
	return encodePBFields([]pbField{{num: fn, wireType: 2, raw: []byte(s)}})
}

func buildPBNested(fn int, child []byte) []byte {
	return encodePBFields([]pbField{{num: fn, wireType: 2, raw: child}})
}

func TestSlimType132VarintIntegrityAndReplaceLocalNeverOverwritesJSONL(t *testing.T) {
	dir := t.TempDir()
	srcDB := filepath.Join(dir, "conv.db")
	dstZst := filepath.Join(dir, "conv.db.zst")

	db, err := sql.Open("sqlite", srcDB)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`
CREATE TABLE steps(idx INTEGER PRIMARY KEY, step_type INTEGER, step_payload BLOB);
CREATE TABLE gen_metadata(id INTEGER PRIMARY KEY, data TEXT);
CREATE TABLE executor_metadata(id INTEGER PRIMARY KEY, data TEXT);
INSERT INTO gen_metadata VALUES(1, 'telemetry-junk');
INSERT INTO executor_metadata VALUES(1, 'exec-junk');
`)
	if err != nil {
		t.Fatal(err)
	}

	userPayload := buildPBNested(2, buildPBStringField(1, "保留原始嵌套 Protobuf 不做改写"))
	bigArg := strings.Repeat("A", 5000)
	tcMsg := encodePBFields([]pbField{
		{num: 1, wireType: 2, raw: []byte("call_1")},
		{num: 3, wireType: 2, raw: []byte(bigArg)},
	})
	f5Msg := buildPBNested(4, tcMsg)
	resMsg := encodePBFields([]pbField{
		{num: 1, wireType: 2, raw: []byte("small tool result")},
		{num: 4, wireType: 2, raw: []byte("FAKE_PNG_SCREENSHOT_BYTES")},
	})
	f140Msg := buildPBNested(2, resMsg)
	toolPayload := encodePBFields([]pbField{
		{num: 5, wireType: 2, raw: f5Msg},
		{num: 140, wireType: 2, raw: f140Msg},
	})

	if _, err := db.Exec(`INSERT INTO steps(idx, step_type, step_payload) VALUES(0, 14, ?), (1, 132, ?)`, userPayload, toolPayload); err != nil {
		t.Fatal(err)
	}
	db.Close()

	p := New()
	if err := p.SlimAndCompressDB(srcDB, dstZst); err != nil {
		t.Fatalf("SlimAndCompressDB 失败：%v", err)
	}

	outDB := filepath.Join(dir, "restored.db")
	if err := decompressZstd(dstZst, outDB); err != nil {
		t.Fatalf("解压失败：%v", err)
	}
	rdb, err := sql.Open("sqlite", outDB)
	if err != nil {
		t.Fatal(err)
	}
	defer rdb.Close()

	var genCnt, execCnt int
	_ = rdb.QueryRow(`SELECT count(*) FROM gen_metadata`).Scan(&genCnt)
	_ = rdb.QueryRow(`SELECT count(*) FROM executor_metadata`).Scan(&execCnt)
	if genCnt != 0 || execCnt != 0 {
		t.Fatalf("遥测表未清空：gen=%d exec=%d", genCnt, execCnt)
	}

	rows, err := rdb.Query(`SELECT idx, step_type, step_payload FROM steps ORDER BY idx`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	for rows.Next() {
		var idx, st int
		var blob []byte
		if err := rows.Scan(&idx, &st, &blob); err != nil {
			t.Fatal(err)
		}
		// 验证所有处理后的 Protobuf wire varint 长度前缀完全合法可解码
		fields, ok := parsePBFields(blob)
		if !ok || len(fields) == 0 {
			t.Fatalf("step idx=%d (type=%d) Protobuf wire 结构损坏", idx, st)
		}
		if st == 132 {
			s := string(blob)
			if strings.Contains(s, "FAKE_PNG_SCREENSHOT_BYTES") {
				t.Fatalf("step_type=132 截图字段 4 未被移除")
			}
			if strings.Contains(s, strings.Repeat("A", 1000)) {
				t.Fatalf("step_type=132 超大参数未被瘦身替换占位")
			}
		}
	}

	// 验证 ReplaceLocal 即使被误传 .jsonl 路径，也只替换 conversations/<id>.db，严禁把 SQLite 二进制覆盖写进 .jsonl！
	agyOrigin := filepath.Join(dir, "agy-home")
	p.Origins = []string{agyOrigin}
	sid := "12345678-1234-1234-1234-1234567890ab"
	localJSONL := filepath.Join(agyOrigin, "brain", sid, ".system_generated", "logs", "transcript_full.jsonl")
	_ = os.MkdirAll(filepath.Dir(localJSONL), 0o755)
	origJSONLText := `{"step_index":0,"type":"USER_INPUT","content":"不能被覆盖的原始日志"}` + "\n"
	_ = os.WriteFile(localJSONL, []byte(origJSONLText), 0o600)

	localDB := filepath.Join(agyOrigin, "conversations", sid+".db")
	_ = os.MkdirAll(filepath.Dir(localDB), 0o755)
	_ = os.WriteFile(localDB, []byte("old-db"), 0o600)
	oldT := time.Now().Add(-10 * time.Minute)
	_ = os.Chtimes(localDB, oldT, oldT)

	appDir := filepath.Join(dir, "backup", "MacA", "antigravity")
	sessPath := filepath.Join(appDir, "sessions", sid+".jsonl")
	convZst := filepath.Join(appDir, "conversations", sid+".db.zst")
	if err := compressZstd(outDB, convZst); err != nil {
		t.Fatal(err)
	}

	trashDir := filepath.Join(dir, "trash")
	_ = os.MkdirAll(trashDir, 0o755)
	trashFn := func(src string) (string, error) {
		dst := filepath.Join(trashDir, filepath.Base(src))
		return dst, os.Rename(src, dst)
	}

	restoredPath, err := p.ReplaceLocal(provider.Session{
		Path:      sessPath,
		SessionID: sid,
		App:       "antigravity",
	}, localJSONL, trashFn, time.Now())
	if err != nil {
		t.Fatalf("ReplaceLocal 失败：%v", err)
	}
	if restoredPath != localDB {
		t.Fatalf("ReplaceLocal 必须写回 .db 而非 .jsonl，实际=%s", restoredPath)
	}
	gotJSONL, _ := os.ReadFile(localJSONL)
	if string(gotJSONL) != origJSONLText {
		t.Fatalf("严重事故：本地 transcript_full.jsonl 被覆写破坏！")
	}
}

func TestPbtxtAndWorkspaceURI(t *testing.T) {
	title, archived := ParsePbtxt("title: \"\\345\\233\\236\\345\\223\\215\"\narchived: true\n")
	if title != "回响" || !archived {
		t.Fatalf("ParsePbtxt 解析错误：title=%q archived=%v", title, archived)
	}
	ws := ParseWorkspaceURIs(`["file:///Users/demo/code/%E5%9B%9E%E5%93%8D/"]`)
	if ws != "/Users/demo/code/回响" {
		t.Fatalf("ParseWorkspaceURIs 错误：%q", ws)
	}
}

func TestExternalMetaTitleOverridesFirstUserFallback(t *testing.T) {
	dir := t.TempDir()
	appDir := filepath.Join(dir, "MacA", "antigravity")
	sessDir := filepath.Join(appDir, "sessions")
	_ = os.MkdirAll(sessDir, 0o755)
	sid := "66e894f2-1111-2222-3333-444444444444"
	sessFile := filepath.Join(sessDir, sid+".jsonl")
	_ = os.WriteFile(sessFile, []byte(`{"step_index":0,"type":"USER_INPUT","created_at":"2026-12-16T10:00:00Z","content":"在 /Users/demo/code/proj 做这件事"}`+"\n"), 0o600)
	_ = os.WriteFile(filepath.Join(appDir, "session_index.jsonl"), []byte(`{"id":"`+sid+`","title":"电脑操控方案与实现","cwd":"/Users/demo/code/proj"}`+"\n"), 0o600)

	reg := provider.NewRegistry(&Provider{HomeDir: dir})
	sessions := reg.ScanAllBackupsCached(dir, nil)
	if len(sessions) != 1 {
		t.Fatalf("预期扫描出 1 条会话，实际=%d", len(sessions))
	}
	if sessions[0].Meta.Title != "电脑操控方案与实现" {
		t.Fatalf("外部索引标题必须覆盖首句兜底，实际=%q", sessions[0].Meta.Title)
	}
}

func TestWorkspaceURIAndMoveOriginSessions(t *testing.T) {
	dir, _ := filepath.EvalSymlinks(t.TempDir())
	oldParent := filepath.Join(dir, "IT 系统")
	oldDir := filepath.Join(oldParent, "续费计划方案分析-2026-12-16")
	newDir := filepath.Join(oldParent, "合同与ARR改造项目")
	_ = os.MkdirAll(newDir, 0o755)

	oldURI := PathToWorkspaceURI(oldDir)
	newURI := PathToWorkspaceURI(newDir)
	parentURI := PathToWorkspaceURI(oldParent)
	if ParseWorkspaceURIs(`["`+oldURI+`"]`) != oldDir {
		t.Fatalf("PathToWorkspaceURI 与 ParseWorkspaceURIs 未互逆：uri=%q parsed=%q want=%q", oldURI, ParseWorkspaceURIs(`["`+oldURI+`"]`), oldDir)
	}

	cliRoot := filepath.Join(dir, "antigravity-cli")
	_ = os.MkdirAll(filepath.Join(cliRoot, "conversations"), 0o755)
	_ = os.MkdirAll(filepath.Join(cliRoot, "brain"), 0o755)

	mainSID := "60eb2fa8-1e45-4fe1-957a-3617bf76c432"
	subSID := "b7080d95-7982-485f-9122-a0ae54b29fb4"

	// 构造 conversation_summaries.db（包含主会话与刚建无 transcript 的子会话）
	sumPath := filepath.Join(cliRoot, "conversation_summaries.db")
	sdb, err := sql.Open("sqlite", sumPath)
	if err != nil {
		t.Fatal(err)
	}
	_, err = sdb.Exec(`
CREATE TABLE conversation_summaries(
  conversation_id TEXT PRIMARY KEY,
  title TEXT NOT NULL DEFAULT '',
  workspace_uris TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT '',
  source TEXT NOT NULL DEFAULT '',
  parent_conversation_id TEXT NOT NULL DEFAULT '',
  nesting_depth INTEGER NOT NULL DEFAULT 0,
  raw_summary BLOB
);`)
	if err != nil {
		t.Fatal(err)
	}

	// 构造含 f9(f1=oldURI, f2=parentURI 保留父级 git root) 与 f17(f1.f1=oldURI, f7=oldURI) 的 raw_summary
	wsMsg := encodePBFields([]pbField{
		{num: 1, wireType: 2, raw: []byte(oldURI)},
		{num: 2, wireType: 2, raw: []byte(parentURI)},
	})
	trajMsg := encodePBFields([]pbField{
		{num: 1, wireType: 2, raw: wsMsg},
		{num: 7, wireType: 2, raw: []byte(oldURI)},
	})
	rawSummary := encodePBFields([]pbField{
		{num: 1, wireType: 2, raw: []byte("ARR 数据修复")},
		{num: 9, wireType: 2, raw: wsMsg},
		{num: 17, wireType: 2, raw: trajMsg},
	})
	if _, err := sdb.Exec(
		`INSERT INTO conversation_summaries(conversation_id, title, workspace_uris, status, parent_conversation_id, nesting_depth, raw_summary) VALUES(?,?,?,?,?,?,?),(?,?,?,?,?,?,?)`,
		mainSID, "ARR 数据修复", `["`+oldURI+`"]`, "CASCADE_RUN_STATUS_IDLE", "", 0, rawSummary,
		subSID, "子会话梳理", `["`+oldURI+`"]`, "CASCADE_RUN_STATUS_IDLE", mainSID, 1, rawSummary,
	); err != nil {
		t.Fatal(err)
	}
	sdb.Close()

	// 构造主会话与子会话各自的 conversations/<sid>.db
	execBlob := encodePBFields([]pbField{
		{num: 10, wireType: 2, raw: buildPBStringField(12, oldURI)},
		{num: 17, wireType: 2, raw: buildPBStringField(12, oldURI)},
	})
	for _, sid := range []string{mainSID, subSID} {
		cdb, err := sql.Open("sqlite", filepath.Join(cliRoot, "conversations", sid+".db"))
		if err != nil {
			t.Fatal(err)
		}
		_, err = cdb.Exec(`
CREATE TABLE trajectory_metadata_blob(id TEXT PRIMARY KEY, data BLOB);
CREATE TABLE executor_metadata(idx INTEGER PRIMARY KEY, data BLOB);
INSERT INTO trajectory_metadata_blob VALUES('main', ?);
INSERT INTO executor_metadata VALUES(1, ?);
`, trajMsg, execBlob)
		if err != nil {
			t.Fatal(err)
		}
		cdb.Close()
	}

	// 将文件时间拨回 10 分钟前，避免触发 2 分钟活跃写保护
	oldTime := time.Now().Add(-10 * time.Minute)
	for _, pth := range []string{sumPath, filepath.Join(cliRoot, "conversations", mainSID+".db"), filepath.Join(cliRoot, "conversations", subSID+".db")} {
		_ = os.Chtimes(pth, oldTime, oldTime)
	}

	// 写 history.jsonl（用 json.Marshal 兼容 Windows 反斜杠路径）
	histPath := filepath.Join(cliRoot, "history.jsonl")
	histLine, _ := json.Marshal(map[string]string{"conversationId": mainSID, "workspace": oldDir})
	_ = os.WriteFile(histPath, append(histLine, '\n'), 0o600)

	p := &Provider{
		HomeDir:      dir,
		Origins:      []string{cliRoot},
		DBBackupsDir: filepath.Join(dir, "db-backups"),
		OpenCheck:    func(string) bool { return false },
	}
	found := p.ScanOriginByCWD(oldDir, oldDir+string(filepath.Separator), "MacMini")
	if len(found) != 2 {
		t.Fatalf("ScanOriginByCWD 应同时扫出主会话与子会话（2 条），实际=%d", len(found))
	}

	done, err := p.MoveOriginSessions(found, newDir, "")
	if err != nil || len(done) != 2 {
		t.Fatalf("MoveOriginSessions 失败：done=%d err=%v", len(done), err)
	}

	// 1. 校验 conversation_summaries.db 备份与字段更新
	if baks, _ := os.ReadDir(p.DBBackupsDir); len(baks) == 0 {
		t.Fatalf("修改 conversation_summaries.db 前未生成备份")
	}
	sdb2, err := sql.Open("sqlite", sumPath)
	if err != nil {
		t.Fatal(err)
	}
	defer sdb2.Close()
	for _, sid := range []string{mainSID, subSID} {
		var ws string
		var raw []byte
		if err := sdb2.QueryRow(`SELECT workspace_uris, raw_summary FROM conversation_summaries WHERE conversation_id=?`, sid).Scan(&ws, &raw); err != nil {
			t.Fatal(err)
		}
		if ParseWorkspaceURIs(ws) != newDir {
			t.Fatalf("sid=%s workspace_uris 未更新：%q", sid, ws)
		}
		if !strings.Contains(string(raw), newURI) || strings.Contains(string(raw), oldURI) {
			t.Fatalf("sid=%s raw_summary URI 未完整替换", sid)
		}
		// 父级 git root（parentURI）不应被误改
		if !strings.Contains(string(raw), parentURI) {
			t.Fatalf("sid=%s 父级 git root URI 被误改", sid)
		}
		if _, ok := parsePBFields(raw); !ok {
			t.Fatalf("sid=%s raw_summary protobuf 结构损坏", sid)
		}
	}

	// 2. 校验 conversations/<sid>.db 内部 protobuf 与 quick_check
	for _, sid := range []string{mainSID, subSID} {
		cdb2, err := sql.Open("sqlite", filepath.Join(cliRoot, "conversations", sid+".db"))
		if err != nil {
			t.Fatal(err)
		}
		var metaBlob, exBlob []byte
		_ = cdb2.QueryRow(`SELECT data FROM trajectory_metadata_blob WHERE id='main'`).Scan(&metaBlob)
		_ = cdb2.QueryRow(`SELECT data FROM executor_metadata WHERE idx=1`).Scan(&exBlob)
		cdb2.Close()
		if !strings.Contains(string(metaBlob), newURI) || strings.Contains(string(metaBlob), oldURI) {
			t.Fatalf("sid=%s trajectory_metadata_blob 未更新", sid)
		}
		if !strings.Contains(string(exBlob), newURI) || strings.Contains(string(exBlob), oldURI) {
			t.Fatalf("sid=%s executor_metadata 未更新", sid)
		}
		if _, ok := parsePBFields(metaBlob); !ok {
			t.Fatalf("sid=%s trajectory_metadata_blob protobuf 损坏", sid)
		}
		if _, ok := parsePBFields(exBlob); !ok {
			t.Fatalf("sid=%s executor_metadata protobuf 损坏", sid)
		}
	}

	// 3. 校验 history.jsonl 更新
	hRaw, _ := os.ReadFile(histPath)
	var hObj map[string]string
	if err := json.Unmarshal(hRaw, &hObj); err != nil || hObj["workspace"] != newDir {
		t.Fatalf("history.jsonl 未更新：raw=%s parsed=%+v want=%q", string(hRaw), hObj, newDir)
	}

	// 4. 校验环境变量 ANTIGRAVITY_CONVERSATION_ID 命中当前运行会话
	pLive := &Provider{HomeDir: dir, Origins: []string{cliRoot}}
	t.Setenv("ANTIGRAVITY_CONVERSATION_ID", mainSID)
	if !pLive.IsSessionOpen(mainSID) {
		t.Fatalf("环境变量匹配当前会话时 IsSessionOpen 应返回 true")
	}
}
