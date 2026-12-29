package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestLocalPanelBounds(t *testing.T) {
	dir := t.TempDir()
	dest := filepath.Join(dir, "UI 接收")
	outside := filepath.Join(dir, "other")
	for _, d := range []string{outside, filepath.Join(dest, "日志")} {
		if e := os.MkdirAll(d, 0700); e != nil {
			t.Fatal(e)
		}
	}
	if e := os.WriteFile(filepath.Join(dest, "local.txt"), []byte("demo"), 0600); e != nil {
		t.Fatal(e)
	}
	link := filepath.Join(dest, "jump")
	linked := os.Symlink(outside, link) == nil
	desk := &Desktop{ui: testDialogs{dir: dir}}
	if _, e := desk.local.selected("", "fake.txt", false); e == nil {
		t.Fatal("closed view")
	}
	v, e := desk.localPanel(request{Kind: "pick"})
	if e != nil {
		t.Fatal(e)
	}
	if v.CanUp || v.Path != "UI 接收" {
		t.Fatal(v.Path)
	}
	if p, e := desk.local.selected(v.Revision, "local.txt", true); e != nil || p != filepath.Join(dest, "local.txt") {
		t.Fatal(e, p)
	}
	for _, name := range []string{"../test.txt", "project/other", "..", "", `a\b`, "C:relative", "foo:stream"} {
		if _, e := desk.local.selected(v.Revision, name, false); e == nil {
			t.Fatal("directory escape", name)
		}
	}
	if linked {
		if _, e := desk.localPanel(request{Kind: "enter", Name: "jump", Revision: v.Revision}); e == nil {
			t.Fatal("followed link")
		}
	}
	w, e := desk.localPanel(request{Kind: "enter", Name: "日志", Revision: v.Revision})
	if e != nil || !w.CanUp {
		t.Fatal(e)
	}
	if _, e := desk.local.selected(v.Revision, "local.txt", true); e == nil {
		t.Fatal("stale revision")
	}
	if _, e := desk.localPanel(request{Kind: "close", Revision: w.Revision}); e != nil {
		t.Fatal(e)
	}
	if _, e := desk.local.selected(w.Revision, "new.txt", false); e == nil {
		t.Fatal("access after close")
	}
}
