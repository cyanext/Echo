// Package codex 实现 Codex 唯一解析源适配器（扫描、解析、瘦身、SQLite 同步、恢复与清理）。
package codex

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

type Provider struct {
	HomeDir      string
	Origin       string
	DBBackupsDir string
}

func New() *Provider { return &Provider{} }

func (p *Provider) home() string { return provider.ResolveHome(p.HomeDir) }

func (p *Provider) Source() provider.Source { return "codex" }
func (p *Provider) Display() provider.Display {
	return provider.Display{Title: "Codex", Icon: "app-codex.svg"}
}
func (p *Provider) Caps() provider.Caps {
	return provider.Caps{
		CanSyncLocal: true, CanMoveOrigin: true, CanDeleteOrigin: true, CanAutoCleanOrigin: true,
		HasExternalIndex: true, SecondaryClean: true, ShortIDLength: 13, EnvSessionIDKey: "CODEX_THREAD_ID",
	}
}

func (p *Provider) OriginDir() string {
	if p.Origin != "" {
		return p.Origin
	}
	return filepath.Join(p.home(), ".codex")
}
func (p *Provider) stateDBPath() string { return filepath.Join(p.OriginDir(), "state_5.sqlite") }
func (p *Provider) backupsDir() string {
	if p.DBBackupsDir != "" {
		return p.DBBackupsDir
	}
	return filepath.Join(config.DefaultSupportDir(), "Codex 数据库备份")
}
func (p *Provider) ProtectedPaths(home string) []string {
	return []string{filepath.Join(provider.ResolveHome(home, p.HomeDir), ".codex")}
}
func (p *Provider) SessionsFolder() string { return "sessions" }
func (p *Provider) ResumeCommand() string  { return "codex resume" }
func (p *Provider) IsInstalled() bool {
	_, err := os.Stat(filepath.Join(p.OriginDir(), "sessions"))
	return err == nil
}
func (p *Provider) SkillDir() string {
	if _, err := os.Stat(p.OriginDir()); err != nil {
		return ""
	}
	return filepath.Join(p.OriginDir(), "skills", "ech")
}
func (p *Provider) ExportExternalIndex(_, _ string) error { return nil }
func (p *Provider) Rename(_ provider.Session, _ string) error {
	return errors.New("Codex 暂不支持改名")
}
func (p *Provider) ScanSharedFiles() (map[string]provider.SharedFileEntry, []string) { return nil, nil }
func (p *Provider) ReadSharedChunk(string, int64, int, int, map[string]bool) ([]provider.SharedRow, int64, int, bool, error) {
	return nil, 0, 0, false, nil
}

