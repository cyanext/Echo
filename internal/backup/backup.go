// Package backup 协调多应用会话扫描、增量追加、瘦身压缩、备份记录、原会话清理与存量备份到期二次瘦身。
package backup

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/slim"
)

type Record struct {
	LastSuccess string                        `json:"lastSuccess,omitempty"`
	Files       map[string]provider.FileStamp `json:"files"`
}

func LoadRecord(path string) Record {
	rec := Record{Files: map[string]provider.FileStamp{}}
	if raw, err := os.ReadFile(path); err == nil {
		_ = json.Unmarshal(raw, &rec)
	}
	if rec.Files == nil {
		rec.Files = map[string]provider.FileStamp{}
	}
	return rec
}

func SaveRecord(path string, rec Record) error {
	if rec.Files == nil {
		rec.Files = map[string]provider.FileStamp{}
	}
	data, err := json.MarshalIndent(rec, "", "  ")
	if err != nil {
		return err
	}
	return osutil.WriteFileAtomic(path, append(data, '\n'), 0o600)
}

type AppendState struct {
	Off      int64    `json:"off"`
	Sig      string   `json:"sig"`
	Out      int64    `json:"out"`
	Git      []string `json:"git,omitempty"`
	Guardian bool     `json:"guardian,omitempty"`
}

func loadAppendMap(supportDir string) map[string]AppendState {
	out := map[string]AppendState{}
	if supportDir != "" {
		if raw, err := os.ReadFile(filepath.Join(supportDir, "追加记录.json")); err == nil {
			_ = json.Unmarshal(raw, &out)
		}
	}
	return out
}

func saveAppendMap(supportDir string, m map[string]AppendState) {
	if supportDir != "" {
		if data, err := json.Marshal(m); err == nil {
			_ = osutil.WriteFileAtomic(filepath.Join(supportDir, "追加记录.json"), data, 0o600)
		}
	}
}

type cleanTrackEntry struct {
	Next any   `json:"next"` // float64 或 "inf"
	Size int64 `json:"size"`
}
type cleanTrackDoc struct {
	Policy string                     `json:"policy"`
	Files  map[string]cleanTrackEntry `json:"files"`
}

func formatExpiryVal(v float64) any {
	if math.IsInf(v, 0) || math.IsNaN(v) || v <= 0 {
		return "inf"
	}
	return math.Round(v)
}

func parseExpiryVal(v any) float64 {
	switch x := v.(type) {
	case float64:
		return x
	case string:
		if x == "inf" {
			return math.Inf(1)
		}
		if f, err := strconv.ParseFloat(x, 64); err == nil {
			return f
		}
	}
	return 0
}

func loadCleanTrack(compDir string) cleanTrackDoc {
	doc := cleanTrackDoc{Files: map[string]cleanTrackEntry{}}
	if raw, err := os.ReadFile(filepath.Join(compDir, "清理记录.json")); err == nil {
		_ = json.Unmarshal(raw, &doc)
	}
	if doc.Files == nil {
		doc.Files = map[string]cleanTrackEntry{}
	}
	return doc
}

func saveCleanTrack(compDir string, doc cleanTrackDoc) {
	if data, err := json.Marshal(doc); err == nil {
		_ = osutil.WriteFileAtomic(filepath.Join(compDir, "清理记录.json"), data, 0o600)
	}
}

type Progress struct {
	Phase string `json:"phase"`
	Done  int    `json:"done"`
	Total int    `json:"total"`
	Label string `json:"label"`
}

type AppResult struct {
	App      provider.Source `json:"app"`
	Total    int             `json:"total"`
	Copied   int             `json:"copied"`
	Skipped  int             `json:"skipped"`
	Appended int             `json:"appended"`
	BytesIn  int64           `json:"bytesIn"`
	BytesOut int64           `json:"bytesOut"`
	Failures []string        `json:"failures,omitempty"`
	Seconds  float64         `json:"seconds"`
}

