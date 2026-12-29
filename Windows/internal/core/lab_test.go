package core

import (
	"bytes"
	"crypto/rand"
	"crypto/x509"
	"encoding/base64"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

type lab struct {
	*testing.T
	*Broker
	dir string
	pw  string
}

func (l lab) read(name string) string {
	data, e := os.ReadFile(filepath.Join(l.dir, name))
	must(l.T, e)
	return string(data)
}
func (l lab) address(kind string) Host {
	key := kind
	if kind == "ssh" || kind == "sftp" {
		key = "port"
	}
	port, e := strconv.Atoi(l.read(key))
	must(l.T, e)
	return Host{Host: "127.0.0.1", Protocol: kind, Port: port, User: "tester"}
}

func (l lab) until(id string, until func(Frame) bool) Frame {
	l.Helper()
	timer := time.NewTimer(12 * time.Second)
	defer timer.Stop()
	for {
		select {
		case f := <-l.frames:
			if f.ID != id {
				continue
			}
			if until(f) {
				return f
			}
			if f.Kind == "warning" || f.Kind == "end" {
				l.Fatalf("unexpected %s on %s: %s", f.Kind, id, f.Data)
			}
		case <-timer.C:
			l.Fatalf("timed out on %s", id)
		}
	}
}
func (l lab) login(c Connect, expected ...string) Host {
	l.Helper()
	must(l.T, l.Start(c))
	result := l.until(c.ID, func(f Frame) bool {
		if f.Kind == "prompt" {
			p := f.Meta.(Prompt)
			if len(expected) == 0 || p.Type != expected[0] {
				l.Fatalf("unexpected prompt %s", p.Type)
			}
			expected = expected[1:]
			value := ""
			switch p.Type {
			case "password", "passphrase":
				value = l.pw
			case "challenge":
				value = l.read("otp")
			}
			must(l.T, l.Reply(Reply{Token: p.Token, Value: value, Accept: true, Remember: true}))
		}
		return f.Kind == "ready"
	})
	if len(expected) > 0 {
		l.Fatalf("missing prompt %s", expected[0])
	}
	return result.Meta.(Host)
}
func (l lab) output(id, needle string) {
	l.Helper()
	var got string
	l.until(id, func(f Frame) bool {
		if f.Kind == "output" {
			p, e := base64.StdEncoding.DecodeString(f.Data)
			must(l.T, e)
			got += string(p)
		}
		return strings.Contains(got, needle)
	})
}
func (l lab) transfer(id, kind, remote, local, want string) {
	l.Helper()
	job, e := l.Transfer(id, kind, remote, local)
	must(l.T, e)
	f := l.until(id, func(f Frame) bool {
		if f.Kind != "progress" {
			return false
		}
		j := f.Meta.(Transfer)
		return j.ID == job && j.Status != "running"
	})
	j := f.Meta.(Transfer)
	if j.Status != want {
		l.Fatalf("transfer %s %s: %s · %s", kind, id, j.Status, j.Error)
	}
}
func (l lab) roundTrip(id string) {
	l.Helper()
	list, e := l.List(id, "")
	must(l.T, e)
	if list.Path != "/" || len(list.Entries) == 0 {
		l.Fatal("file list empty")
	}
	dir := "子目录 " + id
	must(l.T, l.ChangeFile(id, "mkdir", "/", dir, ""))
	must(l.T, l.ChangeFile(id, "rename", "/", dir, dir+"2"))
	remote := "/" + dir + "2"
	tmp := l.TempDir()
	data := make([]byte, (1024<<10)+171)
	_, _ = rand.Read(data)
	src := filepath.Join(tmp, "传输 test.bin")
	dest := filepath.Join(tmp, "download")
	must(l.T, os.WriteFile(src, data, 0600))
	l.transfer(id, "up", remote, src, "done")
	l.transfer(id, "up", remote, src, "failed")
	l.transfer(id, "down", remote+"/传输 test.bin", dest, "done")
	l.transfer(id, "down", remote+"/传输 test.bin", dest, "failed")
	got, e := os.ReadFile(dest)
	must(l.T, e)
	if !bytes.Equal(got, data) {
		l.Fatal("binary transfer mismatch")
	}
	rows, e := l.List(id, remote)
	must(l.T, e)
	if len(rows.Entries) != 1 || rows.Entries[0].Size != int64(len(data)) {
		l.Fatal("unexpected remote listing")
	}
	l.folderAndEditor(id, remote)
	l.resumeTest(id, remote)
}
func (l lab) tlsUploadSizes(id string) {
	l.Helper()
	dir := l.TempDir()
	// Zero bytes require an explicit data handshake. With larger writes the
	// server may still be processing data when the client initiates close.
	for _, n := range []int{0, 1, 65536, 4<<20 + 271} {
		name := fmt.Sprintf("tls-%d.bin", n)
		file := filepath.Join(dir, name)
		data := make([]byte, n)
		_, _ = rand.Read(data)
		must(l.T, os.WriteFile(file, data, 0600))
		l.transfer(id, "up", "/", file, "done")
		got, e := os.ReadFile(filepath.Join(l.dir, "remote", name))
		must(l.T, e)
		if !bytes.Equal(data, got) {
			l.Fatal("FTPS upload truncated", n, len(got))
		}
	}
}

func serveFixture(t *testing.T) string {
	t.Helper()
	python := os.Getenv("XTP_LAB_PY")
	if python == "" {
		t.Skip("set XTP_LAB_PY to run the isolated SSH/FTP fixture")
	}
	tmp := t.TempDir()
	cmd := exec.Command(python, "../../../Tests/Lab/server.py", tmp)
	cmd.Env = append(os.Environ(), "XTP_TLS=1", "PYTHONDONTWRITEBYTECODE=1")
	cmd.Stderr = os.Stderr
	must(t, cmd.Start())
	t.Cleanup(func() { _ = cmd.Process.Signal(os.Interrupt); _ = cmd.Wait() })
	for i := 0; i < 200; i++ {
		if _, e := os.Stat(filepath.Join(tmp, "ftp")); e == nil {
			if _, e := os.Stat(filepath.Join(tmp, "port")); e == nil {
				break
			}
		}
		time.Sleep(50 * time.Millisecond)
	}
	return tmp
}
func TestLoopback(t *testing.T) {
	l := lab{T: t, Broker: NewBroker(tempStore(t)), dir: serveFixture(t)}
	defer l.Shutdown()
	l.pw = l.read("password")
	l.tlsRoots = x509.NewCertPool()
	if !l.tlsRoots.AppendCertsFromPEM([]byte(l.read("ca.pem"))) {
		t.Fatal("fixture CA missing")
	}
	h := l.login(Connect{ID: "first", Host: l.address("ssh"), Cols: 95, Rows: 32}, "trust", "password")
	if h.ID == "" || !h.Saved {
		t.Fatal("login not remembered")
	}
	l.output("first", "tester@lab")
	must(t, l.Resize("first", 140, 45))
	must(t, l.Input("first", "cd /silent\r"))
	l.output("first", "tester@lab")
	dir, e := l.WorkingDirectory("first", "/")
	must(t, e)
	if dir != "/silent" {
		t.Fatalf("queried wrong directory %q", dir)
	}
	target, e := l.UploadTarget("first", dir)
	must(t, e)
	if target != "tester@"+h.Address()+"  /silent" {
		t.Fatalf("bad target %q", target)
	}
	l.login(Connect{ID: "copy", From: "first"})
	l.Close("first")
	must(t, l.Input("copy", "pwd\r"))
	l.output("copy", "\n/silent")
	stats, e := l.Stats("copy")
	must(t, e)
	if stats["MEM"][1] != 320 {
		t.Fatal(stats)
	}
	l.roundTrip("copy")
	l.cancelTransfers("copy")
	l.fanout("copy")
	l.Close("copy")
	l.login(Connect{ID: "again", Profile: h.ID})
	l.closeDuringUpload("again")
	l.login(Connect{ID: "sftp", Host: l.address("sftp")}, "password")
	l.roundTrip("sftp")
	l.Close("sftp")
	for _, protocol := range []string{"ftp", "ftps"} {
		prompts := []string{"password"}
		if protocol == "ftp" {
			prompts = []string{"plaintext", "password"}
		}
		l.login(Connect{ID: protocol, Host: l.address(protocol)}, prompts...)
		l.roundTrip(protocol)
		if protocol == "ftps" {
			l.tlsUploadSizes(protocol)
		}
		l.cancelTransfers(protocol)
		l.Close(protocol)
	}
	otp := l.address("ssh")
	otp.User = "otp"
	l.login(Connect{ID: "otp", Host: otp}, "password", "challenge")
	l.Close("otp")
	keyed := l.address("ssh")
	keyed.User = "key"
	keyed.Key = filepath.Join(l.dir, "agent_key")
	keyed, e = l.Store.SaveHost(keyed, "", false)
	must(t, e)
	l.login(Connect{ID: "key", Profile: keyed.ID})
	l.Close("key")
	l.disconnects(h)
	cred := Credential{Name: "fixture", User: "tester", Ranges: "127.0.0.1"}
	must(t, l.Store.SaveCredential(cred, l.pw, false))
	must(t, l.Store.Remove("host", h.ID))
	l.login(Connect{ID: "automatic", Host: l.address("ssh")})
	l.Close("automatic")
	must(t, l.Store.Remove("pin", h.Address()))
	must(t, l.Store.pin(h.Address(), "SHA256:unexpected"))
	must(t, l.Start(Connect{ID: "changed", Host: l.address("ssh")}))
	end := l.until("changed", func(f Frame) bool {
		if f.Kind == "prompt" {
			t.Fatal("prompt before host key rejection")
		}
		return f.Kind == "end"
	})
	if end.Meta.(map[string]bool)["retryable"] || !strings.Contains(end.Data, "主机密钥") {
		t.Fatal(fmt.Sprintf("failed to reject changed host key: %s", end.Data))
	}
}
func TestDistribution(t *testing.T) {
	aRoot, bRoot := serveFixture(t), serveFixture(t)
	eng := NewBroker(tempStore(t))
	defer eng.Shutdown()
	a := lab{T: t, Broker: eng, dir: aRoot}
	b := lab{T: t, Broker: eng, dir: bRoot}
	a.pw = a.read("password")
	b.pw = b.read("password")
	host := a.login(Connect{ID: "a", Host: a.address("ssh")}, "trust", "password")
	b.login(Connect{ID: "b", Host: b.address("sftp")}, "trust", "password")
	folder := filepath.Join(t.TempDir(), "parallel")
	must(t, os.MkdirAll(filepath.Join(folder, "nested"), 0700))
	payload := make([]byte, 5<<20+1)
	_, _ = rand.Read(payload)
	must(t, os.WriteFile(filepath.Join(folder, "nested", "distribution.txt"), payload, 0600))
	req := CopyRequest{Session: "a", Local: folder, Remote: "/", Direction: "up"}
	if _, e := eng.Queue([]CopyRequest{req, req}); e == nil {
		t.Fatal("duplicate destination permitted")
	}
	dest := req
	dest.Session = "closed"
	if _, e := eng.Queue([]CopyRequest{req, dest}); e == nil {
		t.Fatal("invalid batch queued")
	}
	dest.Session = "b"
	keys, e := eng.Queue([]CopyRequest{req, dest})
	must(t, e)
	results := map[string]Transfer{}
	deadline := time.After(12 * time.Second)
	paused := false
	for len(results) < 2 {
		select {
		case f := <-eng.frames:
			if f.Kind != "progress" {
				continue
			}
			j := f.Meta.(Transfer)
			if j.ID == keys[0] && j.Status == "running" && j.Done > 0 && !paused {
				eng.Pause(j.ID)
				paused = true
			}
			if j.Status != "running" {
				results[j.ID] = j
			}
		case <-deadline:
			t.Fatal("distribution timed out")
		}
	}
	if results[keys[0]].Status != "paused" || results[keys[1]].Status != "done" {
		t.Fatal(results)
	}
	if eng.Retry(keys[0], "b", false) == nil {
		t.Fatal("resume allowed on different server")
	}
	eng.Close("a")
	a.login(Connect{ID: "a2", Profile: host.ID})
	must(t, eng.Retry(keys[0], "a2", false))
	j := a.waitCopy("a2", keys[0], false)
	if j.Status != "done" || j.Resumed == 0 {
		t.Fatal("resume after reconnection", j)
	}
	for _, root := range []string{aRoot, bRoot} {
		got, e := os.ReadFile(filepath.Join(root, "remote", "parallel", "nested", "distribution.txt"))
		must(t, e)
		if !bytes.Equal(got, payload) {
			t.Fatal("multicast content mismatch")
		}
	}
	t.Log("two independent servers, pause, refusal of wrong server, resume across reconnect passed")
}
