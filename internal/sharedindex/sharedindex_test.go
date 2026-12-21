package sharedindex

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	_ "modernc.org/sqlite"

	"github.com/cyanext/echo/internal/provider"
)

type fakeSource struct {
	entries  map[string]provider.SharedFileEntry
	prefixes []string
	rows     []provider.SharedRow
}

func (f fakeSource) ScanSharedFiles() (map[string]provider.SharedFileEntry, []string) {
	return f.entries, f.prefixes
}

func (f fakeSource) ReadSharedChunk(_ string, _ int64, line0, _ int, _ map[string]bool) ([]provider.SharedRow, int64, int, bool, error) {
	return f.rows, 128, line0 + len(f.rows), false, nil
}

func TestSharedIndexBatchCompatItemsPreservedAndSchemaYield(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "shared.sqlite")
	rootDir := filepath.Join(dir, "projects")
	_ = os.MkdirAll(rootDir, 0o755)

	// 1. 模拟无 src.app 列的共享库，并含一条 items:// 虚拟记录与一条非托管路径记录
	initDB, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	_, err = initDB.Exec(`
CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT);
CREATE TABLE src(id INTEGER PRIMARY KEY, sid TEXT UNIQUE, path TEXT, size INTEGER, done INTEGER, lines INTEGER, head TEXT, rules INTEGER, updated REAL, writer TEXT);
CREATE TABLE talk(id INTEGER PRIMARY KEY, src INTEGER, off INTEGER, line INTEGER, ts TEXT, kind TEXT, peer TEXT, agent TEXT, uuid TEXT, text TEXT);
CREATE INDEX talk_src ON talk(src, off);
CREATE VIRTUAL TABLE talk_fts USING fts5(text, content='talk', content_rowid='id', tokenize='trigram');
CREATE TRIGGER talk_ai AFTER INSERT ON talk BEGIN INSERT INTO talk_fts(rowid, text) VALUES (new.id, new.text); END;
CREATE TRIGGER talk_ad AFTER DELETE ON talk BEGIN INSERT INTO talk_fts(talk_fts, rowid, text) VALUES('delete', old.id, old.text); END;
INSERT INTO meta VALUES('schema', '1'), ('root', ?);
INSERT INTO src(sid, path, size, done, lines, head, rules, updated, writer) VALUES
  ('virt_item_01', 'items://virt_item_01', 1, 1, 1, 'abc', 2, 1000, 'peer-app'),
  ('other_tool_01', '/other/peer/session.jsonl', 1, 1, 1, 'def', 2, 1000, 'peer-app');
INSERT INTO talk(src, off, line, ts, kind, uuid, text) VALUES(1, 0, 1, '2026-12-01T00:00:00Z', 'user', 'item:1', '统一检索关键词 虚拟条目不应返回');
`, rootDir)
	if err != nil {
		t.Fatal(err)
	}
	initDB.Close()

	// 2. 空 MetaRoot 绝不允许写入共享索引（防把跨应用共享库的 meta.root 写空锁死）
	emptyRootIdx := New(Options{DBPath: dbPath, MetaRoot: ""})
	skipRes, err := emptyRootIdx.CatchUp(context.Background())
	if err != nil || !skipRes.Skipped {
		t.Fatalf("空 MetaRoot 必须跳过写入：res=%+v err=%v", skipRes, err)
	}

	// 3. 构造 > 500 行（620 行）验证 <= 500 小批次 BEGIN IMMEDIATE 短事务提交
	sessFile := filepath.Join(rootDir, "sess_batch_01.jsonl")
	_ = os.WriteFile(sessFile, []byte("dummy\n"), 0o600)
	st, _ := os.Stat(sessFile)
	var manyRows []provider.SharedRow
	for i := 1; i <= 620; i++ {
		manyRows = append(manyRows, provider.SharedRow{
			Off: int64(i * 10), Line: i, TS: "2026-12-10T10:00:00Z", Kind: "user",
			UUID: fmt.Sprintf("u%d", i), Text: fmt.Sprintf("统一检索关键词 第 %d 条消息", i),
		})
	}
	idx := New(Options{
		DBPath:   dbPath,
		MetaRoot: rootDir,
		Sources: []FileSource{
			fakeSource{
				entries: map[string]provider.SharedFileEntry{
					"sess_batch_01": {Path: sessFile, Size: st.Size(), App: "testapp"},
				},
				prefixes: []string{rootDir + string(filepath.Separator)},
				rows:     manyRows,
			},
		},
	})
	res, err := idx.CatchUp(context.Background())
	if err != nil || res.Changed != 1 || res.Rows != 620 {
		t.Fatalf("分批 CatchUp 失败：res=%+v err=%v", res, err)
	}

	hits, err := idx.SearchFiltered(context.Background(), "统一检索关键词 第 620 条", 20, SearchFilter{})
	if err != nil || len(hits) != 1 || hits[0].Sid != "sess_batch_01" {
		t.Fatalf("Search 失败：hits=%+v err=%v", hits, err)
	}

	// 验证 items:// 与其他应用记录均未被清理误删
	checkDB, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	var keptOther int
	_ = checkDB.QueryRow(`SELECT count(*) FROM src WHERE sid IN ('virt_item_01', 'other_tool_01')`).Scan(&keptOther)
	if keptOther != 2 {
		t.Fatalf("其他应用写入的虚拟记录或非托管记录被误删：kept=%d", keptOther)
	}

	// 4. 模拟未来 schema="2"，验证自动退让只读（CatchUp 返回 Skipped=true, err=nil）
	_, _ = checkDB.Exec(`UPDATE meta SET v='2' WHERE k='schema'`)
	checkDB.Close()

	yieldRes, err := idx.CatchUp(context.Background())
	if err != nil || !yieldRes.Skipped {
		t.Fatalf("遇 schema!='1' 必须自动只读退让：res=%+v err=%v", yieldRes, err)
	}
}