type RunResult struct {
	Apps     []AppResult `json:"apps"`
	Copied   int         `json:"copied"`
	Skipped  int         `json:"skipped"`
	Appended int         `json:"appended"`
	Failures []string    `json:"failures,omitempty"`
	Seconds  float64     `json:"seconds"`
}

type Options struct {
	Config     config.Config
	SupportDir string
	Registry   *provider.Registry
	Version    string
	OnProgress func(Progress)
	Now        time.Time
	SkipLock   bool
}

func policyOf(cfg config.Config, now time.Time) slim.Policy {
	return slim.Policy{
		ToolUse: cfg.KeepToolUse, ToolResult: cfg.KeepToolResult,
		Thinking: cfg.KeepThinking, System: cfg.KeepSystem, Media: cfg.KeepMedia, Now: now,
	}
}

func RunAll(ctx context.Context, opts Options) (RunResult, error) {
	t0 := time.Now()
	var totalRes RunResult
	if opts.Registry == nil {
		return totalRes, errors.New("未注册任何供应商")
	}
	now := opts.Now
	if now.IsZero() {
		now = time.Now()
	}
	compDir, err := opts.Config.ComputerDir()
	if err != nil {
		return totalRes, err
	}
	if !opts.SkipLock && opts.SupportDir != "" {
		lock, err := osutil.AcquireFileLock(filepath.Join(opts.SupportDir, "备份.lock"))
		if err != nil {
			return totalRes, fmt.Errorf("获取备份锁失败：%w", err)
		}
		defer lock.Unlock()
	}

	policy := policyOf(opts.Config, now)
	lite := provider.BackupPolicyLite{KeepMedia: opts.Config.KeepMedia, KeepToolResult: opts.Config.KeepToolResult}
	appendMap, appendDirty := loadAppendMap(opts.SupportDir), false
	track := loadCleanTrack(compDir)
	track.Policy = policy.Key()
	trackDirty := false

	var logEntries []map[string]any
	tsStr := now.UTC().Format(time.RFC3339)

	for _, p := range opts.Registry.All() {
		if ctx.Err() != nil {
			return totalRes, ctx.Err()
		}
		if !opts.Config.SourceEnabled(string(p.Source())) || !p.IsInstalled() {
			continue
		}
		appStart := time.Now()
		appDir := filepath.Join(compDir, string(p.Source()))
		if err := os.MkdirAll(appDir, 0o755); err != nil {
			totalRes.Failures = append(totalRes.Failures, fmt.Sprintf("%s: %v", p.Source(), err))
			continue
		}
		items, err := p.BackupItems("", lite)
		if err != nil {
			totalRes.Failures = append(totalRes.Failures, fmt.Sprintf("%s: %v", p.Source(), err))
			continue
		}
		sort.Slice(items, func(i, j int) bool { return items[i].Stamp.Size > items[j].Stamp.Size })

		recPath := filepath.Join(appDir, "备份记录.json")
		rec := LoadRecord(recPath)
		appRes := AppResult{App: p.Source(), Total: len(items)}
		hook := slim.HookOf(p)
		report := func(done int) {
			if opts.OnProgress != nil {
				opts.OnProgress(Progress{Phase: "backup", Done: done, Total: len(items), Label: "正在备份 " + p.Display().Title})
			}
		}
		report(0)

		for i, item := range items {
			if ctx.Err() != nil {
				return totalRes, ctx.Err()
			}
			outPath, err := osutil.SafeJoin(appDir, item.Out)
			if err != nil {
				appRes.Failures = append(appRes.Failures, fmt.Sprintf("%s: %v", item.Rel, err))
				continue
			}
			if prev, ok := rec.Files[item.Rel]; ok && prev == item.Stamp {
				if _, stErr := os.Stat(outPath); stErr == nil {
					appRes.Skipped++
					report(i + 1)
					continue
				}
			}
			if item.Action == provider.ActionSlim && p.IsSessionItem(item) {
				if item.Stamp.Size == 0 {
					appRes.Skipped++
					continue
				}
				if meta, err := p.ReadMeta(item.Path); err == nil && meta.Empty {
					appRes.Skipped++
					continue
				}
			}
			if err := os.MkdirAll(filepath.Dir(outPath), 0o755); err != nil {
				appRes.Failures = append(appRes.Failures, fmt.Sprintf("%s: %v", item.Rel, err))
				continue
			}
			tmpPath := filepath.Join(filepath.Dir(outPath), fmt.Sprintf(".%s.%d.echo-tmp", filepath.Base(outPath), time.Now().UnixNano()))
			var bIn, bOut int64
			var appended bool

			switch item.Action {
			case provider.ActionSlim:
				var fromOff int64
				state := slim.NewState()
				if st, ok := appendMap[outPath]; ok && filepath.Ext(item.Path) == ".jsonl" && item.Stamp.Size > st.Off {
					if outSt, ok := provider.FileStampOf(outPath); ok && outSt.Size == st.Out {
						if sig, err := jsonl.Signature(item.Path, st.Off); err == nil && sig == st.Sig && osutil.CopyFile(outPath, tmpPath) == nil {
							fromOff, state.Guardian, appended = st.Off, st.Guardian, true
							for _, g := range st.Git {
								state.GitIDs[g] = true
							}
						}
					}
				}
				itemPolicy := policy
				if fromOff > 0 || provider.IsFileActive(item.Path) {
					itemPolicy.CompleteOnly = true
				}
				s, err := slim.SlimFile(item.Path, tmpPath, itemPolicy, fromOff, state, hook)
				if err != nil {
					_ = os.Remove(tmpPath)
					appRes.Failures = append(appRes.Failures, fmt.Sprintf("%s: %v", item.Rel, err))
					continue
				}
				bIn, bOut = s.BytesIn, s.BytesOut
				if err := osutil.AtomicRename(tmpPath, outPath); err != nil {
					_ = os.Remove(tmpPath)
					appRes.Failures = append(appRes.Failures, fmt.Sprintf("%s: %v", item.Rel, err))
					continue
				}
				if outSt, ok := provider.FileStampOf(outPath); ok {
					relTrack := string(p.Source()) + "/" + item.Out
					nextExp := s.NextExpiry
					if appended {
						if prevExp := parseExpiryVal(track.Files[relTrack].Next); prevExp > 0 {
							nextExp = math.Min(nextExp, prevExp)
						}
					}
					track.Files[relTrack] = cleanTrackEntry{Next: formatExpiryVal(nextExp), Size: outSt.Size}
					trackDirty = true
					if newSig, err := jsonl.Signature(item.Path, fromOff+s.BytesIn); err == nil {
						appendMap[outPath] = AppendState{Off: fromOff + s.BytesIn, Sig: newSig, Out: outSt.Size, Git: state.GitPending(), Guardian: state.Guardian}
						appendDirty = true
					}
				}
			case provider.ActionAgyDB:
				comp, ok := p.(provider.DBCompressor)
				if !ok {
					appRes.Skipped++
					continue
				}
				if err := comp.SlimAndCompressDB(item.Path, tmpPath); err != nil {
					_ = os.Remove(tmpPath)
					appRes.Failures = append(appRes.Failures, fmt.Sprintf("%s: %v", item.Rel, err))
					continue
				}
				bIn = item.Stamp.Size
				if st, ok := provider.FileStampOf(tmpPath); ok {
					bOut = st.Size
				}
				if err := osutil.AtomicRename(tmpPath, outPath); err != nil {
					_ = os.Remove(tmpPath)
					appRes.Failures = append(appRes.Failures, fmt.Sprintf("%s: %v", item.Rel, err))
					continue
				}
			default:
				if err := osutil.CopyFile(item.Path, tmpPath); err != nil {
					_ = os.Remove(tmpPath)
					appRes.Failures = append(appRes.Failures, fmt.Sprintf("%s: %v", item.Rel, err))
					continue
				}
				bIn, bOut = item.Stamp.Size, item.Stamp.Size
				if err := osutil.AtomicRename(tmpPath, outPath); err != nil {
					_ = os.Remove(tmpPath)
					appRes.Failures = append(appRes.Failures, fmt.Sprintf("%s: %v", item.Rel, err))
					continue
				}
			}

			rec.Files[item.Rel] = item.Stamp
			appRes.Copied++
			if appended {
				appRes.Appended++
			}
			appRes.BytesIn += bIn
			appRes.BytesOut += bOut
			report(i + 1)
		}

		if p.Caps().HasExternalIndex {
			_ = p.ExportExternalIndex("", appDir)
		}
		if len(appRes.Failures) == 0 {
			rec.LastSuccess = tsStr
		}
		_ = SaveRecord(recPath, rec)

		appRes.Seconds = time.Since(appStart).Seconds()
		totalRes.Apps = append(totalRes.Apps, appRes)
		totalRes.Copied += appRes.Copied
		totalRes.Skipped += appRes.Skipped
		totalRes.Appended += appRes.Appended
		totalRes.Failures = append(totalRes.Failures, appRes.Failures...)

		logEntries = append(logEntries, map[string]any{
			"t": tsStr, "app": string(p.Source()), "files": appRes.Total, "written": appRes.Copied,
			"appended": appRes.Appended, "failed": len(appRes.Failures), "in": appRes.BytesIn, "out": appRes.BytesOut,
			"sec": float64(int(appRes.Seconds*10+0.5)) / 10, "ver": opts.Version,
		})
	}

	if appendDirty {
		saveAppendMap(opts.SupportDir, appendMap)
	}
	if trackDirty {
		saveCleanTrack(compDir, track)
	}
	appendBackupLog(compDir, logEntries)
	totalRes.Seconds = time.Since(t0).Seconds()
	return totalRes, nil
}

