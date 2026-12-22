package antigravity

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/sqlite"
)

var reOpenSessionPath = regexp.MustCompile(`(?:brain|conversations)[/\\]([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})(?:[/\\]|\.db|$)`)

// PathToWorkspaceURI 将本地绝对目录路径编码为 Antigravity 使用的 file:// URI。
func PathToWorkspaceURI(dir string) string {
	clean := filepath.Clean(strings.TrimSpace(dir))
	if clean == "" || clean == "." {
		return ""
	}
	slash := filepath.ToSlash(clean)
	if len(slash) >= 2 && ((slash[0] >= 'A' && slash[0] <= 'Z') || (slash[0] >= 'a' && slash[0] <= 'z')) && slash[1] == ':' {
		slash = "/" + slash
	}
	if !strings.HasPrefix(slash, "/") {
		slash = "/" + slash
	}
	return (&url.URL{Scheme: "file", Path: slash}).String()
}

// RewriteWorkspaceURI 若 uri 为 file:// 且解析后等于或位于 oldDir 下，则映射为 newDir 对应的 URI。
func RewriteWorkspaceURI(uri, oldDir, newDir string) (string, bool) {
	s := strings.TrimSpace(uri)
	if !strings.HasPrefix(s, "file://") {
		return uri, false
	}
	cur := ParseWorkspaceURIs(s)
	if cur == "" {
		return uri, false
	}
	curNorm, oldNorm := osutil.ResolvePath(cur), osutil.ResolvePath(oldDir)
	oldPrefix := osutil.NormalizedPrefix(oldNorm)
	if curNorm == oldNorm {
		return PathToWorkspaceURI(newDir), true
	}
	if strings.HasPrefix(curNorm, oldPrefix) {
		return PathToWorkspaceURI(filepath.Join(newDir, strings.TrimPrefix(curNorm, oldPrefix))), true
	}
	return uri, false
}

// rewriteWorkspacePB 安全递归重写 protobuf 中匹配 oldDir 的 file:// URI 字段，并重算 varint 长度前缀。
func rewriteWorkspacePB(data []byte, oldDir, newDir string, maxDepth int) ([]byte, bool) {
	if len(data) == 0 || !bytes.Contains(data, []byte("file://")) {
		return data, false
	}
	fields, ok := parsePBFields(data)
	if !ok {
		return data, false
	}
	changed := false
	for i := range fields {
		f := &fields[i]
		if f.wireType != 2 || len(f.raw) == 0 || !bytes.Contains(f.raw, []byte("file://")) {
			continue
		}
		if bytes.HasPrefix(f.raw, []byte("file://")) && bytes.IndexFunc(f.raw, func(r rune) bool { return r < 0x20 || r == 0x7f }) < 0 {
			if next, hit := RewriteWorkspaceURI(string(f.raw), oldDir, newDir); hit {
				f.raw, changed = []byte(next), true
			}
			continue
		}
		if maxDepth > 0 {
			if nextRaw, hit := rewriteWorkspacePB(f.raw, oldDir, newDir, maxDepth-1); hit {
				f.raw, changed = nextRaw, true
			}
		}
	}
	if !changed {
		return data, false
	}
	return encodePBFields(fields), true
}

// IsSessionOpen 检测指定 Antigravity 会话是否正在运行或被活进程打开。
func (p *Provider) IsSessionOpen(sessionID string) bool {
	if p.OpenCheck != nil {
		return p.OpenCheck(sessionID)
	}
	if !provider.ValidSessionID(sessionID) {
		return false
	}
	if strings.EqualFold(strings.TrimSpace(os.Getenv("ANTIGRAVITY_CONVERSATION_ID")), sessionID) || p.cachedOpenSessionIDs()[strings.ToLower(sessionID)] {
		return true
	}
	for _, r := range p.allOrigins() {
		dbPath := filepath.Join(r, "conversations", sessionID+".db")
		walPath := dbPath + "-wal"
		logPath := filepath.Join(r, "brain", sessionID, ".system_generated", "logs", "transcript_full.jsonl")
		if provider.IsFileActive(dbPath) || provider.IsFileActive(walPath) || provider.IsFileActive(logPath) {
			return true
		}
		if st, err := os.Stat(walPath); err == nil && st.Size() > 0 && p.summaryIsRunning(r, sessionID) {
			return true
		}
	}
	return false
}

func (p *Provider) summaryIsRunning(root, sessionID string) bool {
	db, err := sqlite.Open(filepath.Join(root, "conversation_summaries.db"), sqlite.OpenOptions{ReadOnly: true})
	if err != nil {
		return false
	}
	defer db.Close()
	var status string
	return db.QueryRow(`SELECT COALESCE(status, '') FROM conversation_summaries WHERE conversation_id = ? LIMIT 1`, sessionID).Scan(&status) == nil &&
		strings.EqualFold(strings.TrimSpace(status), "CASCADE_RUN_STATUS_RUNNING")
}

