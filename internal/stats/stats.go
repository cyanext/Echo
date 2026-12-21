// Package stats 负责总览统计聚合、本机已删除统计、跨机遗忘 tombstone 与模型价格表。
package stats

import (
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/cyanext/echo/internal/gitlog"
	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
)

type DeletedSession struct {
	SID     string                      `json:"sid"`
	A       string                      `json:"a,omitempty"`
	T       string                      `json:"t"`
	CWD     string                      `json:"cwd"`
	C       string                      `json:"c"`
	Deleted string                      `json:"deleted"`
	Days    map[string]provider.DayStat `json:"days"`
	G       []string                    `json:"g,omitempty"`
}

type deletedFile struct {
	Sessions []DeletedSession `json:"sessions"`
}

type ForgetRecord struct {
	Version   int               `json:"version"`
	IDs       []string          `json:"ids,omitempty"`
	Forgotten map[string]string `json:"forgotten,omitempty"`
}

func DeletedURL(computerDir string) string { return filepath.Join(computerDir, "已删除统计.json") }
func ForgetURL(computerDir string) string  { return filepath.Join(computerDir, "遗忘记录.json") }

func LoadDeleted(computerDir string) []DeletedSession {
	raw, err := os.ReadFile(DeletedURL(computerDir))
	if err != nil {
		return nil
	}
	var f deletedFile
	_ = json.Unmarshal(raw, &f)
	return f.Sessions
}

func AddDeleted(list []DeletedSession, computerDir string) error {
	if len(list) == 0 {
		return nil
	}
	ids := map[string]bool{}
	for _, s := range list {
		ids[s.SID] = true
	}
	var kept []DeletedSession
	for _, old := range LoadDeleted(computerDir) {
		if !ids[old.SID] {
			kept = append(kept, old)
		}
	}
	data, err := json.Marshal(deletedFile{Sessions: append(kept, list...)})
	if err != nil {
		return err
	}
	return osutil.WriteFileAtomic(DeletedURL(computerDir), data, 0o600)
}

func RemoveDeleted(computerDir, sid string) error {
	if computerDir == "" || sid == "" {
		return nil
	}
	oldList := LoadDeleted(computerDir)
	if len(oldList) == 0 {
		return nil
	}
	var kept []DeletedSession
	changed := false
	for _, s := range oldList {
		if s.SID == sid {
			changed = true
		} else {
			kept = append(kept, s)
		}
	}
	if !changed {
		return nil
	}
	data, err := json.Marshal(deletedFile{Sessions: kept})
	if err != nil {
		return err
	}
	return osutil.WriteFileAtomic(DeletedURL(computerDir), data, 0o600)
}

func LoadForget(computerDir string) ForgetRecord {
	rec := ForgetRecord{Version: 1, Forgotten: map[string]string{}}
	if raw, err := os.ReadFile(ForgetURL(computerDir)); err == nil {
		_ = json.Unmarshal(raw, &rec)
	}
	if rec.Version <= 0 {
		rec.Version = 1
	}
	if rec.Forgotten == nil {
		rec.Forgotten = map[string]string{}
	}
	for _, id := range rec.IDs {
		if id = strings.TrimSpace(id); id != "" {
			if _, ok := rec.Forgotten[id]; !ok {
				rec.Forgotten[id] = ""
			}
		}
	}
	return rec
}

func Forget(myComputerDir string, ids []string, now time.Time) error {
	if len(ids) == 0 {
		return nil
	}
	if now.IsZero() {
		now = time.Now()
	}
	rec := LoadForget(myComputerDir)
	stamp := now.UTC().Format(time.RFC3339)
	for _, id := range ids {
		if id = strings.TrimSpace(id); id != "" {
			rec.Forgotten[id] = stamp
		}
	}
	rec.IDs = make([]string, 0, len(rec.Forgotten))
	for id := range rec.Forgotten {
		rec.IDs = append(rec.IDs, id)
	}
	sort.Strings(rec.IDs)
	data, err := json.MarshalIndent(rec, "", "  ")
	if err != nil {
		return err
	}
	return osutil.WriteFileAtomic(ForgetURL(myComputerDir), append(data, '\n'), 0o600)
}

func LoadAllDeleted(backupRoot string) []DeletedSession {
	dirs, err := os.ReadDir(backupRoot)
	if err != nil {
		return nil
	}
	forgotten := map[string]bool{}
	var rawAll []DeletedSession
	for _, d := range dirs {
		if !d.IsDir() || provider.IsNonComputerDir(d.Name()) {
			continue
		}
		compDir := filepath.Join(backupRoot, d.Name())
		for id := range LoadForget(compDir).Forgotten {
			forgotten[id] = true
		}
		rawAll = append(rawAll, LoadDeleted(compDir)...)
	}
	var out []DeletedSession
	for _, s := range rawAll {
		if !forgotten[s.C+"/"+s.SID] && !forgotten[s.SID] {
			out = append(out, s)
		}
	}
	return out
}

