package cli

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/cyanext/echo/internal/backup"
	"github.com/cyanext/echo/internal/gitlog"
	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/move"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/restore"
	"github.com/cyanext/echo/internal/sharedindex"
	"os"
	"path/filepath"
	"strings"
)

func (app *App) cmdBackup(a parsedArgs) (string, error) {
	cfg := app.loadConfig()
	ctx := context.Background()
	if app.SupportDir != "" {
		lock, err := osutil.AcquireFileLock(filepath.Join(app.SupportDir, "备份.lock"))
		if err != nil {
			return "", fmt.Errorf("获取备份锁失败：%w", err)
		}
		defer lock.Unlock()
	}
	bOpts := backup.Options{Config: cfg, SupportDir: app.SupportDir, Registry: app.Registry, Version: app.Version, SkipLock: true}
	res, err := backup.RunAll(ctx, bOpts)
	if err != nil {
		return "", err
	}
	_, _ = backup.Clean(bOpts, false, nil)
	_, _ = backup.CleanExpired(bOpts, false, false, nil)

	sessions := app.loadSessions(cfg)
	var dirs []string
	for _, s := range sessions {
		if s.Computer == cfg.ComputerName && s.ProjectPath() != "" {
			dirs = append(dirs, s.ProjectPath())
		}
	}
	if compDir, err := cfg.ComputerDir(); err == nil && len(dirs) > 0 {
		_, _ = gitlog.Write(dirs, compDir, app.SupportDir, app.now(), false)
	}
	idxRes, idxErr := index.Update(app.indexDBPath(), app.Registry, sessions)
	if idxErr != nil {
		return "", idxErr
	}
	if sh := sharedindex.NewFromRegistry(app.SharedIndexPath, app.Registry.SharedMetaRoot(), app.Registry); sh != nil {
		_, _ = sh.CatchUp(ctx)
	}
	if a.flags["json"] {
		b, _ := json.MarshalIndent(map[string]any{"backup": res, "index": idxRes}, "", "  ")
		return string(b), nil
	}
	return fmt.Sprintf("备份完成：写入 %d 个（增量追加 %d 个），跳过 %d 个；索引更新 %d 个会话", res.Copied, res.Appended, res.Skipped, idxRes.Changed), nil
}

func (app *App) cmdIndex(a parsedArgs) (string, error) {
	cfg := app.loadConfig()
	sessions := app.loadSessions(cfg)
	res, err := index.Update(app.indexDBPath(), app.Registry, sessions)
	if err != nil {
		return "", err
	}
	if sh := sharedindex.NewFromRegistry(app.SharedIndexPath, app.Registry.SharedMetaRoot(), app.Registry); sh != nil {
		_, _ = sh.CatchUp(context.Background())
	}
	if a.flags["json"] {
		b, _ := json.MarshalIndent(res, "", "  ")
		return string(b), nil
	}
	return fmt.Sprintf("索引已更新：共 %d 个会话，更新 %d 个，清理 %d 个（%.2fs）", res.Total, res.Changed, res.Removed, res.Seconds), nil
}

