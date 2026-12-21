// Package restore 实现三端统一的会话恢复编排：
// 严格校验 sessionId 防 .. 与路径穿越、比对本机与备份消息集、失败自动从废纸篓回滚、
// 并生成单引号安全转义的恢复命令。
package restore

import (
	"errors"
	"fmt"
	"path/filepath"
	"time"

	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
)

// Result 表示一次恢复执行的结果。
type Result struct {
	RestoredPath string `json:"restoredPath"`
	Command      string `json:"command"`
}

// ResumeCommand 生成单引号安全转义的终端恢复命令。
func ResumeCommand(resumePrefix, cwd, sessionID string) string {
	return provider.FormatResumeCommand(resumePrefix, cwd, sessionID)
}

// State 对比备份会话与本机原会话的状态（missing / newer / upToDate / diverged）。
func State(reg *provider.Registry, s provider.Session) (provider.RestoreState, error) {
	if !provider.ValidSessionID(s.SessionID) {
		return provider.RestoreState{}, fmt.Errorf("非法的会话编号：%q", s.SessionID)
	}
	p, ok := reg.Get(s.App)
	if !ok {
		return provider.RestoreState{}, fmt.Errorf("未知的应用来源：%s", s.App)
	}
	local := p.FindOriginSession(s.SessionID)
	if local == "" {
		return provider.RestoreState{Status: provider.RestoreMissing}, nil
	}
	mine, err := p.MessageIDs(local)
	if err != nil {
		return provider.RestoreState{}, fmt.Errorf("读取本机会话失败：%w", err)
	}
	theirs, err := p.MessageIDs(s.Path)
	if err != nil {
		return provider.RestoreState{}, fmt.Errorf("读取备份会话失败：%w", err)
	}
	onlyMine, onlyTheirs := 0, 0
	for k := range mine {
		if !theirs[k] {
			onlyMine++
		}
	}
	for k := range theirs {
		if !mine[k] {
			onlyTheirs++
		}
	}
	if onlyTheirs == 0 {
		return provider.RestoreState{Status: provider.RestoreUpToDate, Local: local}, nil
	}
	if onlyMine == 0 {
		return provider.RestoreState{Status: provider.RestoreNewer, Local: local}, nil
	}
	return provider.RestoreState{Status: provider.RestoreDiverged, Local: local, Mine: onlyMine, Theirs: onlyTheirs}, nil
}

// Restore 将备份会话恢复到本机：
// - 严格校验 sessionId 合法性（拦截 .. / / / \）
// - 本机不存在时新写回本机并写移动记录
// - 本机存在时：备份更新或 overwrite=true 时执行带废纸篓自动回滚的安全替换；分叉且未确认 overwrite 时报错提示
func Restore(reg *provider.Registry, s provider.Session, targetDir string, overwrite bool, trashFn osutil.TrashFunc, now time.Time) (Result, error) {
	if !provider.ValidSessionID(s.SessionID) {
		return Result{}, fmt.Errorf("非法的会话编号：%q", s.SessionID)
	}
	p, ok := reg.Get(s.App)
	if !ok {
		return Result{}, fmt.Errorf("未知的应用来源：%s", s.App)
	}
	if !p.Caps().CanSyncLocal {
		return Result{}, errors.New("当前应用不支持恢复到本机")
	}
	if now.IsZero() {
		now = time.Now()
	}

	st, err := State(reg, s)
	if err != nil {
		return Result{}, err
	}

	cwd := targetDir
	if cwd == "" {
		cwd = s.ProjectPath()
	}
	if cwd != "" {
		cwd = osutil.ResolvePath(osutil.ExpandTilde(cwd))
	}

	if targetDir != "" {
		s.MovedDir = cwd
	}
	var restored string
	switch st.Status {
	case provider.RestoreMissing:
		restored, err = p.RestoreToLocal(s, cwd, now)
		if err != nil {
			return Result{}, err
		}
	case provider.RestoreUpToDate:
		if !overwrite {
			return Result{
				RestoredPath: st.Local,
				Command:      ResumeCommand(p.ResumeCommand(), cwd, s.SessionID),
			}, nil
		}
		restored, err = p.ReplaceLocal(s, st.Local, trashFn, now)
		if err != nil {
			return Result{}, err
		}
	case provider.RestoreNewer:
		restored, err = p.ReplaceLocal(s, st.Local, trashFn, now)
		if err != nil {
			return Result{}, err
		}
	case provider.RestoreDiverged:
		if !overwrite {
			return Result{}, fmt.Errorf("本机与备份会话已分叉（本机独有 %d 条、备份独有 %d 条），请确认覆盖后再恢复", st.Mine, st.Theirs)
		}
		restored, err = p.ReplaceLocal(s, st.Local, trashFn, now)
		if err != nil {
			return Result{}, err
		}
	}

	if cwd == "" && restored != "" {
		cwd = filepath.Dir(restored)
	}
	return Result{
		RestoredPath: restored,
		Command:      ResumeCommand(p.ResumeCommand(), cwd, s.SessionID),
	}, nil
}
