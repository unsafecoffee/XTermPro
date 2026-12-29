package main

import (
	"bytes"
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

func TestWindowOutputFenceAndFallback(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	link := &windowLink{id: "source", token: "window-123", ctx: ctx, cancel: cancel, initial: make(chan core.Frame, 1), live: make(chan core.Frame, 2)}
	p := &windowPool{active: map[string]*windowLink{"source": link}}
	if p.update("source", link.token, "windowInit", "early") == nil {
		t.Fatal("accepted startup before snapshot boundary")
	}
	p.mirror([]core.Frame{
		{Kind: "output", ID: "source", Data: "already on screen"},
		{Kind: "window", ID: "source", Data: "outdated", Meta: map[string]any{"action": "open"}},
		{Kind: "output", ID: "source", Data: "already included"},
		{Kind: "window", ID: "source", Data: link.token, Meta: map[string]any{"action": "open"}},
		{Kind: "output", ID: "not-source", Data: "another session"},
		{Kind: "auth", ID: "source", Data: "auth request"},
		{Kind: "output", ID: "source", Data: "after boundary"},
	})
	if p.update("source", "stale-token", "windowInit", "wrong") == nil || p.update("source", link.token, "windowInit", "screen") != nil || p.update("source", link.token, "windowInit", "twice") == nil {
		t.Fatal("bad initial token or duplicate init")
	}
	if len(link.initial) != 1 || (<-link.initial).Data != "screen" || len(link.live) != 1 || (<-link.live).Data != "after boundary" {
		t.Fatal("leaked or repeated output")
	}
	link.offer(core.Frame{Kind: "output", Data: "a"})
	link.offer(core.Frame{Kind: "output", Data: "b"})
	if ctx.Err() != nil {
		t.Fatal("early termination")
	}
	link.offer(core.Frame{Kind: "output", Data: "c"})
	if ctx.Err() == nil {
		t.Fatal("unresponsive window should fall back to the main view")
	}
}
func TestWindowOnlyTerminalActions(t *testing.T) {
	var out bytes.Buffer
	s := newSatellite(strings.NewReader("{\"kind\":\"output\",\"data\":\"line\"}\n"), &out)
	select {
	case <-s.done:
	case <-time.After(time.Second):
		t.Fatal("pipe EOF")
	}
	if got := s.Poll(); len(got) != 1 || got[0].Data != "line" || s.Poll() != nil {
		t.Fatal("pipe polling")
	}
	for _, op := range []string{"snapshot", "credentials", "saveHost", "start", "connect", "runSelected", "windowOpen", "editorOpen", "downloadUpdate", "local", "stopRun", "saveRun", "preferences", "close"} {
		if _, e := s.Call(op, "{}"); e == nil {
			t.Fatalf("unexpected operation: %s", op)
		}
	}
	if out.Len() > 0 {
		t.Fatal("rejected operation reached parent")
	}
	if _, e := s.Call("resize", `{"id":"unrelated","rows":50000,"cols":-123}`); e != nil {
		t.Fatal(e)
	}
	var event windowInput
	if json.Unmarshal(out.Bytes(), &event) != nil || event.Rows != 1000 || event.Cols != 2 || event.Op != "resize" || strings.Contains(out.String(), "unrelated") {
		t.Fatal("window attempted to select a different session")
	}
}
