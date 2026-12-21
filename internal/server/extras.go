package server

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"github.com/cyanext/echo/internal/move"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
)

const updateRepo = "cyanext/Echo"

func (s *Server) cliInstallStatus() (installed bool, inPath bool) {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return false, false
	}
	link := filepath.Join(home, ".local", "bin", "ech")
	if runtime.GOOS == "windows" {
		link += ".exe"
	}
	if _, err := os.Stat(link); err == nil {
		installed = true
	}
	if _, err := exec.LookPath("ech"); err == nil {
		inPath = true
	}
	return installed, inPath
}

func (s *Server) handleCLIInstall(w http.ResponseWriter, _ *http.Request) {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "无法获取用户主目录")
		return
	}
	exe, err := os.Executable()
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "无法定位当前程序路径："+err.Error())
		return
	}
	binDir := filepath.Join(home, ".local", "bin")
	if err := os.MkdirAll(binDir, 0o755); err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "创建 ~/.local/bin 失败："+err.Error())
		return
	}
	link := filepath.Join(binDir, "ech")
	if runtime.GOOS == "windows" {
		link += ".exe"
		if err := osutil.CopyFile(exe, link); err != nil {
			writeError(w, http.StatusInternalServerError, "INTERNAL", "复制命令行程序失败："+err.Error())
			return
		}
	} else {
		_ = os.Remove(link)
		if err := os.Symlink(exe, link); err != nil {
			writeError(w, http.StatusInternalServerError, "INTERNAL", "创建软链失败："+err.Error())
			return
		}
	}
	var skills []string
	if content := strings.TrimSpace(s.opts.SkillContent); content != "" && s.opts.Registry != nil {
		data := []byte(content + "\n")
		for _, p := range s.opts.Registry.All() {
			dir := p.SkillDir()
			if dir == "" || os.MkdirAll(dir, 0o755) != nil {
				continue
			}
			dst := filepath.Join(dir, "SKILL.md")
			if osutil.WriteFileAtomic(dst, data, 0o644) == nil {
				skills = append(skills, dst)
			}
		}
	}
	installed, inPath := s.cliInstallStatus()
	writeJSON(w, http.StatusOK, map[string]any{
		"ok": true, "bin": link, "skills": skills, "cliInstalled": installed, "cliInPath": inPath,
	})
}

func (s *Server) handleSessionMove(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Paths []string `json:"paths"`
		To    string   `json:"to"`
	}
	if err := decodeJSON(r, &body); err != nil || len(body.Paths) == 0 || strings.TrimSpace(body.To) == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请提供要移动的会话列表与目标文件夹")
		return
	}
	dest := osutil.ResolvePath(osutil.ExpandTilde(body.To))
	cfg, _, _, _ := s.snapshotConfig()
	if err := move.CheckRefusal(dest, dest, "", cfg.BackupDir, s.opts.Registry); err != nil {
		writeError(w, http.StatusBadRequest, "FORBIDDEN_DIR", err.Error())
		return
	}
	byApp := map[provider.Source][]provider.Session{}
	var errs []string
	for _, p := range body.Paths {
		sess, ok := s.findSessionByPath(cfg, p)
		if !ok {
			errs = append(errs, "找不到会话："+p)
			continue
		}
		if sess.Computer != cfg.ComputerName {
			errs = append(errs, "「"+sess.DisplayTitle()+"」来自其他电脑，仅能在本机移动")
			continue
		}
		byApp[sess.App] = append(byApp[sess.App], sess)
	}
	moved := 0
	for app, list := range byApp {
		p, ok := s.opts.Registry.Get(app)
		if !ok {
			continue
		}
		appDir := filepath.Join(cfg.BackupDir, cfg.ComputerName, string(app))
		moves := map[string]string{}
		if p.Caps().CanMoveOrigin {
			done, err := p.MoveOriginSessions(list, dest, appDir)
			if err != nil {
				errs = append(errs, err.Error())
			}
			for _, it := range done {
				moves[it.SessionID] = dest
				moved++
			}
		} else {
			for _, it := range list {
				moves[it.SessionID] = dest
				moved++
			}
		}
		if len(moves) > 0 {
			if err := move.AddMoved(appDir, moves); err != nil {
				errs = append(errs, err.Error())
			}
		}
	}
	if moved == 0 && len(errs) > 0 {
		writeJSON(w, http.StatusConflict, map[string]any{"moved": 0, "error": errs[0], "errors": errs})
		return
	}
	if moved > 0 {
		s.invalidateCache()
		s.broadcastJSON("sessions_changed", map[string]int{"moved": moved})
		s.broadcastJSON("overview_changed", map[string]bool{"changed": true})
	}
	writeJSON(w, http.StatusOK, map[string]any{"moved": moved, "errors": errs})
}

