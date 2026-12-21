//go:build !windows

package server

import (
	"os"
	"syscall"
)

func hardLinkCount(_ string, st os.FileInfo) uint64 {
	if st == nil {
		return 1
	}
	if sys, ok := st.Sys().(*syscall.Stat_t); ok {
		return uint64(sys.Nlink)
	}
	return 1
}
