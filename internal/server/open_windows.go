//go:build windows

package server

import (
	"fmt"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"unsafe"
)

var (
	shell32DLL        = syscall.NewLazyDLL("shell32.dll")
	procShellExecuteW = shell32DLL.NewProc("ShellExecuteW")
)

func quoteWinArg(s string) string {
	return `"` + strings.ReplaceAll(s, `"`, `\"`) + `"`
}

func startAndReap(cmd *exec.Cmd) error {
	if err := cmd.Start(); err != nil {
		return err
	}
	go func() { _ = cmd.Wait() }()
	return nil
}

func runOpenPlatform(mode, resolved string) error {
	clean := filepath.Clean(resolved)
	switch mode {
	case "reveal":
		cmd := exec.Command("explorer.exe")
		cmd.SysProcAttr = &syscall.SysProcAttr{CmdLine: `explorer.exe /select,` + quoteWinArg(clean)}
		return startAndReap(cmd)
	case "folder":
		return startAndReap(exec.Command("explorer.exe", clean))
	case "text":
		return startAndReap(exec.Command("notepad.exe", clean))
	default:
		verbPtr, err := syscall.UTF16PtrFromString("open")
		if err != nil {
			return err
		}
		filePtr, err := syscall.UTF16PtrFromString(clean)
		if err != nil {
			return err
		}
		r1, _, _ := procShellExecuteW.Call(0, uintptr(unsafe.Pointer(verbPtr)), uintptr(unsafe.Pointer(filePtr)), 0, 0, 1)
		if r1 <= 32 {
			return fmt.Errorf("ShellExecuteW 失败（代码 %d）", r1)
		}
		return nil
	}
}
