// Package move 处理文件夹改名/移动、受保护目录拦截、移动记录（含未备份活会话与项目记忆迁移）与目录模糊猜找。
package move

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strings"
	"time"
	"unicode"

	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
)

func LoadMoved(appDir string) map[string]string { return provider.LoadMovedMap(appDir) }

func AddMoved(appDir string, moves map[string]string) error {
	if len(moves) == 0 {
		return nil
	}
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		return err
	}
	lock, err := osutil.AcquireFileLock(filepath.Join(appDir, ".移动记录.lock"))
	if err != nil {
		return err
	}
	defer lock.Unlock()

	all := LoadMoved(appDir)
	for k, v := range moves {
		all[k] = v
	}
	data, err := json.MarshalIndent(all, "", "  ")
	if err != nil {
		return err
	}
	return osutil.WriteFileAtomic(filepath.Join(appDir, "移动记录.json"), append(data, '\n'), 0o600)
}

func slashClean(p string) string {
	return strings.TrimSuffix(strings.ReplaceAll(filepath.ToSlash(filepath.Clean(p)), `\`, "/"), "/")
}

func insidePath(a, b string) bool {
	if a == "" || b == "" {
		return false
	}
	as, bs := strings.Split(slashClean(a), "/"), strings.Split(slashClean(b), "/")
	if len(as) < len(bs) {
		return false
	}
	for i := range bs {
		if !strings.EqualFold(as[i], bs[i]) {
			return false
		}
	}
	return true
}

func isRootOrDrive(p string) bool {
	s := slashClean(p)
	if s == "" || s == "/" {
		return true
	}
	return len(s) == 2 && ((s[0] >= 'a' && s[0] <= 'z') || (s[0] >= 'A' && s[0] <= 'Z')) && s[1] == ':'
}

func systemProtectedDirs(home string) []string {
	var out []string
	if home != "" {
		out = append(out, osutil.ResolvePath(filepath.Join(home, "Library")))
		if runtime.GOOS == "windows" {
			out = append(out, osutil.ResolvePath(filepath.Join(home, "AppData")))
		}
	}
	if runtime.GOOS == "windows" {
		for _, env := range []string{"SystemRoot", "ProgramData", "ProgramFiles", "ProgramFiles(x86)", "APPDATA", "LOCALAPPDATA"} {
			if v := strings.TrimSpace(os.Getenv(env)); v != "" {
				out = append(out, osutil.ResolvePath(v))
			}
		}
	}
	return out
}

// CheckBackupDir 校验备份目录设置：拒绝根/盘符根、~、~/Library、Windows 系统/AppData 目录及各供应商数据目录。
func CheckBackupDir(dir string, reg *provider.Registry) error {
	trimmed := strings.TrimSpace(dir)
	if trimmed == "" {
		return errors.New("备份文件夹路径不能为空")
	}
	home, _ := os.UserHomeDir()
	home = osutil.ResolvePath(home)
	target := osutil.ResolvePath(osutil.ExpandTilde(trimmed))
	if isRootOrDrive(target) || (home != "" && insidePath(home, target)) {
		return errors.New("不能将主目录或根目录设为备份文件夹")
	}
	protected := systemProtectedDirs(home)
	if reg != nil {
		for _, h := range []string{"", home} {
			for _, p := range reg.ProtectedPaths(h) {
				protected = append(protected, osutil.ResolvePath(p))
			}
		}
	}
	for _, k := range protected {
		if k != "" && insidePath(target, k) {
			return fmt.Errorf("不能将受保护的数据目录「%s」设为备份文件夹", k)
		}
	}
	return nil
}

// CheckRefusal 拦截受保护目录（主目录及其上级、系统资源库/Windows系统目录、各供应商数据目录、备份目录及其内外层）。
func CheckRefusal(from, to, home, backupRoot string, reg *provider.Registry) error {
	if home == "" {
		home, _ = os.UserHomeDir()
	}
	home, from, to = osutil.ResolvePath(home), osutil.ResolvePath(from), osutil.ResolvePath(to)
	keep := systemProtectedDirs(home)
	if backupRoot != "" {
		keep = append(keep, osutil.ResolvePath(backupRoot))
	}
	if reg != nil {
		for _, h := range []string{"", home} {
			for _, p := range reg.ProtectedPaths(h) {
				keep = append(keep, osutil.ResolvePath(p))
			}
		}
	}
	for _, p := range []string{from, to} {
		if isRootOrDrive(p) || (home != "" && insidePath(home, p)) {
			return errors.New("不能改名或移动主目录和它上面的文件夹")
		}
		for _, k := range keep {
			if k != "" && (insidePath(p, k) || insidePath(k, p)) {
				return fmt.Errorf("「%s」是受保护的数据目录，其内部和外层目录均不能在此改名或移动", k)
			}
		}
	}
	return nil
}

type MoveOptions struct {
	MoveFolder bool
	DryRun     bool
}

type PlannedGroup struct {
	From     string             `json:"from"`
	To       string             `json:"to"`
	Sessions []provider.Session `json:"sessions"`
}

type OpenSessionInfo struct {
	App       provider.Source `json:"app"`
	SessionID string          `json:"sessionId"`
	Title     string          `json:"title"`
	CWD       string          `json:"cwd"`
}

type DirMoveResult struct {
	Moved        int                        `json:"moved"`
	FolderMove   bool                       `json:"folderMove,omitempty"`
	Groups       []PlannedGroup             `json:"groups,omitempty"`
	OpenSessions []OpenSessionInfo          `json:"openSessions,omitempty"`
	MetaPlans    []provider.ProjectMetaPlan `json:"metaPlans,omitempty"`
	Conflicts    []string                   `json:"conflicts,omitempty"`
	Errors       []string                   `json:"errors"`
}

func MoveDirWithOpts(fromRaw, toRaw string, opts MoveOptions, myComputer, backupRoot string, reg *provider.Registry, sessions []provider.Session) (DirMoveResult, error) {
	res := DirMoveResult{Errors: []string{}}
	if fromRaw == "" || toRaw == "" {
		return res, errors.New("旧路径与新路径均不能为空")
	}
	fromExpanded, toExpanded := osutil.ExpandTilde(fromRaw), osutil.ExpandTilde(toRaw)
	from, to := osutil.ResolvePath(fromExpanded), osutil.ResolvePath(toExpanded)
	if from == to {
		return res, nil
	}
	if opts.MoveFolder {
		if fi, err := os.Lstat(fromExpanded); err == nil && fi.Mode()&os.ModeSymlink != 0 {
			return res, fmt.Errorf("%s 是指向 %s 的软链，改它会挪走真实文件夹，请直接写真实路径", fromExpanded, from)
		}
	}
	if err := CheckRefusal(from, to, "", backupRoot, reg); err != nil {
		return res, err
	}

	fromPrefix := osutil.NormalizedPrefix(from)
	allCands := make([]provider.Session, 0, len(sessions))
	seenKey := map[string]bool{}
	for _, s := range sessions {
		if s.Computer != myComputer {
			continue
		}
		key := string(s.App) + "|" + s.SessionID
		if !seenKey[key] {
			seenKey[key] = true
			allCands = append(allCands, s)
		}
	}
	// 合并尚未备份但本机原目录已存在的会话
	if reg != nil {
		for _, p := range reg.All() {
			if scanner, ok := p.(provider.OriginSessionScanner); ok {
				for _, osess := range scanner.ScanOriginByCWD(from, fromPrefix, myComputer) {
					key := string(osess.App) + "|" + osess.SessionID
					if !seenKey[key] {
						seenKey[key] = true
						allCands = append(allCands, osess)
					}
				}
			}
		}
	}

	groups := map[string]*PlannedGroup{}
	openSeen := map[string]bool{}
	for _, s := range allCands {
		if s.Computer != myComputer {
			continue
		}
		realCWD := osutil.ResolvePath(s.ProjectPath())
		var dest string
		if realCWD == from {
			dest = to
		} else if strings.HasPrefix(realCWD, fromPrefix) {
			dest = filepath.Join(to, strings.TrimPrefix(realCWD, fromPrefix))
		} else {
			continue
		}
		if reg != nil {
			if p, ok := reg.Get(s.App); ok {
				if checker, ok := p.(provider.SessionOpenChecker); ok && checker.IsSessionOpen(s.SessionID) {
					key := string(s.App) + "|" + s.SessionID
					if !openSeen[key] {
						openSeen[key] = true
						res.OpenSessions = append(res.OpenSessions, OpenSessionInfo{
							App:       s.App,
							SessionID: s.SessionID,
							Title:     s.DisplayTitle(),
							CWD:       realCWD,
						})
					}
				}
			}
		}
		g, ok := groups[dest]
		if !ok {
			g = &PlannedGroup{From: realCWD, To: dest}
			groups[dest] = g
		}
		g.Sessions = append(g.Sessions, s)
	}
	sort.Slice(res.OpenSessions, func(i, j int) bool {
		if res.OpenSessions[i].App != res.OpenSessions[j].App {
			return res.OpenSessions[i].App < res.OpenSessions[j].App
		}
		return res.OpenSessions[i].SessionID < res.OpenSessions[j].SessionID
	})

	if opts.MoveFolder {
		if _, err := os.Stat(to); err == nil {
			fiFrom, err1 := os.Stat(from)
			fiTo, err2 := os.Stat(to)
			if err1 != nil || err2 != nil || !os.SameFile(fiFrom, fiTo) {
				return res, fmt.Errorf("目标文件夹「%s」已存在", filepath.Base(to))
			}
		}
		res.FolderMove = true
	} else if !opts.DryRun {
		for dest := range groups {
			if st, err := os.Stat(dest); err != nil || !st.IsDir() {
				delete(groups, dest)
			}
		}
	}

	dests := make([]string, 0, len(groups))
	for d := range groups {
		dests = append(dests, d)
	}
	sort.Strings(dests)

	cwdPairs := map[string]string{from: to}
	for _, d := range dests {
		g := *groups[d]
		res.Groups = append(res.Groups, g)
		cwdPairs[g.From] = g.To
	}

	if reg != nil {
		pairFroms := make([]string, 0, len(cwdPairs))
		for f := range cwdPairs {
			pairFroms = append(pairFroms, f)
		}
		sort.Strings(pairFroms)
		for _, p := range reg.All() {
			if mover, ok := p.(provider.ProjectMetaMover); ok {
				for _, oldDir := range pairFroms {
					plans, _ := mover.PlanProjectMeta(oldDir, cwdPairs[oldDir])
					for _, pl := range plans {
						res.MetaPlans = append(res.MetaPlans, pl)
						res.Conflicts = append(res.Conflicts, pl.Conflicts...)
					}
				}
			}
		}
	}

	if opts.DryRun {
		for _, g := range res.Groups {
			res.Moved += len(g.Sessions)
		}
		return res, nil
	}

	if len(res.OpenSessions) > 0 {
		return res, formatOpenSessionsError(res.OpenSessions, reg)
	}

	if opts.MoveFolder {
		if len(res.Groups) == 0 {
			return res, errors.New("该文件夹下没有关联的 AI 会话，拒绝移动普通目录")
		}
		if err := os.Rename(from, to); err != nil {
			return res, fmt.Errorf("移动文件夹失败：%w", err)
		}
	}

	if reg != nil {
		for _, p := range reg.All() {
			if mover, ok := p.(provider.ProjectMetaMover); ok {
				for oldDir, newDir := range cwdPairs {
					if _, _, err := mover.MoveProjectMeta(oldDir, newDir); err != nil {
						res.Errors = append(res.Errors, err.Error())
					}
				}
			}
		}
	}

	for _, dest := range dests {
		byApp := map[provider.Source][]provider.Session{}
		for _, s := range groups[dest].Sessions {
			byApp[s.App] = append(byApp[s.App], s)
		}
		for app, list := range byApp {
			p, ok := reg.Get(app)
			if !ok {
				continue
			}
			appDir := ""
			if backupRoot != "" && myComputer != "" {
				appDir = filepath.Join(backupRoot, myComputer, string(app))
			}
			moves := map[string]string{}
			if p.Caps().CanMoveOrigin {
				done, err := p.MoveOriginSessions(list, dest, appDir)
				if err != nil {
					res.Errors = append(res.Errors, err.Error())
				}
				for _, s := range done {
					moves[s.SessionID] = dest
					res.Moved++
				}
			} else {
				for _, s := range list {
					moves[s.SessionID] = dest
					res.Moved++
				}
			}
			if len(moves) > 0 && appDir != "" {
				if err := AddMoved(appDir, moves); err != nil {
					res.Errors = append(res.Errors, err.Error())
				}
			}
		}
	}
	return res, nil
}

func formatOpenSessionsError(list []OpenSessionInfo, reg *provider.Registry) error {
	appName := func(app provider.Source) string {
		if reg != nil {
			if p, ok := reg.Get(app); ok && p.Display().Title != "" {
				return p.Display().Title
			}
		}
		return string(app)
	}
	shortID := func(id string) string {
		if len(id) > 8 {
			return id[:8]
		}
		return id
	}
	if len(list) == 1 {
		s := list[0]
		return fmt.Errorf("会话「%s」（%s %s）当前正在运行，无法热切换，请先关闭后再移动文件夹", s.Title, appName(s.App), shortID(s.SessionID))
	}
	var b strings.Builder
	fmt.Fprintf(&b, "以下 %d 个会话当前正在运行，无法热切换，请先关闭后再移动文件夹：", len(list))
	for _, s := range list {
		fmt.Fprintf(&b, "\n  - [%s] %s  %s", appName(s.App), shortID(s.SessionID), s.Title)
	}
	return errors.New(b.String())
}

// --- 文件夹丢失/改名模糊猜找 ---

type GuessCandidate struct {
	Path  string `json:"path"`
	Name  string `json:"name"`
	Score int    `json:"score"`
	Moved bool   `json:"moved"`
}

var (
	reLeadNum = regexp.MustCompile(`^[0-9]+[ .、_-]*`)
	skipWalk  = map[string]bool{"node_modules": true, "Library": true, ".git": true, "build": true, "dist": true}
)

func Guess(missingPath string, useSpotlight bool) []GuessCandidate {
	target := osutil.ExpandTilde(missingPath)
	name := filepath.Base(target)
	if name == "" || name == "." || name == "/" {
		return []GuessCandidate{}
	}
	isDir := func(p string) bool { st, err := os.Stat(p); return err == nil && st.IsDir() }
	nearScore := func(p string) int {
		a, b := strings.Split(osutil.NormalizeSep(p), "/"), strings.Split(osutil.NormalizeSep(target), "/")
		common := 0
		for i := 0; i < min(len(a), len(b)) && a[i] == b[i]; i++ {
			common++
		}
		return common
	}
	var candidates []GuessCandidate
	seen := map[string]bool{}

	top := filepath.Dir(target)
	for len(top) > 1 && !isDir(top) {
		parent := filepath.Dir(top)
		if parent == top {
			break
		}
		top = parent
	}
	var walk func(dir string, depth int)
	walk = func(dir string, depth int) {
		if depth <= 0 {
			return
		}
		entries, _ := os.ReadDir(dir)
		for _, e := range entries {
			if !e.IsDir() || strings.HasPrefix(e.Name(), ".") || skipWalk[e.Name()] {
				continue
			}
			full := filepath.Join(dir, e.Name())
			if e.Name() == name && full != target && !seen[full] {
				seen[full] = true
				candidates = append(candidates, GuessCandidate{Path: full, Name: e.Name(), Score: 100 + nearScore(full)*10, Moved: true})
			}
			walk(full, depth-1)
		}
	}
	home, _ := os.UserHomeDir()
	if !useSpotlight || (home != "" && strings.HasPrefix(top, home)) {
		walk(top, 3)
	}
	if len(candidates) == 0 && useSpotlight && runtime.GOOS == "darwin" && home != "" {
		for _, p := range spotlightFolders(name, home) {
			if p != target && isDir(p) && !seen[p] {
				seen[p] = true
				candidates = append(candidates, GuessCandidate{Path: p, Name: filepath.Base(p), Score: 90 + nearScore(p)*10, Moved: true})
			}
		}
	}
	if entries, err := os.ReadDir(filepath.Dir(target)); err == nil {
		wc, ww := cjkRunes(name), asciiWords(name)
		if fullScore := len(wc) + 2*len(ww); fullScore > 0 {
			for _, e := range entries {
				if !e.IsDir() || strings.HasPrefix(e.Name(), ".") {
					continue
				}
				full := filepath.Join(filepath.Dir(target), e.Name())
				if full == target || seen[full] {
					continue
				}
				score := intersectCount(cjkRunes(e.Name()), wc) + 2*intersectCount(asciiWords(e.Name()), ww)
				if score >= 2 && float64(score) >= 0.6*float64(fullScore) {
					seen[full] = true
					candidates = append(candidates, GuessCandidate{Path: full, Name: e.Name(), Score: score * 10, Moved: false})
				}
			}
		}
	}
	sort.Slice(candidates, func(i, j int) bool {
		if candidates[i].Score != candidates[j].Score {
			return candidates[i].Score > candidates[j].Score
		}
		return candidates[i].Path < candidates[j].Path
	})
	if candidates == nil {
		return []GuessCandidate{}
	}
	return candidates
}

func coreName(s string) string { return strings.ToLower(reLeadNum.ReplaceAllString(s, "")) }

func cjkRunes(s string) map[rune]bool {
	out := map[rune]bool{}
	for _, r := range coreName(s) {
		if r >= 0x3400 && r <= 0x9FFF {
			out[r] = true
		}
	}
	return out
}

func asciiWords(s string) map[string]bool {
	out := map[string]bool{}
	for _, w := range strings.FieldsFunc(coreName(s), func(r rune) bool { return !(r < 128 && (unicode.IsLetter(r) || unicode.IsDigit(r))) }) {
		if len(w) >= 3 {
			out[w] = true
		}
	}
	return out
}

func intersectCount[K comparable](a, b map[K]bool) (n int) {
	for k := range a {
		if b[k] {
			n++
		}
	}
	return n
}

func spotlightFolders(name, home string) []string {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	q := strings.ReplaceAll(strings.ReplaceAll(name, `\`, `\\`), `"`, `\"`)
	out, err := exec.CommandContext(ctx, "/usr/bin/mdfind", "-onlyin", home, fmt.Sprintf(`kMDItemFSName == "%s" && kMDItemContentType == "public.folder"`, q)).Output()
	if err != nil {
		return nil
	}
	var res []string
	trashPfx, libPfx := filepath.Join(home, ".Trash"), filepath.Join(home, "Library")+"/"
	for _, line := range strings.Split(string(out), "\n") {
		if p := strings.TrimSpace(line); p != "" && !strings.HasPrefix(p, trashPfx) && !strings.HasPrefix(p, libPfx) {
			res = append(res, p)
		}
	}
	return res
}
