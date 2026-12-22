// Package antigravity 实现 Antigravity（CLI 与桌面版）会话扫描、解析、数据库压缩与恢复。
package antigravity

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/sqlite"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	bigThreshold      = 4096
	defaultBusyMaxTry = 8
	defaultBusyLimit  = 10 * time.Second
)

type Provider struct {
	HomeDir      string
	Origins      []string
	DBBackupsDir string
	OpenCheck    func(string) bool

	openMu       sync.Mutex
	openCacheAt  time.Time
	openCacheIDs map[string]bool
}

func New() *Provider { return &Provider{} }

func (p *Provider) home() string { return provider.ResolveHome(p.HomeDir) }
func (p *Provider) allOrigins() []string {
	if len(p.Origins) > 0 {
		return p.Origins
	}
	return []string{filepath.Join(p.home(), ".gemini", "antigravity-cli"), filepath.Join(p.home(), ".gemini", "antigravity")}
}

func (p *Provider) Source() provider.Source { return "antigravity" }
func (p *Provider) Display() provider.Display {
	return provider.Display{Title: "Antigravity", Icon: "app-antigravity.svg"}
}
func (p *Provider) Caps() provider.Caps {
	return provider.Caps{
		CanSyncLocal: true, CanMoveOrigin: true, HasExternalIndex: true, SupportsSharedIndex: true,
		ShortIDLength: 8, EnvSessionIDKey: "ANTIGRAVITY_CONVERSATION_ID",
	}
}
func (p *Provider) backupsDir() string {
	if p.DBBackupsDir != "" {
		return p.DBBackupsDir
	}
	return filepath.Join(config.DefaultSupportDir(), "Antigravity 数据库备份")
}
func (p *Provider) OriginDir() string { return p.allOrigins()[0] }
func (p *Provider) ProtectedPaths(home string) []string {
	return []string{filepath.Join(provider.ResolveHome(home, p.HomeDir), ".gemini")}
}
func (p *Provider) SessionsFolder() string { return "sessions" }
func (p *Provider) ResumeCommand() string  { return "agy -r" }
func (p *Provider) IsInstalled() bool {
	for _, r := range p.allOrigins() {
		if _, err := os.Stat(filepath.Join(r, "brain")); err == nil {
			return true
		}
	}
	return false
}
func (p *Provider) SkillDir() string {
	gemini := filepath.Join(p.home(), ".gemini")
	if _, err := os.Stat(gemini); err != nil {
		return ""
	}
	return filepath.Join(gemini, "config", "skills", "ech")
}
func (p *Provider) Rename(_ provider.Session, _ string) error {
	return errors.New("Antigravity 暂不支持在回响中直接改名")
}
func (p *Provider) AfterDeleteOrigin(_ []string) error { return nil }
func (p *Provider) AutoDeleteCandidates(string, int, time.Time) []provider.AutoDeleteCandidate {
	return nil
}

// --- 发现与元数据 ---

func dbStamp(dbPath string) (provider.FileStamp, bool) {
	st, ok := provider.FileStampOf(dbPath)
	if !ok {
		return provider.FileStamp{}, false
	}
	if wal, ok := provider.FileStampOf(dbPath + "-wal"); ok {
		st.Size += wal.Size
		if wal.Mtime > st.Mtime {
			st.Mtime = wal.Mtime
		}
	}
	return st, true
}