func IsAllASCIIExactDigits(s string, n int) bool {
	if len(s) != n {
		return false
	}
	for i := 0; i < n; i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func ValidateDateSegments(y, m, d string) bool {
	if !IsAllASCIIExactDigits(y, 4) || !IsAllASCIIExactDigits(m, 2) || !IsAllASCIIExactDigits(d, 2) {
		return false
	}
	mm, _ := strconv.Atoi(m)
	dd, _ := strconv.Atoi(d)
	return mm >= 1 && mm <= 12 && dd >= 1 && dd <= 31
}

func ParseRolloutDate(filename string) (y, m, d string, ok bool) {
	if strings.ContainsAny(filename, "/\\\x00") || strings.Contains(filename, "..") || !strings.HasPrefix(filename, "rollout-") {
		return "", "", "", false
	}
	rest := strings.TrimPrefix(filename, "rollout-")
	if len(rest) < 10 {
		return "", "", "", false
	}
	parts := strings.Split(rest[:10], "-")
	if len(parts) != 3 || !ValidateDateSegments(parts[0], parts[1], parts[2]) {
		return "", "", "", false
	}
	return parts[0], parts[1], parts[2], true
}

func SafeTargetPath(srcPath, origin string, now time.Time) (string, error) {
	name := strings.TrimSuffix(filepath.Base(srcPath), ".zst")
	if name == "" || name == "." || name == ".." || strings.ContainsAny(name, "/\\\x00") || strings.Contains(name, "..") {
		return "", fmt.Errorf("非法的 Codex 会话文件名：%q", name)
	}
	if !strings.HasSuffix(name, ".jsonl") {
		return "", fmt.Errorf("非法的 Codex 会话扩展名：%q", name)
	}
	var y, m, d string
	if yy, mm, dd, ok := ParseRolloutDate(name); ok {
		y, m, d = yy, mm, dd
	} else {
		comps := strings.Split(strings.Trim(osutil.NormalizeSep(filepath.Dir(srcPath)), "/"), "/")
		if len(comps) >= 3 && ValidateDateSegments(comps[len(comps)-3], comps[len(comps)-2], comps[len(comps)-1]) {
			y, m, d = comps[len(comps)-3], comps[len(comps)-2], comps[len(comps)-1]
		}
	}
	if y == "" {
		if now.IsZero() {
			now = time.Now()
		}
		y, m, d = now.Format("2006"), now.Format("01"), now.Format("02")
	}
	return osutil.SafeJoin(filepath.Join(origin, "sessions"), y, m, d, name)
}

func (p *Provider) BackupItems(root string, _ provider.BackupPolicyLite) ([]provider.BackupItem, error) {
	if root == "" {
		root = p.OriginDir()
	}
	var out []provider.BackupItem
	seen := map[string]bool{}
	for _, sub := range []string{"sessions", "archived_sessions"} {
		_ = filepath.WalkDir(filepath.Join(root, sub), func(path string, d os.DirEntry, err error) error {
			if err != nil || d.IsDir() || !d.Type().IsRegular() || strings.HasPrefix(d.Name(), ".") {
				return nil
			}
			cleanName := strings.TrimSuffix(d.Name(), ".zst")
			if !strings.HasPrefix(cleanName, "rollout-") || !strings.HasSuffix(cleanName, ".jsonl") {
				return nil
			}
			y, m, day, ok := ParseRolloutDate(cleanName)
			if !ok {
				return nil
			}
			outRel := fmt.Sprintf("sessions/%s/%s/%s/%s", y, m, day, cleanName)
			if seen[outRel] {
				return nil
			}
			st, ok := provider.FileStampOf(path)
			rel, err := filepath.Rel(root, path)
			if ok && err == nil {
				seen[outRel] = true
				out = append(out, provider.BackupItem{Rel: osutil.NormalizeSep(rel), Path: path, Out: outRel, Stamp: st, Action: provider.ActionSlim})
			}
			return nil
		})
	}
	idxPath := filepath.Join(root, "session_index.jsonl")
	if st, ok := provider.FileStampOf(idxPath); ok {
		out = append(out, provider.BackupItem{Rel: "session_index.jsonl", Path: idxPath, Out: "session_index.jsonl", Stamp: st, Action: provider.ActionCopy})
	}
	return out, nil
}

func (p *Provider) IsSessionItem(item provider.BackupItem) bool {
	return strings.HasPrefix(item.Out, "sessions/")
}

func (p *Provider) ScanBackupFiles(root string) []provider.BackupFile {
	byPath := map[string]provider.BackupFile{}
	_ = filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return nil
		}
		if realName, ok := osutil.UnwrapICloudPlaceholder(d.Name()); ok && strings.HasSuffix(realName, ".jsonl") {
			realPath := filepath.Join(filepath.Dir(path), realName)
			if _, exists := byPath[realPath]; !exists {
				byPath[realPath] = provider.BackupFile{Path: realPath, Placeholder: true}
			}
			return nil
		}
		if !strings.HasPrefix(d.Name(), ".") && strings.HasSuffix(d.Name(), ".jsonl") {
			if st, ok := provider.FileStampOf(path); ok {
				byPath[path] = provider.BackupFile{Path: path, Stamp: st}
			}
		}
		return nil
	})
	out := make([]provider.BackupFile, 0, len(byPath))
	for _, v := range byPath {
		out = append(out, v)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Path < out[j].Path })
	return out
}

