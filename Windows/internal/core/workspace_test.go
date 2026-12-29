package core

import (
	"bytes"
	"os"
	"reflect"
	"testing"
)

func TestLayoutRoundTrip(t *testing.T) {
	s := tempStore(t)
	w := WindowLayout{Tabs: []WindowTab{{Shell: "cmd"}, {Host: "dev.invalid", User: "tester", Protocol: "ssh", Port: 2222}}, Active: 1, Root: &Pane{Axis: "x", Ratio: .32, A: &Pane{Tabs: []int{0}}, B: &Pane{Tabs: []int{1}, Current: 1}}}
	must(t, s.SaveLayout(w))
	raw, e := os.ReadFile(s.layoutFile())
	must(t, e)
	if bytes.Contains(raw, []byte("dev.invalid")) {
		t.Fatal("unencrypted workspace")
	}
	got, e := s.LoadLayout()
	must(t, e)
	if !reflect.DeepEqual(*got, w) {
		t.Fatal("restore changed layout")
	}
	w.Root.B.Tabs[0] = 0
	if s.SaveLayout(w) == nil {
		t.Fatal("duplicate tab accepted")
	}
	w.Root.B.Tabs[0] = 1
	w.Tabs[0].Shell = "custom-command"
	if s.SaveLayout(w) == nil {
		t.Fatal("accepted unknown shell")
	}
	w.Tabs[0].Shell = "cmd"
	w.Root.Ratio = 1
	if s.SaveLayout(w) == nil {
		t.Fatal("accepted invalid ratio")
	}
	got, e = s.LoadLayout()
	must(t, e)
	if got.Root.Ratio != .32 {
		t.Fatal("failed layout save destroyed valid copy")
	}
	raw[len(raw)-1] ^= 1
	must(t, os.WriteFile(s.layoutFile(), raw, 0600))
	if _, e = s.LoadLayout(); e == nil {
		t.Fatal("damaged layout accepted")
	}
	must(t, s.SaveLayout(WindowLayout{}))
	if got, e = s.LoadLayout(); e != nil || got != nil {
		t.Fatal("layout clear failed")
	}
}

func (l lab) disconnects(h Host) {
	l.Helper()
	// A clean exit and an unexpected transport close must be distinguishable.
	l.login(Connect{ID: "clean-exit", Profile: h.ID})
	must(l.T, l.Input("clean-exit", "exit\r"))
	frame := l.until("clean-exit", func(f Frame) bool { return f.Kind == "end" })
	if frame.Meta.(map[string]bool)["retryable"] {
		l.Fatal("normal exit triggers retry")
	}
	l.login(Connect{ID: "lost", Profile: h.ID})
	t, e := l.lookup("lost")
	must(l.T, e)
	t.mu.Lock()
	client := t.remote
	t.mu.Unlock()
	ch, e := client.NewSession()
	must(l.T, e)
	_ = ch.Run("fixture disconnect")
	_ = ch.Close()
	frame = l.until("lost", func(f Frame) bool { return f.Kind == "end" })
	if !frame.Meta.(map[string]bool)["retryable"] {
		l.Fatal("transport failure not classified", frame.Data)
	}
	l.login(Connect{ID: "recovered", Profile: h.ID, Recovering: true, Host: h})
	must(l.T, l.Input("recovered", "echo new-connection\r"))
	l.output("recovered", "new-connection")
	l.Close("recovered")
	h.User = "changed"
	must(l.T, l.Start(Connect{ID: "changed-login", Profile: h.ID, Recovering: true, Host: h}))
	frame = l.until("changed-login", func(f Frame) bool { return f.Kind == "end" })
	if frame.Meta.(map[string]bool)["retryable"] || frame.Data == "" {
		l.Fatal("stale identity accepted")
	}
}
