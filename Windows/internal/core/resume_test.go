package core

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestDurableTransfer(t *testing.T) {
	root := serveFixture(t)
	vault := tempStore(t)
	l := lab{T: t, Broker: NewBroker(vault), dir: root}
	defer func() { l.Shutdown() }()
	l.pw = l.read("password")
	h := l.login(Connect{ID: "t0", Host: l.address("ssh")}, "trust", "password")
	data := make([]byte, 16<<20+213)
	_, _ = rand.Read(data)
	file := filepath.Join(t.TempDir(), "restart.bin")
	must(t, os.WriteFile(file, data, 0600))
	target := file + ".local"
	restart := func(id string, task string) {
		l.Shutdown()
		next, e := OpenStore(filepath.Dir(vault.file), vault.p)
		must(t, e)
		l.Broker = NewBroker(next)
		pending := l.PendingTransfers()
		if len(pending) != 1 || pending[0].ID != task || pending[0].Status != "paused" || l.Count() != 0 {
			t.Fatalf("missing or auto-started: %+v", pending)
		}
		raw, e := os.ReadFile(next.transferFile(task))
		must(t, e)
		if bytes.Contains(raw, []byte("restart.bin")) || bytes.Contains(raw, []byte(l.pw)) {
			t.Fatal("checkpoint leaked")
		}
		l.login(Connect{ID: id, Profile: h.ID})
	}
	req := CopyRequest{Session: "t0", Local: file, Direction: "up", Remote: "/", Conflict: "rename"}
	ids, e := l.Queue([]CopyRequest{req})
	must(t, e)
	j := l.waitCopy("t0", ids[0], true)
	if j.Status != "paused" {
		t.Fatal(j)
	}
	restart("t1", j.ID)
	must(t, l.Retry(j.ID, "t1", false))
	j = l.waitCopy("t1", j.ID, false)
	if j.Status != "done" || j.Resumed <= 0 {
		t.Fatal(j)
	}
	t.Log("reopened upload", j.Resumed, "bytes reused")
	req = CopyRequest{Session: "t1", Local: target, Direction: "down", Remote: "/restart.bin", Conflict: "rename"}
	ids, e = l.Queue([]CopyRequest{req})
	must(t, e)
	l.until("t1", func(f Frame) bool {
		return f.Kind == "progress" && f.Meta.(Transfer).ID == ids[0] && f.Meta.(Transfer).Done > 0
	})
	restart("t2", ids[0])
	must(t, l.Retry(ids[0], "t2", false))
	j = l.waitCopy("t2", ids[0], false)
	if j.Status != "done" || j.Resumed <= 0 {
		t.Fatal(j)
	}
	t.Log("interrupted download", j.Resumed, "bytes reused")
	got, e := os.ReadFile(target)
	must(t, e)
	if !bytes.Equal(got, data) {
		t.Fatal("wrong file")
	}
	if _, e = os.Stat(vault.transferFile(j.ID)); !os.IsNotExist(e) {
		t.Fatal("stale checkpoint")
	}
	// A replacement with the same path must survive discard.
	req.Local = target + ".new"
	req.Session = "t2"
	ids, e = l.Queue([]CopyRequest{req})
	must(t, e)
	j = l.waitCopy("t2", ids[0], true)
	if j.Status != "paused" {
		t.Fatal(j)
	}
	l.mu.Lock()
	file = l.retries[j.ID].temp
	l.mu.Unlock()
	if file == "" {
		t.Fatal("no part")
	}
	must(t, os.Rename(file, file+".moved"))
	must(t, os.WriteFile(file, []byte("other"), 0600))
	restart("t3", j.ID)
	must(t, l.Retry(j.ID, "t3", false))
	if l.waitCopy("t3", j.ID, false).Status != "failed" {
		t.Fatal("reused other file")
	}
	must(t, l.Retry(j.ID, "", true))
	got, e = os.ReadFile(file)
	must(t, e)
	if string(got) != "other" {
		t.Fatal("removed unrelated file")
	}
}
func TestInvalidLedgerIgnored(t *testing.T) {
	s := tempStore(t)
	must(t, os.MkdirAll(s.transferDir(), 0700))
	must(t, os.WriteFile(s.transferFile(newID()), []byte("garbage"), 0600))
	b := NewBroker(s)
	defer b.Shutdown()
	if len(b.PendingTransfers()) != 0 {
		t.Fatal("invalid checkpoint")
	}
}
func TestTransferWhileTyping(t *testing.T) {
	l := lab{T: t, Broker: NewBroker(tempStore(t)), dir: serveFixture(t)}
	defer l.Shutdown()
	l.pw = l.read("password")
	l.login(Connect{ID: "mix", Host: l.address("ssh")}, "trust", "password")
	p := filepath.Join(t.TempDir(), "test-transfer.bin")
	f, e := os.Create(p)
	must(t, e)
	const size = 128 << 20
	must(t, f.Truncate(size))
	must(t, f.Close())
	starts := time.Now()
	ids, e := l.Queue([]CopyRequest{{Session: "mix", Local: p, Remote: "/", Direction: "up", Conflict: "rename"}})
	must(t, e)
	var sent time.Time
	var latency time.Duration
	var output string
	var job Transfer
	l.until("mix", func(frame Frame) bool {
		switch frame.Kind {
		case "progress":
			j := frame.Meta.(Transfer)
			if j.ID != ids[0] {
				return false
			}
			if j.Status != "running" {
				job = j
				return true
			}
			if sent.IsZero() && j.Done > 0 && j.Done < size {
				sent = time.Now()
				must(t, l.Input("mix", "echo input-while-copying\r"))
			}
		case "output":
			b, e := base64.StdEncoding.DecodeString(frame.Data)
			must(t, e)
			output += string(b)
			if latency == 0 && !sent.IsZero() && strings.Contains(output, "reply: echo input-while-copying") {
				latency = time.Since(sent)
			}
		}
		return false
	})
	if job.Status != "done" || job.Done != size || latency <= 0 {
		t.Fatalf("input was not acknowledged during transfer: %v / %+v", latency, job)
	}
	t.Logf("128 MiB upload + verification %v, concurrent SSH input acknowledged in %v", time.Since(starts), latency)
}
