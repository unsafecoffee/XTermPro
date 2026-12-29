package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
	"github.com/unsafecoffee/XTermPro/windows/internal/fixed"
)

func TestStandaloneIsolation(t *testing.T) {
	tmp := t.TempDir()
	app := filepath.Join(tmp, "绿色 试用")
	if err := os.Mkdir(app, 0700); err != nil {
		t.Fatal(err)
	}
	exe := filepath.Join(app, "XTerm Pro.exe")
	never := func() (string, error) { t.Fatal("queried installed profile"); return "", nil }
	p, e := layoutFor(exe, fixed.Version, never)
	if e != nil || p.data != filepath.Join(app, "Data") || p.browser != filepath.Join(app, "Runtime") || p.webData() != filepath.Join(app, "Data", "WebView2") || !p.portable {
		t.Fatalf("%+v %v", p, e)
	}
	if _, e := os.Stat(p.data); !os.IsNotExist(e) {
		t.Fatal("path resolution created profile")
	}
	if _, e = layoutFor("relative.exe", fixed.Version, never); e == nil {
		t.Fatal("relative path accepted")
	}
	if _, e = layoutFor(exe, "wrong-version", never); e == nil {
		t.Fatal("incompatible runtime accepted")
	}
	if e = p.prepareData(); e != nil {
		t.Fatal(e)
	}
	file := filepath.Join(p.data, "profiles.dat")
	if e := os.WriteFile(file, []byte("existing"), 0600); e != nil {
		t.Fatal(e)
	}
	if e = p.prepareData(); e != nil {
		t.Fatal(e)
	}
	if v, e := os.ReadFile(file); e != nil || string(v) != "existing" {
		t.Fatal("changed user profile", e)
	}
	if list, e := os.ReadDir(p.webData()); e != nil || len(list) != 0 {
		t.Fatal("left write test files", e)
	}
	getCache := func() (string, error) { return tmp, nil }
	installed, e := layoutFor(filepath.Join(tmp, "Programs", "XTerm Pro", "XTerm Pro.exe"), "", getCache)
	if e != nil || installed.portable || installed.browser != "" || installed.data != filepath.Join(tmp, "XTerm Pro") || installed.instance == p.instance {
		t.Fatalf("installed: %+v %v", installed, e)
	}
	if err := os.Mkdir(p.browser, 0700); err != nil {
		t.Fatal(err)
	}
	portable, e := layoutFor(exe, "", getCache)
	if e != nil || !portable.portable || portable.data != installed.data || portable.browser != "" || portable.instance != installed.instance {
		t.Fatal("regular portable behavior changed")
	}
}
func TestDataDirectoryLinks(t *testing.T) {
	for _, name := range []string{"Data", "WebView2"} {
		t.Run(name, func(t *testing.T) {
			root, out := t.TempDir(), t.TempDir()
			p := clientLayout{data: filepath.Join(root, "Data"), browser: filepath.Join(root, "Runtime")}
			target := p.data
			if name == "WebView2" {
				if err := os.Mkdir(p.data, 0700); err != nil {
					t.Fatal(err)
				}
				target = p.webData()
			}
			if err := os.Symlink(out, target); err != nil {
				t.Skip(err)
			}
			if p.prepareData() == nil {
				t.Fatal("followed linked data")
			}
			if entries, err := os.ReadDir(out); err != nil || len(entries) > 0 {
				t.Fatal("wrote outside app directory", err)
			}
		})
	}
}

func TestStandaloneProfileCheckAndUpdateIsolation(t *testing.T) {
	tmp := t.TempDir()
	data := filepath.Join(tmp, "Data")
	store, key := labStore(t, data)
	if _, err := store.SaveHost(core.Host{Host: "fixture.invalid", Name: "保留原会话", User: "demo"}, "test-only", false); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(data, "profiles.dat")
	before, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	if err = core.CheckProfileAt(tmp, key); err != nil {
		t.Fatal(err)
	}
	after, err := os.ReadFile(file)
	if err != nil || !bytes.Equal(before, after) {
		t.Fatal("self-test changed profile", err)
	}
	if dirs, e := os.ReadDir(tmp); e != nil || len(dirs) != 1 || dirs[0].Name() != "Data" {
		t.Fatal("temporary self-test files", e)
	}
	d := &Desktop{engine: core.NewBroker(store)}
	defer d.engine.Shutdown()
	for _, action := range []string{"updateState", "checkUpdate", "dailyUpdate", "downloadUpdate", "showUpdate", "installUpdate"} {
		if _, err := d.Call(action, "{}"); err == nil || err.Error() != "当前环境不支持应用更新" {
			t.Fatal("offline updater", action, err)
		}
	}
}