type releaseAsset struct {
	Name string `json:"name"`
	URL  string `json:"browser_download_url"`
}

func parseVersionTag(tag string) string {
	v := strings.TrimSpace(tag)
	v = strings.TrimPrefix(v, "app-")
	v = strings.TrimPrefix(v, "v")
	v = strings.TrimPrefix(v, "V")
	return v
}

func selectUpdateAsset(assets []releaseAsset, goos string) string {
	if goos == "darwin" {
		for _, a := range assets {
			low := strings.ToLower(a.Name)
			if strings.HasSuffix(low, ".zip") && !strings.Contains(low, "win") {
				return a.URL
			}
		}
		return ""
	}
	if goos == "windows" {
		fallback := ""
		for _, a := range assets {
			low := strings.ToLower(a.Name)
			if !strings.Contains(low, "win") {
				continue
			}
			if strings.HasSuffix(low, ".exe") {
				return a.URL
			}
			if fallback == "" && strings.HasSuffix(low, ".zip") {
				fallback = a.URL
			}
		}
		return fallback
	}
	return ""
}

func isNewerSemver(latest, current string) bool {
	parse := func(v string) [3]int {
		v = parseVersionTag(v)
		if i := strings.IndexAny(v, "-+"); i >= 0 {
			v = v[:i]
		}
		parts := strings.Split(v, ".")
		var out [3]int
		for i := 0; i < len(parts) && i < 3; i++ {
			out[i], _ = strconv.Atoi(parts[i])
		}
		return out
	}
	a, b := parse(latest), parse(current)
	for i := 0; i < 3; i++ {
		if a[i] != b[i] {
			return a[i] > b[i]
		}
	}
	return false
}

func (s *Server) handleUpdateCheck(w http.ResponseWriter, _ *http.Request) {
	urlStr := strings.TrimSpace(os.Getenv("ECHO_UPDATE_URL"))
	if urlStr == "" {
		urlStr = "https://api.github.com/repos/" + updateRepo + "/releases/latest"
	}
	req, err := http.NewRequest(http.MethodGet, urlStr, nil)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", err.Error())
		return
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", "Echo")
	resp, err := (&http.Client{Timeout: 15 * time.Second}).Do(req)
	if err != nil {
		writeError(w, http.StatusBadGateway, "NETWORK", "无法连接 GitHub，请稍后再试")
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		writeError(w, http.StatusBadGateway, "NETWORK", fmt.Sprintf("检查更新失败（HTTP %d）", resp.StatusCode))
		return
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		writeError(w, http.StatusBadGateway, "NETWORK", "读取更新信息失败")
		return
	}
	var rel struct {
		TagName string         `json:"tag_name"`
		Body    string         `json:"body"`
		HTMLURL string         `json:"html_url"`
		Assets  []releaseAsset `json:"assets"`
	}
	if json.Unmarshal(raw, &rel) != nil || rel.TagName == "" {
		writeError(w, http.StatusBadGateway, "PARSE", "解析发版信息失败")
		return
	}
	latest := parseVersionTag(rel.TagName)
	cur := parseVersionTag(s.opts.Version)
	assetURL := selectUpdateAsset(rel.Assets, runtime.GOOS)
	htmlURL := rel.HTMLURL
	if htmlURL == "" {
		htmlURL = "https://github.com/" + updateRepo + "/releases"
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"hasUpdate":  isNewerSemver(latest, cur),
		"current":    cur,
		"latest":     latest,
		"notes":      rel.Body,
		"htmlUrl":    htmlURL,
		"assetUrl":   assetURL,
		"canInstall": runtime.GOOS == "darwin" && assetURL != "" && strings.Contains(exePathSafe(), ".app/Contents/"),
	})
}

