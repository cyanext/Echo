//go:build !windows

package server

import (
	"os/exec"
	"path/filepath"
	"runtime"
)

func startAndReap(cmd *exec.Cmd) error {
	if err := cmd.Start(); err != nil {
		return err
	}
	go func() { _ = cmd.Wait() }()
	return nil
}

func runOpenPlatform(mode, resolved string) error {
	if runtime.GOOS == "darwin" {
		switch mode {
		case "reveal":
			return startAndReap(exec.Command("/usr/bin/open", "-R", resolved))
		case "text":
			return startAndReap(exec.Command("/usr/bin/open", "-t", resolved))
		default:
			return startAndReap(exec.Command("/usr/bin/open", resolved))
		}
	}
	target := resolved
	if mode == "reveal" {
		target = filepath.Dir(resolved)
	}
	return startAndReap(exec.Command("xdg-open", target))
}
