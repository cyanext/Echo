package codex

import (
	"database/sql"
	"path/filepath"
	"strings"
	"testing"
	"time"

	_ "modernc.org/sqlite"

	"github.com/cyanext/echo/internal/osutil"
)

func TestSafeTargetPathBlocksTraversal(t *testing.T) {
	origin := t.TempDir()
	now := time.Date(2026, 12, 14, 10, 0, 0, 0, time.UTC)

	// 1. 正常 rollout 日期文件名
	got, err := SafeTargetPath("/backup/rollout-2026-11-05-12345678-1234-1234-1234-1234567890ab.jsonl", origin, now)
	if err != nil {
		t.Fatalf("合法路径被误拒：%v", err)
	}
	wantSuffix := filepath.Join("sessions", "2026", "11", "05", "rollout-2026-11-05-12345678-1234-1234-1234-1234567890ab.jsonl")
	if !strings.HasSuffix(got, wantSuffix) {
		t.Fatalf("目标路径不符：got=%s wantSuffix=%s", got, wantSuffix)
	}

	// 2. 恶意日期段含 .. 企图逃逸：必须拦截且不得逃出 sessions/
	gotBadDate, err := SafeTargetPath("/backup/2026/../01/rollout-2026-..-01-12345678.jsonl", origin, now)
	if err == nil {
		// 含 ".." 的文件名必须直接拒绝
		t.Fatalf("含 .. 的文件名必须被拒绝，却返回了：%s", gotBadDate)
	}

	// 3. 非数字目录日期段不应被拼入路径，应安全回退到 now 且严格处于 sessions 下
	gotFallback, err := SafeTargetPath("/backup/evil/ab/cd/custom-session-12345678.jsonl", origin, now)
	if err != nil {
		t.Fatalf("非数字目录回退失败：%v", err)
	}
	if _, err := osutil.EnsureUnderDir(filepath.Join(origin, "sessions"), gotFallback); err != nil {
		t.Fatalf("结果逃出 sessions 目录：%v", err)
	}
	if !strings.Contains(osutil.NormalizeSep(gotFallback), "/sessions/2026/12/14/") {
		t.Fatalf("非数字日期目录未回退到安全日期：%s", gotFallback)
	}

	// 4. 校验 ValidateDateSegments 严格拒绝非数字
	if ValidateDateSegments("2026", "..", "01") || ValidateDateSegments("2026", "13", "01") || ValidateDateSegments("202a", "01", "01") {
		t.Fatalf("ValidateDateSegments 未拦截非法日期段")
	}
}

func TestRemoveThreadsAndBackupDB(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "state_5.sqlite")
	backupsDir := filepath.Join(dir, "backups")

	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`CREATE TABLE threads(id TEXT PRIMARY KEY, rollout_path TEXT, cwd TEXT, archived INTEGER);
INSERT INTO threads VALUES('t1', '/a/1.jsonl', '/work', 0), ('t2', '/a/2.jsonl', '/work', 0);`)
	if err != nil {
		t.Fatal(err)
	}
	db.Close()

	n, err := RemoveThreads(dbPath, backupsDir, []string{"t1"})
	if err != nil || n != 1 {
		t.Fatalf("RemoveThreads 失败：n=%d err=%v", n, err)
	}
	if err := SyncDB(dbPath, backupsDir, "t2", "/new/2.jsonl", "/newcwd"); err != nil {
		t.Fatalf("SyncDB 失败：%v", err)
	}

	db, err = sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var cnt int
	var rp, cwd string
	_ = db.QueryRow(`SELECT count(*) FROM threads`).Scan(&cnt)
	_ = db.QueryRow(`SELECT rollout_path, cwd FROM threads WHERE id='t2'`).Scan(&rp, &cwd)
	if cnt != 1 || rp != "/new/2.jsonl" || cwd != "/newcwd" {
		t.Fatalf("SQLite 状态不符：cnt=%d rp=%s cwd=%s", cnt, rp, cwd)
	}
}
