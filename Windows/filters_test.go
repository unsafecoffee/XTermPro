package main

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"testing"
	"time"
	"unicode/utf16"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

func TestFilterViewLifetime(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	v := filterView{cancel: cancel, listing: "view", token: "active", id: "peer",
		dir:  core.Directory{Path: "/dir", Entries: []core.Entry{{Name: "first"}}},
		hits: []core.FilterRow{{Relative: "first"}, {Relative: "last"}}}
	r := request{ID: "peer", Dir: "/dir", Token: "active", Indexes: []int{1}}
	v.reset("stale")
	v.release("old view")
	selected, _, e := v.selection(r)
	if e != nil || len(selected) != 1 || selected[0].Relative != "last" || ctx.Err() != nil {
		t.Fatal("stale cancel discarded an active selection")
	}
	for _, indexes := range [][]int{nil, {-1}, {2}, {1, 1}} {
		r.Indexes = indexes
		if _, _, e := v.selection(r); !errors.Is(e, staleFilter) {
			t.Fatal("invalid index accepted", indexes)
		}
	}
	r.Indexes = []int{1}
	v.release("view")
	if ctx.Err() == nil || v.dir.Entries != nil || v.hits != nil {
		t.Fatal("scan retained after navigation")
	}
	if _, _, e := v.selection(r); !errors.Is(e, staleFilter) {
		t.Fatal("stale filter accepted")
	}
}

func TestFilteredSessions(t *testing.T) {
	python := os.Getenv("XTP_LAB_PY")
	if python == "" {
		t.Skip("requires the isolated loopback fixture")
	}
	dir := t.TempDir()
	check := func(e error) {
		t.Helper()
		if e != nil {
			t.Fatal(e)
		}
	}
	cmd := exec.Command(python, "../Tests/Lab/server.py", dir)
	cmd.Env = append(os.Environ(), "PYTHONDONTWRITEBYTECODE=1")
	check(cmd.Start())
	defer func() {
		if err := cmd.Process.Signal(os.Interrupt); err != nil {
			_ = cmd.Process.Kill()
		}
		_ = cmd.Wait()
	}()
	for i := 0; i < 200; i++ {
		if _, e := os.Stat(filepath.Join(dir, "ftp")); e == nil {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	get := func(name string) string {
		data, err := os.ReadFile(filepath.Join(dir, name))
		check(err)
		return string(data)
	}
	log := "2026-12-25 20:55:40 event\n  detail\n"
	base := filepath.Join(dir, "remote", "logs", "node")
	check(os.MkdirAll(base, 0700))
	for _, name := range []string{"service.log", "service2.log", "ignore.txt"} {
		check(os.WriteFile(filepath.Join(base, name), []byte(log), 0600))
	}
	store, _ := labStore(t, t.TempDir())
	a := &Desktop{engine: core.NewBroker(store), ui: testDialogs{dir}}
	defer a.engine.Shutdown()
	// Two transports to the same host must not collapse their subtrees.
	for _, target := range []struct{ id, kind, port string }{{"one", "sftp", "port"}, {"two", "ftp", "ftp"}} {
		port, e := strconv.Atoi(get(target.port))
		check(e)
		check(a.engine.Start(core.Connect{ID: target.id, Host: core.Host{Host: "127.0.0.1", Port: port, Protocol: target.kind, User: "tester"}}))
		ready := false
		for !ready {
			frames := a.engine.Poll()
			if len(frames) == 0 {
				t.Fatal("timeout waiting for test session")
			}
			for _, f := range frames {
				if f.ID != target.id {
					continue
				}
				switch f.Kind {
				case "prompt":
					p := f.Meta.(core.Prompt)
					if p.Type != "plaintext" && p.Type != "trust" && p.Type != "password" {
						t.Fatalf("unexpected prompt %s", p.Type)
					}
					value := ""
					if p.Type == "password" {
						value = get("password")
					}
					check(a.engine.Reply(core.Reply{Token: p.Token, Value: value, Accept: true}))
				case "ready":
					ready = true
				case "end", "warning":
					t.Fatalf("%s %s", f.Kind, f.Data)
				}
			}
		}
	}
	r := request{ID: "one", Dir: "/logs", Token: "directory"}
	_, e := a.remoteList(r)
	check(e)
	r.Token = "query"
	r.Targets = []string{"two", "one", "two"}
	r.Filter = core.FilterSpec{Mode: "auto", Name: "service", Recursive: true, Probe: true, Zone: "UTC", Center: "2026-12-25T20:55:40"}
	result, e := a.filterFiles(r)
	check(e)
	if len(result.Rows) != 4 || result.Sampled != 4 || result.Skipped != 0 {
		t.Fatalf("unexpected result %+v", result)
	}
	set, e := dragManifest(t.Context(), a.engine, r.Dir, result.Rows)
	check(e)
	manifest, e := set.wait()
	check(e)
	if len(manifest) != 8 || manifest[0].reader != nil || manifest[1].reader != nil || manifest[2].reader == nil ||
		string(utf16.Decode(manifest[2].name)) != `127.0.0.1\node\service.log` {
		t.Fatalf("unexpected virtual file structure %+v", manifest)
	}
	r.Indexes = []int{3, 0, 2, 1}
	r.Kind = "export"
	jobs, e := a.transferFiltered(r)
	check(e)
	if len(jobs.([]string)) != 2 {
		t.Fatal("one job expected per session")
	}
	done := map[string]bool{}
	for len(done) < 2 {
		frames := a.engine.Poll()
		if len(frames) == 0 {
			t.Fatal("timeout waiting for filtered export")
		}
		for _, frame := range frames {
			if frame.Kind != "progress" {
				continue
			}
			job := frame.Meta.(core.Transfer)
			if job.Status == "running" {
				continue
			}
			if job.Status != "done" || job.Files != 2 {
				t.Fatalf("bad transfer %+v", job)
			}
			done[job.Session] = true
		}
	}
	for _, group := range []string{"127.0.0.1", "127.0.0.1 (2)"} {
		for _, name := range []string{"service.log", "service2.log"} {
			if get(filepath.Join("UI 接收", group, "node", name+".filtered.log")) != log {
				t.Fatal("mismatched export")
			}
		}
	}
}
