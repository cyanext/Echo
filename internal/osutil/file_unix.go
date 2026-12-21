//go:build !windows

package osutil

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"syscall"
)

func LockFileBlock(f *os.File) error {
	if f == nil {
		return errors.New("文件句柄为空")
	}
	return syscall.Flock(int(f.Fd()), syscall.LOCK_EX)
}

func TryLockFile(f *os.File) error {
	if f == nil {
		return errors.New("文件句柄为空")
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		if errors.Is(err, syscall.EWOULDBLOCK) || errors.Is(err, syscall.EAGAIN) {
			return ErrLockBusy
		}
		return err
	}
	return nil
}

func UnlockFile(f *os.File) error {
	if f == nil {
		return nil
	}
	return syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
}

func AtomicRename(src, dst string) error { return os.Rename(src, dst) }

func ProtectPath(path string) error {
	st, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if st.IsDir() {
		return os.Chmod(path, 0o700)
	}
	return os.Chmod(path, 0o600)
}

// ProcessAlive 检测指定 PID 进程当前是否存活（kill(pid, 0)）。
func ProcessAlive(pid int) bool {
	if pid <= 1 {
		return false
	}
	err := syscall.Kill(pid, 0)
	return err == nil || errors.Is(err, syscall.EPERM)
}

func RealPath(p string) (string, error) {
	resolved, err := filepath.EvalSymlinks(p)
	if err != nil {
		return "", err
	}
	return filepath.Abs(resolved)
}

func DefaultTrashDir() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	if runtime.GOOS == "darwin" {
		return filepath.Join(home, ".Trash"), nil
	}
	return filepath.Join(home, ".local", "share", "Trash", "files"), nil
}

func moveToTrashFast(src, dst string, _ bool) error {
	return os.Rename(src, dst)
}
