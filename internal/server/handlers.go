package server

import (
	"context"
	"github.com/cyanext/echo/internal/backup"
	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/del"
	"github.com/cyanext/echo/internal/export"
	"github.com/cyanext/echo/internal/gitlog"
	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/move"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/restore"
	"github.com/cyanext/echo/internal/sharedindex"
	"github.com/cyanext/echo/internal/stats"
	"github.com/cyanext/echo/internal/storage"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// --- /api/* 业务处理器 ---

func (s *Server) snapshotConfig() (config.Config, bool, bool, backup.Progress) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.cfg, s.cfgExists, s.running, s.progress
}

func (s *Server) handleBootstrap(w http.ResponseWriter, _ *http.Request) {
	cfg, exists, running, prog := s.snapshotConfig()
	sessions := s.loadSessions(cfg)
	compSet := map[string]bool{}
	for _, sess := range sessions {
		compSet[sess.Computer] = true
	}
	type sourceItem struct {
		ID       string `json:"id"`
		Name     string `json:"name"`
		Detected bool   `json:"detected"`
		Count    int    `json:"count"`
		Enabled  bool   `json:"enabled"`
	}
	var sources []sourceItem
	if s.opts.Registry != nil {
		for _, p := range s.opts.Registry.All() {
			cnt := 0
			if st := p.OriginStorage(); st != nil {
				cnt = st.Sessions
			}
			sources = append(sources, sourceItem{
				ID: string(p.Source()), Name: p.Display().Title, Detected: p.IsInstalled(),
				Count: cnt, Enabled: cfg.SourceEnabled(string(p.Source())),
			})
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"token": s.token, "version": s.opts.Version, "computer": cfg.ComputerName, "needsOnboard": !exists || !cfg.Onboarded,
		"running": running, "progress": prog, "sources": sources, "config": cfg,
		"backupDir": cfg.BackupDir, "backupDirLabel": cfg.BackupDirLabel(),
		"statsSummary": map[string]int{"sessions": len(sessions), "computers": len(compSet)},
	})
}

func (s *Server) handleSessions(w http.ResponseWriter, r *http.Request) {
	cfg, _, _, _ := s.snapshotConfig()
	q := r.URL.Query()
	fComp, fApp, fFrom, fUntil := q.Get("computer"), q.Get("app"), q.Get("from"), q.Get("until")
	all := s.loadSessions(cfg)

	type sessionItem struct {
		ID             string  `json:"id"`
		Path           string  `json:"path"`
		SessionID      string  `json:"sessionId"`
		Computer       string  `json:"computer"`
		App            string  `json:"app"`
		Title          string  `json:"title"`
		CWD            string  `json:"cwd"`
		Dir            string  `json:"dir"`
		Start          string  `json:"start"`
		End            string  `json:"end"`
		Size           int64   `json:"size"`
		Mtime          float64 `json:"mtime"`
		Turns          int     `json:"turns"`
		Resume         string  `json:"resume"`
		Merged         string  `json:"merged,omitempty"`
		Local          bool    `json:"local"`
		CanRestore     bool    `json:"canRestore"`
		HasLocalResume bool    `json:"hasLocalResume"`
		CanRename      bool    `json:"canRename"`
		DirMissing     bool    `json:"dirMissing,omitempty"`
	}
	homeDir, _ := os.UserHomeDir()
	homePrefix := osutil.NormalizedPrefix(osutil.ResolvePath(homeDir))
	dirExists := map[string]bool{}
	checkDir := func(d string) string {
		if d == "" {
			return ""
		}
		if ok, seen := dirExists[d]; seen {
			if ok {
				return d
			}
			return ""
		}
		st, err := os.Stat(d)
		ok := err == nil && st.IsDir()
		dirExists[d] = ok
		if ok {
			return d
		}
		return ""
	}

	list := make([]sessionItem, 0, len(all))
	for _, sess := range all {
		if (fComp != "" && sess.Computer != fComp) || (fApp != "" && string(sess.App) != fApp) {
			continue
		}
		if (fFrom != "" && sess.Meta.End != "" && sess.Meta.End < fFrom) || (fUntil != "" && sess.Meta.Start != "" && sess.Meta.Start > fUntil+"T23:59:59Z") {
			continue
		}
		cwd := sess.ProjectPath()
		dirName := filepath.Base(cwd)
		if dirName == "" || dirName == "." || dirName == "/" {
			dirName = "未分类"
		}
		p, _ := s.opts.Registry.Get(sess.App)
		hasLocal := p != nil && p.HasLocalResumeFile(sess)
		canRestore := p != nil && p.Caps().CanSyncLocal
		canRename := p != nil && p.Caps().CanRename && sess.Computer == cfg.ComputerName && hasLocal
		cwdExists := checkDir(cwd)
		resumeCmd := ""
		if p != nil {
			resumeCmd = provider.FormatResumeCommand(p.ResumeCommand(), cwdExists, sess.SessionID)
		}
		dirMissing := sess.Computer == cfg.ComputerName && homePrefix != "" && strings.HasPrefix(cwd, homePrefix) && cwdExists == ""
		list = append(list, sessionItem{
			ID: sess.Path, Path: sess.Path, SessionID: sess.SessionID, Computer: sess.Computer,
			App: string(sess.App), Title: sess.DisplayTitle(), CWD: cwd, Dir: dirName,
			Start: sess.Meta.Start, End: sess.Meta.End, Size: sess.Size, Mtime: sess.Mtime,
			Turns: sess.Meta.Turns, Resume: resumeCmd, Merged: sess.Merged,
			Local: sess.Computer == cfg.ComputerName && hasLocal, CanRestore: canRestore,
			HasLocalResume: hasLocal, CanRename: canRename, DirMissing: dirMissing,
		})
	}
	writeJSON(w, http.StatusOK, list)
}

