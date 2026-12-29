//go:build !windows

package core

import (
	"fmt"
	"os"
	"syscall"
)

func fileIdentity(f *os.File) string {
	st, e := f.Stat()
	if e != nil {
		return ""
	}
	v, ok := st.Sys().(*syscall.Stat_t)
	if !ok || v.Nlink != 1 && !st.IsDir() {
		return ""
	}
	return fmt.Sprintf("%x-%x", v.Dev, v.Ino)
}