func (p *Provider) BackupItems(root string, policy provider.BackupPolicyLite) ([]provider.BackupItem, error) {
	roots := p.allOrigins()
	if root != "" {
		roots = []string{root}
	}
	var out []provider.BackupItem
	seen := map[string]bool{}
	for _, r := range roots {
		brain := filepath.Join(r, "brain")
		dirs, err := os.ReadDir(brain)
		if err != nil {
			continue
		}
		sort.Slice(dirs, func(i, j int) bool { return dirs[i].Name() < dirs[j].Name() })
		for _, d := range dirs {
			if !d.IsDir() || strings.HasPrefix(d.Name(), ".") {
				continue
			}
			uuid := d.Name()
			if !provider.ValidSessionID(uuid) || seen[uuid] {
				continue
			}
			logFile := filepath.Join(brain, uuid, ".system_generated", "logs", "transcript_full.jsonl")
			st, ok := provider.FileStampOf(logFile)
			if !ok {
				continue
			}
			seen[uuid] = true
			out = append(out, provider.BackupItem{
				Rel: "brain/" + uuid + "/.system_generated/logs/transcript_full.jsonl", Path: logFile,
				Out: "sessions/" + uuid + ".jsonl", Stamp: st, Action: provider.ActionSlim,
			})
			dbFile := filepath.Join(r, "conversations", uuid+".db")
			if dst, ok := dbStamp(dbFile); ok {
				out = append(out, provider.BackupItem{
					Rel: "conversations/" + uuid + ".db", Path: dbFile,
					Out: "conversations/" + uuid + ".db.zst", Stamp: dst, Action: provider.ActionAgyDB,
				})
			}
			if policy.KeepMedia != 0 {
				seenMedia := map[string]bool{}
				for _, m := range []struct{ sub, prefix string }{{filepath.Join(".system_generated", "logs", "media"), ""}, {".user_uploaded", "uploaded-"}} {
					mDir := filepath.Join(brain, uuid, m.sub)
					files, _ := os.ReadDir(mDir)
					for _, f := range files {
						if f.IsDir() || strings.HasPrefix(f.Name(), ".") {
							continue
						}
						full := filepath.Join(mDir, f.Name())
						if mst, ok := provider.FileStampOf(full); ok {
							outName := f.Name()
							if seenMedia[outName] {
								outName = m.prefix + outName
							}
							seenMedia[outName] = true
							out = append(out, provider.BackupItem{
								Rel: "brain/" + uuid + "/" + osutil.NormalizeSep(m.sub) + "/" + f.Name(), Path: full,
								Out: "sessions/" + uuid + "/media/" + outName, Stamp: mst, Action: provider.ActionCopy,
							})
						}
					}
				}
			}
		}
	}
	return out, nil
}

func (p *Provider) IsSessionItem(item provider.BackupItem) bool {
	parts := strings.Split(osutil.NormalizeSep(item.Out), "/")
	return len(parts) == 2 && parts[0] == "sessions" && strings.HasSuffix(parts[1], ".jsonl")
}

func (p *Provider) ScanBackupFiles(root string) []provider.BackupFile {
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	byName := map[string]provider.BackupFile{}
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		if realName, ok := osutil.UnwrapICloudPlaceholder(e.Name()); ok && strings.HasSuffix(realName, ".jsonl") {
			if _, exists := byName[realName]; !exists {
				byName[realName] = provider.BackupFile{Path: filepath.Join(root, realName), Placeholder: true}
			}
			continue
		}
		if !strings.HasPrefix(e.Name(), ".") && strings.HasSuffix(e.Name(), ".jsonl") {
			full := filepath.Join(root, e.Name())
			if st, ok := provider.FileStampOf(full); ok {
				byName[e.Name()] = provider.BackupFile{Path: full, Stamp: st}
			}
		}
	}
	out := make([]provider.BackupFile, 0, len(byName))
	for _, v := range byName {
		out = append(out, v)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Path < out[j].Path })
	return out
}

func (p *Provider) SessionIDFromPath(path string) string {
	name := strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))
	if name == "transcript_full" || name == "transcript" {
		return filepath.Base(filepath.Dir(filepath.Dir(filepath.Dir(path))))
	}
	return name
}

func (p *Provider) OriginalPath(s provider.Session) string { return p.ExistingDB(s.SessionID) }
func (p *Provider) FindOriginSession(id string) string     { return p.ExistingDB(id) }
func (p *Provider) HasLocalResumeFile(s provider.Session) bool {
	return p.ExistingDB(s.SessionID) != ""
}

func (p *Provider) ExistingDB(id string) string {
	if !provider.ValidSessionID(id) {
		return ""
	}
	for _, r := range p.allOrigins() {
		u := filepath.Join(r, "conversations", id+".db")
		if _, err := os.Stat(u); err == nil {
			return u
		}
	}
	return ""
}

func ParseWorkspaceURIs(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	first := s
	if strings.HasPrefix(s, "[") {
		var arr []string
		if json.Unmarshal([]byte(s), &arr) == nil {
			for _, u := range arr {
				if strings.TrimSpace(u) != "" {
					first = strings.TrimSpace(u)
					break
				}
			}
		}
	}
	if strings.HasPrefix(first, "file://") {
		without := strings.TrimPrefix(first, "file://")
		if dec, err := url.PathUnescape(without); err == nil {
			first = dec
		} else {
			first = without
		}
		if len(first) >= 3 && first[0] == '/' && ((first[1] >= 'A' && first[1] <= 'Z') || (first[1] >= 'a' && first[1] <= 'z')) && first[2] == ':' {
			first = first[1:]
			if runtime.GOOS == "windows" {
				first = filepath.FromSlash(first)
			}
		}
	}
	for len(first) > 1 && strings.HasSuffix(first, "/") {
		first = strings.TrimSuffix(first, "/")
	}
	return first
}