func (s *Server) findSessionByPath(cfg config.Config, reqPath string) (provider.Session, bool) {
	if reqPath == "" {
		return provider.Session{}, false
	}
	cleanReq := osutil.ResolvePath(reqPath)
	for _, sess := range s.loadSessions(cfg) {
		if sess.Path == reqPath || osutil.ResolvePath(sess.Path) == cleanReq || sess.Computer+"/"+string(sess.App)+"/"+sess.SessionID == reqPath {
			return sess, true
		}
		if cfg.BackupDir != "" {
			if rel, err := filepath.Rel(cfg.BackupDir, sess.Path); err == nil && osutil.NormalizeSep(rel) == osutil.NormalizeSep(reqPath) {
				return sess, true
			}
		}
	}
	return provider.Session{}, false
}

func (s *Server) handleSession(w http.ResponseWriter, r *http.Request) {
	cfg, _, _, _ := s.snapshotConfig()
	q := r.URL.Query()
	sess, ok := s.findSessionByPath(cfg, q.Get("path"))
	if !ok {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "找不到指定的会话")
		return
	}
	offset, _ := strconv.Atoi(q.Get("offset"))
	limit, _ := strconv.Atoi(q.Get("limit"))
	bundle, err := export.ExportSessionPage(s.opts.Registry, sess, cfg.ComputerName, s.indexDBPath(), offset, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "读取会话内容失败："+err.Error())
		return
	}
	if len(bundle.Media) > 0 {
		s.mu.Lock()
		if len(s.mediaCache) > 64 {
			s.mediaCache = map[string]map[string]provider.Media{}
		}
		s.mediaCache[sess.Path] = bundle.Media
		s.mu.Unlock()
	}
	writeJSON(w, http.StatusOK, bundle.Payload)
}

func (s *Server) handleSearch(w http.ResponseWriter, r *http.Request) {
	cfg, _, _, _ := s.snapshotConfig()
	q := r.URL.Query()
	limit, _ := strconv.Atoi(q.Get("limit"))
	if limit <= 0 || limit > 500 {
		limit = 200
	}
	sh := sharedindex.NewFromRegistry(s.opts.SharedIndexPath, s.opts.Registry.SharedMetaRoot(), s.opts.Registry)
	res, err := index.SearchCombined(s.indexDBPath(), sh, s.opts.Registry, cfg.ComputerName, s.loadSessions(cfg), index.SearchOpts{
		Query: strings.TrimSpace(q.Get("q")), App: q.Get("app"), Computer: q.Get("computer"),
		From: q.Get("from"), Until: q.Get("until"), Limit: limit,
	})
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "检索失败："+err.Error())
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (s *Server) handleOverview(w http.ResponseWriter, r *http.Request) {
	cfg, _, _, _ := s.snapshotConfig()
	writeJSON(w, http.StatusOK, s.loadOverview(cfg, r.URL.Query().Get("week")))
}

