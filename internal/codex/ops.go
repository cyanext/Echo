package codex

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/sqlite"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// --- SQLite state_5.sqlite、恢复、删除与移动 ---

func BackupDB(db *sql.DB, backupsDir string) error {
	if err := os.MkdirAll(backupsDir, 0o700); err != nil {
		return err
	}
	stamp := time.Now().Format("20060102-150405")
	out := filepath.Join(backupsDir, fmt.Sprintf("state_5-%s.sqlite", stamp))
	for i := 2; ; i++ {
		if _, err := os.Stat(out); errors.Is(err, os.ErrNotExist) {
			break
		}
		out = filepath.Join(backupsDir, fmt.Sprintf("state_5-%s-%d.sqlite", stamp, i))
	}
	if err := sqlite.VacuumInto(context.Background(), db, out); err != nil {
		return err
	}
	if entries, err := os.ReadDir(backupsDir); err == nil {
		var files []string
		for _, e := range entries {
			if !e.IsDir() && strings.HasSuffix(e.Name(), ".sqlite") {
				files = append(files, e.Name())
			}
		}
		sort.Slice(files, func(i, j int) bool { return files[i] > files[j] })
		for _, name := range files[min(10, len(files)):] {
			_ = os.Remove(filepath.Join(backupsDir, name))
		}
	}
	return nil
}

func RemoveThreads(dbPath, backupsDir string, ids []string) (int, error) {
	if len(ids) == 0 {
		return 0, nil
	}
	if _, err := os.Stat(dbPath); err != nil {
		return 0, nil
	}
	db, err := sqlite.Open(dbPath, sqlite.OpenOptions{})
	if err != nil {
		return 0, err
	}
	defer db.Close()

	var matched []string
	seen := map[string]bool{}
	for _, id := range ids {
		if id != "" && !seen[id] {
			seen[id] = true
			var one int
			if db.QueryRow("SELECT 1 FROM threads WHERE id = ? LIMIT 1", id).Scan(&one) == nil {
				matched = append(matched, id)
			}
		}
	}
	if len(matched) == 0 {
		return 0, nil
	}
	if err := BackupDB(db, backupsDir); err != nil {
		return 0, err
	}
	deleted := 0
	err = sqlite.ImmediateTx(context.Background(), db, func(q sqlite.ExecQuerier) error {
		for _, id := range matched {
			res, err := q.ExecContext(context.Background(), "DELETE FROM threads WHERE id = ?", id)
			if err != nil {
				return err
			}
			if n, err := res.RowsAffected(); err == nil {
				deleted += int(n)
			}
		}
		return nil
	})
	return deleted, err
}

func SyncDB(dbPath, backupsDir, sessionID, rolloutPath, cwd string) error {
	if _, err := os.Stat(dbPath); err != nil {
		return nil
	}
	db, err := sqlite.Open(dbPath, sqlite.OpenOptions{})
	if err != nil {
		return err
	}
	defer db.Close()
	var one int
	if db.QueryRow("SELECT 1 FROM threads WHERE id = ? LIMIT 1", sessionID).Scan(&one) != nil {
		return nil
	}
	if err := BackupDB(db, backupsDir); err != nil {
		return err
	}
	return sqlite.ImmediateTx(context.Background(), db, func(q sqlite.ExecQuerier) error {
		if cwd != "" {
			_, err := q.ExecContext(context.Background(), "UPDATE threads SET rollout_path = ?, cwd = ?, archived = 0 WHERE id = ?", rolloutPath, cwd, sessionID)
			return err
		}
		_, err := q.ExecContext(context.Background(), "UPDATE threads SET rollout_path = ?, archived = 0 WHERE id = ?", rolloutPath, sessionID)
		return err
	})
}

func (p *Provider) MessageIDs(path string) (map[string]bool, error) {
	ids := map[string]bool{}
	err := jsonl.EachLine(path, 0, func(line []byte) error {
		b := jsonl.TrimLine(line)
		if _, isMsg := p.StorageKind(b); isMsg {
			var d struct {
				Timestamp string `json:"timestamp"`
				Payload   struct {
					ID   string `json:"id"`
					Role string `json:"role"`
				} `json:"payload"`
			}
			if json.Unmarshal(b, &d) == nil {
				if d.Payload.ID != "" {
					ids["id:"+d.Payload.ID] = true
				} else if d.Timestamp != "" {
					ids["ts:"+d.Timestamp+"|"+d.Payload.Role] = true
				}
			}
		}
		return nil
	})
	return ids, err
}

