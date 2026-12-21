package claude

import (
	"encoding/json"
	"errors"
	"fmt"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// --- 存活探测、改名、恢复、删除、移动与记忆迁移 ---

func IsActive(path string) bool                  { return provider.IsFileActive(path) }
func (p *Provider) IsSessionOpen(id string) bool { return p.isOpen(id) }
func (p *Provider) isOpen(sessionID string) bool {
	if p.OpenCheck != nil {
		return p.OpenCheck(sessionID)
	}
	entries, err := os.ReadDir(p.sessionsDir())
	if err != nil {
		return false
	}
	for _, e := range entries {
		if !e.IsDir() && strings.HasSuffix(e.Name(), ".json") {
			if raw, err := os.ReadFile(filepath.Join(p.sessionsDir(), e.Name())); err == nil {
				var obj struct {
					SessionID string `json:"sessionId"`
					PID       int    `json:"pid"`
				}
				if json.Unmarshal(raw, &obj) == nil && obj.SessionID == sessionID && obj.PID > 1 && osutil.ProcessAlive(obj.PID) {
					return true
				}
			}
		}
	}
	return false
}

func AppendTitle(path, sessionID, title string) error {
	if !provider.ValidSessionID(sessionID) {
		return fmt.Errorf("非法的会话编号：%q", sessionID)
	}
	t := strings.TrimSpace(title)
	if t == "" {
		return errors.New("标题不能为空")
	}
	f, err := os.OpenFile(path, os.O_RDWR|os.O_APPEND, 0)
	if err != nil {
		return err
	}
	defer f.Close()
	if st, err := f.Stat(); err != nil {
		return err
	} else if st.Size() > 0 {
		var last [1]byte
		if _, err := f.ReadAt(last[:], st.Size()-1); err != nil || last[0] != '\n' {
			return errors.New("会话正在写入，稍后再试")
		}
	}
	line := fmt.Sprintf(`{"type":"custom-title","customTitle":%s,"sessionId":%s}`+"\n", jsonl.JSONString(t), jsonl.JSONString(sessionID))
	if _, err := io.WriteString(f, line); err != nil {
		return fmt.Errorf("没有写完，请再试一次：%w", err)
	}
	side := filepath.Join(strings.TrimSuffix(path, filepath.Ext(path)), "custom-title.json")
	if _, err := os.Stat(side); err == nil {
		_ = osutil.WriteFileAtomic(side, []byte(fmt.Sprintf(`{"customTitle":%s}`, jsonl.JSONString(t))), 0o600)
	}
	return nil
}

func (p *Provider) Rename(s provider.Session, title string) error {
	orig := p.OriginalPath(s)
	if orig == "" {
		orig = p.FindOriginSession(s.SessionID)
	}
	if orig == "" {
		return errors.New("只能修改本机仍存在的会话标题")
	}
	return AppendTitle(orig, s.SessionID, title)
}

func (p *Provider) MessageIDs(path string) (map[string]bool, error) {
	ids := map[string]bool{}
	err := jsonl.EachLine(path, 0, func(line []byte) error {
		b := jsonl.TrimLine(line)
		if _, isMsg := p.StorageKind(b); isMsg {
			var d struct {
				UUID string `json:"uuid"`
			}
			if json.Unmarshal(b, &d) == nil && d.UUID != "" {
				ids[d.UUID] = true
			}
		}
		return nil
	})
	return ids, err
}

func stageClaude(src, destDir, id string) (tmpFile, tmpSub string, err error) {
	if err := os.MkdirAll(destDir, 0o755); err != nil {
		return "", "", err
	}
	tmpFile, tmpSub = filepath.Join(destDir, "."+id+".jsonl.echo-tmp"), filepath.Join(destDir, "."+id+".echo-tmp")
	_ = os.Remove(tmpFile)
	_ = os.RemoveAll(tmpSub)
	cleanup := func() { _ = os.Remove(tmpFile); _ = os.RemoveAll(tmpSub) }

	srcSub := strings.TrimSuffix(src, filepath.Ext(src))
	hasSub := false
	if st, err := os.Stat(srcSub); err == nil && st.IsDir() {
		hasSub = true
		if err := osutil.CopyDir(srcSub, tmpSub); err != nil {
			cleanup()
			return "", "", err
		}
	}
	if err := osutil.CopyFile(src, tmpFile); err != nil {
		cleanup()
		return "", "", err
	}
	stA, errA := os.Stat(src)
	stB, errB := os.Stat(tmpFile)
	if errA != nil || errB != nil || stA.Size() != stB.Size() {
		cleanup()
		return "", "", errors.New("复制会话没有完成，请重试")
	}
	if !hasSub {
		tmpSub = ""
	}
	return tmpFile, tmpSub, nil
}

func (p *Provider) RestoreToLocal(s provider.Session, targetDir string, now time.Time) (string, error) {
	if !provider.ValidSessionID(s.SessionID) {
		return "", fmt.Errorf("非法的会话编号：%q", s.SessionID)
	}
	if u := p.FindOriginSession(s.SessionID); u != "" {
		return "", fmt.Errorf("本机已有此会话（%s），不再新写一份", filepath.Base(filepath.Dir(u)))
	}
	encName := ProjectDirName(osutil.ResolvePath(osutil.ExpandTilde(targetDir)))
	if len(encName) > 200 {
		return "", errors.New("文件夹路径过长，无法恢复")
	}
	destDir, err := osutil.SafeJoin(p.OriginDir(), encName)
	if err != nil {
		return "", err
	}
	destFile, err := osutil.SafeJoin(destDir, s.SessionID+".jsonl")
	if err != nil {
		return "", err
	}
	tmpFile, tmpSub, err := stageClaude(s.Path, destDir, s.SessionID)
	if err != nil {
		return "", err
	}
	if tmpSub != "" {
		subDest := filepath.Join(destDir, s.SessionID)
		if _, err := os.Stat(subDest); err == nil {
			_ = os.RemoveAll(tmpSub)
		} else if err := os.Rename(tmpSub, subDest); err != nil {
			_ = os.Remove(tmpFile)
			_ = os.RemoveAll(tmpSub)
			return "", err
		}
	}
	if err := os.Rename(tmpFile, destFile); err != nil {
		_ = os.Remove(tmpFile)
		return "", err
	}
	_ = os.Chtimes(destFile, now, now)
	return destFile, nil
}

func (p *Provider) ReplaceLocal(s provider.Session, localPath string, trashFn osutil.TrashFunc, now time.Time) (string, error) {
	if !provider.ValidSessionID(s.SessionID) {
		return "", fmt.Errorf("非法的会话编号：%q", s.SessionID)
	}
	if p.isOpen(s.SessionID) {
		return "", errors.New("此会话正在打开中，请先关闭再恢复")
	}
	if IsActive(localPath) {
		return "", errors.New("此会话 2 分钟内还有写入，请稍后再恢复")
	}
	tmpFile, tmpSub, err := stageClaude(s.Path, filepath.Dir(localPath), s.SessionID)
	if err != nil {
		return "", err
	}
	if trashFn == nil {
		trashFn = osutil.MoveToTrash
	}
	subLocal := strings.TrimSuffix(localPath, filepath.Ext(localPath))
	var trashedSub string
	if st, err := os.Stat(subLocal); err == nil && st.IsDir() && tmpSub != "" {
		if ts, err := trashFn(subLocal); err != nil {
			_ = os.Remove(tmpFile)
			_ = os.RemoveAll(tmpSub)
			return "", err
		} else {
			trashedSub = ts
		}
		if err := os.Rename(tmpSub, subLocal); err != nil {
			_ = os.Rename(trashedSub, subLocal)
			_ = os.Remove(tmpFile)
			_ = os.RemoveAll(tmpSub)
			return "", err
		}
	} else if tmpSub != "" {
		_ = os.RemoveAll(tmpSub)
	}
	if _, err := osutil.ReplaceWithRollback(tmpFile, localPath, trashFn); err != nil {
		_ = os.Remove(tmpFile)
		if trashedSub != "" {
			_ = os.RemoveAll(subLocal)
			_ = os.Rename(trashedSub, subLocal)
		}
		return "", err
	}
	_ = os.Chtimes(localPath, now, now)
	return localPath, nil
}

func (p *Provider) DeletePaths(s provider.Session, original string, isMine bool) provider.DeletePaths {
	rel := filepath.Base(filepath.Dir(s.Path)) + "/" + filepath.Base(s.Path)
	var rec string
	if isMine {
		rec = filepath.Join(filepath.Dir(filepath.Dir(filepath.Dir(s.Path))), "备份记录.json")
	}
	return provider.DeletePaths{Original: original, Backup: s.Path, Record: rec, Rel: rel}
}

func (p *Provider) AutoDeleteCandidates(appDir string, days int, now time.Time) []provider.AutoDeleteCandidate {
	recorded := provider.LoadRecordedStamps(appDir)
	if len(recorded) == 0 {
		return nil
	}
	root := p.OriginDir()
	projDirs, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	var out []provider.AutoDeleteCandidate
	cutoff := float64(days) * 86400
	for _, pd := range projDirs {
		if !pd.IsDir() || strings.HasPrefix(pd.Name(), ".") {
			continue
		}
		files, _ := os.ReadDir(filepath.Join(root, pd.Name()))
		for _, f := range files {
			if f.IsDir() || !strings.HasSuffix(f.Name(), ".jsonl") {
				continue
			}
			full, rel := filepath.Join(root, pd.Name(), f.Name()), pd.Name()+"/"+f.Name()
			st, ok := provider.FileStampOf(full)
			if !ok || float64(now.Unix())-st.Mtime <= cutoff || IsActive(full) || recorded[rel] != st {
				continue
			}
			if _, err := os.Stat(filepath.Join(appDir, "projects", rel)); err != nil {
				continue
			}
			if p.isOpen(strings.TrimSuffix(f.Name(), ".jsonl")) {
				continue
			}
			out = append(out, provider.AutoDeleteCandidate{Original: full, Rel: rel, Bytes: st.Size})
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Rel < out[j].Rel })
	return out
}

func (p *Provider) ScanOriginByCWD(from, fromPrefix, myComputer string) []provider.Session {
	root := p.OriginDir()
	dirs, err := os.ReadDir(root)
	if err != nil {
		return nil
	}
	var out []provider.Session
	for _, d := range dirs {
		if !d.IsDir() || strings.HasPrefix(d.Name(), ".") {
			continue
		}
		files, _ := os.ReadDir(filepath.Join(root, d.Name()))
		for _, f := range files {
			if f.IsDir() || !strings.HasSuffix(f.Name(), ".jsonl") {
				continue
			}
			full := filepath.Join(root, d.Name(), f.Name())
			sid := strings.TrimSuffix(f.Name(), ".jsonl")
			if !provider.ValidSessionID(sid) {
				continue
			}
			meta, err := p.ReadMeta(full)
			if err != nil || meta.CWD == "" {
				continue
			}
			if provider.MatchCWD(meta.CWD, from, fromPrefix) {
				st, _ := provider.FileStampOf(full)
				out = append(out, provider.Session{Path: full, SessionID: sid, Computer: myComputer, App: p.Source(), Size: st.Size, Mtime: st.Mtime, Meta: meta})
			}
		}
	}
	return out
}

func (p *Provider) MoveOriginSessions(list []provider.Session, targetDir, appBackupDir string) ([]provider.Session, error) {
	enc := ProjectDirName(osutil.ResolvePath(osutil.ExpandTilde(targetDir)))
	if len(enc) > 200 {
		return nil, errors.New("文件夹路径过长，无法移动")
	}
	var done []provider.Session
	var firstErr error
	renamedRels := map[string]string{}

	for _, s := range list {
		orig := p.OriginalPath(s)
		if orig == "" {
			orig = p.FindOriginSession(s.SessionID)
		}
		if orig != "" {
			if IsActive(orig) || p.isOpen(s.SessionID) {
				if firstErr == nil {
					firstErr = fmt.Errorf("「%s」正在使用，请结束后重试", s.DisplayTitle())
				}
				continue
			}
			newOrigDir, err := osutil.SafeJoin(p.OriginDir(), enc)
			if err != nil {
				if firstErr == nil {
					firstErr = err
				}
				continue
			}
			newOrig := filepath.Join(newOrigDir, s.SessionID+".jsonl")
			if osutil.ResolvePath(orig) != osutil.ResolvePath(newOrig) {
				if _, err := os.Stat(newOrig); err == nil {
					if firstErr == nil {
						firstErr = errors.New("新位置已有此会话")
					}
					continue
				}
				if err := os.MkdirAll(newOrigDir, 0o755); err != nil {
					if firstErr == nil {
						firstErr = err
					}
					continue
				}
				if err := os.Rename(orig, newOrig); err != nil {
					if firstErr == nil {
						firstErr = err
					}
					continue
				}
				oldSub := strings.TrimSuffix(orig, filepath.Ext(orig))
				if st, err := os.Stat(oldSub); err == nil && st.IsDir() {
					_ = os.Rename(oldSub, filepath.Join(newOrigDir, s.SessionID))
				}
			}
		}
		// 同步迁移本机备份目录中的项目文件夹路径与备份记录键名
		if appBackupDir != "" && s.Path != "" && strings.HasPrefix(osutil.ResolvePath(s.Path), osutil.NormalizedPrefix(appBackupDir)) {
			oldEnc := filepath.Base(filepath.Dir(s.Path))
			if oldEnc != enc {
				if newBakDir, err := osutil.SafeJoin(filepath.Join(appBackupDir, "projects"), enc); err == nil {
					_ = os.MkdirAll(newBakDir, 0o755)
					newBak := filepath.Join(newBakDir, filepath.Base(s.Path))
					if _, err := os.Stat(newBak); errors.Is(err, os.ErrNotExist) {
						if os.Rename(s.Path, newBak) == nil {
							oldSub := strings.TrimSuffix(s.Path, filepath.Ext(s.Path))
							if st, err := os.Stat(oldSub); err == nil && st.IsDir() {
								_ = os.Rename(oldSub, filepath.Join(newBakDir, s.SessionID))
							}
							renamedRels[oldEnc+"/"+s.SessionID] = enc + "/" + s.SessionID
							s.Path = newBak
						}
					}
				}
			}
		}
		done = append(done, s)
	}
	if len(renamedRels) > 0 && appBackupDir != "" {
		rewriteBackupRecordRels(appBackupDir, renamedRels)
	}
	return done, firstErr
}

func rewriteBackupRecordRels(appDir string, prefixMap map[string]string) {
	recPath := filepath.Join(appDir, "备份记录.json")
	raw, err := os.ReadFile(recPath)
	if err != nil {
		return
	}
	var doc map[string]any
	if json.Unmarshal(raw, &doc) != nil {
		return
	}
	files, _ := doc["files"].(map[string]any)
	if len(files) == 0 {
		return
	}
	changed := false
	for k, v := range files {
		for oldPfx, newPfx := range prefixMap {
			if k == oldPfx+".jsonl" || strings.HasPrefix(k, oldPfx+"/") {
				nk := newPfx + strings.TrimPrefix(k, oldPfx)
				files[nk] = v
				delete(files, k)
				changed = true
				break
			}
		}
	}
	if changed {
		if out, err := json.MarshalIndent(doc, "", "  "); err == nil {
			_ = osutil.WriteFileAtomic(recPath, append(out, '\n'), 0o600)
		}
	}
}

func (p *Provider) PlanProjectMeta(from, to string) ([]provider.ProjectMetaPlan, []string) {
	oldMem := filepath.Join(p.OriginDir(), ProjectDirName(from), "memory")
	st, err := os.Stat(oldMem)
	if err != nil || !st.IsDir() {
		return nil, nil
	}
	newMem := filepath.Join(p.OriginDir(), ProjectDirName(to), "memory")
	plan := provider.ProjectMetaPlan{From: oldMem, To: newMem, Whole: true}
	if st2, err := os.Stat(newMem); err == nil && st2.IsDir() {
		plan.Whole = false
		_ = filepath.WalkDir(oldMem, func(src string, d os.DirEntry, wErr error) error {
			if wErr == nil && !d.IsDir() {
				if rel, err := filepath.Rel(oldMem, src); err == nil {
					if _, err := os.Stat(filepath.Join(newMem, rel)); err == nil {
						plan.Conflicts = append(plan.Conflicts, rel)
					}
				}
			}
			return nil
		})
	}
	return []provider.ProjectMetaPlan{plan}, nil
}

func (p *Provider) MoveProjectMeta(from, to string) (int, []string, error) {
	plans, _ := p.PlanProjectMeta(from, to)
	if len(plans) == 0 {
		return 0, nil, nil
	}
	pl := plans[0]
	if err := os.MkdirAll(filepath.Dir(pl.To), 0o755); err != nil {
		return 0, nil, err
	}
	if pl.Whole {
		if err := os.Rename(pl.From, pl.To); err != nil {
			return 0, nil, err
		}
		return 1, nil, nil
	}
	moved := 0
	_ = filepath.WalkDir(pl.From, func(src string, d os.DirEntry, wErr error) error {
		if wErr != nil || d.IsDir() {
			return nil
		}
		rel, err := filepath.Rel(pl.From, src)
		if err != nil {
			return nil
		}
		dst := filepath.Join(pl.To, rel)
		if _, err := os.Stat(dst); err == nil {
			return nil
		}
		_ = os.MkdirAll(filepath.Dir(dst), 0o755)
		if os.Rename(src, dst) == nil || osutil.CopyFile(src, dst) == nil {
			moved++
		}
		return nil
	})
	return moved, pl.Conflicts, nil
}
