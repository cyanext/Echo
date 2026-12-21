package server

import (
	"bytes"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"

	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/osutil"
)

const maxLocalImageBytes int64 = 64 << 20

var (
	secretNameRe = regexp.MustCompile(`(?i)^(\.env(\..*)?|\.?netrc|_netrc|\.npmrc|\.pypirc|id_(rsa|dsa|ecdsa|ed25519)(\.pub)?|.*\.(pem|key|ppk|rdp|p12|pfx|keystore|jks|mobileprovision|kdbx)|\.?credentials(\..*)?|auth\.json|oauth_creds\.json|google_accounts\.json|ntuser\.dat.*)$`)
	secretDirRe  = regexp.MustCompile(`(?i)/(\.ssh|\.gnupg|\.aws|\.kube|\.docker|\.azure|\.gcloud|Keychains|\.password-store|1Password|Cookies|Login Data|Local State)(/|$)`)
	dosReserved  = map[string]bool{
		"CON": true, "PRN": true, "AUX": true, "NUL": true,
		"COM1": true, "COM2": true, "COM3": true, "COM4": true, "COM5": true, "COM6": true, "COM7": true, "COM8": true, "COM9": true,
		"LPT1": true, "LPT2": true, "LPT3": true, "LPT4": true, "LPT5": true, "LPT6": true, "LPT7": true, "LPT8": true, "LPT9": true,
	}
	safeOpenExts = map[string]bool{
		".md": true, ".markdown": true, ".pdf": true,
		".png": true, ".jpg": true, ".jpeg": true, ".gif": true, ".webp": true, ".bmp": true, ".heic": true,
		".doc": true, ".docx": true, ".xls": true, ".xlsx": true, ".ppt": true, ".pptx": true,
		".mp4": true, ".mov": true, ".webm": true, ".m4v": true,
		".mp3": true, ".m4a": true, ".aac": true, ".wav": true, ".ogg": true,
	}
	dangerousOpenExts = map[string]bool{
		".app": true, ".dmg": true, ".pkg": true, ".mpkg": true, ".command": true, ".terminal": true,
		".applescript": true, ".scpt": true, ".scptd": true, ".workflow": true, ".inetloc": true, ".fileloc": true,
		".webloc": true, ".action": true, ".prefpane": true, ".mobileconfig": true, ".saver": true, ".qlgenerator": true,
		".exe": true, ".bat": true, ".cmd": true, ".msi": true, ".msp": true, ".msix": true, ".com": true, ".scr": true,
		".ps1": true, ".ps1xml": true, ".ps2": true, ".psc1": true, ".psm1": true, ".msh": true,
		".vbs": true, ".vbe": true, ".js": true, ".jse": true, ".mjs": true, ".cjs": true,
		".wsf": true, ".wsh": true, ".hta": true, ".reg": true, ".cpl": true, ".msc": true,
		".pif": true, ".scf": true, ".appref-ms": true, ".application": true, ".gadget": true,
		".lnk": true, ".url": true, ".inf": true, ".docm": true, ".xlsm": true, ".pptm": true,
		".html": true, ".htm": true, ".svg": true,
		".sh": true, ".zsh": true, ".bash": true, ".fish": true, ".csh": true, ".ksh": true,
		".jar": true, ".py": true, ".pyc": true, ".rb": true, ".pl": true, ".php": true,
		".iso": true, ".img": true, ".out": true, ".bin": true, ".run": true, ".elf": true, ".dylib": true, ".so": true, ".dll": true,
	}
)

func isDrivePrefix(p string) bool {
	return len(p) >= 2 && ((p[0] >= 'a' && p[0] <= 'z') || (p[0] >= 'A' && p[0] <= 'Z')) && p[1] == ':'
}