func appendBackupLog(compDir string, entries []map[string]any) {
	if len(entries) == 0 {
		return
	}
	logPath := filepath.Join(compDir, "备份日志.jsonl")
	if st, err := os.Stat(logPath); err == nil && st.Size() > 10<<20 {
		_ = os.Rename(logPath, logPath+".1")
	}
	_ = os.MkdirAll(compDir, 0o755)
	if f, err := os.OpenFile(logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600); err == nil {
		defer f.Close()
		for _, e := range entries {
			if b, err := json.Marshal(e); err == nil {
				_, _ = f.Write(append(b, '\n'))
			}
		}
	}
}

type CleanResult struct {
	Files  int      `json:"files"`
	Bytes  int64    `json:"bytes"`
	Errors []string `json:"errors"`
}

func Clean(opts Options, dryRun bool, trashFn osutil.TrashFunc) (CleanResult, error) {
	return CleanWithMode(opts, dryRun, !dryRun, trashFn)
}

func prepareClean(opts Options, dryRun bool, trashFn osutil.TrashFunc) (now time.Time, compDir string, trash osutil.TrashFunc, unlock func(), err error) {
	unlock = func() {}
	if opts.Registry == nil {
		return time.Time{}, "", nil, unlock, errors.New("未注册任何供应商")
	}
	now = opts.Now
	if now.IsZero() {
		now = time.Now()
	}
	compDir, err = opts.Config.ComputerDir()
	if err != nil {
		return time.Time{}, "", nil, unlock, err
	}
	if !dryRun && !opts.SkipLock && opts.SupportDir != "" {
		lock, lErr := osutil.AcquireFileLock(filepath.Join(opts.SupportDir, "备份.lock"))
		if lErr != nil {
			return time.Time{}, "", nil, unlock, lErr
		}
		unlock = func() { _ = lock.Unlock() }
	}
	if trashFn == nil {
		trashFn = osutil.MoveToTrash
	}
	return now, compDir, trashFn, unlock, nil
}

