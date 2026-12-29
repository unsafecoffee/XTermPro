package main

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

// Only the Go test binary contains this loopback bridge. The Windows desktop
// uses Wails IPC, has no HTTP listener and never reads these variables.
type labKey struct{ cipher.AEAD }

func (l labKey) Seal(b []byte) ([]byte, error) { return l.AEAD.Seal(nil, nil, b, nil), nil }
func (l labKey) Open(b []byte) ([]byte, error) { return l.AEAD.Open(nil, nil, b, nil) }

type testDialogs struct{ dir string }

func (d testDialogs) pick(k string) ([]string, error) {
	switch k {
	case "xtpw":
		return []string{filepath.Join(d.dir, "ui-backup.xtpw")}, nil
	case "xtp":
		return []string{filepath.Join(os.Getenv("XTP_MAC_FIXTURES"), "encrypted.xtp")}, nil
	case "image":
		return []string{"../Sources/Wallpapers/aurora.png"}, nil
	case "files":
		return []string{filepath.Join(d.dir, "UI upload.txt")}, nil
	case "key":
		return []string{filepath.Join(d.dir, "agent_key")}, nil
	case "csv":
		return []string{filepath.Join(d.dir, "hosts.csv")}, nil
	}
	return nil, errors.New("unsupported picker")
}
func (d testDialogs) save(k, name string) (string, error) {
	if k == "backup" || k == "backupWithPasswords" {
		return filepath.Join(d.dir, "ui-backup.xtpw"), nil
	}
	return filepath.Join(d.dir, "download-"+suggestFile(name)), nil
}
func (d testDialogs) approveUpload([]string, string) bool { return false }
func labStore(t *testing.T, dir string) (*core.Store, labKey) {
	t.Helper()
	var key [32]byte
	_, _ = rand.Read(key[:])
	block, _ := aes.NewCipher(key[:])
	gcm, _ := cipher.NewGCMWithRandomNonce(block)
	store, err := core.OpenStore(dir, labKey{gcm})
	if err != nil {
		t.Fatal(err)
	}
	return store, labKey{gcm}
}

type extensionless struct{ testDialogs }

func (d extensionless) save(kind, name string) (string, error) {
	return filepath.Join(d.dir, "ui-backup"), nil
}

func TestBackupDialogLifecycle(t *testing.T) {
	dir := t.TempDir()
	store, _ := labStore(t, dir)
	d := Desktop{engine: core.NewBroker(store), ui: extensionless{testDialogs{dir}}}
	defer d.engine.Shutdown()
	host, err := store.SaveHost(core.Host{Host: "check.invalid", User: "fixture"}, "only-in-backup", false)
	if err != nil {
		t.Fatal(err)
	}
	run := func(op string, r request) any {
		t.Helper()
		v, err := d.handleBackup(op, r)
		if err != nil {
			t.Fatal(op, err)
		}
		return v
	}
	fail := func(op string, r request) {
		t.Helper()
		if _, err := d.handleBackup(op, r); err == nil {
			t.Fatalf("unexpected success: %s", op)
		}
	}
	r := request{Password: "test-backup-password", WithPasswords: true}
	run("createBackup", r)
	fail("createBackup", request{Password: "different-password"})
	if err := store.Remove("host", host.ID); err != nil {
		t.Fatal(err)
	}
	r.ID = run("pickBackup", request{}).(string)
	fail("restoreBackup", r)
	old := r
	r.ID = run("pickBackup", request{}).(string)
	run("discardBackup", old)
	fail("previewBackup", old)
	if err := os.Remove(filepath.Join(dir, "ui-backup.xtpw")); err != nil {
		t.Fatal(err)
	}
	preview := run("previewBackup", r).(core.BackupPreview)
	data, err := json.Marshal(preview)
	if err != nil || strings.Contains(string(data), "check.invalid") || strings.Contains(string(data), "only-in-backup") ||
		preview.Hosts != 1 || preview.Passwords != 1 || len(store.Snapshot().Hosts) != 0 {
		t.Fatal("preview contained private values or changed the inventory")
	}
	fail("previewBackup", r)
	fail("restoreBackup", old)
	run("restoreBackup", r)
	fail("restoreBackup", r)
	if got := store.Snapshot().Hosts; len(got) != 1 || !got[0].Saved || got[0].ID == host.ID {
		t.Fatal("unexpected restored inventory")
	}
}

func TestDesktopUI(t *testing.T) {
	if os.Getenv("XTP_UI_LAB") != "1" {
		t.Skip("use npm run test:ui")
	}
	dir := t.TempDir()
	store, key := labStore(t, dir)
	a := Desktop{engine: core.NewBroker(store), ui: testDialogs{dir}, checkEnvironment: func() (string, bool) {
		if err := core.CheckProfile(key); err != nil {
			return err.Error(), true
		}
		return "测试环境\n临时资料库读写通过", false
	}}
	defer a.engine.Shutdown()
	python := os.Getenv("XTP_LAB_PY")
	if python != "" {
		child := exec.Command(python, "../Tests/Lab/server.py", dir)
		child.Stderr = os.Stderr
		child.Env = append(os.Environ(), "PYTHONDONTWRITEBYTECODE=1")
		if err := child.Start(); err != nil {
			t.Fatal(err)
		}
		defer func() { _ = child.Process.Signal(os.Interrupt); _ = child.Wait() }()
		for i := 0; i < 200; i++ {
			if _, e := os.Stat(filepath.Join(dir, "port")); e == nil {
				break
			}
			time.Sleep(50 * time.Millisecond)
		}
		if _, e := os.Stat(filepath.Join(dir, "port")); e != nil {
			t.Fatal("SSH fixture did not start")
		}
	}
	if err := os.WriteFile(filepath.Join(dir, "UI upload.txt"), []byte("hello 你好"), 0600); err != nil {
		t.Fatal(err)
	}
	var hosts strings.Builder
	hosts.WriteString("host,user,group\n")
	for i := 1; i <= 500; i++ {
		fmt.Fprintf(&hosts, "server-%d.example.org,dev,开发-%d\n", i, (i-1)/25)
	}
	if err := os.WriteFile(filepath.Join(dir, "hosts.csv"), []byte(hosts.String()), 0600); err != nil {
		t.Fatal(err)
	}
	token := make([]byte, 32)
	_, _ = rand.Read(token)
	session := hex.EncodeToString(token)
	mux := http.NewServeMux()
	mux.Handle("/", http.FileServer(http.Dir("frontend/dist")))
	mux.HandleFunc("POST /lab", func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-XTP-Test") != session || r.Header.Get("Sec-Fetch-Site") != "same-origin" {
			http.Error(w, "forbidden", 403)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		var req struct{ Action, Data string }
		if err := json.NewDecoder(io.LimitReader(r.Body, 10<<20)).Decode(&req); err != nil {
			http.Error(w, "bad request", 400)
			return
		}
		var answer any
		var e error
		if req.Action == "poll" {
			answer = a.Poll()
		} else {
			answer, e = a.Call(req.Action, req.Data)
		}
		failure := ""
		if e != nil {
			failure = e.Error()
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"data": answer, "error": failure})
	})
	server := httptest.NewServer(mux)
	defer server.CloseClientConnections()
	defer server.Close()
	defer a.engine.Shutdown()
	test := exec.Command("node", "tests/desktop.mjs")
	test.Env = append(os.Environ(), "XTP_UI_URL="+server.URL, "XTP_UI_TOKEN="+session, "XTP_UI_DIR="+dir)
	test.Stdout = os.Stdout
	test.Stderr = os.Stderr
	if err := test.Run(); err != nil {
		t.Fatal(err)
	}
}
