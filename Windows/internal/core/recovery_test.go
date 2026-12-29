package core

import (
	"bytes"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func TestUpgradeAndRollback(t *testing.T) {
	s := tempStore(t)
	secret := newID()
	must(t, s.SaveCredential(Credential{Name: "test", User: "tester"}, secret, false))
	_, e := s.SaveHost(Host{Host: "private.invalid", User: "tester", Protocol: "ssh", Key: "C:/test.key"}, secret, false)
	must(t, e)
	must(t, s.change(func(d *state) error { d.Pins["private.invalid:22"] = "test-pin"; return nil }))
	opts := s.Options()
	opts.Wallpaper = "custom"
	opts.Startup = "layout"
	photo := testPhoto(t, 31)
	must(t, s.Preferences(opts, photo))
	w := WindowLayout{Tabs: []WindowTab{{Shell: "cmd"}}, Root: &Pane{Tabs: []int{0}}}
	must(t, s.SaveLayout(w))
	before, e := os.ReadFile(s.file)
	must(t, e)
	must(t, s.FirstLaunch())
	must(t, s.FirstLaunch())
	after, e := os.ReadFile(s.file)
	must(t, e)
	if !bytes.Equal(before, after) {
		t.Fatal("launch rewrote vault")
	}
	points, e := s.Points()
	must(t, e)
	if len(points) != 1 || points[0].Hosts != 1 {
		t.Fatal(points)
	}
	id := points[0].ID
	name := filepath.Join(s.pointDir(), id+".xtpr")
	raw, e := os.ReadFile(name)
	must(t, e)
	if bytes.Contains(raw, photo) || bytes.Contains(raw, []byte(secret)) || bytes.Contains(raw, []byte("private.invalid")) {
		t.Fatal("recovery leaked data")
	}
	s2 := tempStore(t)
	must(t, os.MkdirAll(s2.pointDir(), 0700))
	must(t, os.WriteFile(filepath.Join(s2.pointDir(), id+".xtpr"), raw, 0600))
	if _, e = s2.RestorePoint(id); e == nil {
		t.Fatal("foreign recovery accepted")
	}
	_, e = s.SaveHost(Host{Host: "other.invalid", User: "test"}, "", false)
	must(t, e)
	must(t, s.SaveLayout(WindowLayout{}))
	must(t, s.Preferences(opts, testPhoto(t, 56)))
	saved, e := s.RestorePoint(id)
	must(t, e)
	loaded, e := OpenStore(filepath.Dir(s.file), s.p)
	must(t, e)
	got, e := loaded.LoadLayout()
	must(t, e)
	if !reflect.DeepEqual(got, &w) || len(loaded.data.Hosts) != 1 || loaded.data.Pins["private.invalid:22"] != "test-pin" || loaded.data.Hosts[0].Key != "C:/test.key" {
		t.Fatal("restore changed identity/layout")
	}
	found := false
	for _, v := range loaded.data.Secrets {
		got, err := reveal(loaded.p, v)
		must(t, err)
		if got == secret {
			found = true
		}
	}
	if !found {
		t.Fatal("lost secret")
	}
	bg, e := os.ReadFile(loaded.BackgroundPath())
	must(t, e)
	if !bytes.Equal(bg, photo) {
		t.Fatal("custom wallpaper missing")
	}
	_, e = loaded.RestorePoint(saved.ID)
	must(t, e)
	if len(loaded.data.Hosts) != 2 {
		t.Fatal("reverse restore lost inventory")
	}
	raw[len(raw)-1] ^= 1
	must(t, os.WriteFile(name, raw, 0600))
	if _, e = loaded.RestorePoint(id); e == nil || len(loaded.data.Hosts) != 2 {
		t.Fatal("corrupt restore affected vault")
	}
	must(t, loaded.DeletePoint(id))
	if loaded.DeletePoint("../profiles") == nil {
		t.Fatal("arbitrary path")
	}
}
