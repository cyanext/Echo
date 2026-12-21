// Package storage 按需计算本机原文件占用与备份占用（分应用/分电脑），严格对齐 GET /api/storage 契约。
package storage

import (
	"bytes"
	"encoding/json"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/provider"
)

type AppOriginUsage struct {
	App            string `json:"app"`
	Name           string `json:"name"`
	Bytes          int64  `json:"bytes"`
	Sessions       int    `json:"sessions"`
	CleanableBytes int64  `json:"cleanableBytes"`
	CleanableCount int    `json:"cleanableCount"`
}

type OriginSummary struct {
	TotalBytes int64            `json:"totalBytes"`
	ByApp      []AppOriginUsage `json:"byApp"`
}

type AppBackupUsage struct {
	App      string `json:"app"`
	Name     string `json:"name"`
	Bytes    int64  `json:"bytes"`
	Sessions int    `json:"sessions"`
}

type ComputerBackupUsage struct {
	Computer string `json:"computer"`
	Bytes    int64  `json:"bytes"`
	Sessions int    `json:"sessions"`
}

type KindUsage struct {
	Kind  string `json:"kind"`
	Label string `json:"label"`
	Bytes int64  `json:"bytes"`
}

type BackupSummary struct {
	TotalBytes int64                 `json:"totalBytes"`
	ByApp      []AppBackupUsage      `json:"byApp"`
	ByComputer []ComputerBackupUsage `json:"byComputer"`
	ByKind     []KindUsage           `json:"byKind"`
	Dir        string                `json:"dir"`
}

type Summary struct {
	Origin         OriginSummary `json:"origin"`
	Backup         BackupSummary `json:"backup"`
	CleanDays      int           `json:"cleanDays"`
	CleanDaysCodex int           `json:"cleanDaysCodex"`
	AutoClean      bool          `json:"autoClean"`
	AutoCleanCodex bool          `json:"autoCleanCodex"`
}

var kindMeta = []struct {
	id, label string
	kind      provider.StorageKind
}{
	{"message", "对话消息", provider.StorageMessage},
	{"toolUse", "工具调用", provider.StorageToolUse},
	{"toolResult", "工具结果", provider.StorageToolResult},
	{"thinking", "思考过程", provider.StorageThinking},
	{"system", "系统记录", provider.StorageSystem},
	{"media", "图片和文件", ""},
}

var storageKindToID = map[provider.StorageKind]string{
	provider.StorageMessage:    "message",
	provider.StorageToolUse:    "toolUse",
	provider.StorageToolResult: "toolResult",
	provider.StorageThinking:   "thinking",
	provider.StorageSystem:     "system",
}

type storageCacheEntry struct {
	Size  int64            `json:"size"`
	Mtime float64          `json:"mtime"`
	Kinds map[string]int64 `json:"kinds"`
}