func TestSharedIndexFreshDBPermissionsAndAutoVacuum(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "fresh", "会话索引.sqlite")
	rootDir := filepath.Join(dir, "root")
	_ = os.MkdirAll(rootDir, 0o755)

	idx := New(Options{DBPath: dbPath, MetaRoot: rootDir})
	db, writable, hasAppCol, err := idx.openDB(false)
	if err != nil {
		t.Fatalf("新建共享索引失败：%v", err)
	}
	defer db.Close()

	if !writable || !hasAppCol {
		t.Fatalf("新建共享索引状态错误：writable=%v hasAppCol=%v", writable, hasAppCol)
	}
	var av int
	if err := db.QueryRow(`PRAGMA auto_vacuum;`).Scan(&av); err != nil || av != 2 {
		t.Fatalf("预期 auto_vacuum=2 (INCREMENTAL)，实际=%d err=%v", av, err)
	}
	st, err := os.Stat(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" {
		if perm := st.Mode().Perm(); perm != 0o600 {
			t.Fatalf("预期共享索引文件权限 0600，实际=%o", perm)
		}
	}
}

func TestSharedIndexSymlinkMetaRootPreservedAndFilterPushdown(t *testing.T) {
	dir := t.TempDir()
	realRoot := filepath.Join(dir, "real-projects")
	_ = os.MkdirAll(realRoot, 0o755)
	linkRoot := filepath.Join(dir, "link-projects")
	if err := os.Symlink(realRoot, linkRoot); err != nil {
		t.Skipf("当前环境不支持创建软链：%v", err)
	}
	dbPath := filepath.Join(dir, "shared.sqlite")

	// 1. P0-4：经软链路径建库时，meta.root 必须保持未展开的 linkRoot（兼容共享索引精确比对）
	idxLink := New(Options{DBPath: dbPath, MetaRoot: linkRoot})
	db, writable, _, err := idxLink.openDB(false)
	if err != nil || !writable {
		t.Fatalf("软链 MetaRoot 建库失败：writable=%v err=%v", writable, err)
	}
	var storedRoot string
	_ = db.QueryRow(`SELECT v FROM meta WHERE k='root'`).Scan(&storedRoot)
	db.Close()
	if storedRoot != filepath.Clean(linkRoot) {
		t.Fatalf("meta.root 必须保持未展开标准路径 %q，实际=%q", filepath.Clean(linkRoot), storedRoot)
	}

	// 2. 用展开后的真实路径打开同一库，内存规范化比对仍判 writable=true
	idxReal := New(Options{DBPath: dbPath, MetaRoot: realRoot})
	db2, writable2, _, err := idxReal.openDB(false)
	if err != nil || !writable2 {
		t.Fatalf("真实路径打开软链建库应判可写：writable=%v err=%v", writable2, err)
	}
	db2.Close()

	// 3. P0-6：SearchFiltered 将 app / from / until 下推 SQL WHERE
	f1 := filepath.Join(realRoot, "s1.jsonl")
	_ = os.WriteFile(f1, []byte("x\n"), 0o600)
	st1, _ := os.Stat(f1)
	idxPush := New(Options{
		DBPath:   dbPath,
		MetaRoot: linkRoot,
		Sources: []FileSource{
			fakeSource{
				entries: map[string]provider.SharedFileEntry{
					"s1_filter": {Path: f1, Size: st1.Size(), App: "appA"},
				},
				prefixes: []string{realRoot + string(filepath.Separator)},
				rows: []provider.SharedRow{
					{Off: 0, Line: 1, TS: "2026-12-01T10:00:00Z", Kind: "user", UUID: "u1", Text: "过滤下推核心关键词"},
					{Off: 10, Line: 2, TS: "2026-12-15T10:00:00Z", Kind: "user", UUID: "u2", Text: "过滤下推核心关键词"},
				},
			},
		},
	})
	if _, err := idxPush.CatchUp(context.Background()); err != nil {
		t.Fatal(err)
	}
	hits, err := idxPush.SearchFiltered(context.Background(), "过滤下推核心关键词", 10, SearchFilter{App: "appA", From: "2026-12-10T00:00:00Z"})
	if err != nil || len(hits) != 1 || hits[0].Line != 2 {
		t.Fatalf("SQL 过滤下推应仅命中 12-15 第 2 行，实际 hits=%+v err=%v", hits, err)
	}
}
