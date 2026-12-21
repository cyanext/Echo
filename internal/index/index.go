// Package index 实现本机全文与分段索引（索引.sqlite）、缓存表与分支关系。
package index

import (
	"context"
	"database/sql"
	"fmt"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/sqlite"
	"strconv"
	"strings"
	"time"
)

const (
	SchemaVersion  = "12"
	MaxIndexedText = 8000
	indexDDL       = `
DROP TRIGGER IF EXISTS lines_ai; DROP TRIGGER IF EXISTS lines_ad;
DROP TABLE IF EXISTS fts; DROP TABLE IF EXISTS lines; DROP TABLE IF EXISTS commits;
DROP TABLE IF EXISTS segs; DROP TABLE IF EXISTS branch_links; DROP TABLE IF EXISTS files;
CREATE TABLE files(id INTEGER PRIMARY KEY, path TEXT UNIQUE, size INTEGER, mtime REAL, sid TEXT, app TEXT, computer TEXT, title TEXT, cwd TEXT, start TEXT, end TEXT, lines INTEGER, sig TEXT);
CREATE INDEX files_sid ON files(sid);
CREATE TABLE branch_links(child_fid INTEGER NOT NULL, parent_fid INTEGER NOT NULL, parent_sid TEXT NOT NULL, fork_turn INTEGER NOT NULL DEFAULT 0, fork_line INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(child_fid, parent_fid));
CREATE INDEX branch_links_parent ON branch_links(parent_fid);
CREATE TABLE segs(fid INTEGER, n INTEGER, l0 INTEGER, l1 INTEGER, t0 TEXT, t1 TEXT, head TEXT, kind TEXT);
CREATE INDEX segs_fid ON segs(fid, n);
CREATE TABLE commits(fid INTEGER, line INTEGER, ts TEXT, hash TEXT, subject TEXT, dir TEXT);
CREATE INDEX commits_fid ON commits(fid, line);
CREATE TABLE lines(id INTEGER PRIMARY KEY, fid INTEGER, line INTEGER, role TEXT, ts TEXT, text TEXT);
CREATE INDEX lines_fid ON lines(fid, line);
CREATE INDEX lines_ts ON lines(ts);
CREATE TABLE IF NOT EXISTS cache(kind TEXT, path TEXT, data TEXT, PRIMARY KEY(kind, path));
CREATE VIRTUAL TABLE fts USING fts5(text, content='lines', content_rowid='id', tokenize='trigram', detail=none);
CREATE TRIGGER lines_ai AFTER INSERT ON lines BEGIN INSERT INTO fts(rowid, text) VALUES (new.id, new.text); END;
CREATE TRIGGER lines_ad AFTER DELETE ON lines BEGIN INSERT INTO fts(fts, rowid, text) VALUES('delete', old.id, old.text); END;
INSERT OR REPLACE INTO meta(k, v) VALUES('schema', '` + SchemaVersion + `');`
)

type Row struct {
	Line int    `json:"line"`
	Role string `json:"role"`
	TS   string `json:"ts"`
	Text string `json:"text"`
}

type Seg struct {
	N            int      `json:"n"`
	L0           int      `json:"l0"`
	L1           int      `json:"l1"`
	T0           string   `json:"t0"`
	T1           string   `json:"t1"`
	Head         string   `json:"head"`
	Vers         []string `json:"vers,omitempty"`
	Kind         string   `json:"kind"`
	recap, reply string
}

type CommitRow struct {
	Line    int    `json:"line"`
	TS      string `json:"ts"`
	Hash    string `json:"hash"`
	Subject string `json:"subject"`
	Dir     string `json:"dir"`
}

type BranchRef struct {
	SessionID string `json:"sessionId"`
	Path      string `json:"path"`
	Title     string `json:"title"`
	Turn      int    `json:"turn,omitempty"`
	ForkLine  int    `json:"forkLine,omitempty"`
}

