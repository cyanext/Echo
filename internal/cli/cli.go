// Package cli 实现完整 ech 命令行工具（严禁导入 internal/server）。
package cli

import (
	"encoding/json"
	"errors"
	"fmt"
	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

const PageChars = 8000

var bjZone = time.FixedZone("CST", 8*3600)

type App struct {
	Version, SupportDir, ConfigPath, SharedIndexPath, SkillContent string
	Registry                                                       *provider.Registry
	ServeFn                                                        func(args []string) error
	Stdout, Stderr                                                 io.Writer
	Now                                                            time.Time
}

type parsedArgs struct {
	cmd   string
	pos   []string
	opt   map[string]string
	flags map[string]bool
}

var boolFlags = map[string]bool{
	"help": true, "json": true, "tools": true, "overwrite": true,
	"sessions-only": true, "dry-run": true, "detail": true, "force": true,
}

func parseArgs(argv []string) parsedArgs {
	a := parsedArgs{opt: map[string]string{}, flags: map[string]bool{}}
	for i := 0; i < len(argv); i++ {
		x := argv[i]
		if a.cmd == "serve" {
			a.pos = append(a.pos, x)
			continue
		}
		if strings.HasPrefix(x, "--") {
			k := x[2:]
			if eq := strings.IndexByte(k, '='); eq >= 0 {
				a.opt[k[:eq]] = k[eq+1:]
			} else if boolFlags[k] {
				a.flags[k] = true
			} else if i+1 < len(argv) {
				a.opt[k] = argv[i+1]
				i++
			}
		} else if x == "-h" {
			a.flags["help"] = true
		} else if x == "-v" && a.cmd == "" {
			a.cmd = "version"
		} else if a.cmd == "" {
			a.cmd = x
		} else {
			a.pos = append(a.pos, x)
		}
	}
	return a
}

func (a parsedArgs) page() int {
	if n, err := strconv.Atoi(a.opt["page"]); err == nil && n >= 1 {
		return n
	}
	return 1
}
func (a parsedArgs) firstOpt(keys ...string) string {
	for _, k := range keys {
		if v := strings.TrimSpace(a.opt[k]); v != "" {
			return v
		}
	}
	return ""
}

func (app *App) now() time.Time {
	if !app.Now.IsZero() {
		return app.Now
	}
	return time.Now()
}

func (app *App) Run(argv []string) int {
	if app.Stdout == nil {
		app.Stdout = os.Stdout
	}
	if app.Stderr == nil {
		app.Stderr = os.Stderr
	}
	if app.SupportDir == "" {
		app.SupportDir = config.DefaultSupportDir()
	}
	if app.ConfigPath == "" {
		app.ConfigPath = config.Path(app.SupportDir)
	}
	if app.Version == "" {
		app.Version = "dev"
	}

	a := parseArgs(argv)
	if a.flags["help"] || a.cmd == "" || a.cmd == "help" {
		fmt.Fprintln(app.Stdout, helpText())
		return 0
	}

	var out string
	var err error
	switch a.cmd {
	case "version":
		out = "ech " + app.Version
	case "serve":
		if app.ServeFn == nil {
			err = errors.New("当前构建未装配 serve 服务入口")
		} else {
			err = app.ServeFn(a.pos)
		}
	case "search":
		out, err = app.cmdSearch(a)
	case "list":
		out, err = app.cmdList(a)
	case "segments":
		out, err = app.cmdSegments(a)
	case "read":
		out, err = app.cmdRead(a)
	case "context":
		out, err = app.cmdContext(a)
	case "backup":
		out, err = app.cmdBackup(a)
	case "index":
		out, err = app.cmdIndex(a)
	case "mv":
		out, err = app.cmdMv(a)
	case "resume":
		out, err = app.cmdResume(a)
	case "install-skill":
		out, err = app.cmdInstallSkill()
	case "schema":
		out, err = app.cmdSchema(a)
	default:
		err = fmt.Errorf("未知命令「%s」，运行 ech help 查看用法", a.cmd)
	}
	if err != nil {
		fmt.Fprintln(app.Stderr, err.Error())
		return 1
	}
	if out != "" {
		fmt.Fprintln(app.Stdout, out)
	}
	return 0
}

func (app *App) loadConfig() config.Config {
	cfg, _, err := config.Load(app.ConfigPath)
	if err != nil {
		return config.Default()
	}
	return cfg
}

func (app *App) indexDBPath() string { return filepath.Join(app.SupportDir, "索引.sqlite") }

func (app *App) loadSessions(cfg config.Config) []provider.Session {
	db, _ := index.Open(app.indexDBPath(), false)
	var mc provider.MetaCache
	if db != nil {
		mc = index.NewMetaCache(db)
	}
	list := app.Registry.ScanAllBackupsCached(cfg.BackupDir, mc)
	if db != nil {
		_ = db.Close()
	}
	return list
}

func (app *App) cmdInstallSkill() (string, error) {
	content := strings.TrimSpace(app.SkillContent)
	if content == "" {
		return "", errors.New("当前构建未嵌入 ech SKILL.md，拒绝写入不完整技能文件")
	}
	content += "\n"
	var installed []string
	for _, p := range app.Registry.All() {
		dir := p.SkillDir()
		if dir == "" {
			continue
		}
		if err := os.MkdirAll(dir, 0o755); err != nil {
			continue
		}
		dst := filepath.Join(dir, "SKILL.md")
		if err := osutil.WriteFileAtomic(dst, []byte(content), 0o644); err == nil {
			installed = append(installed, dst)
		}
	}
	if len(installed) == 0 {
		return "未检测到可安装技能的本地 AI 工具目录", nil
	}
	return "已安装 ech 技能到：\n" + strings.Join(installed, "\n"), nil
}

func (app *App) cmdSchema(a parsedArgs) (string, error) {
	schemas := map[string]map[string]any{
		"search":   {"usage": "ech search <关键词>", "options": []string{"--agent", "--computer", "--since", "--until", "--project", "--session", "--limit", "--page", "--json"}},
		"list":     {"usage": "ech list", "options": []string{"--agent", "--computer", "--since", "--until", "--project", "--detail", "--page", "--json"}},
		"segments": {"usage": "ech segments <会话>", "options": []string{"--json"}},
		"read":     {"usage": "ech read <会话>[#段号|#L起始-结束]", "options": []string{"--from", "--to", "--tools", "--page", "--json"}},
		"context":  {"usage": "ech context <会话> [<轮次>]", "options": []string{"--page", "--json"}},
		"mv":       {"usage": "ech mv <旧路径> <新路径>", "options": []string{"--dry-run", "--sessions-only", "--json"}},
		"resume":   {"usage": "ech resume <会话>", "options": []string{"--dir", "--overwrite", "--json"}},
		"backup":   {"usage": "ech backup", "options": []string{"--json"}},
		"index":    {"usage": "ech index", "options": []string{"--json"}},
	}
	if len(a.pos) > 0 {
		target := a.pos[0]
		item, ok := schemas[target]
		if !ok {
			return "", fmt.Errorf("未知子命令：%s", target)
		}
		b, _ := json.MarshalIndent(item, "", "  ")
		return string(b), nil
	}
	b, _ := json.MarshalIndent(schemas, "", "  ")
	return string(b), nil
}

func shortSID(reg *provider.Registry, src provider.Source, sid string) string {
	n := 8
	if reg != nil {
		if p, ok := reg.Get(src); ok && p.Caps().ShortIDLength > 0 {
			n = p.Caps().ShortIDLength
		}
	}
	if len(sid) > n {
		return sid[:n]
	}
	return sid
}

func shortHash(h string) string {
	if len(h) > 7 {
		return h[:7]
	}
	return h
}

func bjDayStr(ts string) string {
	if t, ok := provider.ParseTime(ts); ok {
		return t.In(bjZone).Format("2006-01-02")
	}
	return ""
}

func toBJISO(ts string) string {
	if t, ok := provider.ParseTime(ts); ok {
		return t.In(bjZone).Format(time.RFC3339)
	}
	return ts
}

func shortTime(ts string) string {
	if t, ok := provider.ParseTime(ts); ok {
		return t.In(bjZone).Format("01-02 15:04")
	}
	if sec, err := strconv.ParseFloat(strings.TrimSpace(ts), 64); err == nil && sec > 1e9 {
		return time.Unix(int64(sec), 0).In(bjZone).Format("01-02 15:04")
	}
	return ts
}

func formatCompactTokens(n int64) string {
	if n >= 99_950_000 {
		return strings.TrimSuffix(fmt.Sprintf("%.1f", float64(n)/1e8), ".0") + "亿"
	}
	if n >= 1_000_000 {
		return fmt.Sprintf("%.1fM", float64(n)/1_000_000)
	}
	if n >= 1_000 {
		return fmt.Sprintf("%.1fK", float64(n)/1_000)
	}
	return strconv.FormatInt(n, 10)
}

type commitItem struct {
	Hash    string `json:"hash"`
	Time    string `json:"time"`
	Subject string `json:"subject"`
	Repo    string `json:"repo"`
	Added   int    `json:"added"`
	Removed int    `json:"removed"`
}

func uniqueRepos(list []commitItem) []string {
	seen := map[string]bool{}
	var out []string
	for _, c := range list {
		if c.Repo != "" && !seen[c.Repo] {
			seen[c.Repo] = true
			out = append(out, c.Repo)
		}
	}
	sort.Strings(out)
	return out
}

func paginate(text string, page int) string {
	lines := strings.Split(text, "\n")
	var pages []string
	var cur strings.Builder
	for _, l := range lines {
		if cur.Len()+len(l)+1 > PageChars && cur.Len() > 0 {
			pages = append(pages, cur.String())
			cur.Reset()
		}
		if cur.Len() > 0 {
			cur.WriteByte('\n')
		}
		cur.WriteString(l)
	}
	pages = append(pages, cur.String())
	if page > len(pages) {
		page = len(pages)
	}
	out := pages[page-1]
	if page < len(pages) {
		out += fmt.Sprintf("\n\n（第 %d/%d 页，加 --page %d 查看下一页）", page, len(pages), page+1)
	}
	return out
}

func helpText() string {
	return `ech：查回响备份里的会话，以及备份与管理

  ech search <关键词> [--agent ...] [--computer ...] [--since ...] [--until ...] [--project ...] [--session ...]
  ech list [--agent ...] [--computer ...] [--project ...] [--since ...] [--until ...] [--detail]
  ech segments <会话>
  ech read <会话>[#段号|#L起-止] [--tools]
  ech context <会话> [<轮次>]
  ech backup
  ech index
  ech mv <旧路径> <新路径> [--dry-run] [--sessions-only]
  ech resume <会话> [--dir 目标目录] [--overwrite]
  ech install-skill
  ech schema [<命令>]
  ech serve [--addr 127.0.0.1:0] [--web 目录]
  ech version

附加选项：--json 输出 JSON，--page N 分页查看。`
}
