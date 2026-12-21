// Package del 管理会话移入废纸篓、撤销恢复、最近删除列表与彻底清除（严格规范化 .Trash 前缀校验）。
package del

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/cyanext/echo/internal/backup"
	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/stats"
)

type MovePair struct {
	From string `json:"from"`
	To   string `json:"to"`
}

type Undo struct {
	Moves   []MovePair                    `json:"moves"`
	Record  string                        `json:"record,omitempty"`
	Entries map[string]provider.FileStamp `json:"entries,omitempty"`
}

type TrashedItem struct {
	ID        string               `json:"id"`
	SID       string               `json:"sid"`
	Title     string               `json:"title"`
	App       provider.Source      `json:"app"`
	Computer  string               `json:"computer"`
	DeletedAt string               `json:"deletedAt"`
	Deleted   string               `json:"deleted,omitempty"`
	Path      string               `json:"path"`
	View      string               `json:"view,omitempty"`
	Size      int64                `json:"size"`
	Meta      provider.SessionMeta `json:"meta"`
	Undo      Undo                 `json:"undo"`
}

func (t TrashedItem) Alive() bool {
	for _, m := range t.Undo.Moves {
		if _, err := os.Lstat(m.To); err == nil {
			return true
		}
	}
	return false
}

func RecentPath(supportDir string) string { return filepath.Join(supportDir, "最近删除.json") }

func LoadRecent(supportDir string) []TrashedItem {
	raw, err := os.ReadFile(RecentPath(supportDir))
	if err != nil {
		return []TrashedItem{}
	}
	var all []TrashedItem
	if json.Unmarshal(raw, &all) != nil {
		return []TrashedItem{}
	}
	kept := make([]TrashedItem, 0, len(all))
	for _, it := range all {
		if it.DeletedAt == "" && it.Deleted != "" {
			it.DeletedAt = it.Deleted
		}
		if it.Path == "" && it.View != "" {
			it.Path = it.View
		}
		if it.Title == "" {
			it.Title = it.Meta.Title
		}
		if it.Alive() {
			kept = append(kept, it)
		}
	}
	if len(kept) != len(all) {
		_ = saveRecent(supportDir, kept)
	}
	return kept
}

func saveRecent(supportDir string, list []TrashedItem) error {
	if len(list) > 300 {
		list = list[:300]
	}
	data, err := json.MarshalIndent(list, "", "  ")
	if err != nil {
		return err
	}
	return osutil.WriteFileAtomic(RecentPath(supportDir), append(data, '\n'), 0o600)
}

func addRecent(supportDir string, items []TrashedItem) error {
	if len(items) == 0 {
		return nil
	}
	return saveRecent(supportDir, append(items, LoadRecent(supportDir)...))
}

func removeRecent(supportDir, id string) error {
	cur := LoadRecent(supportDir)
	kept := make([]TrashedItem, 0, len(cur))
	for _, it := range cur {
		if it.ID != id {
			kept = append(kept, it)
		}
	}
	return saveRecent(supportDir, kept)
}