func stageCodex(src, dest, id, cwd string) (string, error) {
	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
		return "", err
	}
	tmp := filepath.Join(filepath.Dir(dest), "."+id+".jsonl.echo-tmp")
	_ = os.Remove(tmp)
	fout, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		return "", err
	}
	lineIdx := 0
	var written int64
	err = jsonl.EachLine(src, 0, func(line []byte) error {
		toWrite := line
		if lineIdx == 0 {
			if fixed, ok := FixMetaLine(line, cwd); ok {
				toWrite = append(fixed, '\n')
			}
		}
		n, werr := fout.Write(toWrite)
		written += int64(n)
		lineIdx++
		return werr
	})
	if err == nil {
		err = fout.Sync()
	}
	if cErr := fout.Close(); err == nil {
		err = cErr
	}
	if err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	if st, err := os.Stat(tmp); err != nil || lineIdx == 0 || st.Size() == 0 || st.Size() != written {
		_ = os.Remove(tmp)
		return "", errors.New("复制会话没有完成，请重试")
	}
	return tmp, nil
}

func (p *Provider) RestoreToLocal(s provider.Session, targetDir string, now time.Time) (string, error) {
	if !provider.ValidSessionID(s.SessionID) {
		return "", fmt.Errorf("非法的会话编号：%q", s.SessionID)
	}
	if u := p.FindOriginSession(s.SessionID); u != "" {
		return "", fmt.Errorf("本机已有此会话（%s），不再新写一份", filepath.Base(u))
	}
	dir := osutil.ResolvePath(osutil.ExpandTilde(targetDir))
	dest, err := SafeTargetPath(s.Path, p.OriginDir(), now)
	if err != nil {
		return "", err
	}
	tmp, err := stageCodex(s.Path, dest, s.SessionID, dir)
	if err != nil {
		return "", err
	}
	if err := os.Rename(tmp, dest); err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	_ = os.Chtimes(dest, now, now)
	if err := SyncDB(p.stateDBPath(), p.backupsDir(), s.SessionID, dest, dir); err != nil {
		return dest, fmt.Errorf("同步 Codex 索引库失败：%w", err)
	}
	return dest, nil
}

func (p *Provider) ReplaceLocal(s provider.Session, localPath string, trashFn osutil.TrashFunc, now time.Time) (string, error) {
	if !provider.ValidSessionID(s.SessionID) {
		return "", fmt.Errorf("非法的会话编号：%q", s.SessionID)
	}
	if provider.IsFileActive(localPath) {
		return "", errors.New("此会话 2 分钟内还有写入，请稍后再恢复")
	}
	var dest string
	if _, err := osutil.EnsureUnderDir(filepath.Join(p.OriginDir(), "sessions"), localPath); err == nil && strings.HasSuffix(localPath, ".jsonl") {
		dest = localPath
	} else {
		var err error
		if dest, err = SafeTargetPath(s.Path, p.OriginDir(), now); err != nil {
			return "", err
		}
	}
	dir := s.MovedDir
	tmp, err := stageCodex(s.Path, dest, s.SessionID, dir)
	if err != nil {
		return "", err
	}
	if trashFn == nil {
		trashFn = osutil.MoveToTrash
	}
	if osutil.ResolvePath(dest) == osutil.ResolvePath(localPath) {
		if _, err := osutil.ReplaceWithRollback(tmp, dest, trashFn); err != nil {
			_ = os.Remove(tmp)
			return "", err
		}
	} else {
		movedOld, err := trashFn(localPath)
		if err != nil {
			_ = os.Remove(tmp)
			return "", err
		}
		if _, err := osutil.ReplaceWithRollback(tmp, dest, trashFn); err != nil {
			_ = os.Remove(tmp)
			if movedOld != "" {
				_ = os.Rename(movedOld, localPath)
			}
			return "", err
		}
	}
	_ = os.Chtimes(dest, now, now)
	if err := SyncDB(p.stateDBPath(), p.backupsDir(), s.SessionID, dest, dir); err != nil {
		return dest, fmt.Errorf("同步 Codex 索引库失败：%w", err)
	}
	return dest, nil
}