func (s *Server) handleStorage(w http.ResponseWriter, _ *http.Request) {
	cfg, _, _, _ := s.snapshotConfig()
	writeJSON(w, http.StatusOK, storage.InspectConfigWithCache(s.indexDBPath(), cfg, s.opts.Registry))
}

func (s *Server) settingsResponse(cfg config.Config) map[string]any {
	cliInstalled, cliInPath := s.cliInstallStatus()
	return map[string]any{
		"schemaVersion":  cfg.SchemaVersion,
		"backupDir":      cfg.BackupDir,
		"backupDirLabel": cfg.BackupDirLabel(),
		"sources":        cfg.Sources,
		"launchAtLogin":  cfg.LaunchAtLogin,
		"autoClean":      cfg.AutoClean,
		"cleanDays":      cfg.CleanDays,
		"autoCleanCodex": cfg.AutoCleanCodex,
		"cleanDaysCodex": cfg.CleanDaysCodex,
		"backupHours":    cfg.BackupHours,
		"keepToolUse":    cfg.KeepToolUse,
		"keepToolResult": cfg.KeepToolResult,
		"keepThinking":   cfg.KeepThinking,
		"keepSystem":     cfg.KeepSystem,
		"keepMedia":      cfg.KeepMedia,
		"autoUpdate":     cfg.AutoUpdate,
		"theme":          cfg.Theme,
		"computerName":   cfg.ComputerName,
		"onboarded":      cfg.Onboarded,
		"version":        s.opts.Version,
		"cliInstalled":   cliInstalled,
		"cliInPath":      cliInPath,
	}
}

type settingsPatch struct {
	BackupDir      *string               `json:"backupDir"`
	Sources        *config.SourcesConfig `json:"sources"`
	LaunchAtLogin  *bool                 `json:"launchAtLogin"`
	AutoClean      *bool                 `json:"autoClean"`
	CleanDays      *int                  `json:"cleanDays"`
	AutoCleanCodex *bool                 `json:"autoCleanCodex"`
	CleanDaysCodex *int                  `json:"cleanDaysCodex"`
	BackupHours    *int                  `json:"backupHours"`
	KeepToolUse    *int                  `json:"keepToolUse"`
	KeepToolResult *int                  `json:"keepToolResult"`
	KeepThinking   *int                  `json:"keepThinking"`
	KeepSystem     *int                  `json:"keepSystem"`
	KeepMedia      *int                  `json:"keepMedia"`
	AutoUpdate     *bool                 `json:"autoUpdate"`
	Theme          *string               `json:"theme"`
	ComputerName   *string               `json:"computerName"`
	Onboarded      *bool                 `json:"onboarded"`
}

func (s *Server) applySettingsPatch(next *config.Config, p settingsPatch) error {
	if p.BackupDir != nil && strings.TrimSpace(*p.BackupDir) != "" {
		expanded := osutil.ExpandTilde(strings.TrimSpace(*p.BackupDir))
		if err := move.CheckBackupDir(expanded, s.opts.Registry); err != nil {
			return err
		}
		next.BackupDir = expanded
	}
	if p.Sources != nil {
		next.Sources = *p.Sources
	}
	if p.LaunchAtLogin != nil {
		next.LaunchAtLogin = *p.LaunchAtLogin
	}
	if p.AutoClean != nil {
		next.AutoClean = *p.AutoClean
	}
	if p.CleanDays != nil {
		next.CleanDays = *p.CleanDays
	}
	if p.AutoCleanCodex != nil {
		next.AutoCleanCodex = *p.AutoCleanCodex
	}
	if p.CleanDaysCodex != nil {
		next.CleanDaysCodex = *p.CleanDaysCodex
	}
	if p.BackupHours != nil {
		next.BackupHours = *p.BackupHours
	}
	if p.KeepToolUse != nil {
		next.KeepToolUse = *p.KeepToolUse
	}
	if p.KeepToolResult != nil {
		next.KeepToolResult = *p.KeepToolResult
	}
	if p.KeepThinking != nil {
		next.KeepThinking = *p.KeepThinking
	}
	if p.KeepSystem != nil {
		next.KeepSystem = *p.KeepSystem
	}
	if p.KeepMedia != nil {
		next.KeepMedia = *p.KeepMedia
	}
	if p.AutoUpdate != nil {
		next.AutoUpdate = *p.AutoUpdate
	}
	if p.Theme != nil {
		next.Theme = *p.Theme
	}
	if p.ComputerName != nil && strings.TrimSpace(*p.ComputerName) != "" {
		next.ComputerName = strings.TrimSpace(*p.ComputerName)
	}
	if p.Onboarded != nil {
		next.Onboarded = *p.Onboarded
	}
	return nil
}