type PriceTable struct {
	Date   string               `json:"date"`
	Source string               `json:"source,omitempty"`
	Models map[string][]float64 `json:"models"`
}

func BuiltinPrices() PriceTable {
	return PriceTable{
		Date: "2026-11-22",
		Models: map[string][]float64{
			"claude-fable-5-2": {8, 40, 0.2}, "claude-mythos-5-2": {8, 40, 0.2},
			"claude-fable-5-1": {10, 50, 0.25}, "claude-mythos-5-1": {10, 50, 0.25},
			"claude-fable-5": {10, 50, 1.0}, "claude-mythos-5": {10, 50, 1.0},
			"claude-opus-5-5": {4, 20, 0.2}, "claude-opus-5": {5, 25, 0.5},
			"claude-opus-4-8": {5, 25, 0.5}, "claude-opus-4-7": {5, 25, 0.5}, "claude-opus-4-6": {5, 25, 0.5},
			"claude-sonnet-5-5": {2, 10, 0.1}, "claude-sonnet-5": {2, 10, 0.2}, "claude-sonnet-4-6": {3, 15, 0.3},
			"claude-haiku-5-5": {0.1, 0.5, 0.01}, "claude-haiku-4-5": {1, 5, 0.1},
			"gpt-6.1-sol": {2, 10, 0.1}, "gpt-6-sol": {2, 10, 0.2}, "gpt-6-astra": {10, 50, 1},
			"gpt-5.6-sol": {4, 20, 0.4}, "gpt-5.6-luna": {0.2, 1.2, 0.02}, "gpt-5.5": {5, 30, 0.5}, "gpt-5.4": {2.5, 15, 0.25},
			"glm-5.2": {1.4, 4.4, 0.26}, "glm-5.1": {1.4, 4.4, 0.26}, "glm-5v-turbo": {1.2, 4, 0.24},
			"kimi-k3": {3, 15, 0.3}, "hy3": {0.14, 0.58, 0.035},
			"gemini-4-neon": {2, 12, 0.2}, "gemini-4-hydrogen": {1.25, 10, 0.125}, "gemini-4-carbon": {0.3, 2.5, 0.03},
			"gemini-pro-orchestrator": {2, 12, 0.2}, "gemini-3-pro": {2, 12, 0.2}, "gemini-3-flash": {0.3, 2.5, 0.03},
			"gemini-2.5-pro": {1.25, 10, 0.3125}, "gemini-2.5-flash": {0.3, 2.5, 0.075},
		},
	}
}

func MergedPrices(supportDir string) PriceTable {
	base := BuiltinPrices()
	if supportDir != "" {
		if raw, err := os.ReadFile(filepath.Join(supportDir, "价格.json")); err == nil {
			var fetched PriceTable
			if json.Unmarshal(raw, &fetched) == nil && len(fetched.Models) > 0 {
				for k, v := range fetched.Models {
					base.Models[k] = v
				}
				if fetched.Date != "" {
					base.Date = fetched.Date
				}
			}
		}
	}
	return base
}

const liteLLMPricesURL = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"

var (
	pricePrefixes = []string{"claude-", "gpt-", "glm-", "kimi-", "hy", "gemini-"}
	priceOwners   = map[string]bool{"anthropic": true, "openai": true, "zai": true, "moonshot": true, "tencent": true, "google": true}
)

// ParseLiteLLMPrices 将 LiteLLM 公开价格表转为 [输入, 输出, 读缓存]（每百万 Token 美元）。
func ParseLiteLLMPrices(data []byte) map[string][]float64 {
	var all map[string]struct {
		In    *float64 `json:"input_cost_per_token"`
		Out   *float64 `json:"output_cost_per_token"`
		Cache *float64 `json:"cache_read_input_token_cost"`
	}
	if json.Unmarshal(data, &all) != nil {
		return nil
	}
	out, firstParty := map[string][]float64{}, map[string]bool{}
	for key, v := range all {
		if v.In == nil || v.Out == nil {
			continue
		}
		parts := strings.Split(strings.ToLower(key), "/")
		name := parts[len(parts)-1]
		if strings.Contains(name, ":") {
			continue
		}
		matched := false
		for _, pfx := range pricePrefixes {
			if strings.HasPrefix(name, pfx) {
				matched = true
				break
			}
		}
		if !matched {
			continue
		}
		isFirst := len(parts) == 1 || priceOwners[parts[0]]
		if _, exists := out[name]; exists && (!isFirst || firstParty[name]) {
			continue
		}
		c := *v.In * 0.1
		if v.Cache != nil {
			c = *v.Cache
		}
		r4 := func(x float64) float64 { return math.Round(x*1e6*1e4) / 1e4 }
		out[name] = []float64{r4(*v.In), r4(*v.Out), r4(c)}
		if isFirst {
			firstParty[name] = true
		}
	}
	return out
}

