package core

import (
	"bytes"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

const fixturePassword = "win-跨设备-2026"

func testPhoto(t *testing.T, value byte) []byte {
	t.Helper()
	img := image.NewGray(image.Rect(0, 0, 4, 4))
	img.Pix[0] = value
	var buf bytes.Buffer
	must(t, png.Encode(&buf, img))
	return buf.Bytes()
}

func TestPortableBackupAcrossAccounts(t *testing.T) {
	s := tempStore(t)
	must(t, s.SaveCredential(Credential{Name: "研发账号", User: "demo", Default: true, Ranges: "192.0.2.0/24"}, "shared-test-secret", false))
	c := s.Snapshot().Credentials[0]
	_, e := s.SaveHost(Host{Host: "db.example.org", User: "tester", Name: "数据库", Group: "测试", Starred: true}, "host-test-secret", false)
	must(t, e)
	_, e = s.SaveHost(Host{Host: "build.example.org", Credential: c.ID}, "", false)
	must(t, e)
	_, e = s.SaveHost(Host{Host: "other.example.org", User: "dev", Key: `C:\local-key.pem`}, "", false)
	must(t, e)
	must(t, s.pin("db.example.org:22", "SHA256:demo-fingerprint"))
	prefs := s.Snapshot().Settings
	prefs.Commands = []Command{{Group: "运维", Name: "检查", Text: "echo 测试"}}
	prefs.Theme, prefs.Wallpaper = "light", "custom"
	photo := testPhoto(t, 37)
	must(t, s.Preferences(prefs, photo))
	before := s.Snapshot()
	if _, e = s.Backup("short", true); e == nil {
		t.Fatal("short password accepted")
	}
	encrypted, e := s.Backup(fixturePassword, true)
	must(t, e)
	encrypted2, e := s.Backup(fixturePassword, true)
	must(t, e)
	if bytes.Equal(encrypted, encrypted2) {
		t.Fatal("repeated backup returned identical ciphertext")
	}
	for _, word := range []string{"tester", "example.org", "host-test-secret", "shared-test-secret", "研发账号", fixturePassword} {
		if bytes.Contains(encrypted, []byte(word)) {
			t.Fatalf("visible data in backup: %s", word)
		}
	}
	to := tempStore(t)
	if _, e = to.PreviewBackup(encrypted, "wrong-password"); e == nil {
		t.Fatal("wrong password accepted")
	}
	corrupted := bytes.Clone(encrypted)
	corrupted[len(corrupted)/2] ^= 1
	for _, bad := range [][]byte{nil, encrypted[:9], encrypted[:len(encrypted)-1], corrupted, append(bytes.Clone(encrypted), 0)} {
		if _, e = to.PreviewBackup(bad, fixturePassword); e == nil {
			t.Fatal("corrupt input accepted")
		}
	}
	plan, e := to.PreviewBackup(encrypted, fixturePassword)
	must(t, e)
	v := plan.Preview
	if v.Hosts != 3 || v.Skipped != 0 || v.Credentials != 1 || v.Passwords != 2 || v.Keys != 1 || !v.Rules || !v.Custom || v.Commands != 1 {
		t.Fatal(v)
	}
	if _, e = os.Stat(to.file); !os.IsNotExist(e) {
		t.Fatal("preview wrote to disk")
	}
	b, _ := json.Marshal(v)
	if bytes.Contains(b, []byte("secret")) || bytes.Contains(b, []byte("tester")) || bytes.Contains(b, []byte("example.org")) {
		t.Fatal("preview leaked info")
	}
	must(t, plan.Apply(true, true))
	if e = plan.Apply(true, true); e == nil {
		t.Fatal("stale plan applied twice")
	}
	again, e := OpenStore(filepath.Dir(to.file), to.p)
	must(t, e)
	after := again.Snapshot()
	if len(after.Pins) != 0 || len(after.Hosts) != 3 || !after.Hosts[0].Starred || after.Hosts[0].Group != "测试" || after.Hosts[2].Key != "" ||
		after.Hosts[1].Credential != after.Credentials[0].ID || after.Credentials[0].ID == c.ID || !after.Credentials[0].Default || after.Credentials[0].Ranges != c.Ranges ||
		!reflect.DeepEqual(after.Settings, prefs) {
		t.Fatal("wrong restored profile")
	}
	for i, expected := range []string{"host-test-secret", "shared-test-secret", ""} {
		got, e := again.secret(after.Hosts[i])
		must(t, e)
		if got != expected {
			t.Fatal("secret was not re-wrapped")
		}
	}
	got, e := os.ReadFile(to.BackgroundPath())
	must(t, e)
	if !bytes.Equal(got, photo) {
		t.Fatal("wallpaper changed")
	}
	if !reflect.DeepEqual(before, s.Snapshot()) {
		t.Fatal("source profile changed")
	}
	without, e := s.Backup(fixturePassword, false)
	must(t, e)
	clean := tempStore(t)
	plan, e = clean.PreviewBackup(without, fixturePassword)
	must(t, e)
	if plan.Preview.Passwords != 0 {
		t.Fatal("included passwords without request")
	}
	must(t, plan.Apply(false, false))
	snap := clean.Snapshot()
	if snap.Credentials[0].Default || snap.Credentials[0].Ranges != "" || snap.Hosts[0].Saved || snap.Credentials[0].Saved || !reflect.DeepEqual(snap.Settings, defaults()) {
		t.Fatal("unrequested settings, credential rules or passwords")
	}
}

func TestBackupMergeWithoutOverwriting(t *testing.T) {
	a, b := tempStore(t), tempStore(t)
	for i, s := range []*Store{a, b} {
		name := []string{"PublicΣ", "publicς"}[i]
		must(t, s.SaveCredential(Credential{Name: name, User: "demo", Default: true}, "secret-"+s.file, false))
		_, e := s.SaveHost(Host{Host: "main.example.org", User: "operator"}, "login-"+s.file, false)
		must(t, e)
	}
	_, e := a.SaveHost(Host{Host: "new.example.org", Credential: a.Snapshot().Credentials[0].ID}, "", false)
	must(t, e)
	z, e := a.Backup(fixturePassword, true)
	must(t, e)
	r, e := b.PreviewBackup(z, fixturePassword)
	must(t, e)
	if v := r.Preview; v.Skipped != 1 || v.Hosts != 1 || v.Unlinked != 1 || v.Credentials != 0 || v.Passwords != 0 || v.Rules {
		t.Fatal(v)
	}
	must(t, b.pin("demo:22", "local-fingerprint"))
	if e = r.Apply(false, false); e == nil {
		t.Fatal("accepted outdated preview")
	}
	r, e = b.PreviewBackup(z, fixturePassword)
	must(t, e)
	must(t, r.Apply(false, false))
	snap := b.Snapshot()
	if len(snap.Hosts) != 2 || len(snap.Credentials) != 1 || snap.Hosts[1].Credential != "" || snap.Pins["demo:22"] != "local-fingerprint" {
		t.Fatal("bad merge")
	}
	pass, e := b.secret(snap.Hosts[0])
	must(t, e)
	if pass != "login-"+b.file {
		t.Fatal("overwrote local password")
	}
	pass, e = reveal(b.p, b.data.Secrets[snap.Credentials[0].ID])
	must(t, e)
	if pass != "secret-"+b.file {
		t.Fatal("overwrote shared credentials")
	}
	r, e = b.PreviewBackup(z, fixturePassword)
	must(t, e)
	if r.Preview.Hosts != 0 || r.Preview.Credentials != 0 {
		t.Fatal("duplicate entries on second import")
	}
}

func TestFailedBackupRestoreKeepsPreviousImageAndDatabase(t *testing.T) {
	src, dst := tempStore(t), tempStore(t)
	prefs := defaults()
	prefs.Wallpaper = "custom"
	old := testPhoto(t, 0)
	must(t, dst.Preferences(prefs, old))
	prefs.Size = 22
	must(t, src.Preferences(prefs, testPhoto(t, 65)))
	_, e := src.SaveHost(Host{Host: "test.example.org", User: "dev"}, "demo", false)
	must(t, e)
	z, e := src.Backup(fixturePassword, true)
	must(t, e)
	before, e := os.ReadFile(dst.file)
	must(t, e)
	r, e := dst.PreviewBackup(z, fixturePassword)
	must(t, e)
	dst.p.(*disposable).fail = true
	if e = r.Apply(true, false); e == nil {
		t.Fatal("restore succeeded despite disk encryption failure")
	}
	if _, e = dst.PreviewBackup(z, fixturePassword); e == nil {
		t.Fatal("password re-wrap should have failed")
	}
	dst.p.(*disposable).fail = false
	after, e := os.ReadFile(dst.file)
	must(t, e)
	current, e := os.ReadFile(dst.BackgroundPath())
	must(t, e)
	files, e := os.ReadDir(filepath.Dir(dst.file))
	must(t, e)
	if !bytes.Equal(before, after) || len(dst.Snapshot().Hosts) != 0 || !bytes.Equal(current, old) || len(files) != 2 {
		t.Fatal("partial restore")
	}
}

func TestBackup500(t *testing.T) {
	s, dst := tempStore(t), tempStore(t)
	var csv strings.Builder
	csv.WriteString("host,user,group\n")
	for i := range 500 {
		fmt.Fprintf(&csv, "host-%d.example.org,dev,测试-%d\n", i, i/20)
	}
	n, e := s.ImportCSV([]byte(csv.String()))
	must(t, e)
	if n != 500 {
		t.Fatal(n)
	}
	out, e := s.Backup(fixturePassword, false)
	must(t, e)
	r, e := dst.PreviewBackup(out, fixturePassword)
	must(t, e)
	if r.Preview.Hosts != 500 {
		t.Fatal("preview count")
	}
	must(t, r.Apply(false, false))
	if got := dst.Snapshot().Hosts; len(got) != 500 || got[499].Group != "测试-24" {
		t.Fatal("lost records")
	}
}
func TestExtraMigration(t *testing.T) {
	s, other := tempStore(t), tempStore(t)
	h, e := s.SaveHost(Host{Host: "lab.example.org", User: "tester"}, "", false)
	must(t, e)
	local, e := other.SaveHost(Host{Host: h.Host, User: h.User}, "locally-kept", false)
	must(t, e)
	must(t, s.Group("", "测试 / 空组"))
	w := WindowLayout{Tabs: []WindowTab{{Profile: h.ID, Protocol: h.Protocol, Host: h.Host, User: h.User, Port: h.Port}}, Root: &Pane{Tabs: []int{0}}}
	must(t, s.SaveSpace("测试", w, false))
	key := "ssh · tester@lab.example.org:22"
	f := Forward{ID: newID(), Peer: key, Kind: "local", Name: "预设", Port: 5812, Target: "127.0.0.1", To: 5218}
	must(t, s.change(func(d *state) error {
		d.Forwards = []Forward{f}
		d.Bookmarks = map[string][]string{key: {"/var/log"}}
		return nil
	}))
	data, e := s.Backup(fixturePassword, false)
	must(t, e)
	for pass := range 2 {
		plan, e := other.PreviewBackup(data, fixturePassword)
		must(t, e)
		p := plan.Preview
		if p.Forwards != 1-pass || p.Spaces != 1-pass || p.Bookmarks != 1-pass || p.Groups != 1-pass {
			t.Fatal(p)
		}
		must(t, plan.Apply(false, false))
	}
	if other.data.Forwards[0].ID == f.ID || other.Spaces()[0].Layout.Tabs[0].Profile != local.ID || len(other.data.Bookmarks[key]) != 1 {
		t.Fatal("incorrect merge")
	}
	pw, e := other.secret(local)
	must(t, e)
	if pw != "locally-kept" {
		t.Fatal("local password changed")
	}
}