func (s *Server) handleGetSettings(w http.ResponseWriter, _ *http.Request) {
	cfg, _, _, _ := s.snapshotConfig()
	writeJSON(w, http.StatusOK, s.settingsResponse(cfg))
}

func (s *Server) saveSettingsPatch(w http.ResponseWriter, r *http.Request, beforeSave func(*config.Config) error, afterSave func(prev, next config.Config)) {
	var patch settingsPatch
	if err := decodeJSON(r, &patch); err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请求体格式无效")
		return
	}
	s.mu.Lock()
	prev := s.cfg
	next := s.cfg
	if err := s.applySettingsPatch(&next, patch); err != nil {
		s.mu.Unlock()
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", err.Error())
		return
	}
	if beforeSave != nil {
		if err := beforeSave(&next); err != nil {
			s.mu.Unlock()
			writeError(w, http.StatusBadRequest, "BAD_REQUEST", err.Error())
			return
		}
	}
	if err := config.Save(s.opts.ConfigPath, next); err != nil {
		s.mu.Unlock()
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", err.Error())
		return
	}
	s.cfg, s.cfgExists = next, true
	s.mu.Unlock()

	if afterSave != nil {
		afterSave(prev, next)
	}
	writeJSON(w, http.StatusOK, s.settingsResponse(next))
}

func (s *Server) handlePutSettings(w http.ResponseWriter, r *http.Request) {
	s.saveSettingsPatch(w, r, nil, func(prev, next config.Config) {
		if prev.BackupDir != next.BackupDir || prev.ComputerName != next.ComputerName {
			s.invalidateCache()
		}
		if prev.BackupHours != next.BackupHours {
			s.notifyScheduleChange()
		}
	})
}

func (s *Server) handleOnboardFinish(w http.ResponseWriter, r *http.Request) {
	s.saveSettingsPatch(w, r, func(next *config.Config) error {
		if err := move.CheckBackupDir(next.BackupDir, s.opts.Registry); err != nil {
			return err
		}
		next.Onboarded = true
		return nil
	}, func(_, _ config.Config) {
		s.invalidateCache()
		s.notifyScheduleChange()
		s.startBackupAsync()
	})
}

