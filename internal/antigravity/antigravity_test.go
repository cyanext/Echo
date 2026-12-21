package antigravity

import (
	"database/sql"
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