func exePathSafe() string {
	p, _ := os.Executable()
	return p
}

func (s *Server) handleUpdateInstall(w http.ResponseWriter, r *http.Request) {
	var body struct {
		AssetURL string `json:"assetUrl"`
	}
	if err := decodeJSON(r, &body); err != nil || !strings.HasPrefix(body.AssetURL, "https://") {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "无效的安装包下载地址")
		return
	}
	exe := exePathSafe()
	idx := strings.Index(exe, ".app/Contents/")
	if runtime.GOOS != "darwin" || idx < 0 {
		writeJSON(w, http.StatusOK, map[string]any{"ok": false, "openUrl": "https://github.com/" + updateRepo + "/releases"})
		return
	}
	destApp := exe[:idx+4]
	workDir, err := os.MkdirTemp("", "echo-update-*")
	if err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", err.Error())
		return
	}
	zipPath := filepath.Join(workDir, "update.zip")
	resp, err := (&http.Client{Timeout: 90 * time.Second}).Get(body.AssetURL)
	if err != nil || resp.StatusCode != http.StatusOK {
		_ = os.RemoveAll(workDir)
		writeError(w, http.StatusBadGateway, "DOWNLOAD", "安装包下载失败，请稍后再试")
		return
	}
	f, err := os.Create(zipPath)
	if err == nil {
		_, err = io.Copy(f, io.LimitReader(resp.Body, 256<<20))
		_ = f.Close()
	}
	_ = resp.Body.Close()
	if err != nil {
		_ = os.RemoveAll(workDir)
		writeError(w, http.StatusBadGateway, "DOWNLOAD", "保存安装包失败："+err.Error())
		return
	}
	if out, err := exec.Command("/usr/bin/ditto", "-x", "-k", zipPath, workDir).CombinedOutput(); err != nil {
		_ = os.RemoveAll(workDir)
		writeError(w, http.StatusBadGateway, "UNZIP", "解压安装包失败："+strings.TrimSpace(string(out)))
		return
	}
	entries, _ := os.ReadDir(workDir)
	newApp := ""
	for _, e := range entries {
		if strings.HasSuffix(e.Name(), ".app") {
			newApp = filepath.Join(workDir, e.Name())
			break
		}
	}
	if newApp == "" {
		_ = os.RemoveAll(workDir)
		writeError(w, http.StatusBadGateway, "INVALID", "安装包中未找到应用程序")
		return
	}
	if out, err := exec.Command("/usr/bin/codesign", "--verify", "--deep", "--strict", newApp).CombinedOutput(); err != nil {
		_ = os.RemoveAll(workDir)
		writeError(w, http.StatusBadGateway, "SIGN", "安装包签名校验未通过："+strings.TrimSpace(string(out)))
		return
	}
	// 带失败回滚的安全替换脚本，避免 mv 失败误删现网应用
	script := fmt.Sprintf(`sleep 1
SRC=%q; DEST=%q; BAK="${DEST}.echo-old.$$"; WORK=%q
if mv "$DEST" "$BAK"; then
  if ditto "$SRC" "$DEST"; then
    rm -rf "$BAK" "$WORK"
    open "$DEST"
  else
    rm -rf "$DEST"; mv "$BAK" "$DEST"; rm -rf "$WORK"
  fi
else
  rm -rf "$WORK"
fi
`, newApp, destApp, workDir)
	cmd := exec.Command("/bin/sh", "-c", script)
	if err := cmd.Start(); err != nil {
		_ = os.RemoveAll(workDir)
		writeError(w, http.StatusInternalServerError, "INSTALL", err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "relaunching": true})
}
