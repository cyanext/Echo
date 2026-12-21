// Package osutil 提供跨平台文件锁、原子安全写、带废纸篓回滚的安全替换、
// iCloud 占位识别与防穿越路径校验等底层原语，仅使用 Go 标准库。
package osutil

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
)

// AppDataDir 返回跨平台用户应用数据目录（macOS Application Support / Windows LocalAppData / Linux XDG_DATA_HOME）。
func AppDataDir(sub ...string) string {
	home, _ := os.UserHomeDir()
	if home == "" {
		return ""
	}
	base := filepath.Join(home, ".local", "share")
	if runtime.GOOS == "darwin" {
		base = filepath.Join(home, "Library", "Application Support")
	} else if runtime.GOOS == "windows" {
		if base = os.Getenv("LOCALAPPDATA"); base == "" {
			base = filepath.Join(home, "AppData", "Local")
		}
	} else if xdg := os.Getenv("XDG_DATA_HOME"); xdg != "" {
		base = xdg
	}
	return filepath.Join(append([]string{base}, sub...)...)
}

// WriteFileAtomic 以同目录临时文件 + Sync + Chmod + AtomicRename 原子写入文件。
func WriteFileAtomic(path string, data []byte, perm os.FileMode) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, "."+filepath.Base(path)+".*")
	if err != nil {
		return err
	}
	name, keep := tmp.Name(), false
	defer func() {
		if !keep {
			_ = os.Remove(name)
		}
	}()
	_, err = tmp.Write(data)
	if err == nil {
		err = tmp.Sync()
	}
	if err == nil {
		err = tmp.Chmod(perm)
	}
	if cErr := tmp.Close(); err == nil {
		err = cErr
	}
	if err != nil {
		return err
	}
	if err := AtomicRename(name, path); err != nil {
		return err
	}
	keep = true
	return nil
}

var ErrLockBusy = errors.New("已有其他备份或清理任务正在进行")

type FileLock struct{ f *os.File }

func AcquireFileLock(path string) (*FileLock, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := LockFileBlock(f); err != nil {
		_ = f.Close()
		return nil, err
	}
	return &FileLock{f: f}, nil
}

func TryAcquireFileLock(path string) (*FileLock, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := TryLockFile(f); err != nil {
		_ = f.Close()
		return nil, err
	}
	return &FileLock{f: f}, nil
}

func (l *FileLock) Unlock() error {
	if l == nil || l.f == nil {
		return nil
	}
	err1, err2 := UnlockFile(l.f), l.f.Close()
	l.f = nil
	if err1 != nil {
		return err1
	}
	return err2
}

type TrashFunc func(path string) (trashedPath string, err error)

func ReplaceWithRollback(staged, dst string, trashFn TrashFunc) (string, error) {
	if trashFn == nil {
		trashFn = MoveToTrash
	}
	var movedOld string
	var err error
	if _, statErr := os.Lstat(dst); statErr == nil {
		if movedOld, err = trashFn(dst); err != nil {
			return "", fmt.Errorf("移走原文件失败：%w", err)
		}
	}
	if err := os.Rename(staged, dst); err != nil {
		if movedOld != "" {
			if rbErr := os.Rename(movedOld, dst); rbErr != nil {
				return movedOld, fmt.Errorf("替换失败（%v），且回滚原文件失败：%w", err, rbErr)
			}
		}
		return "", fmt.Errorf("替换目标文件失败：%w", err)
	}
	return movedOld, nil
}

func IsCloudEvicted(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, syscall.EDEADLK) || errors.Is(err, syscall.ETIMEDOUT) {
		return true
	}
	low := strings.ToLower(err.Error())
	return strings.Contains(low, "resource deadlock avoided") || strings.Contains(low, "edeadlk")
}

func UnwrapICloudPlaceholder(name string) (string, bool) {
	if strings.HasPrefix(name, ".") && strings.HasSuffix(name, ".icloud") && len(name) > len("..icloud") {
		if orig := name[1 : len(name)-len(".icloud")]; orig != "" && orig != "." && orig != ".." {
			return orig, true
		}
	}
	return "", false
}

func NormalizeSep(p string) string { return strings.ReplaceAll(p, "\\", "/") }

func PathBase(p string) string {
	n := strings.TrimRight(NormalizeSep(p), "/")
	if n == "" {
		if p != "" {
			return "/"
		}
		return "."
	}
	if i := strings.LastIndexByte(n, '/'); i >= 0 {
		return n[i+1:]
	}
	return n
}

