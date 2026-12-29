package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"
	"testing"
	"time"
)

type disposable struct {
	cipher.AEAD
	fail bool
}

func memoryKey() *disposable {
	var k [32]byte
	_, _ = rand.Read(k[:])
	block, _ := aes.NewCipher(k[:])
	a, _ := cipher.NewGCMWithRandomNonce(block)
	return &disposable{AEAD: a}
}
func (d *disposable) Seal(p []byte) ([]byte, error) {
	if d.fail {
		return nil, errors.New("fixture")
	}
	return d.AEAD.Seal(nil, nil, p, nil), nil
}
func (d *disposable) Open(p []byte) ([]byte, error) { return d.AEAD.Open(nil, nil, p, nil) }
func tempStore(t *testing.T) *Store {
	t.Helper()
	s, err := OpenStore(t.TempDir(), memoryKey())
	must(t, err)
	return s
}
func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
func TestPersistenceAndIsolation(t *testing.T) {
	dir := t.TempDir()
	key := memoryKey()
	s, e := OpenStore(dir, key)
	must(t, e)
	password := newID()
	h, e := s.SaveHost(Host{Host: "db.example.org", User: "tester"}, password, false)
	must(t, e)
	raw, e := os.ReadFile(s.file)
	must(t, e)
	if bytes.Contains(raw, []byte(password)) || bytes.Contains(raw, []byte("db.example")) {
		t.Fatal("cleartext on disk")
	}
	visible, _ := json.Marshal(s.Snapshot())
	if bytes.Contains(visible, []byte(password)) || strings.Contains(string(visible), "secrets") {
		t.Fatal("renderer sees secrets")
	}
	key.fail = true
	if e = s.Remove("host", h.ID); e == nil || len(s.Snapshot().Hosts) != 1 {
		t.Fatal("failed save changed the vault")
	}
	key.fail = false
	if _, e = OpenStore(dir, memoryKey()); e == nil {
		t.Fatal("opened with different key")
	}
	s, e = OpenStore(dir, key)
	must(t, e)
	if p, e := s.secret(h); e != nil || p != password {
		t.Fatal("stored login was not restored")
	}
	h.Host = "elsewhere.example.org"
	h, e = s.SaveHost(h, "", false)
	must(t, e)
	if p, e := s.secret(h); e != nil || p != "" || h.Saved {
		t.Fatal("inherited password at changed endpoint")
	}
	must(t, os.WriteFile(s.file, []byte("invalid"), 0600))
	if _, e = OpenStore(dir, key); e == nil {
		t.Fatal("opened corrupt vault")
	}
}
func TestBackgroundCommit(t *testing.T) {
	key := memoryKey()
	dir := t.TempDir()
	s, e := OpenStore(dir, key)
	must(t, e)
	prefs := s.Snapshot().Settings
	prefs.Wallpaper = "custom"
	must(t, s.Preferences(prefs, []byte("first")))
	key.fail = true
	if e = s.Preferences(prefs, []byte("second")); e == nil {
		t.Fatal("commit should fail")
	}
	key.fail = false
	s, e = OpenStore(dir, key)
	must(t, e)
	old, e := os.ReadFile(s.BackgroundPath())
	must(t, e)
	if string(old) != "first" {
		t.Fatal("previous image lost")
	}
	must(t, s.Preferences(prefs, []byte("third")))
	data, e := os.ReadFile(s.BackgroundPath())
	must(t, e)
	if string(data) != "third" {
		t.Fatal("incorrect replacement")
	}
}

func TestCredentialRouting(t *testing.T) {
	all := []Credential{{ID: "default", Default: true, User: "me"}, {ID: "site", User: "me", Ranges: "192.0.2.0/24，2001:db8::/32"}, {ID: "one", User: "me", Ranges: "192.0.2.42"}}
	for _, tt := range []struct {
		h, u, p, w string
		ask        bool
	}{
		{"192.0.2.42", "me", "ssh", "one", false}, {"192.0.2.17", "", "ssh", "site", false}, {"example.org", "me", "ssh", "default", true}, {"2001:db8::1", "me", "sftp", "site", false}, {"192.0.2.42", "someone", "ssh", "", false}, {"192.0.2.42", "me", "ftp", "", false},
	} {
		c, ok := matchCredential(all, Host{User: tt.u, Host: tt.h, Protocol: tt.p})
		if c.ID != tt.w || ok != tt.ask {
			t.Fatal(tt, c, ok)
		}
	}
	all = append(all, Credential{ID: "conflict", User: "me", Ranges: "192.0.2.42"})
	if c, _ := matchCredential(all, Host{User: "me", Host: "192.0.2.42", Protocol: "ssh"}); c.ID != "" {
		t.Fatal("ambiguous rule silently selected")
	}
	s := tempStore(t)
	must(t, s.SaveCredential(Credential{Name: "my account", User: "me", Default: true}, "p", false))
	c := s.Snapshot().Credentials[0]
	h, e := s.SaveHost(Host{Host: "example.org", Credential: c.ID}, "", false)
	must(t, e)
	must(t, s.SaveCredential(c, "new", false))
	if p, e := s.secret(h); e != nil || p != "new" {
		t.Fatal("bound credentials not refreshed")
	}
	must(t, s.Remove("credential", c.ID))
	if s.Snapshot().Hosts[0].Credential != "" {
		t.Fatal("dangling credential")
	}
}
func TestImport500(t *testing.T) {
	s := tempStore(t)
	var text strings.Builder
	text.WriteString("name,host,user,port,protocol,group,tags,password\n")
	for i := range 500 {
		fmt.Fprintf(&text, "=test%d,db-%d.example.org,me,22,ssh,研发,存储,NeverExport\n", i, i)
	}
	n, e := s.ImportCSV([]byte(text.String()))
	must(t, e)
	if n != 500 {
		t.Fatal(n)
	}
	n, e = s.ImportCSV([]byte(text.String()))
	must(t, e)
	if n != 0 {
		t.Fatal(n)
	}
	out, e := s.CSV()
	must(t, e)
	if bytes.Contains(out, []byte("NeverExport")) || !bytes.Contains(out, []byte("'=test0")) {
		t.Fatal("unsafe export")
	}
	if n, e = s.ImportCSV([]byte("host,user\nhost1,u\nhost2,\n")); e == nil || n != 0 || len(s.Snapshot().Hosts) != 500 {
		t.Fatal("partial import")
	}
	other := tempStore(t)
	n, e = other.ImportCSV(out)
	must(t, e)
	if n != 500 || other.Snapshot().Hosts[0].Name != "=test0" {
		t.Fatal("roundtrip failed")
	}
}
func TestLocalConsole(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	must(t, SelfCheck(ctx))
	cancel()
	if !errors.Is(SelfCheck(ctx), context.Canceled) {
		t.Fatal("console started after cancellation")
	}
}

