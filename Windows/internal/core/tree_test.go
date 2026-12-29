package core

import (
	"bytes"
	"crypto/rand"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func (l lab) waitCopy(id, key string, pause bool) Transfer {
	l.Helper()
	fr := l.until(id, func(f Frame) bool {
		if f.Kind != "progress" {
			return false
		}
		j := f.Meta.(Transfer)
		if j.ID != key {
			return false
		}
		if j.Status != "running" {
			return true
		}
		if pause && j.Done > 0 && j.Done < j.Total {
			l.Pause(key)
			pause = false
		}
		return false
	})
	return fr.Meta.(Transfer)
}
func (l lab) folderAndEditor(id, dir string) {
	l.Helper()
	tmp := l.TempDir()
	local := filepath.Join(tmp, "目录 - 测试")
	target := filepath.Join(tmp, "下载")
	remote := dir + "/目录 - 测试"
	must(l.T, os.MkdirAll(filepath.Join(local, "空目录"), 0700))
	must(l.T, os.MkdirAll(filepath.Join(local, "sub"), 0700))
	must(l.T, os.WriteFile(filepath.Join(local, "sub", "a.txt"), []byte("\ufeff你好\r\n尾行\r\n"), 0600))
	must(l.T, os.WriteFile(filepath.Join(local, "a.bin"), []byte{0, 1, 2, 3}, 0600))
	copyTree := func(up bool, conflict string) Transfer {
		l.Helper()
		req := CopyRequest{Session: id, Direction: "down", Local: target, Remote: remote, Directory: true, Conflict: conflict}
		if up {
			req.Direction = "up"
			req.Local = local
			req.Remote = dir
		}
		keys, e := l.Queue([]CopyRequest{req})
		must(l.T, e)
		j := l.waitCopy(id, keys[0], false)
		if j.Status != "done" || j.Files+j.Skipped != 2 {
			l.Fatalf("directory on %s: %+v", id, j)
		}
		return j
	}
	copyTree(true, "rename")
	if copyTree(true, "skip").Skipped != 2 {
		l.Fatal("same-name skip")
	}
	if _, e := l.EditText(id, remote, "a.bin", "", "", false); !errors.Is(e, errEditType) {
		l.Fatal("binary opened for edit")
	}
	doc, e := l.EditText(id, remote+"/sub", "a.txt", "", "", false)
	must(l.T, e)
	if doc.Text != "你好\n尾行\n" || !doc.BOM || doc.Ending != "CRLF" {
		l.Fatal("editor failed to detect BOM or CRLF")
	}
	_, e = l.EditText(id, remote+"/sub", "a.txt", doc.Revision, "新内容\n", true)
	must(l.T, e)
	_, e = l.EditText(id, remote+"/sub", "a.txt", doc.Revision, "stale", true)
	if !errors.Is(e, errEditConflict) {
		l.Fatal("stale save accepted", e)
	}
	copyTree(false, "rename")
	check := func(file, content string) {
		data, e := os.ReadFile(filepath.Join(target, "sub", file))
		must(l.T, e)
		if string(data) != content {
			l.Fatal("file content after merge", file)
		}
	}
	if st, e := os.Stat(filepath.Join(target, "空目录")); e != nil || !st.IsDir() {
		l.Fatal("empty dir missing")
	}
	check("a.txt", "\ufeff新内容\r\n")
	copyTree(false, "rename")
	check("a (2).txt", "\ufeff新内容\r\n")
	copyTree(true, "replace")
	copyTree(false, "replace")
	check("a.txt", "\ufeff你好\r\n尾行\r\n")
	copyTree(true, "rename")
	doc, e = l.EditText(id, remote+"/sub", "a (2).txt", "", "", false)
	must(l.T, e)
	if doc.Text != "你好\n尾行\n" {
		l.Fatal("upload rename")
	}
	l.Log(id, "directory, skip, rename, replace, editor conflict, binary rejection passed")
}
func (l lab) resumeTest(id, dir string) {
	tmp := l.TempDir()
	data := make([]byte, 8<<20+583)
	_, _ = rand.Read(data)
	file := filepath.Join(tmp, "暂停.bin")
	must(l.T, os.WriteFile(file, data, 0600))
	for _, direction := range []string{"up", "down"} {
		req := CopyRequest{Session: id, Direction: direction, Local: file, Remote: dir, Conflict: "rename"}
		if direction == "down" {
			req.Local = filepath.Join(tmp, "received")
			req.Remote += "/暂停.bin"
		}
		keys, e := l.Queue([]CopyRequest{req})
		must(l.T, e)
		j := l.waitCopy(id, keys[0], true)
		if j.Status != "paused" {
			l.Fatalf("pause %s %s: %+v", id, direction, j)
		}
		must(l.T, l.Retry(j.ID, id, false))
		j = l.waitCopy(id, j.ID, false)
		if j.Status != "done" || j.Resumed < 1 || j.Done != j.Total {
			l.Fatalf("resume %s %s: %+v", id, direction, j)
		}
		l.Log(id, direction, "verified resume from", j.Resumed)
	}
	out, e := os.ReadFile(filepath.Join(tmp, "received"))
	must(l.T, e)
	if !bytes.Equal(data, out) {
		l.Fatal("resumed content changed")
	}
}
func TestWindowsComponent(t *testing.T) {
	for _, s := range []string{"../a", "b\\", "..", "aux", "Nul.log", "con", "LPT1.ini", "COM²", "foo:bar", "trailing.", "file ", "a?", "*.txt"} {
		if windowsComponent(s) {
			t.Fatal("unsafe path accepted", s)
		}
	}
	if !windowsComponent("测试 1.txt") {
		t.Fatal("valid path rejected")
	}
}

// A user can move or replace a partial download in Explorer before removing
// the paused job. Neither the moved part nor its replacement belongs to us.
func TestDiscardPartIdentity(t *testing.T) {
	b := NewBroker(tempStore(t))
	defer b.Shutdown()
	dir := t.TempDir()
	file := filepath.Join(dir, ".xtp-fixture.part")
	moved := filepath.Join(dir, "moved")
	must(t, os.WriteFile(file, []byte("old"), 0600))
	st, e := os.Stat(file)
	must(t, e)
	p := &copyPlan{CopyRequest: CopyRequest{Direction: "down"}, temp: file, tempInfo: st}
	b.retries["download"] = p
	must(t, os.Rename(file, moved))
	must(t, os.WriteFile(file, []byte("new"), 0600))
	must(t, b.Retry("download", "", true))
	if len(b.retries) != 0 {
		t.Fatal("discarded job still present")
	}
	for path, want := range map[string]string{file: "new", moved: "old"} {
		got, e := os.ReadFile(path)
		must(t, e)
		if string(got) != want {
			t.Fatal("discard removed a different file")
		}
	}
	b.retries["upload"] = &copyPlan{CopyRequest: CopyRequest{Direction: "up"}, temp: "/.xtp-fixture.part"}
	if b.Retry("upload", "offline", true) == nil || b.retries["upload"] == nil || b.retries["upload"].removing {
		t.Fatal("failed remote cleanup dropped or locked the pending job")
	}
}