func CleanWithMode(opts Options, dryRun, respectAuto bool, trashFn osutil.TrashFunc) (CleanResult, error) {
	res := CleanResult{Errors: []string{}}
	now, compDir, trashFn, unlock, err := prepareClean(opts, dryRun, trashFn)
	if err != nil {
		return res, err
	}
	defer unlock()

	for _, p := range opts.Registry.All() {
		if !p.Caps().CanAutoCleanOrigin {
			continue
		}
		enabled, appDays := opts.Config.CleanSetting(p.Caps().SecondaryClean)
		if respectAuto && !enabled {
			continue
		}
		appDir := filepath.Join(compDir, string(p.Source()))
		cands := p.AutoDeleteCandidates(appDir, appDays, now)
		if dryRun {
			for _, c := range cands {
				res.Files++
				res.Bytes += c.Bytes
			}
			continue
		}
		rec := LoadRecord(filepath.Join(appDir, "备份记录.json"))
		var removedIDs []string
		for _, c := range cands {
			if checker, ok := p.(provider.SessionOpenChecker); ok && checker.IsSessionOpen(p.SessionIDFromPath(c.Original)) {
				continue
			}
			subDir := strings.TrimSuffix(c.Original, filepath.Ext(c.Original))
			subBacked := true
			if st, err := os.Stat(subDir); err == nil && st.IsDir() {
				relPrefix := strings.TrimSuffix(c.Rel, filepath.Ext(c.Rel)) + "/"
				_ = filepath.WalkDir(subDir, func(fp string, d os.DirEntry, wErr error) error {
					if wErr == nil && !d.IsDir() && filepath.Ext(d.Name()) == ".jsonl" {
						if relSub, rErr := filepath.Rel(subDir, fp); rErr == nil {
							if _, ok := rec.Files[filepath.ToSlash(relPrefix+relSub)]; !ok {
								subBacked = false
							}
						}
					}
					return nil
				})
			}
			if !subBacked {
				continue
			}
			if _, err := trashFn(c.Original); err != nil {
				res.Errors = append(res.Errors, fmt.Sprintf("%s: %v", c.Rel, err))
				continue
			}
			if st, err := os.Stat(subDir); err == nil && st.IsDir() {
				_, _ = trashFn(subDir)
			}
			res.Files++
			res.Bytes += c.Bytes
			removedIDs = append(removedIDs, p.SessionIDFromPath(c.Original))
		}
		if len(removedIDs) > 0 {
			_ = p.AfterDeleteOrigin(removedIDs)
		}
	}
	return res, nil
}

