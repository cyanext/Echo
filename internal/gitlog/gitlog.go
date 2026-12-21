// Package gitlog 只读采集本机 Git 仓库提交并写入备份目录/<电脑名>/git/。
package gitlog

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
)

const FormatVersion = 1

type Item struct {
	H string `json:"h"`
	D string `json:"d"`
	S string `json:"s"`
	A int    `json:"a"`
	R int    `json:"r"`
}

type Record struct {
	Version int    `json:"version"`
	Root    string `json:"root"`
	Project string `json:"project"`
	Path    string `json:"path"`
	Updated string `json:"updated"`
	Commits []Item `json:"commits"`
}

type LoadedRecord struct {
	Computer string
	Record   Record
}

func Dir(computerDir string) string { return filepath.Join(computerDir, "git") }
func FilePath(computerDir, rootHash string) string {
	if len(rootHash) > 12 {
		rootHash = rootHash[:12]
	}
	return filepath.Join(Dir(computerDir), rootHash+".json")
}
func HalfYearAgo(now time.Time) string { return now.AddDate(0, -6, 0).Format("2006-01-02") }

func IsTempDir(path string) bool {
	norm := osutil.NormalizeSep(filepath.Clean(path))
	for _, pfx := range []string{"/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"} {
		if strings.HasPrefix(norm, pfx) {
			return true
		}
	}
	if tmp := os.TempDir(); tmp != "" {
		tNorm := strings.TrimRight(osutil.NormalizeSep(filepath.Clean(tmp)), "/") + "/"
		if strings.HasPrefix(norm+"/", tNorm) {
			return true
		}
	}
	return false
}

func runGit(args ...string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "git", args...).Output()
	if err != nil {
		return ""
	}
	return string(out)
}

func RepoRootHash(repo string) string {
	var roots []string
	for _, line := range strings.Split(runGit("-C", repo, "rev-list", "--max-parents=0", "HEAD"), "\n") {
		if s := strings.TrimSpace(line); s != "" {
			roots = append(roots, s)
		}
	}
	if len(roots) == 0 {
		return ""
	}
	sort.Strings(roots)
	return roots[0]
}

func ParseLog(raw string) []Item {
	var out []Item
	seen := map[string]bool{}
	for _, rec := range strings.Split(raw, "\x1e") {
		if rec = strings.TrimSpace(rec); rec == "" {
			continue
		}
		lines := strings.Split(rec, "\n")
		head := strings.Split(lines[0], "\x1f")
		if len(head) < 3 {
			continue
		}
		hash := strings.TrimSpace(head[0])
		if hash == "" || seen[hash] {
			continue
		}
		seen[hash] = true
		item := Item{H: hash, D: strings.TrimSpace(head[1]), S: strings.TrimSpace(head[2])}
		for _, l := range lines[1:] {
			if parts := strings.SplitN(l, "\t", 3); len(parts) == 3 {
				if a, err := strconv.Atoi(parts[0]); err == nil {
					item.A += a
				}
				if r, err := strconv.Atoi(parts[1]); err == nil {
					item.R += r
				}
			}
		}
		out = append(out, item)
	}
	return out
}

