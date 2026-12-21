// Package claude 实现 Claude Code 唯一解析源适配器（扫描、解析、瘦身、改名、恢复、移动与记忆迁移）。
package claude

import (
	"bytes"
	"encoding/json"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"unicode/utf16"
)

type Provider struct {
	HomeDir     string
	Origin      string
	SessionsDir string
	OpenCheck   func(sessionID string) bool
}

func New() *Provider { return &Provider{} }

func (p *Provider) home() string { return provider.ResolveHome(p.HomeDir) }

func (p *Provider) Source() provider.Source { return "claude" }
func (p *Provider) Display() provider.Display {
	return provider.Display{Title: "Claude Code", Icon: "app-claude.svg"}
}
func (p *Provider) Caps() provider.Caps {
	return provider.Caps{
		CanRename: true, CanSyncLocal: true, CanMoveOrigin: true, CanDeleteOrigin: true,
		CanAutoCleanOrigin: true, SupportsSharedIndex: true, IsFallbackDetector: true,
		SharedMetaRoot: true, ShortIDLength: 8, EnvSessionIDKey: "CLAUDE_CODE_SESSION_ID",
	}
}

func (p *Provider) OriginDir() string {
	if p.Origin != "" {
		return p.Origin
	}
	return filepath.Join(p.home(), ".claude", "projects")
}
func (p *Provider) sessionsDir() string {
	if p.SessionsDir != "" {
		return p.SessionsDir
	}
	return filepath.Join(filepath.Dir(p.OriginDir()), "sessions")
}
func (p *Provider) ProtectedPaths(home string) []string {
	return []string{filepath.Join(provider.ResolveHome(home, p.HomeDir), ".claude")}
}
func (p *Provider) SessionsFolder() string                                     { return "projects" }
func (p *Provider) ResumeCommand() string                                      { return "claude --resume" }
func (p *Provider) IsInstalled() bool                                          { _, err := os.Stat(p.OriginDir()); return err == nil }
func (p *Provider) SkillDir() string                                           { return filepath.Join(p.home(), ".claude", "skills", "ech") }
func (p *Provider) LoadExternalMeta(_ string) map[string]provider.ExternalMeta { return nil }
func (p *Provider) ExportExternalIndex(_, _ string) error                      { return nil }
func (p *Provider) IsOwnFile(_ string) (bool, error)                           { return true, nil }
func (p *Provider) AfterDeleteOrigin(_ []string) error                         { return nil }

// ProjectDirName 按 Claude Code UTF-16 码元规则将路径编码为项目目录名。
func ProjectDirName(path string) string {
	u16 := utf16.Encode([]rune(path))
	out := make([]byte, len(u16))
	for i, c := range u16 {
		if (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') {
			out[i] = byte(c)
		} else {
			out[i] = '-'
		}
	}
	return string(out)
}

var mediaExts = map[string]bool{".jpg": true, ".jpeg": true, ".png": true, ".gif": true, ".webp": true, ".heic": true, ".pdf": true}

func IsMediaFile(name string) bool { return mediaExts[strings.ToLower(filepath.Ext(name))] }
func IsToolText(rel string) bool {
	name := osutil.PathBase(rel)
	return strings.Contains("/"+osutil.NormalizeSep(rel), "/tool-results/") && !IsMediaFile(name) && strings.ToLower(filepath.Ext(name)) != ".jsonl"
}

func ActionForRel(rel string, policy provider.BackupPolicyLite) provider.BackupAction {
	name := osutil.PathBase(rel)
	if strings.HasPrefix(name, ".") {
		return provider.ActionSkip
	}
	if strings.EqualFold(filepath.Ext(name), ".jsonl") {
		return provider.ActionSlim
	}
	if IsMediaFile(name) {
		if policy.KeepMedia == 0 {
			return provider.ActionSkip
		}
		return provider.ActionCopy
	}
	if IsToolText(rel) && policy.KeepToolResult == 0 {
		return provider.ActionSkip
	}
	return provider.ActionCopy
}

func (p *Provider) BackupItems(root string, policy provider.BackupPolicyLite) ([]provider.BackupItem, error) {
	if root == "" {
		root = p.OriginDir()
	}
	if _, err := os.Stat(root); err != nil {
		return nil, err
	}
	var out []provider.BackupItem
	err := filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			if path != root && strings.HasPrefix(d.Name(), ".") {
				return filepath.SkipDir
			}
			return nil
		}
		if !d.Type().IsRegular() {
			return nil
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return nil
		}
		relSlash := osutil.NormalizeSep(rel)
		if act := ActionForRel(relSlash, policy); act != provider.ActionSkip {
			if st, ok := provider.FileStampOf(path); ok {
				out = append(out, provider.BackupItem{Rel: relSlash, Path: path, Out: "projects/" + relSlash, Stamp: st, Action: act})
			}
		}
		return nil
	})
	return out, err
}