func (s *Server) startBackupAsync() bool {
	s.mu.Lock()
	if s.running {
		s.mu.Unlock()
		return false
	}
	s.running = true
	s.progress = backup.Progress{Phase: "backup", Label: "正在准备备份"}
	cfg := s.cfg
	s.mu.Unlock()

	go func() {
		defer func() {
			s.mu.Lock()
			s.running = false
			s.mu.Unlock()
		}()
		var lock *osutil.FileLock
		if s.opts.SupportDir != "" {
			var lErr error
			lock, lErr = osutil.TryAcquireFileLock(filepath.Join(s.opts.SupportDir, "备份.lock"))
			if lErr != nil {
				s.broadcastJSON("backup_done", map[string]any{"ok": false, "error": lErr.Error()})
				return
			}
			defer lock.Unlock()
		}
		ctx := context.Background()
		emitPhase := func(phase, label string) {
			p := backup.Progress{Phase: phase, Label: label}
			s.mu.Lock()
			s.progress = p
			s.mu.Unlock()
			s.broadcastJSON("progress", p)
		}
		bOpts := backup.Options{
			Config: cfg, SupportDir: s.opts.SupportDir, Registry: s.opts.Registry, Version: s.opts.Version, SkipLock: true,
			OnProgress: func(p backup.Progress) {
				s.mu.Lock()
				s.progress = p
				s.mu.Unlock()
				s.broadcastJSON("progress", p)
			},
		}
		res, err := backup.RunAll(ctx, bOpts)
		if err == nil {
			_, _ = backup.Clean(bOpts, false, s.opts.TrashFn)
			_, _ = backup.CleanExpired(bOpts, false, false, s.opts.TrashFn)
		}
		// 后台收尾阶段保活前台旧缓存，直接用独立只读快照扫描新会话，避免清空缓存导致前台请求被打穿
		var sessions []provider.Session
		if s.opts.Registry != nil {
			var mc provider.MetaCache
			if roDB, rErr := index.Open(s.indexDBPath(), true); rErr == nil {
				mc = asyncMetaCache{dbPath: s.indexDBPath(), preloaded: index.CacheAll(roDB, "meta")}
				_ = roDB.Close()
			}
			sessions = s.opts.Registry.ScanAllBackupsCached(cfg.BackupDir, mc)
		}
		var dirs []string
		for _, sess := range sessions {
			if sess.Computer == cfg.ComputerName && sess.ProjectPath() != "" {
				dirs = append(dirs, sess.ProjectPath())
			}
		}
		if compDir, cErr := cfg.ComputerDir(); cErr == nil && len(dirs) > 0 {
			emitPhase("git", "正在整理提交记录…")
			_, _ = gitlog.Write(dirs, compDir, s.opts.SupportDir, time.Now(), false)
		}
		emitPhase("index", "正在更新搜索索引…")
		if _, idxErr := index.Update(s.indexDBPath(), s.opts.Registry, sessions); idxErr != nil && err == nil {
			err = idxErr
		}
		if sh := sharedindex.NewFromRegistry(s.opts.SharedIndexPath, s.opts.Registry.SharedMetaRoot(), s.opts.Registry); sh != nil {
			emitPhase("shared", "正在同步共享索引…")
			_, _ = sh.CatchUp(ctx)
		}
		s.invalidateCache()
		payload := map[string]any{"ok": err == nil, "copied": res.Copied, "skipped": res.Skipped}
		if err != nil {
			payload["error"] = err.Error()
		}
		s.broadcastJSON("backup_done", payload)
		s.broadcastJSON("sessions_changed", map[string]int{"count": len(sessions)})
		s.broadcastJSON("overview_changed", map[string]bool{"changed": true})
	}()
	return true
}

func (s *Server) handleBackup(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]bool{"started": s.startBackupAsync()})
}

func (s *Server) handleClean(w http.ResponseWriter, r *http.Request) {
	var body struct {
		DryRun bool   `json:"dryRun"`
		Mode   string `json:"mode"`
	}
	_ = decodeJSON(r, &body)
	cfg, _, _, _ := s.snapshotConfig()
	bOpts := backup.Options{Config: cfg, SupportDir: s.opts.SupportDir, Registry: s.opts.Registry, Version: s.opts.Version}
	if !body.DryRun && s.opts.SupportDir != "" {
		lock, err := osutil.TryAcquireFileLock(filepath.Join(s.opts.SupportDir, "备份.lock"))
		if err != nil {
			writeError(w, http.StatusConflict, "BUSY", err.Error())
			return
		}
		defer lock.Unlock()
		bOpts.SkipLock = true
	}
	var res backup.CleanResult
	var err error
	if body.Mode == "expired" {
		res, err = backup.CleanExpired(bOpts, body.DryRun, true, s.opts.TrashFn)
	} else {
		res, err = backup.CleanWithMode(bOpts, body.DryRun, false, s.opts.TrashFn)
		if err == nil && body.Mode == "all" {
			expRes, expErr := backup.CleanExpired(bOpts, body.DryRun, true, s.opts.TrashFn)
			if expErr != nil {
				err = expErr
			} else {
				res.Files += expRes.Files
				res.Bytes += expRes.Bytes
				res.Errors = append(res.Errors, expRes.Errors...)
			}
		}
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", err.Error())
		return
	}
	if !body.DryRun && res.Files > 0 {
		s.invalidateCache()
		s.broadcastJSON("sessions_changed", map[string]bool{"cleaned": true})
	}
	writeJSON(w, http.StatusOK, res)
}