func TestProfileCheck(t *testing.T) {
	dir := t.TempDir()
	for _, name := range []string{"TMP", "TEMP", "TMPDIR"} {
		t.Setenv(name, dir)
	}
	key := memoryKey()
	must(t, CheckProfile(key))
	key.fail = true
	if err := CheckProfile(key); err == nil || strings.Contains(err.Error(), dir) {
		t.Fatal("self-test did not report a private failure")
	}
	files, err := os.ReadDir(dir)
	must(t, err)
	if len(files) != 0 {
		t.Fatal("self-test left temporary files")
	}
}
func TestDirectoryQuoting(t *testing.T) {
	for _, bad := range []string{"../foo", "/tmp/../test", "/a\r\nb", "a", "/a\x00b"} {
		if validDir(bad) {
			t.Fatalf("accepted %q", bad)
		}
	}
	cmd, token := launch("/目录/'$(echo MARK);`echo abc`")
	if token == "" || strings.Contains(cmd, "MARK") || strings.Contains(cmd, "echo abc") {
		t.Fatal("unsafe shell path")
	}
}
func TestPreviewThreeUpgrade(t *testing.T) {
	// Construct the previous wire format explicitly. The temporary protector
	// is the only substitution for Windows DPAPI on the cross-build host.
	key := memoryKey()
	dir := t.TempDir()
	password := newID()
	secret, err := protect(key, password)
	must(t, err)
	body := fmt.Sprintf(`{
		"settings":{"theme":"light","shell":"powershell","size":17,"history":10000,"autoCopy":true,"rightPaste":true,
		  "confirmClose":true,"remember":true,"wallpaper":"liyue","opacity":22,"wordPattern":"","startup":"layout",
		  "commands":[{"name":"目录","text":"pwd"}],"reconnect":true,"retryCount":3,"retrySeconds":5,"logOutput":true,
		  "logDays":30,"logMB":100,"checkDaily":false,"updateTrack":"preview"},
		"hosts":[{"id":"11111111111111111111111111111111","host":"preview.example.org","user":"tester","port":2222,
		  "credential":"22222222222222222222222222222222","name":"测试服务","protocol":"ssh","group":"演示","starred":true}],
		"credentials":[{"id":"22222222222222222222222222222222","name":"共享","user":"tester","saved":true}],
		"pins":{"preview.example.org:2222":"test-fingerprint"},
		"secrets":{"22222222222222222222222222222222":%q}
	}`, secret)
	raw, err := key.Seal([]byte(body))
	must(t, err)
	file := dir + string(os.PathSeparator) + "profiles.dat"
	source := append([]byte("XTPW\x01"), raw...)
	must(t, os.WriteFile(file, source, 0600))
	s, err := OpenStore(dir, key)
	must(t, err)
	data, err := os.ReadFile(file)
	must(t, err)
	if !bytes.Equal(data, source) {
		t.Fatal("upgrade rewrote the file on open")
	}
	check := func(s *Store) {
		v := s.Snapshot()
		if len(v.Hosts) != 1 || len(v.Credentials) != 1 || !v.Hosts[0].Starred ||
			v.Pins["preview.example.org:2222"] != "test-fingerprint" || v.Settings.Wallpaper != "liyue" ||
			v.Settings.Theme != "light" || len(v.Settings.Commands) != 1 || v.Settings.Commands[0].Text != "pwd" ||
			!v.Settings.Reconnect || !v.Settings.LogOutput || v.Settings.MonitorBackground || v.Settings.MonitorNotify {
			t.Fatal("Preview 3 configuration changed")
		}
		value, e := s.secret(v.Hosts[0])
		must(t, e)
		if value != password {
			t.Fatal("shared credential was lost")
		}
	}
	check(s)
	must(t, s.Group("", "测试 / 预览"))
	opt := s.Options()
	opt.Cursor = "bar"
	must(t, s.Preferences(opt, nil))
	s, err = OpenStore(dir, key)
	must(t, err)
	check(s)
	if s.Options().Cursor != "bar" || len(s.Snapshot().Groups) == 0 {
		t.Fatal("new preferences lost")
	}
}