// RefreshPricesIfDue 每 7 天后台拉取一次 LiteLLM 公开模型单价并原子写入 supportDir/价格.json。
func RefreshPricesIfDue(supportDir string) {
	if supportDir == "" {
		return
	}
	dst := filepath.Join(supportDir, "价格.json")
	if st, err := os.Stat(dst); err == nil && time.Since(st.ModTime()) < 7*24*time.Hour {
		return
	}
	req, err := http.NewRequest(http.MethodGet, liteLLMPricesURL, nil)
	if err != nil {
		return
	}
	req.Header.Set("User-Agent", "Echo")
	resp, err := (&http.Client{Timeout: 25 * time.Second}).Do(req)
	if err != nil {
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
	if err != nil {
		return
	}
	models := ParseLiteLLMPrices(body)
	if len(models) < 10 {
		return
	}
	if data, err := json.Marshal(PriceTable{Date: time.Now().Format("2006-01-02"), Source: liteLLMPricesURL, Models: models}); err == nil {
		_ = osutil.WriteFileAtomic(dst, data, 0o600)
	}
}

type OverviewCommit struct {
	H string `json:"h"`
	D string `json:"d"`
	S string `json:"s"`
	A int    `json:"a"`
	R int    `json:"r"`
	P string `json:"p"`
	C string `json:"c,omitempty"`
	O string `json:"o,omitempty"`
}

type OverviewSession struct {
	ID   string                      `json:"id"`
	SID  string                      `json:"sid,omitempty"`
	A    string                      `json:"a"`
	T    string                      `json:"t"`
	P    string                      `json:"p"`
	D    string                      `json:"d"`
	C    string                      `json:"c"`
	Days map[string]provider.DayStat `json:"days"`
	X    bool                        `json:"x,omitempty"`
}

type OverviewData struct {
	Today     string               `json:"today"`
	Prices    map[string][]float64 `json:"prices"`
	PriceDate string               `json:"priceDate"`
	Sessions  []OverviewSession    `json:"sessions"`
	Deleted   []OverviewSession    `json:"deleted"`
	Commits   []OverviewCommit     `json:"commits"`
	Updated   string               `json:"updated"`
}

type cachedSessionStats struct {
	Size  int64                       `json:"size"`
	Mtime float64                     `json:"mtime"`
	Days  map[string]provider.DayStat `json:"days"`
	IDs   []string                    `json:"ids,omitempty"`
}

func projectLabel(cwd string) string {
	name := filepath.Base(strings.TrimRight(cwd, "/\\"))
	if name == "" || name == "." || name == "/" {
		return "其他"
	}
	return name
}

func sessionStatFingerprint(s provider.Session) (int64, float64) {
	size, mtime := s.Size, s.Mtime
	subDir := filepath.Join(strings.TrimSuffix(s.Path, filepath.Ext(s.Path)), "subagents")
	if entries, err := os.ReadDir(subDir); err == nil {
		for _, e := range entries {
			if !e.IsDir() && strings.HasSuffix(e.Name(), ".jsonl") {
				if info, err := e.Info(); err == nil {
					size += info.Size()
					if mt := float64(info.ModTime().UnixNano()) / 1e9; mt > mtime {
						mtime = mt
					}
				}
			}
		}
	}
	return size, mtime
}

func BuildOverviewWithCache(db *sql.DB, backupRoot, supportDir string, reg *provider.Registry, sessions []provider.Session, commitsBySession map[string][]index.CommitRow, weekFilter string) OverviewData {
	return BuildOverviewWithCacheFn(db, func(dirty map[string]string) {
		if db != nil && len(dirty) > 0 {
			_ = index.CacheUpsertBatch(db, "stats", dirty)
		}
	}, backupRoot, supportDir, reg, sessions, commitsBySession, weekFilter)
}

func BuildOverviewWithCacheFn(db *sql.DB, saveDirty func(map[string]string), backupRoot, supportDir string, reg *provider.Registry, sessions []provider.Session, commitsBySession map[string][]index.CommitRow, weekFilter string) OverviewData {
	priceTable := MergedPrices(supportDir)
	deletedRaw := LoadAllDeleted(backupRoot)
	gitRecords := gitlog.LoadAll(backupRoot)

	var statCache map[string]string
	if db != nil {
		statCache = index.CacheAll(db, "stats")
	}
	dirtyCache := map[string]string{}

	dayWeek := func(day string) string {
		t, err := time.Parse("2006-01-02", day)
		if err != nil {
			return ""
		}
		y, w := t.ISOWeek()
		return fmt.Sprintf("%04d-W%02d", y, w)
	}
	filterDays := func(days map[string]provider.DayStat) map[string]provider.DayStat {
		if weekFilter == "" {
			return days
		}
		out := map[string]provider.DayStat{}
		for day, st := range days {
			if dayWeek(day) == weekFilter {
				out[day] = st
			}
		}
		return out
	}

	ovSessions := make([]OverviewSession, 0, len(sessions))
	liveSIDs, seenReq, commitOwner := map[string]bool{}, map[string]bool{}, map[string]string{}

	for _, s := range sessions {
		liveSIDs[s.SessionID] = true
		p, ok := reg.Get(s.App)
		if !ok {
			continue
		}
		for _, r := range commitsBySession[s.Path] {
			if r.Hash != "" {
				commitOwner[r.Hash] = s.Path
			}
			if k := index.CommitKey(r.Subject); k != "" {
				commitOwner["m:"+k] = s.Path
			}
		}
		var days map[string]provider.DayStat
		var cached cachedSessionStats
		hasCached := false
		if statCache != nil {
			if raw, ok := statCache[s.Path]; ok && json.Unmarshal([]byte(raw), &cached) == nil {
				hasCached = true
			}
		}
		fpSize, fpMtime := sessionStatFingerprint(s)
		if hasCached && cached.Size == fpSize && math.Abs(cached.Mtime-fpMtime) < 0.01 {
			days = cached.Days
			for _, id := range cached.IDs {
				seenReq[id] = true
			}
		} else if d2, ids, err := p.ReadStats(s.Path, seenReq); err != nil {
			if !hasCached {
				continue
			}
			days = cached.Days
		} else {
			days = d2
			idList := make([]string, 0, len(ids))
			for id := range ids {
				seenReq[id], idList = true, append(idList, id)
			}
			if saveDirty != nil {
				if raw, mErr := json.Marshal(cachedSessionStats{Size: fpSize, Mtime: fpMtime, Days: days, IDs: idList}); mErr == nil {
					dirtyCache[s.Path] = string(raw)
				}
			}
		}
		fd := filterDays(days)
		if len(fd) == 0 && weekFilter != "" {
			continue
		}
		cwd := s.ProjectPath()
		ovSessions = append(ovSessions, OverviewSession{
			ID: s.Path, SID: s.SessionID, A: string(s.App), T: s.DisplayTitle(),
			P: projectLabel(cwd), D: cwd, C: s.Computer, Days: fd,
		})
	}
	if saveDirty != nil && len(dirtyCache) > 0 {
		saveDirty(dirtyCache)
	}

	dfltApp := reg.DefaultSource()
	ovDeleted := make([]OverviewSession, 0, len(deletedRaw))
	for _, ds := range deletedRaw {
		if liveSIDs[ds.SID] {
			continue
		}
		fd := filterDays(ds.Days)
		if len(fd) == 0 && weekFilter != "" {
			continue
		}
		delID := "deleted:" + ds.SID
		for _, ck := range ds.G {
			if _, exists := commitOwner[ck]; !exists {
				commitOwner[ck] = delID
			}
		}
		app := ds.A
		if app == "" {
			app = dfltApp
		}
		ovDeleted = append(ovDeleted, OverviewSession{
			ID: delID, SID: ds.SID, A: app, T: ds.T,
			P: projectLabel(ds.CWD), D: ds.CWD, C: ds.C, Days: fd, X: true,
		})
	}

	seenCommit := map[string]bool{}
	commits := make([]OverviewCommit, 0)
	for _, lr := range gitRecords {
		for _, c := range lr.Record.Commits {
			if seenCommit[c.H] || (weekFilter != "" && len(c.D) >= 10 && dayWeek(c.D[:10]) != weekFilter) {
				continue
			}
			seenCommit[c.H] = true
			owner := commitOwner[c.H]
			if owner == "" && len(c.H) >= 7 {
				owner = commitOwner[c.H[:7]]
			}
			if owner == "" {
				if k := index.CommitKey(c.S); k != "" {
					owner = commitOwner["m:"+k]
				}
			}
			commits = append(commits, OverviewCommit{
				H: c.H, D: c.D, S: c.S, A: c.A, R: c.R, P: lr.Record.Project, C: lr.Computer, O: owner,
			})
		}
	}
	sort.Slice(commits, func(i, j int) bool { return commits[i].D > commits[j].D })

	now := time.Now()
	return OverviewData{
		Today: now.Format("2006-01-02"), Prices: priceTable.Models, PriceDate: priceTable.Date,
		Sessions: ovSessions, Deleted: ovDeleted, Commits: commits, Updated: now.UTC().Format(time.RFC3339),
	}
}