func (s *Server) handleSessionRename(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Path  string `json:"path"`
		Title string `json:"title"`
	}
	if err := decodeJSON(r, &body); err != nil || body.Path == "" || strings.TrimSpace(body.Title) == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请提供会话路径和新标题")
		return
	}
	cfg, _, _, _ := s.snapshotConfig()
	sess, ok := s.findSessionByPath(cfg, body.Path)
	if !ok {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "找不到指定的会话")
		return
	}
	p, ok := s.opts.Registry.Get(sess.App)
	if !ok || !p.Caps().CanRename {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "该应用不支持改名")
		return
	}
	if err := p.Rename(sess, body.Title); err != nil {
		writeError(w, http.StatusConflict, "CONFLICT", err.Error())
		return
	}
	s.invalidateCache()
	s.broadcastJSON("sessions_changed", map[string]string{"renamed": sess.Path})
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleSessionRestore(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Path      string `json:"path"`
		TargetDir string `json:"targetDir"`
		Overwrite bool   `json:"overwrite"`
	}
	if err := decodeJSON(r, &body); err != nil || body.Path == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请提供要恢复的会话路径")
		return
	}
	cfg, _, _, _ := s.snapshotConfig()
	sess, ok := s.findSessionByPath(cfg, body.Path)
	if !ok {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "找不到指定的会话")
		return
	}
	res, err := restore.Restore(s.opts.Registry, sess, body.TargetDir, body.Overwrite, s.opts.TrashFn, time.Now())
	if err != nil {
		writeError(w, http.StatusConflict, "CONFLICT", err.Error())
		return
	}
	if body.TargetDir != "" {
		if compDir, err := cfg.ComputerDir(); err == nil {
			_ = move.AddMoved(filepath.Join(compDir, string(sess.App)), map[string]string{sess.SessionID: osutil.ResolvePath(body.TargetDir)})
		}
	}
	s.invalidateCache()
	s.broadcastJSON("sessions_changed", map[string]string{"restored": sess.SessionID})
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "command": res.Command})
}

func (s *Server) handleSessionDelete(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Paths     []string `json:"paths"`
		KeepStats bool     `json:"keepStats"`
		Purge     bool     `json:"purge"`
	}
	if err := decodeJSON(r, &body); err != nil || len(body.Paths) == 0 {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请提供要删除的会话路径列表")
		return
	}
	cfg, _, _, _ := s.snapshotConfig()
	var targets []provider.Session
	var errs []string
	for _, p := range body.Paths {
		if sess, ok := s.findSessionByPath(cfg, p); ok {
			targets = append(targets, sess)
		} else {
			errs = append(errs, "找不到会话："+p)
		}
	}
	deleted, delErrs := del.DeleteSessions(targets, del.Options{
		SupportDir: s.opts.SupportDir, BackupRoot: cfg.BackupDir, MyComputer: cfg.ComputerName,
		Registry: s.opts.Registry, KeepStats: body.KeepStats, PurgeDirect: body.Purge,
		TrashFn: s.opts.TrashFn, TrashRoots: s.opts.TrashRoots,
	})
	errs = append(errs, delErrs...)
	if errs == nil {
		errs = []string{}
	}
	if deleted == 0 && len(errs) > 0 {
		writeJSON(w, http.StatusConflict, map[string]any{"deleted": 0, "error": errs[0], "errors": errs})
		return
	}
	if deleted > 0 {
		s.invalidateCache()
		s.broadcastJSON("sessions_changed", map[string]int{"deleted": deleted})
		s.broadcastJSON("overview_changed", map[string]bool{"changed": true})
	}
	writeJSON(w, http.StatusOK, map[string]any{"deleted": deleted, "errors": errs})
}

