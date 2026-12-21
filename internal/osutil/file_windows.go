//go:build windows

package osutil

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

var (
	kernel32                 = syscall.NewLazyDLL("kernel32.dll")
	advapi32                 = syscall.NewLazyDLL("advapi32.dll")
	procLockFileEx           = kernel32.NewProc("LockFileEx")
	procUnlockFileEx         = kernel32.NewProc("UnlockFileEx")
	procMoveFileExW          = kernel32.NewProc("MoveFileExW")
	procGetFinalPathByHandle = kernel32.NewProc("GetFinalPathNameByHandleW")
	procOpenProcess          = kernel32.NewProc("OpenProcess")
	procGetExitCodeProcess   = kernel32.NewProc("GetExitCodeProcess")
	procCloseHandle          = kernel32.NewProc("CloseHandle")
	procConvertStringSDToSDW = advapi32.NewProc("ConvertStringSecurityDescriptorToSecurityDescriptorW")
	procGetSDDacl            = advapi32.NewProc("GetSecurityDescriptorDacl")
	procSetNamedSecurityInfo = advapi32.NewProc("SetNamedSecurityInfoW")
)

const (
	lockfileFailImmediately   = 0x00000001
	lockfileExclusiveLock     = 0x00000002
	movefileReplaceExisting   = 0x00000001
	movefileCopyAllowed       = 0x00000002
	errAccessDenied           = syscall.Errno(5)
	errSharingViolate         = syscall.Errno(32)
	errLockViolation          = syscall.Errno(33)
	sddlRevision1             = 1
	seFileObject              = 1
	daclSecurityInformation   = 0x00000004
	protectedDACLSecurityInfo = 0x80000000
	fileFlagBackupSemantics   = 0x02000000
	fileNameNormalized        = 0x0
	processQueryLimitedInfo   = 0x1000
	stillActive               = 259
)

func ProcessAlive(pid int) bool {
	if pid <= 1 {
		return false
	}
	h, _, _ := procOpenProcess.Call(uintptr(processQueryLimitedInfo), 0, uintptr(pid))
	if h == 0 {
		return false
	}
	defer procCloseHandle.Call(h)
	var code uint32
	r1, _, _ := procGetExitCodeProcess.Call(h, uintptr(unsafe.Pointer(&code)))
	return r1 != 0 && code == stillActive
}

func LockFileBlock(f *os.File) error {
	if f == nil {
		return errors.New("文件句柄为空")
	}
	var ov syscall.Overlapped
	r1, _, e1 := procLockFileEx.Call(f.Fd(), uintptr(lockfileExclusiveLock), 0, 1, 0, uintptr(unsafe.Pointer(&ov)))
	if r1 == 0 {
		return e1
	}
	return nil
}

func TryLockFile(f *os.File) error {
	if f == nil {
		return errors.New("文件句柄为空")
	}
	var ov syscall.Overlapped
	r1, _, e1 := procLockFileEx.Call(f.Fd(), uintptr(lockfileExclusiveLock|lockfileFailImmediately), 0, 1, 0, uintptr(unsafe.Pointer(&ov)))
	if r1 == 0 {
		if e1 == errLockViolation || e1 == errSharingViolate {
			return ErrLockBusy
		}
		return e1
	}
	return nil
}

func UnlockFile(f *os.File) error {
	if f == nil {
		return nil
	}
	var ov syscall.Overlapped
	r1, _, e1 := procUnlockFileEx.Call(f.Fd(), 0, 1, 0, uintptr(unsafe.Pointer(&ov)))
	if r1 == 0 {
		return e1
	}
	return nil
}

func AtomicRename(src, dst string) error {
	srcPtr, err := syscall.UTF16PtrFromString(src)
	if err != nil {
		return err
	}
	dstPtr, err := syscall.UTF16PtrFromString(dst)
	if err != nil {
		return err
	}
	backoffs := []time.Duration{2, 5, 10, 20, 40, 80, 120, 200}
	var lastErr error
	for i := 0; i <= len(backoffs); i++ {
		r1, _, e1 := procMoveFileExW.Call(uintptr(unsafe.Pointer(srcPtr)), uintptr(unsafe.Pointer(dstPtr)), uintptr(movefileReplaceExisting))
		if r1 != 0 {
			return nil
		}
		lastErr = e1
		if e1 != errAccessDenied && e1 != errSharingViolate && e1 != errLockViolation {
			return e1
		}
		if i < len(backoffs) {
			time.Sleep(backoffs[i] * time.Millisecond)
		}
	}
	return lastErr
}