func DiscoverRepos(dirs []string, keepTemp bool) []string {
	found := map[string]bool{}
	for _, d := range dirs {
		if st, err := os.Stat(d); d == "" || err != nil || !st.IsDir() {
			continue
		}
		common := strings.TrimSpace(runGit("-C", d, "rev-parse", "--path-format=absolute", "--git-common-dir"))
		if strings.HasSuffix(common, "/.git") {
			if repo := strings.TrimSuffix(common, "/.git"); keepTemp || !IsTempDir(repo) {
				found[repo] = true
			}
		} else if top := strings.TrimSpace(runGit("-C", d, "rev-parse", "--show-toplevel")); top != "" && (keepTemp || !IsTempDir(top)) {
			found[top] = true
		}
	}
	out := make([]string, 0, len(found))
	for k := range found {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

func Write(dirs []string, computerDir, supportDir string, now time.Time, keepTemp bool) (int, error) {
	if now.IsZero() {
		now = time.Now()
	}
	repos, since := DiscoverRepos(dirs, keepTemp), HalfYearAgo(now)
	type copyInfo struct{ path, refs string }
	groups := map[string][]copyInfo{}
	for _, repo := range repos {
		if root := RepoRootHash(repo); root != "" {
			groups[root] = append(groups[root], copyInfo{path: repo, refs: runGit("-C", repo, "rev-parse", "--all")})
		}
	}
	cachePath, cache := filepath.Join(supportDir, "提交记录缓存.json"), map[string]string{}
	if raw, err := os.ReadFile(cachePath); err == nil {
		_ = json.Unmarshal(raw, &cache)
	}
	if err := os.MkdirAll(Dir(computerDir), 0o755); err != nil {
		return 0, err
	}
	nextCache, wrote, stamp := map[string]string{}, 0, now.UTC().Format(time.RFC3339)
	roots := make([]string, 0, len(groups))
	for r := range groups {
		roots = append(roots, r)
	}
	sort.Strings(roots)

	for _, root := range roots {
		copies := groups[root]
		sort.Slice(copies, func(i, j int) bool {
			if len(copies[i].path) != len(copies[j].path) {
				return len(copies[i].path) < len(copies[j].path)
			}
			return copies[i].path < copies[j].path
		})
		keyParts := []string{since, computerDir}
		for _, c := range copies {
			keyParts = append(keyParts, c.path+"\n"+c.refs)
		}
		key, dst := strings.Join(keyParts, "\n"), FilePath(computerDir, root)
		if cache[root] == key {
			if _, err := os.Stat(dst); err == nil {
				nextCache[root] = key
				continue
			}
		}
		var fresh []Item
		have := map[string]bool{}
		for _, c := range copies {
			rawLog := runGit("-c", "core.quotePath=false", "-C", c.path, "log", "--all", "--no-merges",
				"--since="+since+" 00:00:00", "--date=iso-strict", "--pretty=format:%x1e%H%x1f%aI%x1f%s", "--numstat")
			for _, it := range ParseLog(rawLog) {
				if !have[it.H] {
					have[it.H], fresh = true, append(fresh, it)
				}
			}
		}
		var kept []Item
		if oldRaw, err := os.ReadFile(dst); err == nil {
			var oldRec Record
			if json.Unmarshal(oldRaw, &oldRec) == nil {
				for _, it := range oldRec.Commits {
					if !have[it.H] && len(it.D) >= 10 && it.D[:10] < since {
						kept = append(kept, it)
					}
				}
			}
		}
		allCommits := append(fresh, kept...)
		sort.Slice(allCommits, func(i, j int) bool { return allCommits[i].D > allCommits[j].D })
		rec := Record{Version: FormatVersion, Root: root, Project: filepath.Base(copies[0].path), Path: copies[0].path, Updated: stamp, Commits: allCommits}
		if data, err := json.Marshal(rec); err == nil && osutil.WriteFileAtomic(dst, data, 0o600) == nil {
			nextCache[root], wrote = key, wrote+1
		}
	}
	if supportDir != "" {
		if b, err := json.Marshal(nextCache); err == nil {
			_ = osutil.WriteFileAtomic(cachePath, b, 0o600)
		}
	}
	return wrote, nil
}

func LoadAll(backupRoot string) []LoadedRecord {
	compDirs, err := os.ReadDir(backupRoot)
	if err != nil {
		return nil
	}
	var out []LoadedRecord
	for _, cd := range compDirs {
		if !cd.IsDir() || provider.IsNonComputerDir(cd.Name()) {
			continue
		}
		gDir := Dir(filepath.Join(backupRoot, cd.Name()))
		files, _ := os.ReadDir(gDir)
		for _, f := range files {
			if !f.IsDir() && strings.HasSuffix(f.Name(), ".json") {
				if raw, err := os.ReadFile(filepath.Join(gDir, f.Name())); err == nil {
					var rec Record
					if json.Unmarshal(raw, &rec) == nil {
						out = append(out, LoadedRecord{Computer: cd.Name(), Record: rec})
					}
				}
			}
		}
	}
	return out
}