var cleanMediaExts = map[string]bool{".jpg": true, ".jpeg": true, ".png": true, ".gif": true, ".webp": true, ".heic": true, ".pdf": true}

// CleanExpired 执行存量备份到期二次瘦身（对齐旧版 EchoClean）：
// 1. JSONL 备份超过保留期且值得重写（节省 >= 1MB 或 >= 10%）时，将原备份移入废纸篓并替换为二次瘦身文件；
// 2. 备份中的媒体附件或 tool-results 文本文件超过保留期时移入废纸篓。
func CleanExpired(opts Options, dryRun, force bool, trashFn osutil.TrashFunc) (CleanResult, error) {
	res := CleanResult{Errors: []string{}}
	now, compDir, trashFn, unlock, err := prepareClean(opts, dryRun, trashFn)
	if err != nil {
		return res, err
	}
	defer unlock()
	if _, err := os.Stat(compDir); err != nil {
		return res, nil
	}

	policy := policyOf(opts.Config, now)
	track := loadCleanTrack(compDir)
	samePolicy := !force && track.Policy == policy.Key()
	nextTrack := cleanTrackDoc{Policy: policy.Key(), Files: map[string]cleanTrackEntry{}}
	appendMap, appendDirty := loadAppendMap(opts.SupportDir), false
	nowSec := float64(now.UnixNano()) / 1e9

	worth := func(oldBytes, newBytes int64) bool {
		saved := oldBytes - newBytes
		return saved > 0 && (saved >= 1<<20 || float64(saved) >= float64(oldBytes)*0.1)
	}
	fileExpired := func(days int, mtime float64) bool {
		if days < 0 {
			return false
		}
		if days == 0 {
			return true
		}
		return nowSec-mtime > float64(days)*86400
	}

	for _, p := range opts.Registry.All() {
		appDir := filepath.Join(compDir, string(p.Source()))
		if st, err := os.Stat(appDir); err != nil || !st.IsDir() {
			continue
		}
		hook := slim.HookOf(p)
		_ = filepath.WalkDir(appDir, func(full string, d os.DirEntry, wErr error) error {
			if wErr != nil || d.IsDir() || !d.Type().IsRegular() || strings.HasPrefix(d.Name(), ".") {
				return nil
			}
			relApp, err := filepath.Rel(appDir, full)
			if err != nil {
				return nil
			}
			relSlash := osutil.NormalizeSep(relApp)
			if relSlash == "备份记录.json" || relSlash == "移动记录.json" || relSlash == "session_index.jsonl" {
				return nil
			}
			st, ok := provider.FileStampOf(full)
			if !ok {
				return nil
			}
			ext := strings.ToLower(filepath.Ext(d.Name()))
			if ext == ".jsonl" {
				relComp := string(p.Source()) + "/" + relSlash
				if samePolicy {
					if prev, has := track.Files[relComp]; has && prev.Size == st.Size && parseExpiryVal(prev.Next) > nowSec {
						nextTrack.Files[relComp] = prev
						return nil
					}
				}
				trial, sErr := slim.SlimFile(full, "", policy, 0, nil, hook)
				if sErr != nil {
					return nil
				}
				if !worth(st.Size, trial.BytesOut) {
					nextTrack.Files[relComp] = cleanTrackEntry{Next: formatExpiryVal(trial.NextExpiry), Size: st.Size}
					return nil
				}
				if dryRun {
					res.Files++
					res.Bytes += st.Size - trial.BytesOut
					return nil
				}
				tmp := filepath.Join(filepath.Dir(full), fmt.Sprintf(".%s.%d.clean-tmp", d.Name(), time.Now().UnixNano()))
				s2, sErr := slim.SlimFile(full, tmp, policy, 0, nil, hook)
				if sErr != nil {
					_ = os.Remove(tmp)
					res.Errors = append(res.Errors, fmt.Sprintf("%s: %v", relComp, sErr))
					return nil
				}
				if _, rErr := osutil.ReplaceWithRollback(tmp, full, trashFn); rErr != nil {
					_ = os.Remove(tmp)
					res.Errors = append(res.Errors, fmt.Sprintf("%s: %v", relComp, rErr))
					return nil
				}
				mt := time.Unix(0, int64(st.Mtime*1e9))
				_ = os.Chtimes(full, mt, mt)
				nextTrack.Files[relComp] = cleanTrackEntry{Next: formatExpiryVal(s2.NextExpiry), Size: s2.BytesOut}
				if _, has := appendMap[full]; has {
					delete(appendMap, full)
					appendDirty = true
				}
				res.Files++
				res.Bytes += st.Size - s2.BytesOut
				return nil
			}
			// 附属媒体文件与 tool-results 文本到期清理
			isMedia := cleanMediaExts[ext] || strings.Contains("/"+relSlash, "/media/")
			isToolTxt := strings.Contains("/"+relSlash, "/tool-results/") && !isMedia
			if (isMedia && fileExpired(opts.Config.KeepMedia, st.Mtime)) || (isToolTxt && fileExpired(opts.Config.KeepToolResult, st.Mtime)) {
				if dryRun {
					res.Files++
					res.Bytes += st.Size
				} else if _, tErr := trashFn(full); tErr == nil {
					res.Files++
					res.Bytes += st.Size
				} else {
					res.Errors = append(res.Errors, fmt.Sprintf("%s: %v", relSlash, tErr))
				}
			}
			return nil
		})
	}

	if !dryRun {
		saveCleanTrack(compDir, nextTrack)
		if appendDirty {
			saveAppendMap(opts.SupportDir, appendMap)
		}
	}
	return res, nil
}
