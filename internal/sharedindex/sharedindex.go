// Package sharedindex 实现跨应用共享的本机对话全文索引（会话索引.sqlite，schema=1, rules=2）。
package sharedindex

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/sqlite"
)

const (
	Schema, ItemPathPrefix    = "1", "items://"
	Rules, MaxQuery, batchCap = 2, 200, 500
	sharedDDL                 = `CREATE TABLE IF NOT EXISTS src(id INTEGER PRIMARY KEY, sid TEXT UNIQUE, path TEXT, size INTEGER, done INTEGER, lines INTEGER, head TEXT, rules INTEGER, updated REAL, writer TEXT, app TEXT DEFAULT ''); CREATE TABLE IF NOT EXISTS talk(id INTEGER PRIMARY KEY, src INTEGER, off INTEGER, line INTEGER, ts TEXT, kind TEXT, peer TEXT, agent TEXT, uuid TEXT, text TEXT); CREATE INDEX IF NOT EXISTS talk_src ON talk(src, off); CREATE VIRTUAL TABLE IF NOT EXISTS talk_fts USING fts5(text, content='talk', content_rowid='id', tokenize='trigram'); CREATE TRIGGER IF NOT EXISTS talk_ai AFTER INSERT ON talk BEGIN INSERT INTO talk_fts(rowid, text) VALUES (new.id, new.text); END; CREATE TRIGGER IF NOT EXISTS talk_ad AFTER DELETE ON talk BEGIN INSERT INTO talk_fts(talk_fts, rowid, text) VALUES('delete', old.id, old.text); END;`
)

var ErrNoIndex = errors.New("共享会话索引不可用")

func DefaultPath() string {
	if env := strings.TrimSpace(os.Getenv("ECHO_SHARED_INDEX")); env != "" {
		return env
	}
	return osutil.AppDataDir("cyanext", "会话索引.sqlite")
}

func ValidID(s string) bool            { return provider.ValidSessionID(s) }
func Head(file string, n int64) string { return jsonl.HeadSHA256(file, n) }

type FileSource interface {
	ScanSharedFiles() (entries map[string]provider.SharedFileEntry, prefixes []string)
	ReadSharedChunk(path string, fromOffset int64, line0, maxPrevStep int, seen map[string]bool) ([]provider.SharedRow, int64, int, bool, error)
}
type CatchUpResult struct {
	Changed, Rows int
	Skipped       bool
}
type Hit struct {
	Sid, Path, App, TS, Kind, Peer, Agent, Snip string
	Off                                         int64
	Line                                        int
}
type SearchFilter struct{ App, Sid, From, Until string }
type Options struct {
	DBPath, MetaRoot string
	Sources          []FileSource
}
type Index struct {
	dbPath, metaRoot string
	sources          []FileSource
	mu               sync.Mutex
}

func New(opts Options) *Index {
	p, root := opts.DBPath, ""
	if p == "" {
		p = DefaultPath()
	}
	if s := strings.TrimSpace(opts.MetaRoot); s != "" {
		root = filepath.Clean(s)
	}
	return &Index{dbPath: p, metaRoot: root, sources: append([]FileSource(nil), opts.Sources...)}
}

func NewFromRegistry(dbPath, metaRoot string, reg *provider.Registry) *Index {
	var sources []FileSource
	if reg != nil {
		if metaRoot == "" {
			metaRoot = reg.SharedMetaRoot()
		}
		for _, p := range reg.All() {
			if p.Caps().SupportsSharedIndex {
				sources = append(sources, p)
			}
		}
	}
	return New(Options{DBPath: dbPath, MetaRoot: metaRoot, Sources: sources})
}