func (p *Provider) DeletePaths(s provider.Session, original string, isMine bool) provider.DeletePaths {
	rel := filepath.Base(s.Path)
	if original != "" {
		if r, err := filepath.Rel(p.OriginDir(), original); err == nil {
			rel = osutil.NormalizeSep(r)
		}
	}
	var rec string
	if isMine {
		d := filepath.Dir(s.Path)
		for i := 0; i < 4; i++ {
			d = filepath.Dir(d)
		}
		rec = filepath.Join(d, "备份记录.json")
	}
	return provider.DeletePaths{Original: original, Backup: s.Path, Record: rec, Rel: rel}
}

func (p *Provider) AfterDeleteOrigin(ids []string) error {
	_, err := RemoveThreads(p.stateDBPath(), p.backupsDir(), ids)
	return err
}

func (p *Provider) AutoDeleteCandidates(appDir string, days int, now time.Time) []provider.AutoDeleteCandidate {
	recorded := provider.LoadRecordedStamps(appDir)
	if len(recorded) == 0 {
		return nil
	}
	items, _ := p.BackupItems(p.OriginDir(), provider.BackupPolicyLite{})
	cutoff := float64(days) * 86400
	var out []provider.AutoDeleteCandidate
	for _, it := range items {
		if !p.IsSessionItem(it) || recorded[it.Rel] != it.Stamp || float64(now.Unix())-it.Stamp.Mtime <= cutoff || provider.IsFileActive(it.Path) {
			continue
		}
		if _, err := os.Stat(filepath.Join(appDir, it.Out)); err == nil {
			out = append(out, provider.AutoDeleteCandidate{Original: it.Path, Rel: it.Rel, Bytes: it.Stamp.Size})
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Rel < out[j].Rel })
	return out
}

func (p *Provider) ScanOriginByCWD(from, fromPrefix, myComputer string) []provider.Session {
	items, err := p.BackupItems(p.OriginDir(), provider.BackupPolicyLite{})
	if err != nil {
		return nil
	}
	var out []provider.Session
	for _, it := range items {
		if !p.IsSessionItem(it) {
			continue
		}
		sid := p.SessionIDFromPath(it.Path)
		if !provider.ValidSessionID(sid) {
			continue
		}
		meta, err := p.ReadMeta(it.Path)
		if err != nil || meta.CWD == "" {
			continue
		}
		if provider.MatchCWD(meta.CWD, from, fromPrefix) {
			out = append(out, provider.Session{Path: it.Path, SessionID: sid, Computer: myComputer, App: p.Source(), Size: it.Stamp.Size, Mtime: it.Stamp.Mtime, Meta: meta})
		}
	}
	return out
}

func (p *Provider) MoveOriginSessions(list []provider.Session, targetDir, _ string) ([]provider.Session, error) {
	if len(list) == 0 {
		return nil, nil
	}
	dbPath := p.stateDBPath()
	if _, err := os.Stat(dbPath); err != nil {
		return nil, errors.New("找不到 Codex 的会话记录")
	}
	dir := osutil.ResolvePath(osutil.ExpandTilde(targetDir))
	var okList []provider.Session
	var firstErr error
	for _, s := range list {
		orig := p.OriginalPath(s)
		if orig == "" {
			orig = p.FindOriginSession(s.SessionID)
		}
		if orig == "" {
			if firstErr == nil {
				firstErr = fmt.Errorf("「%s」不在本机，无法移动", s.DisplayTitle())
			}
			continue
		}
		if provider.IsFileActive(orig) {
			if firstErr == nil {
				firstErr = fmt.Errorf("「%s」正在使用，请结束后重试", s.DisplayTitle())
			}
			continue
		}
		okList = append(okList, s)
	}
	if len(okList) == 0 {
		return nil, firstErr
	}
	db, err := sqlite.Open(dbPath, sqlite.OpenOptions{})
	if err != nil {
		return nil, err
	}
	defer db.Close()
	if err := BackupDB(db, p.backupsDir()); err != nil {
		return nil, err
	}
	var done []provider.Session
	err = sqlite.ImmediateTx(context.Background(), db, func(q sqlite.ExecQuerier) error {
		for _, s := range okList {
			res, err := q.ExecContext(context.Background(), "UPDATE threads SET cwd = ? WHERE id = ?", dir, s.SessionID)
			if err != nil {
				return err
			}
			if n, _ := res.RowsAffected(); n == 1 {
				done = append(done, s)
			} else if firstErr == nil {
				firstErr = fmt.Errorf("Codex 中没有「%s」的记录", s.DisplayTitle())
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return done, firstErr
}