func ProtectPath(path string) error {
	st, err := os.Stat(path)
	if err != nil {
		return err
	}
	tok, err := syscall.OpenCurrentProcessToken()
	if err != nil {
		return err
	}
	defer tok.Close()
	u, err := tok.GetTokenUser()
	if err != nil {
		return err
	}
	sid, err := u.User.Sid.String()
	if err != nil {
		return err
	}
	sddl := fmt.Sprintf("D:P(A;;GA;;;%s)(A;;GA;;;SY)", sid)
	if st.IsDir() {
		sddl = fmt.Sprintf("D:P(A;OICI;GA;;;%s)(A;OICI;GA;;;SY)", sid)
	}
	sddlPtr, err := syscall.UTF16PtrFromString(sddl)
	if err != nil {
		return err
	}
	var sd uintptr
	if r1, _, e1 := procConvertStringSDToSDW.Call(uintptr(unsafe.Pointer(sddlPtr)), uintptr(sddlRevision1), uintptr(unsafe.Pointer(&sd)), 0); r1 == 0 {
		return e1
	}
	defer syscall.LocalFree(syscall.Handle(sd))
	var daclPresent, daclDefaulted uint32
	var dacl uintptr
	if r1, _, e1 := procGetSDDacl.Call(sd, uintptr(unsafe.Pointer(&daclPresent)), uintptr(unsafe.Pointer(&dacl)), uintptr(unsafe.Pointer(&daclDefaulted))); r1 == 0 || daclPresent == 0 || dacl == 0 {
		return e1
	}
	pathPtr, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	if ret, _, _ := procSetNamedSecurityInfo.Call(uintptr(unsafe.Pointer(pathPtr)), uintptr(seFileObject), uintptr(daclSecurityInformation|protectedDACLSecurityInfo), 0, 0, dacl, 0); ret != 0 {
		return syscall.Errno(ret)
	}
	return nil
}

func RealPath(p string) (string, error) {
	ptr, err := syscall.UTF16PtrFromString(p)
	if err != nil {
		return "", err
	}
	h, err := syscall.CreateFile(ptr, 0, syscall.FILE_SHARE_READ|syscall.FILE_SHARE_WRITE|syscall.FILE_SHARE_DELETE, nil, syscall.OPEN_EXISTING, fileFlagBackupSemantics, 0)
	if err != nil {
		return "", err
	}
	defer syscall.CloseHandle(h)
	buf := make([]uint16, 512)
	for {
		n, _, e1 := procGetFinalPathByHandle.Call(uintptr(h), uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)), uintptr(fileNameNormalized))
		if n == 0 {
			return "", e1
		}
		if int(n) < len(buf) {
			raw := syscall.UTF16ToString(buf[:n])
			if strings.HasPrefix(raw, `\\?\UNC\`) {
				return `\\` + raw[len(`\\?\UNC\`):], nil
			}
			if strings.HasPrefix(raw, `\\?\`) {
				return filepath.Clean(raw[len(`\\?\`):]), nil
			}
			return filepath.Clean(raw), nil
		}
		buf = make([]uint16, int(n)+1)
	}
}

func DefaultTrashDir() (string, error) {
	if local := strings.TrimSpace(os.Getenv("LOCALAPPDATA")); local != "" {
		return filepath.Join(local, "回响", "Trash"), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, ".Trash"), nil
}

func moveToTrashFast(src, dst string, isDir bool) error {
	if err := AtomicRename(src, dst); err == nil {
		return nil
	}
	if !isDir {
		srcPtr, _ := syscall.UTF16PtrFromString(src)
		dstPtr, _ := syscall.UTF16PtrFromString(dst)
		if srcPtr != nil && dstPtr != nil {
			if r1, _, _ := procMoveFileExW.Call(uintptr(unsafe.Pointer(srcPtr)), uintptr(unsafe.Pointer(dstPtr)), uintptr(movefileReplaceExisting|movefileCopyAllowed)); r1 != 0 {
				return nil
			}
		}
	}
	return errors.New("cross-volume fallback")
}