func (x *Index) openDB(readonly bool) (*sql.DB, bool, bool, error) {
	if x.dbPath == "" {
		return nil, false, false, ErrNoIndex
	}
	probeRO := func() (*sql.DB, string, error) {
		db, err := sqlite.Open(x.dbPath, sqlite.OpenOptions{ReadOnly: true})
		var sc string
		if err == nil {
			_ = db.QueryRow(`SELECT v FROM meta WHERE k='schema'`).Scan(&sc)
		}
		return db, sc, err
	}
	if readonly {
		db, sc, err := probeRO()
		if err != nil || sc != Schema {
			if db != nil {
				db.Close()
			}
			return nil, false, false, ErrNoIndex
		}
		return db, false, sqlite.TableColumns(db, "src")["app"], nil
	}
	if ro, sc, err := probeRO(); err == nil {
		ro.Close()
		if sc != "" && sc != Schema {
			return nil, false, false, ErrNoIndex
		}
	}
	db, err := sqlite.Open(x.dbPath, sqlite.OpenOptions{IncrementalVacuum: true})
	if err != nil {
		return nil, false, false, err
	}
	meta, ctx := map[string]string{}, context.Background()
	err = sqlite.ImmediateTx(ctx, db, func(q sqlite.ExecQuerier) error {
		if _, e := q.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT)`); e != nil {
			return e
		}
		_ = sqlite.QueryEach(ctx, q, `SELECT k, v FROM meta`, func(r *sql.Rows) {
			var k, v string
			if r.Scan(&k, &v) == nil {
				meta[k] = v
			}
		})
		if meta["schema"] == "" {
			if _, e := q.ExecContext(ctx, sharedDDL); e != nil {
				return e
			}
			_, e := q.ExecContext(ctx, `INSERT INTO meta(k, v) VALUES('schema', ?), ('root', ?)`, Schema, x.metaRoot)
			meta["schema"], meta["root"] = Schema, x.metaRoot
			return e
		}
		if meta["root"] == "" && x.metaRoot != "" && meta["schema"] == Schema {
			_, _ = q.ExecContext(ctx, `INSERT OR REPLACE INTO meta(k, v) VALUES('root', ?)`, x.metaRoot)
			meta["root"] = x.metaRoot
		}
		return nil
	})
	if err != nil || meta["schema"] != Schema {
		db.Close()
		return nil, false, false, map[bool]error{true: ErrNoIndex, false: err}[err == nil]
	}
	writable := x.metaRoot != "" && (meta["root"] == "" || meta["root"] == x.metaRoot || osutil.ResolvePath(meta["root"]) == osutil.ResolvePath(x.metaRoot))
	return db, writable, sqlite.TableColumns(db, "src")["app"], nil
}

func (x *Index) CatchUp(ctx context.Context) (CatchUpResult, error) {
	x.mu.Lock()
	defer x.mu.Unlock()
	db, writable, hasApp, err := x.openDB(false)
	if err != nil || !writable {
		if db != nil {
			db.Close()
		}
		if err == nil || errors.Is(err, ErrNoIndex) {
			return CatchUpResult{Skipped: true}, nil
		}
		return CatchUpResult{}, err
	}
	defer db.Close()

	type srcRow struct {
		ID, Size, Done     int64
		Lines, Rules       int
		Sid, Path, Head, A string
		Updated            float64
	}
	listed, owner, prefixes := map[string]provider.SharedFileEntry{}, map[string]FileSource{}, []string(nil)
	for _, s := range x.sources {
		if s != nil {
			entries, pfxs := s.ScanSharedFiles()
			prefixes = append(prefixes, pfxs...)
			for sid, e := range entries {
				if _, dup := listed[sid]; !dup && ValidID(sid) && !strings.HasPrefix(e.Path, ItemPathPrefix) {
					listed[sid], owner[sid] = e, s
				}
			}
		}
	}
	if len(prefixes) == 0 && len(listed) == 0 {
		return CatchUpResult{Skipped: true}, nil
	}
	res, known := CatchUpResult{}, map[string]srcRow{}
	appSel := map[bool]string{true: "COALESCE(app,'')", false: "''"}[hasApp]
	if err := sqlite.QueryEach(ctx, db, "SELECT sid, id, path, size, done, lines, head, rules, updated, "+appSel+" FROM src", func(rows *sql.Rows) {
		var r srcRow
		if rows.Scan(&r.Sid, &r.ID, &r.Path, &r.Size, &r.Done, &r.Lines, &r.Head, &r.Rules, &r.Updated, &r.A) == nil {
			known[r.Sid] = r
		}
	}); err != nil {
		return res, err
	}

	now := float64(time.Now().UnixMilli()) / 1000
	type job struct {
		sid   string
		e     provider.SharedFileEntry
		s     FileSource
		from  int64
		line0 int
		old   *srcRow
		reset bool
	}
	var jobs []job
	for sid, e := range listed {
		if k, has := known[sid]; !has {
			jobs = append(jobs, job{sid: sid, e: e, s: owner[sid]})
		} else if k.Rules > Rules && now-k.Updated < 86400 {
			continue
		} else if k.Rules == Rules && e.Size == k.Size {
			if e.Path != k.Path && Head(e.Path, k.Done) == k.Head {
				_ = sqlite.ImmediateTx(ctx, db, func(q sqlite.ExecQuerier) error {
					_, e2 := q.ExecContext(ctx, `UPDATE src SET path=? WHERE id=? AND done=?`, e.Path, k.ID, k.Done)
					return e2
				})
			}
		} else if cp := k; k.Rules != Rules || e.Size < k.Done || Head(e.Path, k.Done) != k.Head {
			jobs = append(jobs, job{sid: sid, e: e, s: owner[sid], old: &cp, reset: true})
		} else {
			jobs = append(jobs, job{sid: sid, e: e, s: owner[sid], from: k.Done, line0: k.Lines, old: &cp})
		}
	}

	for _, j := range jobs {
		if ctx.Err() != nil {
			return res, ctx.Err()
		}
		seen, maxPrev := map[string]bool{}, -1
		if j.from > 0 && j.old != nil {
			_ = sqlite.QueryEach(ctx, db, `SELECT uuid FROM talk WHERE src=? AND uuid<>''`, func(r *sql.Rows) {
				var u string
				if r.Scan(&u) == nil {
					seen[u] = true
					if _, suf, ok := strings.Cut(u, ":"); ok {
						if n, e := strconv.Atoi(suf); e == nil && n > maxPrev {
							maxPrev = n
						}
					}
				}
			}, j.old.ID)
		}
		rows, done, lines, rewind, e := j.s.ReadSharedChunk(j.e.Path, j.from, j.line0, maxPrev, seen)
		if e == nil && rewind {
			rows, done, lines, _, e = j.s.ReadSharedChunk(j.e.Path, 0, 0, -1, map[string]bool{})
			j.reset = true
		}
		head := ""
		if e == nil {
			head = Head(j.e.Path, done)
		}
		if e != nil || (head == "" && done == 0 && len(rows) == 0 && j.e.Size > 0) {
			continue
		}
		var curID int64
		skip := false
		if err := sqlite.ImmediateTx(ctx, db, func(q sqlite.ExecQuerier) error {
			var curDone int64
			rErr := q.QueryRowContext(ctx, `SELECT id, done FROM src WHERE sid=?`, j.sid).Scan(&curID, &curDone)
			if j.old == nil {
				if rErr == nil {
					skip = true
					return nil
				}
				r, e := q.ExecContext(ctx, `INSERT INTO src(sid,path,size,done,lines,head,rules,updated,writer) VALUES(?,?,0,0,0,'',?,?,'echo')`, j.sid, j.e.Path, Rules, now)
				if curID, _ = r.LastInsertId(); e == nil && hasApp {
					_, e = q.ExecContext(ctx, `UPDATE src SET app=? WHERE id=?`, string(j.e.App), curID)
				}
				return e
			}
			if rErr != nil || curID != j.old.ID || curDone != j.old.Done {
				skip = true
				return nil
			}
			if j.from == 0 || j.reset {
				if _, e := q.ExecContext(ctx, `DELETE FROM talk WHERE src=?`, curID); e != nil {
					return e
				}
				_, e := q.ExecContext(ctx, `UPDATE src SET done=0, lines=0, head='' WHERE id=?`, curID)
				return e
			}
			return nil
		}); err != nil {
			return res, err
		} else if skip {
			continue
		}
		for start := 0; ; start += batchCap {
			end := min(len(rows), start+batchCap)
			chunk, last := rows[start:end], end >= len(rows)
			if err := sqlite.ImmediateTx(ctx, db, func(q sqlite.ExecQuerier) error {
				for _, r := range chunk {
					pv, av := sql.NullString{String: r.Peer, Valid: r.Peer != ""}, sql.NullString{String: r.Agent, Valid: r.Agent != ""}
					if _, e := q.ExecContext(ctx, `INSERT INTO talk(src,off,line,ts,kind,peer,agent,uuid,text) VALUES(?,?,?,?,?,?,?,?,?)`, curID, r.Off, r.Line, r.TS, r.Kind, pv, av, r.UUID, r.Text); e != nil {
						return e
					}
				}
				upd := float64(time.Now().UnixMilli()) / 1000
				if !last {
					if end < len(rows) && rows[end].Off > 0 {
						nextOff := rows[end].Off
						_, e := q.ExecContext(ctx, `UPDATE src SET done=?,lines=?,head=?,updated=?,writer='echo' WHERE id=?`, nextOff, rows[end-1].Line, Head(j.e.Path, nextOff), upd, curID)
						return e
					}
					return nil
				}
				_, e := q.ExecContext(ctx, `UPDATE src SET path=?,size=?,done=?,lines=?,head=?,rules=?,updated=?,writer='echo' WHERE id=?`, j.e.Path, j.e.Size, done, lines, head, Rules, upd, curID)
				if e == nil && hasApp {
					_, e = q.ExecContext(ctx, `UPDATE src SET app=? WHERE id=?`, string(j.e.App), curID)
				}
				return e
			}); err != nil {
				return res, err
			}
			if last {
				break
			}
		}
		res.Changed, res.Rows = res.Changed+1, res.Rows+len(rows)
	}

	var gone []int64
	for sid, k := range known {
		if _, ok := listed[sid]; !ok && !strings.HasPrefix(k.Path, ItemPathPrefix) {
			for _, pfx := range prefixes {
				if strings.HasPrefix(osutil.ResolvePath(k.Path), pfx) {
					gone = append(gone, k.ID)
					break
				}
			}
		}
	}
	if len(gone) > 0 {
		_ = sqlite.ImmediateTx(ctx, db, func(q sqlite.ExecQuerier) error {
			for _, id := range gone {
				_, _ = q.ExecContext(ctx, `DELETE FROM talk WHERE src=?`, id)
				_, _ = q.ExecContext(ctx, `DELETE FROM src WHERE id=?`, id)
			}
			return nil
		})
	}
	_, _ = db.ExecContext(ctx, `PRAGMA incremental_vacuum;`)
	return res, nil
}

func (x *Index) SearchFiltered(ctx context.Context, query string, limit int, f SearchFilter) ([]Hit, error) {
	if utf8.RuneCountInString(query) > MaxQuery {
		query = string([]rune(query)[:MaxQuery])
	}
	terms := strings.FieldsFunc(query, unicode.IsSpace)
	if len(terms) == 0 {
		return []Hit{}, nil
	}
	if limit <= 0 || limit > 500 {
		limit = 200
	}
	db, _, hasApp, err := x.openDB(true)
	if err != nil {
		return nil, err
	}
	defer db.Close()
	var long, where []string
	var args []any
	for _, w := range terms {
		if utf8.RuneCountInString(w) >= 3 {
			long = append(long, `"`+strings.ReplaceAll(w, `"`, `""`)+`"`)
		} else {
			where = append(where, `t.text LIKE ? ESCAPE '\'`)
			args = append(args, "%"+strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`).Replace(w)+"%")
		}
	}
	from := `talk t JOIN src s ON s.id = t.src`
	if len(long) > 0 {
		from = `talk_fts JOIN talk t ON t.id = talk_fts.rowid JOIN src s ON s.id = t.src`
		where, args = append([]string{`talk_fts MATCH ?`}, where...), append([]any{strings.Join(long, " ")}, args...)
	}
	where = append(where, `s.path NOT LIKE 'items://%'`, `t.kind IN ('user','command','reply','summary','recap','peer','wake')`)
	if f.App != "" && hasApp {
		where, args = append(where, `(s.app = ? OR s.app = '' OR s.app IS NULL)`), append(args, f.App)
	}
	if f.Sid != "" {
		where, args = append(where, `s.sid = ?`), append(args, f.Sid)
	}
	if f.From != "" {
		where, args = append(where, `t.ts >= ?`), append(args, f.From)
	}
	if f.Until != "" {
		where, args = append(where, `t.ts <= ?`), append(args, f.Until)
	}
	appCol, out := map[bool]string{true: `COALESCE(s.app,'')`, false: `''`}[hasApp], []Hit{}
	err = sqlite.QueryEach(ctx, db, fmt.Sprintf(`SELECT s.sid, s.path, %s, t.off, t.line, t.ts, t.kind, COALESCE(t.peer,''), COALESCE(t.agent,''), t.text FROM %s WHERE %s ORDER BY t.ts DESC, t.off DESC LIMIT ?`, appCol, from, strings.Join(where, " AND ")), func(rows *sql.Rows) {
		var h Hit
		var txt string
		if rows.Scan(&h.Sid, &h.Path, &h.App, &h.Off, &h.Line, &h.TS, &h.Kind, &h.Peer, &h.Agent, &txt) == nil && !strings.HasPrefix(h.Path, ItemPathPrefix) {
			if runes := []rune(txt); len(runes) > 140 {
				st := 0
				if bi := strings.Index(strings.ToLower(txt), strings.ToLower(terms[0])); bi >= 0 {
					st = max(0, utf8.RuneCountInString(strings.ToLower(txt)[:bi])-40)
				}
				txt = string(runes[st:min(len(runes), st+140)])
			}
			h.Snip = txt
			out = append(out, h)
		}
	}, append(args, limit)...)
	return out, err
}
