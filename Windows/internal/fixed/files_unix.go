//go:build !windows

package fixed

import (
	"io/fs"
	"os"
	"syscall"
)

func reparse(info fs.FileInfo) bool { return info.Mode()&fs.ModeSymlink != 0 }
func singleFile(f *os.File) bool {
	fi, err := f.Stat()
	if err != nil {
		return false
	}
	stat, ok := fi.Sys().(*syscall.Stat_t)
	return ok && stat.Nlink == 1
}