func InspectConfigWithCache(indexDBPath string, cfg config.Config, reg *provider.Registry) Summary {
	days := cfg.CleanDays
	if days <= 0 {
		days = 30
	}
	days2 := cfg.CleanDaysCodex
	if days2 <= 0 {
		days2 = 30
	}
	res := Summary{
		Origin:         OriginSummary{ByApp: []AppOriginUsage{}},
		Backup:         BackupSummary{ByApp: []AppBackupUsage{}, ByComputer: []ComputerBackupUsage{}, ByKind: []KindUsage{}, Dir: cfg.BackupDir},
		CleanDays:      days,
		CleanDaysCodex: days2,
		AutoClean:      cfg.AutoClean,
		AutoCleanCodex: cfg.AutoCleanCodex,
	}
	if reg == nil {
		return res
	}
	now := time.Now()
	appBackupMap := map[provider.Source]*AppBackupUsage{}
	for _, p := range reg.All() {
		origUsage := AppOriginUsage{App: string(p.Source()), Name: p.Display().Title}
		if st := p.OriginStorage(); st != nil {
			origUsage.Bytes, origUsage.Sessions = st.Bytes, st.Sessions
			res.Origin.TotalBytes += st.Bytes
		}
		if p.Caps().CanAutoCleanOrigin && cfg.BackupDir != "" && cfg.ComputerName != "" {
			_, appDays := cfg.CleanSetting(p.Caps().SecondaryClean)
			cands := p.AutoDeleteCandidates(filepath.Join(cfg.BackupDir, cfg.ComputerName, string(p.Source())), appDays, now)
			origUsage.CleanableCount = len(cands)
			for _, c := range cands {
				origUsage.CleanableBytes += c.Bytes
			}
		}
		res.Origin.ByApp = append(res.Origin.ByApp, origUsage)
		appBackupMap[p.Source()] = &AppBackupUsage{App: string(p.Source()), Name: p.Display().Title}
	}
	kindTotals := map[string]int64{}
	var cacheMap map[string]string
	dirtyCache := map[string]string{}
	if indexDBPath != "" {
		if sqlDB, err := index.Open(indexDBPath, false); err == nil {
			defer sqlDB.Close()
			cacheMap = index.CacheAll(sqlDB, "storage")
			defer func() {
				if len(dirtyCache) > 0 {
					_ = index.CacheUpsertBatch(sqlDB, "storage", dirtyCache)
				}
			}()
		}
	}
	nBase64, nBase64Key := []byte(";base64,"), []byte(`"base64"`)
	if cfg.BackupDir != "" {
		if compDirs, err := os.ReadDir(cfg.BackupDir); err == nil {
			for _, cd := range compDirs {
				if !cd.IsDir() || provider.IsNonComputerDir(cd.Name()) {
					continue
				}
				compPath := filepath.Join(cfg.BackupDir, cd.Name())
				compUsage, hasAppDir := ComputerBackupUsage{Computer: cd.Name()}, false
				for _, p := range reg.All() {
					appDir := filepath.Join(compPath, string(p.Source()))
					if st, err := os.Stat(appDir); err != nil || !st.IsDir() {
						continue
					}
					hasAppDir = true
					sessFiles := p.ScanBackupFiles(filepath.Join(appDir, p.SessionsFolder()))
					b, sc := dirSize(appDir), len(sessFiles)
					compUsage.Bytes, compUsage.Sessions = compUsage.Bytes+b, compUsage.Sessions+sc
					res.Backup.TotalBytes += b
					if ab := appBackupMap[p.Source()]; ab != nil {
						ab.Bytes, ab.Sessions = ab.Bytes+b, ab.Sessions+sc
					}
					// 按内容类型粗统计当前电脑的备份（命中 SQLite cache 毫秒级完成，iCloud 占位自动降级用缓存）
					if cd.Name() == cfg.ComputerName {
						for _, bf := range sessFiles {
							var entry storageCacheEntry
							hasC := cacheMap != nil && json.Unmarshal([]byte(cacheMap[bf.Path]), &entry) == nil
							if hasC && entry.Size == bf.Stamp.Size && math.Abs(entry.Mtime-bf.Stamp.Mtime) < 0.01 {
								for k, v := range entry.Kinds {
									kindTotals[k] += v
								}
								continue
							}
							counts := map[string]int64{}
							if !strings.HasSuffix(bf.Path, ".jsonl") {
								counts["media"] = bf.Stamp.Size
							} else {
								err := jsonl.EachLine(bf.Path, 0, func(line []byte) error {
									tb := jsonl.TrimLine(line)
									sk, isMsg := p.StorageKind(tb)
									k := storageKindToID[sk]
									if k == "" {
										k = "system"
									}
									if !isMsg && (bytes.Contains(tb, nBase64) || bytes.Contains(tb, nBase64Key)) {
										k = "media"
									}
									counts[k] += int64(len(line))
									return nil
								})
								if err != nil && hasC {
									counts = entry.Kinds
								}
							}
							for k, v := range counts {
								kindTotals[k] += v
							}
							if cacheMap != nil && len(counts) > 0 {
								if raw, err := json.Marshal(storageCacheEntry{Size: bf.Stamp.Size, Mtime: bf.Stamp.Mtime, Kinds: counts}); err == nil {
									dirtyCache[bf.Path] = string(raw)
								}
							}
						}
					}
				}
				if hasAppDir {
					compUsage.Bytes += dirSize(filepath.Join(compPath, "git"))
					res.Backup.ByComputer = append(res.Backup.ByComputer, compUsage)
				}
			}
		}
	}
	for _, km := range kindMeta {
		res.Backup.ByKind = append(res.Backup.ByKind, KindUsage{Kind: km.id, Label: km.label, Bytes: kindTotals[km.id]})
	}
	for _, p := range reg.All() {
		if ab := appBackupMap[p.Source()]; ab != nil {
			res.Backup.ByApp = append(res.Backup.ByApp, *ab)
		}
	}
	sort.Slice(res.Backup.ByComputer, func(i, j int) bool { return res.Backup.ByComputer[i].Bytes > res.Backup.ByComputer[j].Bytes })
	return res
}

func dirSize(root string) int64 {
	var total int64
	_ = filepath.WalkDir(root, func(_ string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() && d.Type().IsRegular() {
			if info, err := d.Info(); err == nil {
				total += info.Size()
			}
		}
		return nil
	})
	return total
}
