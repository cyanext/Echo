// Package sqlite 封装纯 Go modernc.org/sqlite 的安全建库（0700 目录 + 0600 文件 + WAL + busy_timeout）、
// BEGIN IMMEDIATE 写事务、表列探测、VACUUM INTO 快照与有界繁忙重试。
package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	_ "modernc.org/sqlite"

	"github.com/cyanext/echo/internal/osutil"
)

// OpenOptions 控制 SQLite 连接打开行为。
type OpenOptions struct {
	ReadOnly          bool
	IncrementalVacuum bool
	Immutable         bool
}

// ExecQuerier 抽象 *sql.DB、*sql.Conn 与 *sql.Tx 的公共执行查询接口。
type ExecQuerier interface {
	ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
	PrepareContext(ctx context.Context, query string) (*sql.Stmt, error)
}

// Open 打开或安全初始化 SQLite 数据库（单连接池，默认 busy_timeout=5000 + WAL + synchronous=NORMAL）。
func Open(path string, opts OpenOptions) (*sql.DB, error) {
	if opts.ReadOnly {
		if _, err := os.Stat(path); err != nil {
			return nil, err
		}
		dsn := "file:" + filepath.ToSlash(path) + "?mode=ro&_pragma=busy_timeout(5000)"
		if opts.Immutable {
			dsn = "file:" + filepath.ToSlash(path) + "?mode=ro&immutable=1"
		}
		db, err := sql.Open("sqlite", dsn)
		if err != nil {
			return nil, err
		}
		db.SetMaxOpenConns(1)
		return db, nil
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	_ = osutil.ProtectPath(dir)
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	_ = f.Close()
	_ = osutil.ProtectPath(path)

	dsn := "file:" + filepath.ToSlash(path) + "?_pragma=busy_timeout(5000)&_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)"
	if opts.IncrementalVacuum {
		dsn += "&_pragma=auto_vacuum(INCREMENTAL)"
	}
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	if _, err := db.Exec("PRAGMA busy_timeout=5000;"); err != nil {
		_ = db.Close()
		return nil, err
	}
	return db, nil
}

// ImmediateTx 在单连接上显式开启 BEGIN IMMEDIATE 短事务，回调成功则 COMMIT，出错或 panic 则 ROLLBACK。
func ImmediateTx(ctx context.Context, db *sql.DB, fn func(q ExecQuerier) error) (err error) {
	conn, err := db.Conn(ctx)
	if err != nil {
		return err
	}
	defer conn.Close()
	if _, err := conn.ExecContext(ctx, "BEGIN IMMEDIATE"); err != nil {
		return err
	}
	defer func() {
		if p := recover(); p != nil {
			_, _ = conn.ExecContext(context.Background(), "ROLLBACK")
			panic(p)
		}
		if err != nil {
			_, _ = conn.ExecContext(context.Background(), "ROLLBACK")
		}
	}()
	if err = fn(conn); err != nil {
		return err
	}
	_, err = conn.ExecContext(ctx, "COMMIT")
	return err
}

// QueryEach 执行查询并对每一行回调 fn，自动关闭 Rows。
func QueryEach(ctx context.Context, q ExecQuerier, query string, fn func(*sql.Rows), args ...any) error {
	rows, err := q.QueryContext(ctx, query, args...)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		fn(rows)
	}
	return rows.Err()
}

// TableColumns 返回指定表的所有列名集合。
func TableColumns(db ExecQuerier, table string) map[string]bool {
	cols := map[string]bool{}
	_ = QueryEach(context.Background(), db, "PRAGMA table_info("+table+")", func(r *sql.Rows) {
		var cid, notnull, pk int
		var name, ctype string
		var dflt any
		if r.Scan(&cid, &name, &ctype, &notnull, &dflt, &pk) == nil {
			cols[name] = true
		}
	})
	return cols
}

// VacuumInto 执行一致性快照备份（VACUUM INTO）。
func VacuumInto(ctx context.Context, db *sql.DB, dst string) error {
	escaped := strings.ReplaceAll(dst, "'", "''")
	_, err := db.ExecContext(ctx, "VACUUM INTO '"+escaped+"'")
	return err
}

// BackupKeep 将 SQLite 快照备份至 backupsDir（按 prefix + 时间戳命名），并保留最近 keep 份。
func BackupKeep(ctx context.Context, db *sql.DB, backupsDir, prefix string, keep int) error {
	if err := os.MkdirAll(backupsDir, 0o700); err != nil {
		return err
	}
	stamp := time.Now().Format("20060102-150405")
	out := filepath.Join(backupsDir, prefix+"-"+stamp+".sqlite")
	for i := 2; ; i++ {
		if _, err := os.Stat(out); errors.Is(err, os.ErrNotExist) {
			break
		}
		out = filepath.Join(backupsDir, fmt.Sprintf("%s-%s-%d.sqlite", prefix, stamp, i))
	}
	if err := VacuumInto(ctx, db, out); err != nil {
		return err
	}
	if keep <= 0 {
		keep = 10
	}
	entries, _ := os.ReadDir(backupsDir)
	var files []string
	for _, e := range entries {
		if !e.IsDir() && strings.HasPrefix(e.Name(), prefix+"-") && strings.HasSuffix(e.Name(), ".sqlite") {
			files = append(files, e.Name())
		}
	}
	sort.Slice(files, func(i, j int) bool { return files[i] > files[j] })
	for _, name := range files[min(keep, len(files)):] {
		_ = os.Remove(filepath.Join(backupsDir, name))
	}
	return nil
}

// RetryBusy 对 SQLITE_BUSY / database is locked 做有界指数退避重试。
func RetryBusy(ctx context.Context, maxTries int, fn func() error) error {
	if maxTries <= 0 {
		maxTries = 8
	}
	backoff := 25 * time.Millisecond
	var lastErr error
	for i := 0; i < maxTries; i++ {
		if err := ctx.Err(); err != nil {
			return err
		}
		if err := fn(); err == nil {
			return nil
		} else {
			lastErr = err
			low := strings.ToLower(err.Error())
			if !strings.Contains(low, "busy") && !strings.Contains(low, "locked") {
				return err
			}
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(backoff):
			if backoff < 500*time.Millisecond {
				backoff *= 2
			}
		}
	}
	return fmt.Errorf("数据库繁忙，超过最大重试次数：%w", lastErr)
}