func (s *Server) handleGetTrash(w http.ResponseWriter, _ *http.Request) {
	list := del.LoadRecent(s.opts.SupportDir)
	type item struct {
		ID        string `json:"id"`
		SID       string `json:"sid"`
		Title     string `json:"title"`
		App       string `json:"app"`
		Computer  string `json:"computer"`
		DeletedAt string `json:"deletedAt"`
		Path      string `json:"path"`
		Size      int64  `json:"size"`
	}
	out := make([]item, 0, len(list))
	for _, it := range list {
		out = append(out, item{
			ID: it.ID, SID: it.SID, Title: it.Title, App: string(it.App),
			Computer: it.Computer, DeletedAt: it.DeletedAt, Path: it.Path, Size: it.Size,
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": out})
}

func (s *Server) handleTrashRestore(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID string `json:"id"`
	}
	if err := decodeJSON(r, &body); err != nil || body.ID == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请提供要恢复的记录 ID")
		return
	}
	cfg, _, _, _ := s.snapshotConfig()
	if err := del.RestoreRecentWithBackup(s.opts.SupportDir, cfg.BackupDir, body.ID); err != nil {
		writeError(w, http.StatusConflict, "CONFLICT", err.Error())
		return
	}
	s.invalidateCache()
	s.broadcastJSON("sessions_changed", map[string]string{"undo": body.ID})
	s.broadcastJSON("overview_changed", map[string]bool{"changed": true})
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleTrashPurge(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID string `json:"id"`
	}
	if err := decodeJSON(r, &body); err != nil || body.ID == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请提供要彻底清除的记录 ID")
		return
	}
	if err := del.PurgeRecent(s.opts.SupportDir, body.ID, s.opts.TrashRoots...); err != nil {
		writeError(w, http.StatusConflict, "CONFLICT", err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleStatsForget(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID  string   `json:"id"`
		IDs []string `json:"ids"`
	}
	if err := decodeJSON(r, &body); err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请求体格式无效")
		return
	}
	ids := append([]string{}, body.IDs...)
	if strings.TrimSpace(body.ID) != "" {
		ids = append(ids, strings.TrimSpace(body.ID))
	}
	if len(ids) == 0 {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请提供要遗忘的统计 ID")
		return
	}
	cfg, _, _, _ := s.snapshotConfig()
	compDir, err := cfg.ComputerDir()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", err.Error())
		return
	}
	if err := stats.Forget(compDir, ids, time.Now()); err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", err.Error())
		return
	}
	s.invalidateCache()
	s.broadcastJSON("overview_changed", map[string]string{"forgot": ids[0]})
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleDirMove(w http.ResponseWriter, r *http.Request) {
	var body struct {
		From       string `json:"from"`
		To         string `json:"to"`
		MoveFolder bool   `json:"moveFolder"`
		DryRun     bool   `json:"dryRun"`
	}
	if err := decodeJSON(r, &body); err != nil || body.From == "" || body.To == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请提供旧路径和新路径")
		return
	}
	cfg, _, _, _ := s.snapshotConfig()
	res, err := move.MoveDirWithOpts(body.From, body.To, move.MoveOptions{MoveFolder: body.MoveFolder, DryRun: body.DryRun}, cfg.ComputerName, cfg.BackupDir, s.opts.Registry, s.loadSessions(cfg))
	if err != nil {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", err.Error())
		return
	}
	if !body.DryRun {
		s.invalidateCache()
		s.broadcastJSON("sessions_changed", map[string]int{"moved": res.Moved})
	}
	writeJSON(w, http.StatusOK, res)
}

func (s *Server) handleDirGuess(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Path string `json:"path"`
	}
	if err := decodeJSON(r, &body); err != nil || body.Path == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请提供目录路径")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"candidates": move.Guess(body.Path, true)})
}

func (s *Server) handleMedia(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Security-Policy", SandboxCSP)

	q := r.URL.Query()
	sessKey := q.Get("path")
	if sessKey == "" {
		sessKey = q.Get("s")
	}
	id := q.Get("id")
	if sessKey == "" || id == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "缺少图片参数")
		return
	}
	cfg, _, _, _ := s.snapshotConfig()
	sess, found := s.findSessionByPath(cfg, sessKey)
	if !found {
		writeError(w, http.StatusForbidden, "FORBIDDEN", "非法的会话文件路径")
		return
	}
	s.mu.RLock()
	m, ok := s.mediaCache[sess.Path][id]
	s.mu.RUnlock()
	if !ok {
		if bundle, err := export.ExportSession(s.opts.Registry, sess, cfg.ComputerName, ""); err == nil {
			m, ok = bundle.Media[id]
			if len(bundle.Media) > 0 {
				var addBytes int64
				for _, item := range bundle.Media {
					addBytes += int64(len(item.Data))
				}
				s.mu.Lock()
				if s.mediaCacheBytes+addBytes > 64<<20 {
					s.mediaCache = map[string]map[string]provider.Media{}
					s.mediaCacheBytes = 0
				}
				if addBytes <= 64<<20 {
					s.mediaCache[sess.Path] = bundle.Media
					s.mediaCacheBytes += addBytes
				}
				s.mu.Unlock()
			}
		}
	}
	if !ok {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "找不到图片")
		return
	}
	if !provider.AllowedImageMIME(m.MIME) {
		writeError(w, http.StatusForbidden, "FORBIDDEN", "仅允许光栅图片格式")
		return
	}
	w.Header().Set("Content-Type", m.MIME)
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(m.Data)
}