func (p *Provider) IsSessionItem(item provider.BackupItem) bool {
	return len(strings.Split(osutil.NormalizeSep(item.Rel), "/")) == 2 && strings.HasSuffix(item.Rel, ".jsonl")
}

func (p *Provider) ScanBackupFiles(root string) []provider.BackupFile {
	dirs, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	newest := map[string]provider.BackupFile{}
	for _, d := range dirs {
		if !d.IsDir() || strings.HasPrefix(d.Name(), ".") {
			continue
		}
		projDir := filepath.Join(root, d.Name())
		files, err := os.ReadDir(projDir)
		if err != nil {
			continue
		}
		for _, f := range files {
			if f.IsDir() {
				continue
			}
			if realName, ok := osutil.UnwrapICloudPlaceholder(f.Name()); ok && strings.HasSuffix(realName, ".jsonl") {
				if _, exists := newest[realName]; !exists {
					newest[realName] = provider.BackupFile{Path: filepath.Join(projDir, realName), Placeholder: true}
				}
				continue
			}
			if strings.HasPrefix(f.Name(), ".") || !strings.HasSuffix(f.Name(), ".jsonl") {
				continue
			}
			full := filepath.Join(projDir, f.Name())
			if st, ok := provider.FileStampOf(full); ok {
				if prev, exists := newest[f.Name()]; !exists || prev.Placeholder || st.Mtime > prev.Stamp.Mtime {
					newest[f.Name()] = provider.BackupFile{Path: full, Stamp: st}
				}
			}
		}
	}
	out := make([]provider.BackupFile, 0, len(newest))
	for _, v := range newest {
		out = append(out, v)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Path < out[j].Path })
	return out
}

func (p *Provider) SessionIDFromPath(path string) string {
	return strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))
}

func (p *Provider) OriginalPath(s provider.Session) string {
	if !provider.ValidSessionID(s.SessionID) {
		return ""
	}
	cand, err := osutil.SafeJoin(p.OriginDir(), filepath.Base(filepath.Dir(s.Path)), filepath.Base(s.Path))
	if err == nil {
		if _, err := os.Stat(cand); err == nil {
			return cand
		}
	}
	return ""
}

func (p *Provider) HasLocalResumeFile(s provider.Session) bool {
	return p.OriginalPath(s) != "" || p.FindOriginSession(s.SessionID) != ""
}

func (p *Provider) FindOriginSession(id string) string {
	if !provider.ValidSessionID(id) {
		return ""
	}
	dirs, err := os.ReadDir(p.OriginDir())
	if err != nil {
		return ""
	}
	for _, d := range dirs {
		if d.IsDir() {
			u := filepath.Join(p.OriginDir(), d.Name(), id+".jsonl")
			if _, err := os.Stat(u); err == nil {
				return u
			}
		}
	}
	return ""
}

// --- 统计与存储分类 ---

var (
	nAssistant       = []byte(`"type":"assistant"`)
	nUser            = []byte(`"type":"user"`)
	nToolUse         = []byte(`"type":"tool_use"`)
	nToolResult      = []byte(`"tool_result"`)
	nThinking        = []byte(`"type":"thinking"`)
	nThinkingCleaned = []byte(`[已清理：思考过程`)
	nRedacted        = []byte(`"type":"redacted_thinking"`)
	nText            = []byte(`"type":"text"`)
	nMeta            = []byte(`"isMeta":true`)
	nSummary         = []byte(`"isCompactSummary":true`)
	nUsage           = []byte(`"usage"`)
	nTurnDur         = []byte(`"turn_duration"`)
	nQueued          = []byte(`"queued_command"`)
)

func (p *Provider) StorageKind(b []byte) (provider.StorageKind, bool) {
	if bytes.Contains(b, nAssistant) {
		if bytes.Contains(b, nToolUse) {
			return provider.StorageToolUse, false
		}
		if bytes.Contains(b, nThinking) || bytes.Contains(b, nRedacted) || bytes.Contains(b, nThinkingCleaned) {
			return provider.StorageThinking, false
		}
		return provider.StorageMessage, bytes.Contains(b, nText)
	}
	if bytes.Contains(b, nUser) {
		if bytes.Contains(b, nToolResult) {
			return provider.StorageToolResult, false
		}
		if bytes.Contains(b, nMeta) || bytes.Contains(b, nSummary) {
			return provider.StorageSystem, false
		}
		return provider.StorageMessage, true
	}
	return provider.StorageSystem, false
}