func (p *Provider) cachedOpenSessionIDs() map[string]bool {
	p.openMu.Lock()
	defer p.openMu.Unlock()
	if p.openCacheIDs != nil && time.Since(p.openCacheAt) < 2*time.Second {
		return p.openCacheIDs
	}
	p.openCacheIDs, p.openCacheAt = p.scanOpenSessionIDs(), time.Now()
	return p.openCacheIDs
}

func (p *Provider) scanOpenSessionIDs() map[string]bool {
	out := map[string]bool{}
	if runtime.GOOS == "windows" {
		return out
	}
	pidSet := map[int]bool{}
	for _, r := range p.allOrigins() {
		entries, _ := os.ReadDir(filepath.Join(r, "daemon"))
		for _, e := range entries {
			if e.IsDir() || !strings.HasSuffix(e.Name(), ".json") {
				continue
			}
			var info struct{ PID int `json:"pid"` }
			if raw, err := os.ReadFile(filepath.Join(r, "daemon", e.Name())); err == nil && json.Unmarshal(raw, &info) == nil && info.PID > 1 && osutil.ProcessAlive(info.PID) {
				pidSet[info.PID] = true
			}
		}
	}
	if len(pidSet) == 0 {
		return out
	}
	pids := make([]string, 0, len(pidSet))
	for pid := range pidSet {
		pids = append(pids, strconv.Itoa(pid))
	}
	sort.Strings(pids)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	rawOut, _ := exec.CommandContext(ctx, "lsof", "-Fn", "-p", strings.Join(pids, ",")).Output()
	for _, line := range strings.Split(string(rawOut), "\n") {
		if m := reOpenSessionPath.FindStringSubmatch(line); len(m) == 2 {
			out[strings.ToLower(m[1])] = true
		}
	}
	return out
}