func UnescapePbtxtString(raw string) string {
	b, out := []byte(raw), make([]byte, 0, len(raw))
	hexDigit := func(c byte) int {
		switch {
		case c >= '0' && c <= '9':
			return int(c - '0')
		case c >= 'A' && c <= 'F':
			return int(c-'A') + 10
		case c >= 'a' && c <= 'f':
			return int(c-'a') + 10
		default:
			return -1
		}
	}
	for i := 0; i < len(b); {
		if b[i] == '\\' && i+1 < len(b) {
			next := b[i+1]
			switch next {
			case 'n':
				out, i = append(out, '\n'), i+2
			case 'r':
				out, i = append(out, '\r'), i+2
			case 't':
				out, i = append(out, '\t'), i+2
			case '"', '\'', '\\':
				out, i = append(out, next), i+2
			case '0', '1', '2', '3', '4', '5', '6', '7':
				val, cnt, j := 0, 0, i+1
				for j < len(b) && cnt < 3 && b[j] >= '0' && b[j] <= '7' {
					val, j, cnt = val*8+int(b[j]-'0'), j+1, cnt+1
				}
				out, i = append(out, byte(val&0xFF)), j
			case 'x':
				val, cnt, j := 0, 0, i+2
				for j < len(b) && cnt < 2 {
					d := hexDigit(b[j])
					if d < 0 {
						break
					}
					val, j, cnt = val*16+d, j+1, cnt+1
				}
				if cnt > 0 {
					out, i = append(out, byte(val&0xFF)), j
				} else {
					out, i = append(out, b[i]), i+1
				}
			default:
				out, i = append(out, next), i+2
			}
		} else {
			out, i = append(out, b[i]), i+1
		}
	}
	return string(out)
}

func ParsePbtxt(text string) (title string, archived bool) {
	for _, rawLine := range strings.Split(text, "\n") {
		line := strings.TrimSpace(rawLine)
		if strings.HasPrefix(line, "title") {
			if idx := strings.IndexByte(line, ':'); idx >= 0 {
				rest := strings.TrimSpace(line[idx+1:])
				if len(rest) >= 2 && rest[0] == '"' && rest[len(rest)-1] == '"' {
					if dec := strings.TrimSpace(UnescapePbtxtString(rest[1 : len(rest)-1])); dec != "" {
						title = dec
					}
				}
			}
		} else if strings.HasPrefix(line, "archived") {
			if idx := strings.IndexByte(line, ':'); idx >= 0 {
				if rest := strings.ToLower(strings.TrimSpace(line[idx+1:])); rest == "true" || rest == "1" {
					archived = true
				}
			}
		}
	}
	return title, archived
}

type IndexEntry struct {
	ID       string `json:"id"`
	Title    string `json:"title"`
	CWD      string `json:"cwd"`
	ParentID string `json:"parent_id"`
	Archived bool   `json:"archived"`
	Source   string `json:"source"`
}

