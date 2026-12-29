//go:build !windows

package core

import (
	"github.com/creack/pty"
	"os"
	"os/exec"
	"strings"
)

func checkLine() string            { return "echo XTP-$(echo CONPTY)-OK\nexit 0\n" }
func containsMarker(s string) bool { return strings.Contains(s, "XTP-CONPTY-OK") }
func openConsole(program string, args []string, home string, cols, rows int) (*console, error) {
	cmd := exec.Command(program, args...)
	cmd.Env = []string{"HOME=" + home, "TERM=xterm-256color", "PATH=/usr/bin:/bin", "HISTFILE=/dev/null", "LANG=en_US.UTF-8"}
	cmd.Dir = home
	size := func(x, y int) *pty.Winsize { return &pty.Winsize{Cols: uint16(x), Rows: uint16(y)} }
	f, err := pty.StartWithSize(cmd, size(cols, rows))
	if err != nil {
		return nil, err
	}
	return &console{in: f, out: f, wait: cmd.Wait, close: func() { _ = cmd.Process.Signal(os.Kill); _ = f.Close() }, resize: func(x, y int) error { return pty.Setsize(f, size(x, y)) }}, nil
}