func (app *App) cmdMv(a parsedArgs) (string, error) {
	if len(a.pos) < 2 {
		return "", errors.New("用法：ech mv <旧路径> <新路径> [--dry-run] [--sessions-only]")
	}
	cfg := app.loadConfig()
	fromExp := osutil.ExpandTilde(a.pos[0])
	toExp := osutil.ExpandTilde(a.pos[1])
	moveFolder := !a.flags["sessions-only"]
	if moveFolder {
		// 旧路径已不存在，或是指向新路径的软链时，自动转为只移动会话
		if fi, err := os.Lstat(fromExp); errors.Is(err, os.ErrNotExist) {
			moveFolder = false
		} else if err == nil && fi.Mode()&os.ModeSymlink != 0 && osutil.ResolvePath(fromExp) == osutil.ResolvePath(toExp) {
			moveFolder = false
		}
	}
	sessions := app.loadSessions(cfg)
	res, err := move.MoveDirWithOpts(a.pos[0], a.pos[1], move.MoveOptions{MoveFolder: moveFolder, DryRun: a.flags["dry-run"]}, cfg.ComputerName, cfg.BackupDir, app.Registry, sessions)
	if err != nil {
		return "", err
	}
	if a.flags["json"] {
		b, _ := json.MarshalIndent(res, "", "  ")
		return string(b), nil
	}
	if a.flags["dry-run"] {
		var b strings.Builder
		folderAct := "不移动文件夹（仅迁移会话与记忆）"
		if res.FolderMove {
			folderAct = fmt.Sprintf("移动文件夹：%s -> %s", fromExp, toExp)
		}
		fmt.Fprintf(&b, "[预览 --dry-run] %s\n将迁移 %d 个会话，%d 份项目记忆", folderAct, res.Moved, len(res.MetaPlans))
		for _, g := range res.Groups {
			fmt.Fprintf(&b, "\n  %s -> %s（%d 个会话）", g.From, g.To, len(g.Sessions))
			for _, s := range g.Sessions {
				sid := s.SessionID
				if len(sid) > 8 {
					sid = sid[:8]
				}
				appTitle := string(s.App)
				if p, ok := app.Registry.Get(s.App); ok {
					appTitle = p.Display().Title
				}
				fmt.Fprintf(&b, "\n    - [%s] %s  %s", appTitle, sid, s.DisplayTitle())
			}
		}
		if len(res.OpenSessions) > 0 {
			fmt.Fprintf(&b, "\n警告：以下 %d 个会话正在运行，无法热切换，执行前请先关闭：", len(res.OpenSessions))
			for _, osess := range res.OpenSessions {
				sid := osess.SessionID
				if len(sid) > 8 {
					sid = sid[:8]
				}
				appTitle := string(osess.App)
				if p, ok := app.Registry.Get(osess.App); ok {
					appTitle = p.Display().Title
				}
				fmt.Fprintf(&b, "\n  - [%s] %s  %s", appTitle, sid, osess.Title)
			}
		}
		if len(res.Conflicts) > 0 {
			fmt.Fprintf(&b, "\n记忆同名冲突（不会覆盖）：%s", strings.Join(res.Conflicts, "、"))
		}
		return b.String(), nil
	}
	msg := fmt.Sprintf("已移动 %d 个会话", res.Moved)
	if len(res.MetaPlans) > 0 {
		msg += fmt.Sprintf("，迁移 %d 份项目记忆", len(res.MetaPlans))
	}
	if len(res.Conflicts) > 0 {
		msg += "\n记忆同名未覆盖：" + strings.Join(res.Conflicts, "、")
	}
	if len(res.Errors) > 0 {
		msg += "\n部分迁移提示：\n  - " + strings.Join(res.Errors, "\n  - ")
	}
	return msg, nil
}

func (app *App) cmdResume(a parsedArgs) (string, error) {
	if len(a.pos) == 0 {
		return "", errors.New("用法：ech resume <会话> [--dir 目标目录] [--overwrite]")
	}
	cfg := app.loadConfig()
	sess, err := app.resolveSession(cfg, a.pos[0])
	if err != nil {
		return "", err
	}
	if dir := a.opt["dir"]; dir != "" || a.flags["overwrite"] {
		res, err := restore.Restore(app.Registry, sess, dir, a.flags["overwrite"], nil, app.now())
		if err != nil {
			return "", err
		}
		if a.flags["json"] {
			b, _ := json.MarshalIndent(res, "", "  ")
			return string(b), nil
		}
		return res.Command, nil
	}
	p, ok := app.Registry.Get(sess.App)
	if !ok {
		return "", fmt.Errorf("未知应用：%s", sess.App)
	}
	cwd := sess.ProjectPath()
	if st, err := os.Stat(cwd); err != nil || !st.IsDir() {
		cwd = ""
	}
	cmd := restore.ResumeCommand(p.ResumeCommand(), cwd, sess.SessionID)
	if a.flags["json"] {
		b, _ := json.MarshalIndent(map[string]string{"command": cmd}, "", "  ")
		return string(b), nil
	}
	return cmd, nil
}
