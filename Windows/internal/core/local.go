package core

import (
	"context"
	"errors"
	"io"
	"os"
	"time"
)

type console struct {
	in     io.Writer
	out    io.Reader
	resize func(int, int) error
	wait   func() error
	close  func()
}

func (t *endpoint) local(c Connect) error {
	name, args, err := shellCommand(c.Shell)
	if err != nil {
		return err
	}
	home, _ := os.UserHomeDir()
	t.mu.Lock()
	cols, rows := t.cols, t.rows
	t.mu.Unlock()
	p, err := openConsole(name, args, home, cols, rows)
	if err != nil {
		return err
	}
	read := make(chan struct{})
	go func() { t.pump(p.out); close(read) }()
	t.online(p.in, p.resize, Host{Name: c.Shell, Protocol: "local"}, nil, nil)
	done := make(chan error, 1)
	go func() { done <- p.wait() }()
	select {
	case err = <-done:
	case <-t.ctx.Done():
		err = context.Canceled
	}
	// ConPTY may synchronously flush its last bytes when closed. Its output
	// pipe is drained on another goroutine even when the tab is cancelled.
	p.close()
	select {
	case <-read:
	case <-time.After(2 * time.Second):
	}
	return err
}

// SelfCheck uses an isolated child and prints a fixed marker only.
func SelfCheck(ctx context.Context) error {
	name, args, err := shellCommand("cmd")
	if err != nil {
		return err
	}
	home, _ := os.UserHomeDir()
	p, err := openConsole(name, args, home, 80, 25)
	if err != nil {
		return err
	}
	defer p.close()
	seen := make(chan bool, 1)
	go func() {
		buf := make([]byte, 2048)
		var tail string
		for {
			n, readErr := p.out.Read(buf)
			tail += string(buf[:n])
			if len(tail) > 8192 {
				tail = tail[len(tail)-4096:]
			}
			if containsMarker(tail) {
				select {
				case seen <- true:
				default:
				}
			}
			if readErr != nil {
				return
			}
		}
	}()
	if err := p.resize(95, 31); err != nil {
		return err
	}
	if _, err := io.WriteString(p.in, checkLine()); err != nil {
		return err
	}
	done := make(chan error, 1)
	go func() { done <- p.wait() }()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case err := <-done:
		if err != nil {
			return err
		}
	}
	select {
	case <-seen:
		return nil
	case <-time.After(time.Second):
		return errors.New("未收到本地终端自检输出")
	}
}