func (p *Provider) collectMetadata(roots []string) map[string]*IndexEntry {
	out, hasAnnTitle, cliPresent := map[string]*IndexEntry{}, map[string]bool{}, map[string]bool{}
	ensure := func(id, tag string) *IndexEntry {
		if e, ok := out[id]; ok {
			return e
		}
		e := &IndexEntry{ID: id, Source: tag}
		out[id] = e
		return e
	}
	for ri := len(roots) - 1; ri >= 0; ri-- {
		root := roots[ri]
		tag := map[bool]string{true: "cli", false: "desktop"}[ri == 0 || strings.Contains(filepath.Base(root), "cli")]
		brain := filepath.Join(root, "brain")
		if dirs, err := os.ReadDir(brain); err == nil {
			for _, d := range dirs {
				if !d.IsDir() || strings.HasPrefix(d.Name(), ".") {
					continue
				}
				uuid := d.Name()
				if _, err := os.Stat(filepath.Join(brain, uuid, ".system_generated", "logs", "transcript_full.jsonl")); err == nil {
					e := ensure(uuid, tag)
					if tag == "cli" {
						cliPresent[uuid], e.Source = true, "cli"
					}
				}
				if subs, err := os.ReadDir(filepath.Join(brain, uuid, ".system_generated", "subagents")); err == nil {
					for _, sf := range subs {
						if !sf.IsDir() && strings.HasSuffix(sf.Name(), ".json") {
							if subID := strings.TrimSuffix(sf.Name(), ".json"); subID != "" {
								if e := ensure(subID, tag); e.ParentID == "" {
									e.ParentID = uuid
								}
							}
						}
					}
				}
			}
		}
		if db, err := sqlite.Open(filepath.Join(root, "conversation_summaries.db"), sqlite.OpenOptions{ReadOnly: true}); err == nil {
			cols := sqlite.TableColumns(db, "conversation_summaries")
			if cols["conversation_id"] {
				colOr := func(c, dflt string) string {
					if cols[c] {
						return "COALESCE(" + c + "," + dflt + ")"
					}
					return dflt
				}
				q := fmt.Sprintf("SELECT conversation_id, %s, %s, %s, %s, %s FROM conversation_summaries",
					colOr("title", "''"), colOr("workspace_uris", "''"), colOr("parent_conversation_id", "''"), colOr("nesting_depth", "0"), colOr("source", "''"))
				if rows, err := db.Query(q); err == nil {
					for rows.Next() {
						var id, title, ws, parent, src string
						var depth int
						if rows.Scan(&id, &title, &ws, &parent, &depth, &src) != nil || strings.TrimSpace(id) == "" {
							continue
						}
						id = strings.TrimSpace(id)
						t := tag
						if strings.Contains(strings.ToUpper(src), "CLI") {
							t = "cli"
						}
						e := ensure(id, t)
						if strings.TrimSpace(title) != "" && !hasAnnTitle[id] {
							e.Title = strings.TrimSpace(title)
						}
						if cwd := ParseWorkspaceURIs(ws); cwd != "" {
							e.CWD = cwd
						}
						if strings.TrimSpace(parent) != "" {
							e.ParentID = strings.TrimSpace(parent)
						} else if depth > 0 && e.ParentID == "" {
							e.ParentID = "subagent"
						}
						if cliPresent[id] || t == "cli" {
							e.Source = "cli"
						}
					}
					rows.Close()
				}
			}
			db.Close()
		}
		_ = jsonl.EachLine(filepath.Join(root, "history.jsonl"), 0, func(line []byte) error {
			var d map[string]any
			if json.Unmarshal(jsonl.TrimLine(line), &d) == nil && d != nil {
				id := strings.TrimSpace(provider.StrVal(d["conversationId"]))
				if id == "" {
					id = strings.TrimSpace(provider.StrVal(d["conversation_id"]))
				}
				ws := strings.TrimRight(strings.TrimSpace(provider.StrVal(d["workspace"])), "/")
				if id != "" && ws != "" {
					if e := ensure(id, tag); e.CWD == "" {
						e.CWD = ws
					}
				}
			}
			return nil
		})
		if files, err := os.ReadDir(filepath.Join(root, "annotations")); err == nil {
			for _, f := range files {
				if !f.IsDir() && strings.HasSuffix(f.Name(), ".pbtxt") {
					id := strings.TrimSuffix(f.Name(), ".pbtxt")
					if raw, err := os.ReadFile(filepath.Join(root, "annotations", f.Name())); err == nil {
						title, arch := ParsePbtxt(string(raw))
						e := ensure(id, tag)
						if title != "" {
							e.Title, hasAnnTitle[id] = title, true
						}
						if arch {
							e.Archived = true
						}
					}
				}
			}
		}
	}
	return out
}

func (p *Provider) ExportExternalIndex(root, appDir string) error {
	roots := p.allOrigins()
	if root != "" {
		roots = []string{root}
	}
	meta := p.collectMetadata(roots)
	if len(meta) == 0 {
		return nil
	}
	ids := make([]string, 0, len(meta))
	for id := range meta {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	var buf bytes.Buffer
	for _, id := range ids {
		if b, err := json.Marshal(meta[id]); err == nil {
			buf.Write(b)
			buf.WriteByte('\n')
		}
	}
	dst := filepath.Join(appDir, "session_index.jsonl")
	if old, err := os.ReadFile(dst); err == nil && bytes.Equal(old, buf.Bytes()) {
		return nil
	}
	return osutil.WriteFileAtomic(dst, buf.Bytes(), 0o600)
}

func (p *Provider) LoadExternalMeta(appDir string) map[string]provider.ExternalMeta {
	out := map[string]provider.ExternalMeta{}
	_ = jsonl.EachLine(filepath.Join(appDir, "session_index.jsonl"), 0, func(line []byte) error {
		var e IndexEntry
		if json.Unmarshal(jsonl.TrimLine(line), &e) == nil && e.ID != "" {
			out[e.ID] = provider.ExternalMeta{Title: strings.TrimSpace(e.Title), CWD: strings.TrimSpace(e.CWD), Sub: strings.TrimSpace(e.ParentID) != ""}
		}
		return nil
	})
	return out
}

func lookupSessionIndex(path, sid string) (provider.ExternalMeta, bool) {
	d := filepath.Dir(path)
	for i := 0; i < 3; i++ {
		if _, err := os.Stat(filepath.Join(d, "session_index.jsonl")); err == nil {
			m := (&Provider{}).LoadExternalMeta(d)
			em, ok := m[sid]
			return em, ok
		}
		parent := filepath.Dir(d)
		if parent == d {
			break
		}
		d = parent
	}
	return provider.ExternalMeta{}, false
}