// ScanOriginByCWD 扫描本机 Antigravity（CLI 与桌面版）中匹配旧目录的会话（含尚未备份的新会话与子会话）。
func (p *Provider) ScanOriginByCWD(from, fromPrefix, myComputer string) []provider.Session {
	roots := p.allOrigins()
	metaMap := p.collectMetadata(roots)
	if len(metaMap) == 0 {
		return nil
	}
	fromNorm := osutil.ResolvePath(from)
	if fromPrefix == "" {
		fromPrefix = osutil.NormalizedPrefix(fromNorm)
	} else {
		fromPrefix = osutil.NormalizedPrefix(fromNorm)
	}
	ids := make([]string, 0, len(metaMap))
	for id := range metaMap {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	var out []provider.Session
	for _, id := range ids {
		e := metaMap[id]
		if e == nil || !provider.ValidSessionID(id) || !provider.MatchCWD(e.CWD, fromNorm, fromPrefix) {
			continue
		}
		path, stamp := p.locateOriginSessionFile(roots, id)
		if path == "" {
			continue
		}
		out = append(out, provider.Session{
			Path: path, SessionID: id, Computer: myComputer, App: p.Source(), Size: stamp.Size, Mtime: stamp.Mtime,
			Meta: provider.SessionMeta{SID: id, Title: strings.TrimSpace(e.Title), CWD: e.CWD, Sub: strings.TrimSpace(e.ParentID) != ""},
		})
	}
	return out
}

func (p *Provider) locateOriginSessionFile(roots []string, sid string) (string, provider.FileStamp) {
	for _, r := range roots {
		if f := filepath.Join(r, "brain", sid, ".system_generated", "logs", "transcript_full.jsonl"); true {
			if st, ok := provider.FileStampOf(f); ok {
				return f, st
			}
		}
		if f := filepath.Join(r, "conversations", sid+".db"); true {
			if st, ok := dbStamp(f); ok {
				return f, st
			}
		}
	}
	for _, r := range roots {
		if st, ok := provider.FileStampOf(filepath.Join(r, "conversation_summaries.db")); ok {
			return filepath.Join(r, "conversations", sid+".db"), st
		}
	}
	return "", provider.FileStamp{}
}

// MoveOriginSessions 迁移本机 Antigravity 会话（摘要库、会话库与 history.jsonl）的工作区路径。
func (p *Provider) MoveOriginSessions(list []provider.Session, targetDir, _ string) ([]provider.Session, error) {
	if len(list) == 0 {
		return nil, nil
	}
	newDir := osutil.ResolvePath(osutil.ExpandTilde(targetDir))
	newURI := PathToWorkspaceURI(newDir)
	if newURI == "" {
		return nil, errors.New("目标目录无效")
	}
	var okList []provider.Session
	var firstErr error
	for _, s := range list {
		if !provider.ValidSessionID(s.SessionID) {
			continue
		}
		if p.IsSessionOpen(s.SessionID) {
			if firstErr == nil {
				firstErr = fmt.Errorf("Antigravity 会话「%s」当前正在运行，请先关闭后再移动", s.DisplayTitle())
			}
			continue
		}
		okList = append(okList, s)
	}
	if len(okList) == 0 {
		return nil, firstErr
	}
	oldByID := map[string]string{}
	for _, s := range okList {
		oldByID[s.SessionID] = osutil.ResolvePath(s.ProjectPath())
	}
	updatedIDs := map[string]bool{}
	for _, root := range p.allOrigins() {
		if st, err := os.Stat(root); err != nil || !st.IsDir() {
			continue
		}
		if sumPath := filepath.Join(root, "conversation_summaries.db"); fileExists(sumPath) {
			if ids, err := p.updateSummariesDB(sumPath, filepath.Base(root), okList, oldByID, newDir, newURI); err != nil && firstErr == nil {
				firstErr = err
			} else {
				for id := range ids {
					updatedIDs[id] = true
				}
			}
		}
		for _, s := range okList {
			if dbPath := filepath.Join(root, "conversations", s.SessionID+".db"); fileExists(dbPath) {
				if err := updateConversationDB(dbPath, oldByID[s.SessionID], newDir); err != nil {
					if firstErr == nil {
						firstErr = fmt.Errorf("更新 Antigravity 会话库「%s」失败：%w", s.DisplayTitle(), err)
					}
				} else {
					updatedIDs[s.SessionID] = true
				}
			}
		}
		if histPath := filepath.Join(root, "history.jsonl"); fileExists(histPath) {
			if ids, err := updateHistoryJSONL(histPath, oldByID, newDir); err != nil && firstErr == nil {
				firstErr = err
			} else {
				for id := range ids {
					updatedIDs[id] = true
				}
			}
		}
	}
	var done []provider.Session
	for _, s := range okList {
		if updatedIDs[s.SessionID] {
			done = append(done, s)
		} else if firstErr == nil {
			firstErr = fmt.Errorf("本机 Antigravity 中未找到「%s」的原始会话记录", s.DisplayTitle())
		}
	}
	return done, firstErr
}

func fileExists(p string) bool { _, err := os.Stat(p); return err == nil }

func (p *Provider) updateSummariesDB(dbPath, rootTag string, list []provider.Session, oldByID map[string]string, newDir, newURI string) (map[string]bool, error) {
	db, err := sqlite.Open(dbPath, sqlite.OpenOptions{})
	if err != nil {
		return nil, err
	}
	defer db.Close()
	cols := sqlite.TableColumns(db, "conversation_summaries")
	if !cols["conversation_id"] || !cols["workspace_uris"] {
		return nil, nil
	}
	hasRaw := cols["raw_summary"]
	type rowData struct {
		id, ws string
		raw    []byte
	}
	var matched []rowData
	for _, s := range list {
		var ws string
		var raw []byte
		if (hasRaw && db.QueryRow(`SELECT COALESCE(workspace_uris,''), raw_summary FROM conversation_summaries WHERE conversation_id = ? LIMIT 1`, s.SessionID).Scan(&ws, &raw) == nil) ||
			(!hasRaw && db.QueryRow(`SELECT COALESCE(workspace_uris,'') FROM conversation_summaries WHERE conversation_id = ? LIMIT 1`, s.SessionID).Scan(&ws) == nil) {
			matched = append(matched, rowData{id: s.SessionID, ws: ws, raw: raw})
		}
	}
	if len(matched) == 0 {
		return nil, nil
	}
	if err := sqlite.BackupKeep(context.Background(), db, p.backupsDir(), "summaries-"+rootTag, 10); err != nil {
		return nil, fmt.Errorf("备份 Antigravity 摘要库失败：%w", err)
	}
	updated := map[string]bool{}
	err = sqlite.ImmediateTx(context.Background(), db, func(q sqlite.ExecQuerier) error {
		for _, r := range matched {
			oldDir := oldByID[r.id]
			nextWS := rewriteWorkspaceURIsJSON(r.ws, oldDir, newDir, newURI)
			if hasRaw {
				nextRaw := r.raw
				if len(r.raw) > 0 && oldDir != "" {
					if patched, ok := rewriteWorkspacePB(r.raw, oldDir, newDir, 5); ok {
						nextRaw = patched
					}
				}
				if _, err := q.ExecContext(context.Background(), `UPDATE conversation_summaries SET workspace_uris = ?, raw_summary = ? WHERE conversation_id = ?`, nextWS, nextRaw, r.id); err != nil {
					return err
				}
			} else if _, err := q.ExecContext(context.Background(), `UPDATE conversation_summaries SET workspace_uris = ? WHERE conversation_id = ?`, nextWS, r.id); err != nil {
				return err
			}
			updated[r.id] = true
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if newBase := filepath.Base(newDir); newBase != "" && sqlite.TableColumns(db, "conversations_fts")["workspace"] {
		for id := range updated {
			_, _ = db.Exec(`UPDATE conversations_fts SET workspace = ? WHERE conversation_id = ? AND workspace <> ''`, newBase, id)
		}
	}
	return updated, nil
}

func rewriteWorkspaceURIsJSON(rawWS, oldDir, newDir, newURI string) string {
	var arr []string
	if s := strings.TrimSpace(rawWS); strings.HasPrefix(s, "[") && json.Unmarshal([]byte(s), &arr) == nil {
		changed := false
		for i, u := range arr {
			if next, ok := RewriteWorkspaceURI(u, oldDir, newDir); ok {
				arr[i], changed = next, true
			}
		}
		if !changed {
			if len(arr) == 0 {
				arr = []string{newURI}
			} else {
				arr[0] = newURI
			}
		}
		if b, err := json.Marshal(arr); err == nil {
			return string(b)
		}
	}
	b, _ := json.Marshal([]string{newURI})
	return string(b)
}

func updateConversationDB(dbPath, oldDir, newDir string) error {
	if oldDir == "" {
		return nil
	}
	db, err := sqlite.Open(dbPath, sqlite.OpenOptions{})
	if err != nil {
		return err
	}
	defer db.Close()
	type pbPatch struct {
		table, keyCol string
		key           any
		data          []byte
	}
	var patches []pbPatch
	for _, spec := range []struct{ tbl, col string }{{"trajectory_metadata_blob", "id"}, {"executor_metadata", "idx"}} {
		if !sqlite.TableColumns(db, spec.tbl)["data"] {
			continue
		}
		rows, err := db.Query("SELECT " + spec.col + ", data FROM " + spec.tbl)
		if err != nil {
			return err
		}
		for rows.Next() {
			var k any
			var blob []byte
			if rows.Scan(&k, &blob) == nil {
				if next, ok := rewriteWorkspacePB(blob, oldDir, newDir, 5); ok {
					patches = append(patches, pbPatch{table: spec.tbl, keyCol: spec.col, key: k, data: next})
				}
			}
		}
		rows.Close()
	}
	if len(patches) == 0 {
		return nil
	}
	if err := sqlite.ImmediateTx(context.Background(), db, func(q sqlite.ExecQuerier) error {
		for _, pt := range patches {
			if _, err := q.ExecContext(context.Background(), "UPDATE "+pt.table+" SET data = ? WHERE "+pt.keyCol+" = ?", pt.data, pt.key); err != nil {
				return err
			}
		}
		return nil
	}); err != nil {
		return err
	}
	var chk string
	if err := db.QueryRow(`PRAGMA quick_check`).Scan(&chk); err != nil || chk != "ok" {
		return fmt.Errorf("迁移后校验会话库失败：%q %v", chk, err)
	}
	return nil
}

func updateHistoryJSONL(path string, oldByID map[string]string, newDir string) (map[string]bool, error) {
	updated, changed := map[string]bool{}, false
	var out bytes.Buffer
	err := jsonl.EachLine(path, 0, func(line []byte) error {
		var obj map[string]any
		if trimmed := jsonl.TrimLine(line); len(trimmed) > 0 && json.Unmarshal(trimmed, &obj) == nil && obj != nil {
			id := strings.TrimSpace(provider.StrVal(obj["conversationId"]))
			if id == "" {
				id = strings.TrimSpace(provider.StrVal(obj["conversation_id"]))
			}
			if oldDir, ok := oldByID[id]; ok {
				if ws := strings.TrimSpace(provider.StrVal(obj["workspace"])); ws != "" && provider.MatchCWD(ws, oldDir, osutil.NormalizedPrefix(oldDir)) {
					if osutil.ResolvePath(ws) == oldDir {
						obj["workspace"] = newDir
					} else {
						obj["workspace"] = filepath.Join(newDir, strings.TrimPrefix(osutil.ResolvePath(ws), osutil.NormalizedPrefix(oldDir)))
					}
					if b, err := json.Marshal(obj); err == nil {
						out.Write(b)
						out.WriteByte('\n')
						changed, updated[id] = true, true
						return nil
					}
				}
			}
		}
		out.Write(line)
		return nil
	})
	if err != nil || !changed {
		return updated, err
	}
	return updated, osutil.WriteFileAtomic(path, out.Bytes(), 0o600)
}