func validateRawPath(raw string) error {
	if raw == "" || strings.ContainsRune(raw, '\x00') {
		return errors.New("路径无效")
	}
	if strings.HasPrefix(raw, `\\.\`) || strings.HasPrefix(raw, `\\?\`) || strings.HasPrefix(raw, `//./`) || strings.HasPrefix(raw, `//?/`) {
		return errors.New("禁止访问设备路径")
	}
	if strings.HasPrefix(raw, `\\`) || strings.HasPrefix(raw, `//`) {
		return errors.New("禁止访问网络共享路径")
	}
	rest := raw
	if isDrivePrefix(rest) {
		rest = rest[2:]
	}
	if runtime.GOOS == "windows" && strings.ContainsRune(rest, ':') {
		return errors.New("禁止访问备用数据流")
	}
	for _, seg := range strings.FieldsFunc(rest, func(r rune) bool { return r == '/' || r == '\\' }) {
		s := strings.TrimRight(seg, " .")
		if base, _, ok := strings.Cut(s, "."); ok {
			s = base
		}
		if dosReserved[strings.ToUpper(s)] {
			return errors.New("禁止访问系统保留设备名")
		}
	}
	return nil
}

func slashClean(p string) string {
	return strings.TrimSuffix(strings.ReplaceAll(filepath.ToSlash(filepath.Clean(p)), `\`, "/"), "/")
}

func insideFold(dir, file string) bool {
	if dir == "" || file == "" {
		return false
	}
	d := strings.Split(slashClean(dir), "/")
	f := strings.Split(slashClean(file), "/")
	if len(f) < len(d) {
		return false
	}
	for i := range d {
		if !strings.EqualFold(d[i], f[i]) {
			return false
		}
	}
	return true
}

func pathDepth(p string) int {
	s := slashClean(p)
	if isDrivePrefix(s) {
		s = s[2:]
	}
	n := 0
	for _, seg := range strings.Split(s, "/") {
		if seg != "" {
			n++
		}
	}
	return n
}

func bundleLike(dir string) bool {
	return strings.Contains(strings.TrimLeft(filepath.Base(dir), "."), ".")
}

func (s *Server) protectedDirs() []string {
	var out []string
	if s.opts.SupportDir != "" {
		out = append(out, osutil.ResolvePath(s.opts.SupportDir))
	}
	if s.opts.Registry != nil {
		for _, p := range s.opts.Registry.ProtectedPaths("") {
			if r := osutil.ResolvePath(p); r != "" {
				out = append(out, r)
			}
		}
	}
	return out
}

func isSensitivePath(p string, protected []string) bool {
	if p == "" {
		return true
	}
	if secretNameRe.MatchString(filepath.Base(p)) {
		return true
	}
	sl := slashClean(p)
	if !strings.HasPrefix(sl, "/") {
		sl = "/" + sl
	}
	if secretDirRe.MatchString(sl) {
		return true
	}
	for _, dir := range protected {
		if dir != "" && insideFold(dir, p) {
			return true
		}
	}
	return false
}

func eligibleWorkspace(dir string, protected []string) bool {
	if dir == "" || validateRawPath(dir) != nil {
		return false
	}
	r := osutil.ResolvePath(osutil.ExpandTilde(dir))
	if r == "" || r == "/" || isSensitivePath(r, protected) {
		return false
	}
	home, _ := os.UserHomeDir()
	if home != "" {
		home = osutil.ResolvePath(home)
	}
	if runtime.GOOS == "windows" {
		if len(r) < 3 || !isDrivePrefix(r) || (r[2] != '\\' && r[2] != '/') {
			return false
		}
		for _, env := range []string{"SystemRoot", "ProgramData", "ProgramFiles", "ProgramFiles(x86)", "APPDATA"} {
			if v := strings.TrimSpace(os.Getenv(env)); v != "" && insideFold(osutil.ResolvePath(v), r) {
				return false
			}
		}
		if local := strings.TrimSpace(os.Getenv("LOCALAPPDATA")); local != "" {
			lr := osutil.ResolvePath(local)
			if insideFold(lr, r) {
				tempRoot := filepath.Join(lr, "Temp")
				if !insideFold(tempRoot, r) || pathDepth(r)-pathDepth(tempRoot) < 2 {
					return false
				}
			}
		}
		if home != "" {
			if insideFold(r, home) {
				return false
			}
			if insideFold(home, r) {
				return pathDepth(r)-pathDepth(home) >= 2
			}
		}
		return pathDepth(r) >= 2
	}
	if pathDepth(r) < 3 {
		return false
	}
	if home != "" {
		if insideFold(r, home) || insideFold(filepath.Join(home, "Library"), r) {
			return false
		}
		if insideFold(home, r) && pathDepth(r)-pathDepth(home) < 2 {
			return false
		}
	}
	return true
}

func (s *Server) allowedFileRoot(cfg config.Config, resolved string, allowBackupRoot, allowExactSessionDir bool) bool {
	if resolved == "" || resolved == "/" || validateRawPath(resolved) != nil {
		return false
	}
	protected := s.protectedDirs()
	if isSensitivePath(resolved, protected) {
		return false
	}
	if cfg.BackupDir != "" {
		br := osutil.ResolvePath(cfg.BackupDir)
		if br != "" && br != "/" && insideFold(br, resolved) && (allowBackupRoot || !strings.EqualFold(slashClean(br), slashClean(resolved))) {
			return true
		}
	}
	for _, sess := range s.loadSessions(cfg) {
		proj := sess.ProjectPath()
		if proj == "" {
			continue
		}
		pr := osutil.ResolvePath(osutil.ExpandTilde(proj))
		if pr == "" {
			continue
		}
		if allowExactSessionDir && strings.EqualFold(slashClean(pr), slashClean(resolved)) {
			return true
		}
		if eligibleWorkspace(pr, protected) && insideFold(pr, resolved) {
			return true
		}
	}
	return false
}

func sniffRasterImageMIME(head []byte) string {
	switch {
	case len(head) >= 8 && bytes.Equal(head[:8], []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}):
		return "image/png"
	case len(head) >= 3 && head[0] == 0xff && head[1] == 0xd8 && head[2] == 0xff:
		return "image/jpeg"
	case len(head) >= 6 && (string(head[:6]) == "GIF87a" || string(head[:6]) == "GIF89a"):
		return "image/gif"
	case len(head) >= 12 && string(head[:4]) == "RIFF" && string(head[8:12]) == "WEBP":
		return "image/webp"
	case len(head) >= 2 && head[0] == 'B' && head[1] == 'M':
		return "image/bmp"
	case len(head) >= 12 && string(head[4:8]) == "ftyp":
		switch string(head[8:12]) {
		case "heic", "heix", "hevc", "hevx", "mif1", "msf1":
			return "image/heic"
		}
	}
	return ""
}

func openModeFor(resolved string, st os.FileInfo) (mode, notice string) {
	if st.IsDir() {
		if bundleLike(resolved) {
			return "reveal", "目录包为安全起见已转为在文件管理器中定位显示"
		}
		return "folder", ""
	}
	if !st.Mode().IsRegular() {
		return "reveal", "非常规文件为安全起见已转为在文件管理器中定位显示"
	}
	ext := strings.ToLower(filepath.Ext(resolved))
	if dangerousOpenExts[ext] || (runtime.GOOS != "windows" && st.Mode()&0o111 != 0) {
		return "reveal", "可执行文件、脚本或潜在危险类型已转为在文件管理器中定位显示"
	}
	if safeOpenExts[ext] {
		return "open", ""
	}
	fh, err := os.Open(resolved)
	if err == nil {
		head := make([]byte, 4096)
		n, _ := fh.ReadAt(head, 0)
		_ = fh.Close()
		if bytes.IndexByte(head[:n], 0) < 0 {
			return "text", ""
		}
	}
	return "reveal", "非白名单文件类型已转为在文件管理器中定位显示"
}

func (s *Server) handleOpenFile(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Path   string `json:"path"`
		CWD    string `json:"cwd"`
		Reveal bool   `json:"reveal"`
	}
	if err := decodeJSON(r, &body); err != nil || strings.TrimSpace(body.Path) == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "请提供文件路径")
		return
	}
	raw := strings.TrimSpace(body.Path)
	if err := validateRawPath(raw); err != nil {
		writeError(w, http.StatusForbidden, "FORBIDDEN", err.Error())
		return
	}
	target := osutil.ExpandTilde(raw)
	if !filepath.IsAbs(target) && body.CWD != "" {
		target = filepath.Join(osutil.ExpandTilde(body.CWD), target)
	}
	resolved := osutil.ResolvePath(target)
	if err := validateRawPath(resolved); err != nil {
		writeError(w, http.StatusForbidden, "FORBIDDEN", err.Error())
		return
	}
	cfg, _, _, _ := s.snapshotConfig()
	if !s.allowedFileRoot(cfg, resolved, true, true) {
		writeError(w, http.StatusForbidden, "FORBIDDEN", "禁止打开会话工作目录或备份目录之外的路径")
		return
	}
	st, err := os.Stat(resolved)
	if err != nil {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "本机找不到该文件")
		return
	}
	mode, notice := "reveal", ""
	if !body.Reveal {
		mode, notice = openModeFor(resolved, st)
	}
	if s.opts.OpenFunc != nil {
		if err := s.opts.OpenFunc(resolved, mode == "reveal"); err != nil {
			writeError(w, http.StatusInternalServerError, "INTERNAL", "打开文件失败："+err.Error())
			return
		}
	} else if err := runOpenPlatform(mode, resolved); err != nil {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "打开文件失败："+err.Error())
		return
	}
	resp := map[string]any{"ok": true, "revealed": mode == "reveal", "how": mode}
	if notice != "" {
		resp["notice"] = notice
	}
	writeJSON(w, http.StatusOK, resp)
}

func (s *Server) handleFileImg(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Security-Policy", SandboxCSP)

	rawPath := strings.TrimSpace(r.URL.Query().Get("path"))
	cwd := strings.TrimSpace(r.URL.Query().Get("cwd"))
	if rawPath == "" {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "缺少图片路径")
		return
	}
	if err := validateRawPath(rawPath); err != nil {
		writeError(w, http.StatusForbidden, "FORBIDDEN", err.Error())
		return
	}
	target := osutil.ExpandTilde(rawPath)
	if !filepath.IsAbs(target) && cwd != "" {
		target = filepath.Join(osutil.ExpandTilde(cwd), target)
	}
	resolved := osutil.ResolvePath(target)
	if err := validateRawPath(resolved); err != nil {
		writeError(w, http.StatusForbidden, "FORBIDDEN", err.Error())
		return
	}
	cfg, _, _, _ := s.snapshotConfig()
	if !s.allowedFileRoot(cfg, resolved, false, false) {
		writeError(w, http.StatusForbidden, "FORBIDDEN", "禁止读取会话工作目录或备份目录之外的图片")
		return
	}
	fh, err := os.Open(resolved)
	if err != nil {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "找不到图片文件")
		return
	}
	defer fh.Close()
	fst, err := fh.Stat()
	if err != nil {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "找不到图片文件")
		return
	}
	if !fst.Mode().IsRegular() {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "目标不是常规文件")
		return
	}
	if hardLinkCount(resolved, fst) > 1 {
		writeError(w, http.StatusForbidden, "FORBIDDEN", "禁止读取存在多个硬链接的文件")
		return
	}
	if fst.Size() <= 0 {
		writeError(w, http.StatusNotFound, "NOT_FOUND", "图片为空或已损坏")
		return
	}
	if fst.Size() > maxLocalImageBytes {
		writeError(w, http.StatusRequestEntityTooLarge, "TOO_LARGE", "图片超过 64 MB 限制")
		return
	}
	data, err := io.ReadAll(io.LimitReader(fh, maxLocalImageBytes+1))
	if err != nil {
		writeError(w, http.StatusForbidden, "FORBIDDEN", "读取图片失败")
		return
	}
	if int64(len(data)) > maxLocalImageBytes {
		writeError(w, http.StatusRequestEntityTooLarge, "TOO_LARGE", "图片超过 64 MB 限制")
		return
	}
	mimeType := sniffRasterImageMIME(data)
	if mimeType == "" {
		writeError(w, http.StatusUnsupportedMediaType, "UNSUPPORTED_MEDIA", "不是受支持的光栅图片格式")
		return
	}
	w.Header().Set("Content-Type", mimeType)
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(data)
}