func ResolvePath(p string) string {
	if p == "" {
		return ""
	}
	clean := filepath.Clean(p)
	if r, err := RealPath(clean); err == nil {
		return r
	}
	var tail []string
	for cur := clean; ; {
		parent := filepath.Dir(cur)
		if parent == cur {
			if abs, err := filepath.Abs(clean); err == nil {
				return abs
			}
			return clean
		}
		tail, cur = append(tail, filepath.Base(cur)), parent
		if r, err := RealPath(cur); err == nil {
			parts := []string{r}
			for i := len(tail) - 1; i >= 0; i-- {
				parts = append(parts, tail[i])
			}
			return filepath.Join(parts...)
		}
	}
}

func NormalizedPrefix(dir string) string {
	p, sep := ResolvePath(dir), string(filepath.Separator)
	if strings.HasSuffix(p, sep) {
		return p
	}
	return p + sep
}

func EnsureUnderDir(baseDir, target string) (string, error) {
	if baseDir == "" || target == "" {
		return "", errors.New("路径不能为空")
	}
	base, full := ResolvePath(baseDir), ResolvePath(target)
	rel, err := filepath.Rel(base, full)
	if err != nil {
		return "", fmt.Errorf("非法路径：%w", err)
	}
	if rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", fmt.Errorf("路径越界：%s 不在 %s 内", target, baseDir)
	}
	return full, nil
}

func SafeJoin(baseDir string, elems ...string) (string, error) {
	if baseDir == "" {
		return "", errors.New("基准目录不能为空")
	}
	for _, e := range elems {
		if e == "" {
			continue
		}
		norm := NormalizeSep(e)
		if strings.HasPrefix(norm, "/") || strings.Contains(norm, "\x00") {
			return "", fmt.Errorf("非法相对路径段：%q", e)
		}
		for _, seg := range strings.Split(norm, "/") {
			if seg == ".." {
				return "", fmt.Errorf("路径包含非法上级段：%q", e)
			}
		}
	}
	return EnsureUnderDir(baseDir, filepath.Join(append([]string{baseDir}, elems...)...))
}

func IsInTrash(path string, trashRoots ...string) bool {
	if path == "" || strings.ContainsRune(path, '\x00') {
		return false
	}
	clean := ResolvePath(path)
	if len(trashRoots) > 0 {
		for _, root := range trashRoots {
			if root != "" {
				if r := ResolvePath(root); clean != r && strings.HasPrefix(clean, NormalizedPrefix(r)) {
					return true
				}
			}
		}
		return false
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		for _, sub := range []string{".Trash", filepath.Join(".local", "share", "Trash", "files")} {
			if r := ResolvePath(filepath.Join(home, sub)); clean != r && strings.HasPrefix(clean, NormalizedPrefix(r)) {
				return true
			}
		}
	}
	norm := NormalizeSep(clean)
	return strings.Contains(norm, "/.Trashes/") && !strings.HasSuffix(norm, "/.Trashes/")
}

func CopyFile(src, dst string) error {
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	st, err := in.Stat()
	if err != nil {
		return err
	}
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, st.Mode().Perm())
	if err != nil {
		return err
	}
	_, err = io.Copy(out, in)
	if err == nil {
		err = out.Sync()
	}
	if cErr := out.Close(); err == nil {
		err = cErr
	}
	if err != nil {
		_ = os.Remove(dst)
	}
	return err
}

func CopyDir(src, dst string) error {
	return filepath.WalkDir(src, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		if d.Type().IsRegular() {
			return CopyFile(path, target)
		}
		return nil
	})
}

func ExpandTilde(p string) string {
	if p == "~" || strings.HasPrefix(p, "~/") || strings.HasPrefix(p, `~\`) {
		if home, err := os.UserHomeDir(); err == nil && home != "" {
			if p == "~" {
				return home
			}
			return filepath.Join(home, p[2:])
		}
	}
	return p
}

func MoveToTrash(path string) (string, error) {
	st, err := os.Lstat(path)
	if err != nil {
		return "", err
	}
	trashDir, err := DefaultTrashDir()
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(trashDir, 0o700); err != nil {
		return "", err
	}
	base := filepath.Base(path)
	ext := filepath.Ext(base)
	stem := strings.TrimSuffix(base, ext)
	dst := filepath.Join(trashDir, base)
	for i := 1; ; i++ {
		if _, err := os.Lstat(dst); errors.Is(err, os.ErrNotExist) {
			break
		}
		dst = filepath.Join(trashDir, fmt.Sprintf("%s-%d-%d%s", stem, time.Now().Unix(), i, ext))
	}
	if err := moveToTrashFast(path, dst, st.IsDir()); err == nil {
		return dst, nil
	}
	if st.IsDir() {
		if err := CopyDir(path, dst); err != nil {
			return "", err
		}
		if err := os.RemoveAll(path); err != nil {
			_ = os.RemoveAll(dst)
			return "", err
		}
		return dst, nil
	}
	if err := CopyFile(path, dst); err != nil {
		return "", err
	}
	if err := os.Remove(path); err != nil {
		_ = os.Remove(dst)
		return "", err
	}
	return dst, nil
}