func newID() string {
	var b [12]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

func sameNameDir(f string) string {
	dir := strings.TrimSuffix(f, filepath.Ext(f))
	if st, err := os.Stat(dir); err == nil && st.IsDir() {
		return dir
	}
	return ""
}

type Options struct {
	SupportDir, BackupRoot, MyComputer string
	Registry                           *provider.Registry
	KeepStats, PurgeDirect             bool
	TrashFn                            osutil.TrashFunc
	TrashRoots                         []string
	Now                                time.Time
}

func DeleteSessions(sessions []provider.Session, opts Options) (deleted int, errs []string) {
	if opts.Registry == nil {
		return 0, []string{"未注册任何供应商"}
	}
	now := opts.Now
	if now.IsZero() {
		now = time.Now()
	}
	trashFn := opts.TrashFn
	if trashFn == nil {
		trashFn = osutil.MoveToTrash
	}

	var recent []TrashedItem
	var delStats []stats.DeletedSession
	removedOriginByApp := map[provider.Source][]string{}

	for _, s := range sessions {
		p, ok := opts.Registry.Get(s.App)
		if !ok {
			errs = append(errs, fmt.Sprintf("未知应用：%s", s.App))
			continue
		}
		isMine := s.Computer == opts.MyComputer
		var orig string
		if isMine && p.Caps().CanDeleteOrigin {
			orig = p.OriginalPath(s)
		}
		if orig != "" && provider.IsFileActive(orig) {
			errs = append(errs, fmt.Sprintf("「%s」仍在进行，请结束后再删除", s.DisplayTitle()))
			continue
		}
		if checker, ok := p.(provider.SessionOpenChecker); ok && isMine && checker.IsSessionOpen(s.SessionID) {
			errs = append(errs, fmt.Sprintf("「%s」当前仍在打开状态，请关闭后再删除", s.DisplayTitle()))
			continue
		}
		if opts.KeepStats {
			if days, _, err := p.ReadStats(s.Path, nil); err == nil && len(days) > 0 {
				var g []string
				if tr, err := p.ParseConversation(s.Path, s.Computer); err == nil {
					g = index.CommitKeys(index.ExtractCommits(tr.Turns, s.ProjectPath()))
				}
				delStats = append(delStats, stats.DeletedSession{
					SID: s.SessionID, A: string(s.App), T: s.DisplayTitle(),
					CWD: s.ProjectPath(), C: s.Computer, Deleted: now.UTC().Format(time.RFC3339),
					Days: days, G: g,
				})
			}
		}
		dp := p.DeletePaths(s, orig, isMine)
		undo, err := trashPaths(dp, trashFn)
		if err != nil {
			errs = append(errs, fmt.Sprintf("删除「%s」失败：%v", s.DisplayTitle(), err))
			continue
		}
		if orig != "" {
			removedOriginByApp[s.App] = append(removedOriginByApp[s.App], s.SessionID)
		}
		if opts.PurgeDirect {
			if err := PurgeUndo(undo, opts.TrashRoots...); err != nil {
				errs = append(errs, err.Error())
			}
		} else {
			nowStr := now.UTC().Format(time.RFC3339)
			recent = append(recent, TrashedItem{
				ID: newID(), SID: s.SessionID, Title: s.DisplayTitle(), App: s.App, Computer: s.Computer,
				DeletedAt: nowStr, Deleted: nowStr, Path: s.Path, View: s.Path, Size: s.Size, Meta: s.Meta, Undo: undo,
			})
		}
		deleted++
	}

	for app, ids := range removedOriginByApp {
		if p, ok := opts.Registry.Get(app); ok {
			if err := p.AfterDeleteOrigin(ids); err != nil {
				errs = append(errs, err.Error())
			}
		}
	}
	if len(delStats) > 0 && opts.BackupRoot != "" && opts.MyComputer != "" {
		_ = stats.AddDeleted(delStats, filepath.Join(opts.BackupRoot, opts.MyComputer))
	}
	if len(recent) > 0 && opts.SupportDir != "" {
		_ = addRecent(opts.SupportDir, recent)
	}
	return deleted, errs
}

func trashPaths(dp provider.DeletePaths, trashFn osutil.TrashFunc) (Undo, error) {
	undo := Undo{Entries: map[string]provider.FileStamp{}}
	var targets []string
	seen := map[string]bool{}
	addTarget := func(f string) {
		if f == "" || seen[f] {
			return
		}
		if _, err := os.Lstat(f); err == nil {
			seen[f] = true
			targets = append(targets, f)
		}
	}
	for _, f := range append([]string{dp.Original, dp.Backup}, dp.ExtraBackups...) {
		if f != "" {
			addTarget(f)
			if sub := sameNameDir(f); sub != "" {
				addTarget(sub)
			}
		}
	}
	for _, u := range targets {
		to, err := trashFn(u)
		if err != nil {
			return undo, err
		}
		if to != "" {
			undo.Moves = append(undo.Moves, MovePair{From: u, To: to})
		}
	}
	if dp.Record != "" {
		rec := backup.LoadRecord(dp.Record)
		prefix := strings.TrimSuffix(dp.Rel, filepath.Ext(dp.Rel)) + "/"
		bName := filepath.Base(dp.Backup)
		kept := map[string]provider.FileStamp{}
		matchRel := func(k string) bool {
			if k == dp.Rel || (dp.Rel != "" && strings.HasPrefix(k, prefix)) {
				return true
			}
			for _, pfx := range dp.RelPrefixes {
				if pfx != "" && (k == pfx || strings.HasPrefix(k, pfx)) {
					return true
				}
			}
			return strings.Contains(k, "rollout-") && strings.TrimSuffix(filepath.Base(k), ".zst") == bName
		}
		for k, v := range rec.Files {
			if matchRel(k) {
				undo.Entries[k] = v
			} else {
				kept[k] = v
			}
		}
		if len(undo.Entries) > 0 {
			undo.Record, rec.Files = dp.Record, kept
			_ = backup.SaveRecord(dp.Record, rec)
		}
	}
	return undo, nil
}

func UndoTrash(u Undo) error {
	var firstErr error
	put := 0
	for i := len(u.Moves) - 1; i >= 0; i-- {
		m := u.Moves[i]
		if _, err := os.Lstat(m.To); err != nil {
			if firstErr == nil {
				firstErr = fmt.Errorf("废纸篓里已没有「%s」", filepath.Base(m.From))
			}
			continue
		}
		if _, err := os.Lstat(m.From); err == nil {
			if firstErr == nil {
				firstErr = fmt.Errorf("原位置已有「%s」，没有放回", filepath.Base(m.From))
			}
			continue
		}
		if err := os.MkdirAll(filepath.Dir(m.From), 0o755); err != nil {
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		if err := os.Rename(m.To, m.From); err != nil {
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		put++
	}
	if put > 0 && u.Record != "" && len(u.Entries) > 0 {
		rec := backup.LoadRecord(u.Record)
		for k, v := range u.Entries {
			if _, exists := rec.Files[k]; !exists {
				rec.Files[k] = v
			}
		}
		_ = backup.SaveRecord(u.Record, rec)
	}
	return firstErr
}

func RestoreRecentWithBackup(supportDir, backupRoot, id string) error {
	for _, it := range LoadRecent(supportDir) {
		if it.ID == id {
			if err := UndoTrash(it.Undo); err != nil {
				return err
			}
			if backupRoot != "" && it.Computer != "" && it.SID != "" {
				_ = stats.RemoveDeleted(filepath.Join(backupRoot, it.Computer), it.SID)
			}
			return removeRecent(supportDir, id)
		}
	}
	return errors.New("找不到对应的最近删除记录")
}

func PurgeUndo(u Undo, trashRoots ...string) error {
	var firstErr error
	for _, m := range u.Moves {
		if _, err := os.Lstat(m.To); err != nil {
			continue
		}
		if !osutil.IsInTrash(m.To, trashRoots...) {
			if firstErr == nil {
				firstErr = fmt.Errorf("拒绝删除不在废纸篓中的路径：%s", m.To)
			}
			continue
		}
		if err := os.RemoveAll(m.To); err != nil && firstErr == nil {
			firstErr = err
		}
	}
	return firstErr
}

func PurgeRecent(supportDir, id string, trashRoots ...string) error {
	for _, it := range LoadRecent(supportDir) {
		if it.ID == id {
			if err := PurgeUndo(it.Undo, trashRoots...); err != nil {
				return err
			}
			return removeRecent(supportDir, id)
		}
	}
	return errors.New("找不到对应的最近删除记录")
}