func (p *Provider) OriginStorage() *provider.OriginStorageStat {
	root := p.OriginDir()
	if _, err := os.Stat(root); err != nil {
		return nil
	}
	rootClean := osutil.ResolvePath(root)
	var sessions int
	var totalBytes int64
	_ = filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() || !d.Type().IsRegular() {
			return nil
		}
		if info, err := d.Info(); err == nil {
			totalBytes += info.Size()
			if strings.HasSuffix(d.Name(), ".jsonl") && osutil.ResolvePath(filepath.Dir(filepath.Dir(path))) == rootClean {
				sessions++
			}
		}
		return nil
	})
	return &provider.OriginStorageStat{Sessions: sessions, Bytes: totalBytes}
}

func (p *Provider) ReadStats(path string, skip map[string]bool) (map[string]provider.DayStat, map[string]bool, error) {
	days, seen := provider.DayStats{}, map[string]bool{}
	claim := func(id string) bool {
		if id == "" {
			return true
		}
		if seen[id] || skip[id] {
			return false
		}
		seen[id] = true
		return true
	}
	readFile := func(file string, isSub bool) error {
		return jsonl.EachLine(file, 0, func(line []byte) error {
			b := jsonl.TrimLine(line)
			if len(b) == 0 {
				return nil
			}
			hasU := bytes.Contains(b, nUsage)
			hasTurn := !isSub && bytes.Contains(b, nTurnDur)
			hasUser := !isSub && bytes.Contains(b, nUser) && !bytes.Contains(b, nToolResult)
			hasQ := !isSub && bytes.Contains(b, nQueued)
			if !hasU && !hasTurn && !hasUser && !hasQ {
				return nil
			}
			var d map[string]any
			if json.Unmarshal(b, &d) != nil || d == nil {
				return nil
			}
			day, _, ok := days.Touch(provider.StrVal(d["timestamp"]))
			if !ok {
				return nil
			}
			t := provider.StrVal(d["type"])
			if t == "assistant" && hasU {
				msg, _ := d["message"].(map[string]any)
				if u, _ := msg["usage"].(map[string]any); u != nil {
					rid := provider.StrVal(d["requestId"])
					if rid == "" {
						rid = provider.StrVal(msg["id"])
					}
					if rid == "" {
						rid = provider.StrVal(d["uuid"])
					}
					if !claim(rid) {
						return nil
					}
					if model := provider.StrVal(msg["model"]); model != "<synthetic>" {
						cc, _ := u["cache_creation"].(map[string]any)
						w5, w1 := provider.NumVal(cc["ephemeral_5m_input_tokens"]), provider.NumVal(cc["ephemeral_1h_input_tokens"])
						if rem := provider.NumVal(u["cache_creation_input_tokens"]) - w5 - w1; rem > 0 {
							w5 += rem
						}
						days.AddTokens(day, model, provider.NumVal(u["input_tokens"]), provider.NumVal(u["output_tokens"]), provider.NumVal(u["cache_read_input_tokens"]), w5, w1)
					}
				}
			} else if !isSub && t == "system" && provider.StrVal(d["subtype"]) == "turn_duration" {
				if claim(provider.StrVal(d["uuid"])) {
					days.AddDuration(day, provider.NumVal(d["durationMs"]))
				}
			} else if !isSub && t == "user" && hasUser {
				if role, _, ok := userRole(d); ok && role == provider.RoleUser && claim(provider.StrVal(d["uuid"])) {
					days.AddMessage(day)
				}
			} else if !isSub && hasQ {
				if _, ok := queuedPrompt(d); ok && claim(provider.StrVal(d["uuid"])) {
					days.AddMessage(day)
				}
			}
			return nil
		})
	}
	if err := readFile(path, false); err != nil {
		return nil, nil, err
	}
	if entries, err := os.ReadDir(filepath.Join(strings.TrimSuffix(path, filepath.Ext(path)), "subagents")); err == nil {
		for _, e := range entries {
			if !e.IsDir() && strings.HasSuffix(e.Name(), ".jsonl") {
				_ = readFile(filepath.Join(strings.TrimSuffix(path, filepath.Ext(path)), "subagents", e.Name()), true)
			}
		}
	}
	return days, seen, nil
}