func (p *Provider) SessionIDFromPath(path string) string {
	name := strings.TrimSuffix(strings.TrimSuffix(filepath.Base(path), ".zst"), ".jsonl")
	if strings.HasPrefix(name, "rollout-") && len(name) >= 36 {
		return name[len(name)-36:]
	}
	return name
}

func (p *Provider) OriginalPath(s provider.Session) string {
	if !provider.ValidSessionID(s.SessionID) {
		return ""
	}
	name := filepath.Base(s.Path)
	comps := strings.Split(strings.Trim(osutil.NormalizeSep(filepath.Dir(s.Path)), "/"), "/")
	var candidates []string
	if len(comps) >= 3 && ValidateDateSegments(comps[len(comps)-3], comps[len(comps)-2], comps[len(comps)-1]) {
		if u, err := osutil.SafeJoin(p.OriginDir(), "sessions", comps[len(comps)-3], comps[len(comps)-2], comps[len(comps)-1], name); err == nil {
			candidates = append(candidates, u, u+".zst")
		}
	}
	if u, err := osutil.SafeJoin(p.OriginDir(), "archived_sessions", name); err == nil {
		candidates = append(candidates, u, u+".zst")
	}
	for _, c := range candidates {
		if _, err := os.Stat(c); err == nil {
			return c
		}
	}
	return ""
}

func (p *Provider) HasLocalResumeFile(s provider.Session) bool {
	return p.FindOriginSession(s.SessionID) != ""
}

func (p *Provider) FindOriginSession(id string) string {
	if !provider.ValidSessionID(id) {
		return ""
	}
	for _, sub := range []string{"sessions", "archived_sessions"} {
		var found string
		_ = filepath.WalkDir(filepath.Join(p.OriginDir(), sub), func(path string, d os.DirEntry, err error) error {
			if err == nil && !d.IsDir() && found == "" && (strings.HasSuffix(d.Name(), id+".jsonl") || strings.HasSuffix(d.Name(), id+".jsonl.zst")) {
				found = path
				return filepath.SkipAll
			}
			return nil
		})
		if found != "" {
			return found
		}
	}
	return ""
}

func (p *Provider) LoadExternalMeta(appDir string) map[string]provider.ExternalMeta {
	out := map[string]provider.ExternalMeta{}
	_ = jsonl.EachLine(filepath.Join(appDir, "session_index.jsonl"), 0, func(line []byte) error {
		var d struct {
			ID         string `json:"id"`
			ThreadName string `json:"thread_name"`
		}
		if json.Unmarshal(jsonl.TrimLine(line), &d) == nil && d.ID != "" && d.ThreadName != "" {
			out[d.ID] = provider.ExternalMeta{Title: d.ThreadName}
		}
		return nil
	})
	return out
}

func (p *Provider) IsOwnFile(path string) (bool, error) {
	matched := false
	err := jsonl.EachLine(path, 0, func(line []byte) error {
		b := jsonl.TrimLine(line)
		if len(b) == 0 {
			return nil
		}
		var d struct {
			Type string `json:"type"`
		}
		if json.Unmarshal(b, &d) == nil && d.Type == "session_meta" {
			matched = true
		}
		return jsonl.ErrStop
	})
	return matched, err
}

// --- 统计与存储分类 ---

var cxPairs = []struct {
	needle []byte
	kind   provider.StorageKind
}{
	{[]byte(`"payload":{"type":"function_call_output"`), provider.StorageToolResult},
	{[]byte(`"payload":{"type":"custom_tool_call_output"`), provider.StorageToolResult},
	{[]byte(`"payload":{"type":"function_call"`), provider.StorageToolUse},
	{[]byte(`"payload":{"type":"custom_tool_call"`), provider.StorageToolUse},
	{[]byte(`"payload":{"type":"web_search_call"`), provider.StorageToolUse},
	{[]byte(`"payload":{"type":"reasoning"`), provider.StorageThinking},
}

