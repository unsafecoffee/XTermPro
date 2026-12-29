package core

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Simulate a consumer that is too slow to render. Verify bounded buffering,
// exact byte order after recovery, and a close while the queue is full.
func TestBoundedOutput(t *testing.T) {
	b := NewBroker(nil)
	defer b.Shutdown()
	buf := make([]byte, (16<<20)+777)
	_, _ = rand.Read(buf)
	for _, abort := range []bool{false, true} {
		ctx, stop := context.WithCancel(b.ctx)
		term := &endpoint{ctx: ctx, cancel: stop, id: "load", broker: b}
		done := make(chan struct{})
		go func() { defer close(done); term.pump(bytes.NewReader(buf)) }()
		until := time.Now().Add(2 * time.Second)
		for len(b.frames) < cap(b.frames) && time.Now().Before(until) {
			time.Sleep(time.Millisecond)
		}
		if len(b.frames) != 96 {
			stop()
			t.Fatal("unexpected queue bound", len(b.frames))
		}
		select {
		case <-done:
			stop()
			t.Fatal("producer bypassed the queue")
		default:
		}
		if !abort {
			count := 0
			for count < len(buf) {
				batch := b.Poll()
				if len(batch) == 0 || len(batch) > 64 {
					stop()
					t.Fatal("invalid batch")
				}
				for _, frame := range batch {
					p, e := base64.StdEncoding.DecodeString(frame.Data)
					must(t, e)
					if len(p) > 24<<10 || frame.Kind != "output" || count+len(p) > len(buf) || !bytes.Equal(p, buf[count:count+len(p)]) {
						stop()
						t.Fatal("stream corruption at", count)
					}
					count += len(p)
				}
			}
			if len(b.frames) != 0 {
				stop()
				t.Fatal("unexpected trailing frames")
			}
		}
		stop()
		select {
		case <-done:
		case <-time.After(time.Second):
			t.Fatal("blocked after cancellation")
		}
	}
}

func (l lab) cancelTransfers(id string) {
	l.Helper()
	tmp := l.TempDir()
	root := filepath.Join(l.dir, "remote")
	for _, direction := range []string{"down", "up"} {
		name := "abort-" + id + "-" + direction + ".bin"
		local := filepath.Join(tmp, name)
		remote := "/" + name
		source := filepath.Join(root, name)
		if direction == "up" {
			source = local
			remote = "/"
		}
		file, e := os.Create(source)
		must(l.T, e)
		must(l.T, file.Truncate(16<<20))
		must(l.T, file.Close())
		job, e := l.Transfer(id, direction, remote, local)
		must(l.T, e)
		cancelled := false
		last := l.until(id, func(f Frame) bool {
			if f.Kind != "progress" {
				return false
			}
			j := f.Meta.(Transfer)
			if j.ID != job {
				return false
			}
			if j.Status != "running" {
				return true
			}
			if j.Done > 0 && !cancelled {
				l.Cancel(job)
				cancelled = true
			}
			return false
		})
		if j := last.Meta.(Transfer); j.Status != "cancelled" || !cancelled {
			l.Fatalf("%s %s did not cancel: %s (%d)", id, direction, j.Status, j.Done)
		}
		if _, e := l.List(id, "/"); e != nil {
			l.Fatalf("%s %s lost file channel: %s", id, direction, e)
		}
		must(l.T, os.Remove(source))
		for _, d := range []string{tmp, root} {
			paths, e := os.ReadDir(d)
			must(l.T, e)
			for _, p := range paths {
				if p.Name() == name || filepath.Ext(p.Name()) == ".part" {
					l.Fatalf("%s %s left temporary or incomplete file %s", id, direction, p.Name())
				}
			}
		}
	}
}

func (l lab) closeDuringUpload(id string) {
	l.Helper()
	tmp := l.TempDir()
	local := filepath.Join(tmp, "close-during-copy.bin")
	file, e := os.Create(local)
	must(l.T, e)
	must(l.T, file.Truncate(16<<20))
	must(l.T, file.Close())
	job, e := l.Transfer(id, "up", "/", local)
	must(l.T, e)
	l.until(id, func(f Frame) bool {
		if f.Kind != "progress" {
			return false
		}
		v := f.Meta.(Transfer)
		return v.ID == job && v.Done > 0 && v.Status == "running"
	})
	l.Close(id)
	until := time.Now().Add(3 * time.Second)
	for {
		l.mu.Lock()
		active := l.jobs[job] != nil
		l.mu.Unlock()
		if !active {
			break
		}
		if time.Now().After(until) {
			l.Fatal("job hung after closing tab")
		}
		time.Sleep(5 * time.Millisecond)
	}
	entries, e := os.ReadDir(filepath.Join(l.dir, "remote"))
	must(l.T, e)
	for _, p := range entries {
		if p.Name() == filepath.Base(local) || filepath.Ext(p.Name()) == ".part" {
			l.Fatal("unfinished upload left on server after closing tab")
		}
	}
}

func (l lab) fanout(id string) {
	l.Helper()
	var ids []string
	for i := 0; i < 8; i++ {
		child := fmt.Sprintf("child-%d", i)
		ids = append(ids, child)
		l.login(Connect{ID: child, From: id})
		must(l.T, l.Input(child, "pwd\r"))
		l.output(child, "\n/silent")
	}
	for _, child := range ids {
		l.Close(child)
	}
	must(l.T, l.Input(id, "pwd\r"))
	l.output(id, "\n/silent")
}
