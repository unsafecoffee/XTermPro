package core

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestLogReplayRetention(t *testing.T) {
	s := tempStore(t)
	b := NewBroker(s)
	defer b.Shutdown()
	r := b.Logs
	term := &endpoint{broker: b, ctx: b.ctx, id: "term", cols: 110, rows: 31, host: Host{Protocol: "ssh", Host: "lab.testing", Name: "蓝色", User: "tester", Port: 2222}}
	term.record([]byte("off"))
	if _, e := os.Stat(r.folder); !os.IsNotExist(e) {
		t.Fatal("disabled logging touched disk")
	}
	opts := s.Options()
	opts.LogOutput = true
	opts.LogDays = 7
	opts.LogMB = 1
	must(t, s.Preferences(opts, nil))
	r.Configure()
	term.record([]byte("\x1b[32m会话\x1b[0m输出\r\nhello_"))
	term.cols = 90
	term.record([]byte("WORLD\x00\r\n"))
	r.finish(term.id)
	hits, e := r.Search("lab.test", time.Now().Format("2006-01-02"), "hello_world", 0)
	must(t, e)
	if hits.Total != 1 || !hits.Enabled || hits.Size <= 0 || hits.Clips[0].Server != "蓝色 · tester@lab.testing:2222" {
		t.Fatal(hits)
	}
	id := hits.Clips[0].ID
	raw, e := os.ReadFile(filepath.Join(r.folder, id+".xlog"))
	must(t, e)
	if bytes.Contains(raw, []byte("tester")) || bytes.Contains(raw, []byte("WORLD")) || bytes.Contains(raw, []byte("蓝色")) {
		t.Fatal("plaintext log")
	}
	v, e := r.Search("蓝色", "", "会话输出", 0)
	must(t, e)
	if v.Total != 1 {
		t.Fatal("ANSI lookup")
	}
	v, e = r.Search("bad-name", "", "", 0)
	must(t, e)
	if v.Total != 0 {
		t.Fatal("server filter")
	}
	v, e = r.Search("", "2000-01-01", "", 0)
	must(t, e)
	if v.Total != 0 {
		t.Fatal("date filter")
	}
	frames, e := r.Replay(id)
	must(t, e)
	if len(frames) != 2 || frames[0].Cols != 110 || frames[1].Cols != 90 || string(frames[1].Data) != "WORLD\x00\r\n" {
		t.Fatal(frames)
	}
	if e := r.Delete("../profiles"); e == nil {
		t.Fatal("accepted invalid log id")
	}
	// Restart without reusing in-memory records.
	b.Shutdown()
	b2 := NewBroker(s)
	defer b2.Shutdown()
	r = b2.Logs
	term.broker = b2
	term.ctx = b2.ctx
	_, e = r.Replay(id)
	must(t, e)
	old := time.Now().AddDate(0, 0, -10)
	must(t, os.Chtimes(filepath.Join(r.folder, id+".xlog"), old, old))
	unrelated := filepath.Join(r.folder, "keep.log")
	must(t, os.WriteFile(unrelated, []byte("unrelated"), 0600))
	v, e = r.Search("", "", "", 0)
	must(t, e)
	if v.Total != 0 {
		t.Fatal("expired clip retained")
	}
	for i := 0; i < 240; i++ {
		term.record([]byte(strings.Repeat("A", 24<<10)))
	}
	term.record([]byte("still-here"))
	r.finish(term.id)
	v, e = r.Search("", "", "still-here", 0)
	must(t, e)
	if v.Total != 1 || v.Size > 1<<20 {
		t.Fatal("size limit", v)
	}
	must(t, r.Delete(v.Clips[0].ID))
	v, e = r.Search("", "", "still-here", 0)
	must(t, e)
	if v.Total != 0 {
		t.Fatal("deleted log listed")
	}
	if _, e = os.Stat(unrelated); e != nil {
		t.Fatal(e)
	}
	opts.LogOutput = false
	must(t, s.Preferences(opts, nil))
	r.Configure()
	term.record([]byte("after-disabled"))
	v, e = r.Search("", "", "after-disabled", 0)
	must(t, e)
	if v.Total != 0 || v.Enabled {
		t.Fatal("recording didn't stop")
	}
}

// Simulate a slow disk: the writer is still flushing an earlier block when
// the user turns recording off. The last accepted output must survive.
func TestLogDrainOnDisable(t *testing.T) {
	s := tempStore(t)
	opts := s.Options()
	opts.LogOutput = true
	must(t, s.Preferences(opts, nil))
	b := NewBroker(s)
	defer b.Shutdown()
	r := b.Logs
	term := &endpoint{broker: b, ctx: b.ctx, id: "test", cols: 80, rows: 24, host: Host{Protocol: "local", Name: "demo"}}
	started, release := make(chan struct{}), make(chan struct{})
	r.events <- logEvent{reply: make(chan error, 1), barrier: func() error {
		close(started)
		<-release
		return nil
	}}
	<-started
	term.record([]byte("before-disable"))
	opts.LogOutput = false
	if err := s.Preferences(opts, nil); err != nil {
		close(release)
		t.Fatal(err)
	}
	finished := make(chan struct{})
	go func() { r.Configure(); close(finished) }()
	timeout := time.Now().Add(3 * time.Second)
	for r.enabled.Load() && time.Now().Before(timeout) {
		time.Sleep(time.Millisecond)
	}
	accepting := r.enabled.Load()
	term.record([]byte("after-disable"))
	close(release)
	<-finished
	if accepting {
		t.Fatal("did not stop admission")
	}
	result, e := r.Search("", "", "before-disable", 0)
	must(t, e)
	if result.Total != 1 || result.Enabled {
		t.Fatal("lost pending output", result)
	}
	result, e = r.Search("", "", "after-disable", 0)
	must(t, e)
	if result.Total != 0 {
		t.Fatal("recorded output after opt-out")
	}
}