func (p *Provider) StorageKind(b []byte) (provider.StorageKind, bool) {
	for _, pair := range cxPairs {
		if bytes.Contains(b, pair.needle) {
			return pair.kind, false
		}
	}
	if bytes.Contains(b, []byte(`"payload":{"type":"message"`)) && (bytes.Contains(b, []byte(`"role":"user"`)) || bytes.Contains(b, []byte(`"role":"assistant"`))) {
		return provider.StorageMessage, true
	}
	return provider.StorageSystem, false
}

func (p *Provider) OriginStorage() *provider.OriginStorageStat {
	items, err := p.BackupItems(p.OriginDir(), provider.BackupPolicyLite{})
	if err != nil {
		return nil
	}
	var sessions int
	var totalBytes int64
	for _, it := range items {
		if !p.IsSessionItem(it) {
			continue
		}
		totalBytes += it.Stamp.Size
		isMain := false
		_ = jsonl.EachLine(it.Path, 0, func(line []byte) error {
			var d map[string]any
			if json.Unmarshal(jsonl.TrimLine(line), &d) == nil {
				if pl, ok := d["payload"].(map[string]any); ok {
					_, isMain = pl["source"].(string)
				}
			}
			return jsonl.ErrStop
		})
		if isMain {
			sessions++
		}
	}
	if totalBytes == 0 && sessions == 0 {
		return nil
	}
	return &provider.OriginStorageStat{Sessions: sessions, Bytes: totalBytes}
}

func (p *Provider) ReadStats(path string, skip map[string]bool) (map[string]provider.DayStat, map[string]bool, error) {
	days, seen, lastModel := provider.DayStats{}, map[string]bool{}, "?"
	var prevIn, prevOut, prevCached float64
	err := jsonl.EachLine(path, 0, func(line []byte) error {
		b := jsonl.TrimLine(line)
		if len(b) == 0 {
			return nil
		}
		var d map[string]any
		if json.Unmarshal(b, &d) != nil || d == nil {
			return nil
		}
		pl, _ := d["payload"].(map[string]any)
		if pl == nil {
			return nil
		}
		t, ts := provider.StrVal(d["type"]), provider.StrVal(d["timestamp"])
		if t == "turn_context" {
			if m := provider.StrVal(pl["model"]); m != "" {
				lastModel = m
			}
			return nil
		}
		day, _, ok := days.Touch(ts)
		if !ok {
			return nil
		}
		if t == "response_item" && provider.StrVal(pl["type"]) == "message" && provider.StrVal(pl["role"]) == "user" {
			if h, _ := codexUserParts(pl); h != "" {
				key := "cx:u:" + ts
				if !seen[key] && !skip[key] {
					seen[key] = true
					days.AddMessage(day)
				}
			}
		} else if t == "event_msg" && provider.StrVal(pl["type"]) == "token_count" {
			info, _ := pl["info"].(map[string]any)
			if total, _ := info["total_token_usage"].(map[string]any); total != nil {
				inp, out, cached := provider.NumVal(total["input_tokens"]), provider.NumVal(total["output_tokens"]), provider.NumVal(total["cached_input_tokens"])
				dIn, dOut, dCached := max(0.0, inp-prevIn), max(0.0, out-prevOut), max(0.0, cached-prevCached)
				prevIn, prevOut, prevCached = inp, out, cached
				nonCached := max(0.0, dIn-dCached)
				if nonCached > 0 || dOut > 0 || dCached > 0 {
					days.AddTokens(day, lastModel, nonCached, dOut, dCached, 0, 0)
				}
			}
		}
		return nil
	})
	return days, seen, err
}
