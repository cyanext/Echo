package index

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/cyanext/echo/internal/claude"
	"github.com/cyanext/echo/internal/provider"
)

func TestBranchLinksIncrementalCacheAndEnglishSearchRoles(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "索引.sqlite")
	backupRoot := filepath.Join(dir, "backup")
	projDir := filepath.Join(backupRoot, "MacA", "claude", "projects", "-tmp-demo")
	_ = os.MkdirAll(projDir, 0o755)

	parentID := "11111111-1111-1111-1111-111111111111"
	childID := "22222222-2222-2222-2222-222222222222"
	parentFile := filepath.Join(projDir, parentID+".jsonl")
	childFile := filepath.Join(projDir, childID+".jsonl")

	parentLines := `{"type":"user","uuid":"u1","timestamp":"2026-12-10T10:00:00Z","cwd":"/tmp/demo","origin":{"kind":"human"},"message":{"role":"user","content":"开始开发回响核心模块"}}` + "\n" +
		`{"type":"assistant","uuid":"a1","timestamp":"2026-12-10T10:00:05Z","message":{"id":"m1","role":"assistant","content":[{"type":"text","text":"好的，我们按五层架构实现。"}]}}` + "\n" +
		`{"type":"user","uuid":"u2","timestamp":"2026-12-10T10:10:00Z","cwd":"/tmp/demo","origin":{"kind":"human"},"message":{"role":"user","content":"第二轮继续推进"}}` + "\n"
	childLines := `{"type":"user","uuid":"u3","timestamp":"2026-12-10T11:00:00Z","cwd":"/tmp/demo","origin":{"kind":"human"},"message":{"role":"user","content":"/ech context 11111111-1111-1111-1111-111111111111 1 继续优化检索"}}` + "\n" +
		`{"type":"assistant","uuid":"a3","timestamp":"2026-12-10T11:00:05Z","message":{"id":"m2","role":"assistant","content":[{"type":"text","text":"已接上分叉会话。"}]}}` + "\n"

	_ = os.WriteFile(parentFile, []byte(parentLines), 0o600)
	_ = os.WriteFile(childFile, []byte(childLines), 0o600)

	reg := provider.NewRegistry(claude.New())
	sessions := reg.ScanAllBackupsCached(backupRoot, nil)
	res, err := Update(dbPath, reg, sessions)
	if err != nil || res.Changed != 2 {
		t.Fatalf("Update 失败：res=%+v err=%v", res, err)
	}

	parentRef, _ := GetBranches(dbPath, childFile)
	if parentRef == nil || parentRef.SessionID != parentID || parentRef.Turn != 1 || parentRef.ForkLine != 2 {
		t.Fatalf("子会话分叉关系或轮次/行号计算不符：%+v", parentRef)
	}
	_, children := GetBranches(dbPath, parentFile)
	if len(children) != 1 || children[0].SessionID != childID || children[0].Turn != 1 {
		t.Fatalf("父会话子分支不符：%+v", children)
	}
	limits := CallerBranchLimits(dbPath, childID)
	if limits[parentID] != 2 {
		t.Fatalf("CallerBranchLimits 分支视野隔离行号错误：%+v", limits)
	}

	db, err := Open(dbPath, false)
	if err != nil {
		t.Fatal(err)
	}
	_ = CacheUpsertBatch(db, "meta", map[string]string{"k1": `{"a":1}`, "k2": `{"b":2}`})
	_ = CacheUpsertBatch(db, "meta", map[string]string{"k1": `{"a":99}`})
	allCache := CacheAll(db, "meta")
	if v, ok := allCache["k1"]; !ok || v != `{"a":99}` {
		t.Fatalf("CacheUpsertBatch 更新失败：ok=%v v=%s", ok, v)
	}
	if v, ok := allCache["k2"]; !ok || v != `{"b":2}` {
		t.Fatalf("其他缓存 key 被误清空：ok=%v v=%s", ok, v)
	}
	db.Close()

	sr, err := Search(dbPath, SearchOpts{Query: "回响核心模块"})
	if err != nil || sr.Total == 0 || len(sr.Groups) == 0 || sr.Groups[0].Hits[0].Role != "user" {
		t.Fatalf("Search 角色必须为英文枚举 user，实际：%+v err=%v", sr, err)
	}
}

func TestNoToolRowsInIndexAndVersionSegmentsPreserved(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "索引.sqlite")
	backupRoot := filepath.Join(dir, "backup")
	projDir := filepath.Join(backupRoot, "MacA", "claude", "projects", "-tmp-seg")
	_ = os.MkdirAll(projDir, 0o755)

	sid := "33333333-3333-3333-3333-333333333333"
	sessFile := filepath.Join(projDir, sid+".jsonl")
	raw := `{"type":"user","uuid":"u1","timestamp":"2026-12-10T10:00:00Z","cwd":"/tmp/seg","origin":{"kind":"human"},"message":{"role":"user","content":"开始实现第一版功能"}}` + "\n" +
		`{"type":"assistant","uuid":"a1","timestamp":"2026-12-10T10:01:00Z","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"git commit -m \"v1.2.0 发布索引瘦身\""}}]}}` + "\n" +
		`{"type":"user","uuid":"tr1","timestamp":"2026-12-10T10:01:05Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"[main 1234567] v1.2.0 发布索引瘦身"}]}}` + "\n" +
		`{"type":"user","uuid":"u2","timestamp":"2026-12-10T10:05:00Z","cwd":"/tmp/seg","origin":{"kind":"human"},"message":{"role":"user","content":"继续推进第二阶段任务"}}` + "\n"
	_ = os.WriteFile(sessFile, []byte(raw), 0o600)

	reg := provider.NewRegistry(claude.New())
	sessions := reg.ScanAllBackupsCached(backupRoot, nil)
	if _, err := Update(dbPath, reg, sessions); err != nil {
		t.Fatalf("Update 失败：%v", err)
	}

	// 工具命令不进入 lines 表，搜索工具专属命令文本返回 0 命中
	srTool, err := Search(dbPath, SearchOpts{Query: "git commit"})
	if err != nil || srTool.Total != 0 {
		t.Fatalf("工具行不应被索引，实际：%+v err=%v", srTool, err)
	}
	// 对话正文经 FTS5 (detail=none) 正常命中
	srText, err := Search(dbPath, SearchOpts{Query: "第二阶段任务"})
	if err != nil || srText.Total != 1 {
		t.Fatalf("正文 FTS5 检索应命中 1 条，实际：%+v err=%v", srText, err)
	}
	// 即使不索引工具行，版本提交仍应正确切出「版本后」分段
	segs := GetSegments(dbPath, sessFile)
	if len(segs) != 2 || segs[1].Kind != "版本后" {
		t.Fatalf("版本提交应正确触发版本后分段，实际：%+v", segs)
	}
}