type FileRow struct {
	ID, Size                                    int64
	Mtime                                       float64
	Path, SID, App, Computer, Title, CWD, Start string
	End, Sig                                    string
	Lines                                       int
}

type UpdateResult struct {
	Changed, Removed, Total int
	Seconds                 float64
}

type SearchOpts struct {
	Query, App, Computer, From, Until string
	Limit                             int
}

type SearchHit struct {
	Line    int    `json:"line"`
	Role    string `json:"role"`
	TS      string `json:"ts"`
	Snippet string `json:"snippet"`
}

type SearchGroup struct {
	SessionPath string      `json:"sessionPath"`
	SessionID   string      `json:"sessionId"`
	Title       string      `json:"title"`
	App         string      `json:"app"`
	Computer    string      `json:"computer"`
	CWD         string      `json:"cwd"`
	Hits        []SearchHit `json:"hits"`
}

type SearchResult struct {
	Groups  []SearchGroup `json:"groups"`
	Total   int           `json:"total"`
	Capped  bool          `json:"capped"`
	Updated string        `json:"updated"`
}

func Open(dbPath string, readonly bool) (*sql.DB, error) {
	db, err := sqlite.Open(dbPath, sqlite.OpenOptions{ReadOnly: readonly, IncrementalVacuum: !readonly})
	if err != nil || readonly {
		return db, err
	}
	// 已初始化到当前版本时直接返回，避免普通读写连接一打开就抢 BEGIN IMMEDIATE 写锁与后台索引互锁
	var existingVer string
	if db.QueryRow(`SELECT v FROM meta WHERE k='schema'`).Scan(&existingVer) == nil && existingVer == SchemaVersion {
		return db, nil
	}
	needVacuum := false
	ctx := context.Background()
	if err := sqlite.ImmediateTx(ctx, db, func(q sqlite.ExecQuerier) error {
		if _, err := q.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT);`); err != nil {
			return err
		}
		var ver string
		_ = q.QueryRowContext(ctx, `SELECT v FROM meta WHERE k='schema'`).Scan(&ver)
		if ver != SchemaVersion {
			if _, err := q.ExecContext(ctx, indexDDL); err != nil {
				return fmt.Errorf("初始化索引库失败：%w", err)
			}
			needVacuum = true
		}
		return nil
	}); err != nil {
		db.Close()
		return nil, err
	}
	if needVacuum {
		_, _ = db.Exec(`PRAGMA auto_vacuum=INCREMENTAL; VACUUM;`)
	}
	return db, nil
}

// --- 增量 cache 表与 provider.MetaCache 适配 ---

func CacheUpsertBatch(db *sql.DB, kind string, items map[string]string) error {
	if len(items) == 0 {
		return nil
	}
	return sqlite.ImmediateTx(context.Background(), db, func(q sqlite.ExecQuerier) error {
		stmt, err := q.PrepareContext(context.Background(), `INSERT INTO cache(kind, path, data) VALUES(?,?,?) ON CONFLICT(kind, path) DO UPDATE SET data=excluded.data`)
		if err != nil {
			return err
		}
		defer stmt.Close()
		for p, d := range items {
			if _, err := stmt.ExecContext(context.Background(), kind, p, d); err != nil {
				return err
			}
		}
		return nil
	})
}
func CacheAll(db *sql.DB, kind string) map[string]string {
	out := map[string]string{}
	if rows, err := db.Query(`SELECT path, data FROM cache WHERE kind=?`, kind); err == nil {
		defer rows.Close()
		for rows.Next() {
			var p, d string
			if rows.Scan(&p, &d) == nil {
				out[p] = d
			}
		}
	}
	return out
}

type dbMetaCache struct{ db *sql.DB }

func NewMetaCache(db *sql.DB) provider.MetaCache {
	if db == nil {
		return nil
	}
	return dbMetaCache{db: db}
}
func (c dbMetaCache) LoadMetaCache() map[string]string { return CacheAll(c.db, "meta") }
func (c dbMetaCache) SaveMetaCache(dirty map[string]string) {
	_ = CacheUpsertBatch(c.db, "meta", dirty)
}

// NormalizeRole 将内部中文角色与共享索引 kind 统一映射为英文枚举。
func NormalizeRole(r string) string {
	switch r {
	case "我", "user", "peer", "wake":
		return "user"
	case "AI", "assistant", "reply":
		return "assistant"
	case "总结", "summary":
		return "summary"
	case "回顾", "recap":
		return "recap"
	case "命令", "command":
		return "command"
	case "工具", "tool":
		return "tool"
	default:
		return "user"
	}
}

// --- 增量更新、分叉关系与联合全文搜索 ---

func Update(dbPath string, reg *provider.Registry, sessions []provider.Session) (UpdateResult, error) {
	t0 := time.Now()
	res := UpdateResult{Total: len(sessions)}
	db, err := Open(dbPath, false)
	if err != nil {
		return res, err
	}
	defer db.Close()

	existing := map[string]FileRow{}
	if rows, err := db.Query(`SELECT id, path, size, mtime, sid, app, computer, title, cwd, start, end, lines, sig FROM files`); err == nil {
		for rows.Next() {
			var f FileRow
			if rows.Scan(&f.ID, &f.Path, &f.Size, &f.Mtime, &f.SID, &f.App, &f.Computer, &f.Title, &f.CWD, &f.Start, &f.End, &f.Lines, &f.Sig) == nil {
				existing[f.Path] = f
			}
		}
		rows.Close()
	}

	present := map[string]bool{}
	type parsedJob struct {
		s                provider.Session
		rows             []Row
		segs             []Seg
		commits          []CommitRow
		sig, parentID    string
		forkTurn, forkLn int
	}
	var jobs []parsedJob
	for _, s := range sessions {
		present[s.Path] = true
		if ex, ok := existing[s.Path]; ok && ex.Size == s.Size && ex.Mtime == s.Mtime && ex.Computer == s.Computer && ex.Title == s.DisplayTitle() && ex.CWD == s.ProjectPath() {
			continue
		}
		p, ok := reg.Get(s.App)
		if !ok {
			continue
		}
		tr, err := p.ParseConversation(s.Path, s.Computer)
		if err != nil {
			continue
		}
		rs := ExtractRows(tr.Turns)
		commits := ExtractCommits(tr.Turns, s.ProjectPath())
		segs := extractSegmentsFromRows(rs, commits)
		sig, _ := jsonl.Signature(s.Path, 0)
		parentID, forkTurn, forkLn := detectBranchParent(tr.Turns, s.SessionID)
		jobs = append(jobs, parsedJob{s: s, rows: rs, segs: segs, commits: commits, sig: sig, parentID: parentID, forkTurn: forkTurn, forkLn: forkLn})
	}

	var removedIDs []int64
	for path, ex := range existing {
		if !present[path] {
			removedIDs = append(removedIDs, ex.ID)
		}
	}

	ctx := context.Background()
	type pendingLink struct {
		childFID         int64
		parentSID        string
		forkTurn, forkLn int
	}
	var links []pendingLink

	if len(removedIDs) > 0 {
		if err = sqlite.ImmediateTx(ctx, db, func(q sqlite.ExecQuerier) error {
			for _, fid := range removedIDs {
				for _, tbl := range []string{"lines", "segs", "commits"} {
					_, _ = q.ExecContext(ctx, "DELETE FROM "+tbl+" WHERE fid=?", fid)
				}
				_, _ = q.ExecContext(ctx, `DELETE FROM branch_links WHERE child_fid=? OR parent_fid=?`, fid, fid)
				_, _ = q.ExecContext(ctx, `DELETE FROM files WHERE id=?`, fid)
				res.Removed++
			}
			return nil
		}); err != nil {
			return res, err
		}
	}

	const batchFiles = 50
	for start := 0; start < len(jobs); start += batchFiles {
		batch := jobs[start:min(len(jobs), start+batchFiles)]
		if err = sqlite.ImmediateTx(ctx, db, func(q sqlite.ExecQuerier) error {
			insLine, err := q.PrepareContext(ctx, `INSERT INTO lines(fid, line, role, ts, text) VALUES(?,?,?,?,?)`)
			if err != nil {
				return err
			}
			defer insLine.Close()
			insSeg, err := q.PrepareContext(ctx, `INSERT INTO segs(fid, n, l0, l1, t0, t1, head, kind) VALUES(?,?,?,?,?,?,?,?)`)
			if err != nil {
				return err
			}
			defer insSeg.Close()
			insCommit, err := q.PrepareContext(ctx, `INSERT INTO commits(fid, line, ts, hash, subject, dir) VALUES(?,?,?,?,?,?)`)
			if err != nil {
				return err
			}
			defer insCommit.Close()

			for _, j := range batch {
				var fid int64
				if ex, ok := existing[j.s.Path]; ok {
					fid = ex.ID
					for _, tbl := range []string{"lines", "segs", "commits"} {
						_, _ = q.ExecContext(ctx, "DELETE FROM "+tbl+" WHERE fid=?", fid)
					}
					_, _ = q.ExecContext(ctx, `DELETE FROM branch_links WHERE child_fid=?`, fid)
					_, err = q.ExecContext(ctx, `UPDATE files SET size=?, mtime=?, sid=?, app=?, computer=?, title=?, cwd=?, start=?, end=?, lines=?, sig=? WHERE id=?`,
						j.s.Size, j.s.Mtime, j.s.SessionID, string(j.s.App), j.s.Computer, j.s.DisplayTitle(), j.s.ProjectPath(), j.s.Meta.Start, j.s.Meta.End, len(j.rows), j.sig, fid)
				} else {
					r, e := q.ExecContext(ctx, `INSERT INTO files(path, size, mtime, sid, app, computer, title, cwd, start, end, lines, sig) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)`,
						j.s.Path, j.s.Size, j.s.Mtime, j.s.SessionID, string(j.s.App), j.s.Computer, j.s.DisplayTitle(), j.s.ProjectPath(), j.s.Meta.Start, j.s.Meta.End, len(j.rows), j.sig)
					err = e
					if err == nil {
						fid, _ = r.LastInsertId()
					}
				}
				if err != nil {
					return err
				}
				for _, r := range j.rows {
					if _, err := insLine.ExecContext(ctx, fid, r.Line, r.Role, r.TS, r.Text); err != nil {
						return err
					}
				}
				for _, sg := range j.segs {
					if _, err := insSeg.ExecContext(ctx, fid, sg.N, sg.L0, sg.L1, sg.T0, sg.T1, sg.Head, sg.Kind); err != nil {
						return err
					}
				}
				for _, c := range j.commits {
					if _, err := insCommit.ExecContext(ctx, fid, c.Line, c.TS, c.Hash, c.Subject, c.Dir); err != nil {
						return err
					}
				}
				if j.parentID != "" {
					links = append(links, pendingLink{childFID: fid, parentSID: j.parentID, forkTurn: j.forkTurn, forkLn: j.forkLn})
				}
				res.Changed++
			}
			return nil
		}); err != nil {
			return res, err
		}
	}

	err = sqlite.ImmediateTx(ctx, db, func(q sqlite.ExecQuerier) error {
		for _, lk := range links {
			var parentFID int64
			var parentSID string
			if q.QueryRowContext(ctx, `SELECT id, sid FROM files WHERE sid = ? OR sid LIKE ? ORDER BY mtime DESC LIMIT 1`, lk.parentSID, lk.parentSID+"%").Scan(&parentFID, &parentSID) == nil && parentFID != lk.childFID {
				forkLn := lk.forkLn
				if lk.forkTurn > 0 {
					var pLine int
					if q.QueryRowContext(ctx, `SELECT line FROM lines WHERE fid=? AND role IN ('我','命令') ORDER BY line LIMIT 1 OFFSET ?`, parentFID, lk.forkTurn-1).Scan(&pLine) == nil && pLine > 0 {
						var nextUserLine int
						if q.QueryRowContext(ctx, `SELECT line FROM lines WHERE fid=? AND role IN ('我','命令') AND line > ? ORDER BY line LIMIT 1`, parentFID, pLine).Scan(&nextUserLine) == nil && nextUserLine > 1 {
							forkLn = nextUserLine - 1
						} else {
							_ = q.QueryRowContext(ctx, `SELECT COALESCE(MAX(line), ?) FROM lines WHERE fid=?`, pLine, parentFID).Scan(&forkLn)
						}
					}
				}
				_, _ = q.ExecContext(ctx, `INSERT OR REPLACE INTO branch_links(child_fid, parent_fid, parent_sid, fork_turn, fork_line) VALUES(?,?,?,?,?)`, lk.childFID, parentFID, parentSID, lk.forkTurn, forkLn)
			}
		}
		_, _ = q.ExecContext(ctx, `INSERT OR REPLACE INTO meta(k, v) VALUES('updated', ?)`, time.Now().UTC().Format(time.RFC3339))
		return nil
	})
	if err != nil {
		return res, err
	}
	_, _ = db.Exec(`PRAGMA incremental_vacuum;`)
	res.Seconds = time.Since(t0).Seconds()
	return res, nil
}

// DetectBranchParent 识别会话前 2 轮中显式分支自父会话的编号与轮次（供 CLI 未备份直读防剧透复用）。
func DetectBranchParent(turns []provider.Turn, selfSID string) (string, int, int) {
	return detectBranchParent(turns, selfSID)
}

// ResolveParentForkLine 按父会话 ID 与分叉轮次查询索引库中的截断行号及完整父会话 ID。
func ResolveParentForkLine(dbPath, parentPrefix string, forkTurn, forkLine int) (string, int) {
	db, err := Open(dbPath, true)
	if err != nil {
		return parentPrefix, forkLine
	}
	defer db.Close()
	var parentFID int64
	var parentSID string
	if db.QueryRow(`SELECT id, sid FROM files WHERE sid = ? OR sid LIKE ? ORDER BY mtime DESC LIMIT 1`, parentPrefix, parentPrefix+"%").Scan(&parentFID, &parentSID) != nil {
		return parentPrefix, forkLine
	}
	if forkTurn > 0 {
		var pLine int
		if db.QueryRow(`SELECT line FROM lines WHERE fid=? AND role IN ('我','命令') ORDER BY line LIMIT 1 OFFSET ?`, parentFID, forkTurn-1).Scan(&pLine) == nil && pLine > 0 {
			var nextUserLine int
			if db.QueryRow(`SELECT line FROM lines WHERE fid=? AND role IN ('我','命令') AND line > ? ORDER BY line LIMIT 1`, parentFID, pLine).Scan(&nextUserLine) == nil && nextUserLine > 1 {
				return parentSID, nextUserLine - 1
			}
			var maxL int
			if db.QueryRow(`SELECT COALESCE(MAX(line), ?) FROM lines WHERE fid=?`, pLine, parentFID).Scan(&maxL) == nil && maxL > 0 {
				return parentSID, maxL
			}
		}
	}
	return parentSID, forkLine
}

func detectBranchParent(turns []provider.Turn, selfSID string) (string, int, int) {
	for _, t := range turns {
		if t.Role != provider.RoleUser && t.Role != provider.RoleCommand {
			continue
		}
		if m := reBranchRef.FindStringSubmatch(t.Text); len(m) >= 2 {
			cand := m[1]
			if cand != selfSID && !strings.HasPrefix(selfSID, cand) {
				turn, _ := strconv.Atoi(m[2])
				return cand, turn, t.Line
			}
		}
		break
	}
	return "", 0, 0
}

func GetBranches(dbPath, sessionPath string) (parent *BranchRef, branches []BranchRef) {
	db, err := Open(dbPath, true)
	if err != nil {
		return nil, nil
	}
	defer db.Close()
	var fid int64
	if db.QueryRow(`SELECT id FROM files WHERE path=?`, sessionPath).Scan(&fid) != nil {
		return nil, nil
	}
	var p BranchRef
	if db.QueryRow(`SELECT f.sid, f.path, f.title, b.fork_turn, b.fork_line FROM branch_links b JOIN files f ON f.id = b.parent_fid WHERE b.child_fid = ? LIMIT 1`, fid).Scan(&p.SessionID, &p.Path, &p.Title, &p.Turn, &p.ForkLine) == nil {
		parent = &p
	}
	if rows, err := db.Query(`SELECT f.sid, f.path, f.title, b.fork_turn, b.fork_line FROM branch_links b JOIN files f ON f.id = b.child_fid WHERE b.parent_fid = ? ORDER BY f.start`, fid); err == nil {
		defer rows.Close()
		for rows.Next() {
			var c BranchRef
			if rows.Scan(&c.SessionID, &c.Path, &c.Title, &c.Turn, &c.ForkLine) == nil {
				branches = append(branches, c)
			}
		}
	}
	return parent, branches
}

// CallerBranchLimit 若 callerSID 是从某个父会话分叉出的子分支，返回父会话 sid -> 允许查看的最大行号映射。
func CallerBranchLimits(dbPath, callerSID string) map[string]int {
	if dbPath == "" || callerSID == "" {
		return nil
	}
	db, err := Open(dbPath, true)
	if err != nil {
		return nil
	}
	defer db.Close()
	out := map[string]int{}
	cur := callerSID
	for depth := 0; depth < 5 && cur != ""; depth++ {
		var pSID string
		var forkLine int
		err := db.QueryRow(`SELECT b.parent_sid, b.fork_line FROM branch_links b JOIN files cf ON cf.id = b.child_fid WHERE cf.sid = ? LIMIT 1`, cur).Scan(&pSID, &forkLine)
		if err != nil || pSID == "" || out[pSID] > 0 {
			break
		}
		if forkLine > 0 {
			out[pSID] = forkLine
		}
		cur = pSID
	}
	return out
}

func SessionCommits(dbPath string) map[string][]CommitRow {
	out := map[string][]CommitRow{}
	db, err := Open(dbPath, true)
	if err != nil {
		return out
	}
	defer db.Close()
	if rows, err := db.Query(`SELECT f.path, c.line, c.ts, c.hash, c.subject, c.dir FROM commits c JOIN files f ON f.id = c.fid ORDER BY c.fid, c.line`); err == nil {
		defer rows.Close()
		for rows.Next() {
			var p string
			var c CommitRow
			if rows.Scan(&p, &c.Line, &c.TS, &c.Hash, &c.Subject, &c.Dir) == nil {
				out[p] = append(out[p], c)
			}
		}
	}
	return out
}

func GetSegments(dbPath, sessionPath string) []Seg {
	db, err := Open(dbPath, true)
	if err != nil {
		return nil
	}
	defer db.Close()
	rows, err := db.Query(`SELECT s.n, s.l0, s.l1, s.t0, s.t1, s.head, s.kind FROM segs s JOIN files f ON f.id = s.fid WHERE f.path=? ORDER BY s.n`, sessionPath)
	if err != nil {
		return nil
	}
	defer rows.Close()
	var out []Seg
	for rows.Next() {
		var s Seg
		if rows.Scan(&s.N, &s.L0, &s.L1, &s.T0, &s.T1, &s.Head, &s.Kind) == nil {
			out = append(out, s)
		}
	}
	return out
}
