package core

import (
	"bytes"
	"context"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func TestFilterCalendar(t *testing.T) {
	data, e := os.ReadFile("../../../Tests/Lab/time-windows.json")
	must(t, e)
	var tests []struct {
		File, At, Zone, Format, Result string
		Before, After                  int
	}
	must(t, json.Unmarshal(data, &tests))
	for _, v := range tests {
		if v.Zone == "" {
			v.Zone = "UTC"
		}
		f, e := compileTimeFilter(FilterSpec{Mode: "auto", Center: v.At, Zone: v.Zone, Format: v.Format, Before: v.Before, After: v.After})
		must(t, e)
		span, ok := f.fileSpan(v.File)
		got := "unknown"
		if ok {
			got = "miss"
			if f.window.intersects(span) {
				got = "match"
			}
		}
		if got != v.Result {
			t.Errorf("%q: %s expected %s, %v vs %v", v.File, got, v.Result, span, f.window)
		}
	}
	for _, spec := range []FilterSpec{
		{Mode: "auto", Zone: "+27:32", Center: "2026-02-23T04:05"},
		{Mode: "auto", Center: "2026-02-30T04:05"}, {Mode: "name", Start: "2026-02-01T10:00", End: "2026-02-01T08:00"},
		{Name: "[", Regex: true}, {Mode: "name", Format: "MM-mm-dd", Center: "2026-01-05T04:05"},
	} {
		if _, e := compileTimeFilter(spec); e == nil {
			t.Errorf("accepted %v", spec)
		}
	}
}

func logSpec() FilterSpec {
	return FilterSpec{Mode: "auto", Name: `^app.*\.log`, Regex: true, Zone: "UTC", Center: "2026-12-25T20:55:40", Before: 1, After: 1}
}

const logMatch = "2026-12-25 20:54:40.001 start\r\n  at A(B:2)\r\n\r\n[2026/12/25 20:56:40.999] last\n    note\n"
const logBody = "header\n2026-12-25 20:54:39 old\r\n at 1\n" + logMatch + "2026-12-25T20:56:41Z next\n no\n"

func TestFilterExtraction(t *testing.T) {
	ctx := context.Background()
	f, e := compileTimeFilter(logSpec())
	must(t, e)
	for _, test := range []struct {
		input, want string
		n           int
	}{
		{logBody, logMatch, 2}, {logMatch + "unclosed", logMatch + "unclosed", 2},
		{"no times\n", "", 0}, {logBody + logMatch, logMatch + logMatch, 4},
		{logMatch + strings.Repeat("s", 200000), logMatch + strings.Repeat("s", 200000), 2},
	} {
		var dst bytes.Buffer
		n, e := f.extract(ctx, strings.NewReader(test.input), &dst)
		must(t, e)
		if n != test.n || dst.String() != test.want {
			t.Errorf("got %d records / %d bytes want %d / %d", n, dst.Len(), test.n, len(test.want))
		}
	}
	for _, bad := range []string{"\x00\n" + logBody, logBody + strings.Repeat("x", maxLineBytes+1)} {
		if _, e = f.extract(ctx, strings.NewReader(bad), io.Discard); e == nil {
			t.Fatal("expected rejection")
		}
	}
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if _, e = f.extract(cancelled, strings.NewReader(logBody), io.Discard); !errors.Is(e, context.Canceled) {
		t.Fatal(e)
	}
}
func TestFilterRangeBoundaries(t *testing.T) {
	spec := logSpec()
	spec.Ordered = true
	f, e := compileTimeFilter(spec)
	must(t, e)
	const size = 16 << 20
	block := func(stamp string, n int) string { return strings.Repeat(stamp+" "+strings.Repeat("x", 43)+"\n", n/64) }
	for _, v := range [][2]int{{0, size / 4}, {size / 4, size / 2}, {size / 2, size}, {0, size}} {
		a, b := v[0], v[1]
		body := block("2026-12-25 20:54:39", a) + block("2026-12-25 20:54:40", b-a) + block("2026-12-25 20:56:41", size-b)
		lo, hi, n, e := f.orderedRange(t.Context(), strings.NewReader(body), size)
		must(t, e)
		if lo > int64(a) || hi < int64(b) || hi-lo > int64(b-a)+(1<<20) || n > 42*sampleBytes {
			t.Fatal(v, lo, hi, n)
		}
	}
	body := block("2026-12-25 20:56:41", size/2) + block("2026-12-25 20:54:39", size/2)
	for _, s := range []string{body, strings.Repeat("x", size)} {
		lo, hi, _, e := f.orderedRange(t.Context(), strings.NewReader(s), size)
		must(t, e)
		if lo != 0 || hi != size {
			t.Fatal("unclear order did not trigger a full read")
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, _, _, e = f.orderedRange(ctx, strings.NewReader(body), size); !errors.Is(e, context.Canceled) {
		t.Fatal(e)
	}
}

func TestFilterOrderedExport(t *testing.T) {
	l := lab{T: t, Broker: NewBroker(tempStore(t)), dir: serveFixture(t)}
	defer l.Shutdown()
	l.pw = l.read("password")
	l.login(Connect{ID: "sftp", Host: l.address("sftp")}, "trust", "password")
	const name = "metered-ordered.log"
	half := func(stamp string) string { return strings.Repeat(stamp+" "+strings.Repeat("x", 43)+"\n", 131072) }
	input := half("2026-12-25 20:54:39") + logBody + half("2026-12-25 20:56:41")
	must(t, os.WriteFile(filepath.Join(l.dir, "remote", name), []byte(input), 0600))
	row := FilterRow{Entry: Entry{Name: name, Size: int64(len(input))}, Relative: name, Session: "sftp"}
	for _, ordered := range []bool{false, true} {
		spec := logSpec()
		spec.Ordered = ordered
		dest := t.TempDir()
		meter := filepath.Join(l.dir, "payload-count")
		must(t, os.WriteFile(meter, nil, 0600))
		jobs, e := l.QueueFiltered("sftp", "/", dest, []FilterRow{row}, spec, true)
		must(t, e)
		done := l.until("sftp", func(f Frame) bool {
			return f.Kind == "progress" && f.Meta.(Transfer).ID == jobs[0] && f.Meta.(Transfer).Status != "running"
		}).Meta.(Transfer)
		if done.Status != "done" || done.Files != 1 {
			t.Fatal(done)
		}
		var actual int64
		for _, s := range strings.Fields(l.read("payload-count")) {
			n, e := strconv.ParseInt(s, 10, 64)
			must(t, e)
			actual += n
		}
		t.Logf("Windows SFTP ordered=%v payload=%d / %d", ordered, actual, len(input))
		if done.Done != actual || done.Total != actual || ordered && actual >= int64(len(input))/8 || !ordered && actual != int64(len(input)) {
			t.Fatal(done)
		}
		data, e := os.ReadFile(filepath.Join(dest, name+".filtered.log"))
		must(t, e)
		if string(data) != logMatch {
			t.Fatalf("unexpected result length %d", len(data))
		}
	}
}

func TestFilterCancelSlowTransfer(t *testing.T) {
	l := lab{T: t, Broker: NewBroker(tempStore(t)), dir: serveFixture(t)}
	defer l.Shutdown()
	l.pw = l.read("password")
	l.login(Connect{ID: "sftp", Host: l.address("sftp")}, "trust", "password")
	const name = "slow-cancel.log"
	const size = 4 << 20
	must(t, os.WriteFile(filepath.Join(l.dir, "remote", name), bytes.Repeat([]byte("a"), size), 0600))
	row := FilterRow{Entry: Entry{Name: name, Size: size}, Relative: name, Session: "sftp"}
	dest := t.TempDir()
	jobs, e := l.QueueFiltered("sftp", "/", dest, []FilterRow{row}, logSpec(), false)
	must(t, e)
	wait := func() Transfer {
		return l.until("sftp", func(f Frame) bool {
			if f.Kind != "progress" {
				return false
			}
			j := f.Meta.(Transfer)
			return j.ID == jobs[0] && (j.Status != "running" || j.Done > 0)
		}).Meta.(Transfer)
	}
	if first := wait(); first.Status != "running" || first.Done >= size {
		t.Fatalf("not a partial transfer: %+v", first)
	}
	l.Cancel(jobs[0])
	for {
		j := wait()
		if j.Status == "running" {
			continue
		}
		if j.Status != "cancelled" || j.Remaining != 0 || len(l.PendingTransfers()) != 0 {
			t.Fatal(j)
		}
		break
	}
	files, e := os.ReadDir(dest)
	must(t, e)
	if len(files) != 0 {
		t.Fatal("cancel left partial files", files)
	}
	_, e = l.List("sftp", "/")
	must(t, e)
}

func TestFilterBudget(t *testing.T) {
	spec := logSpec()
	rows := []Entry{{Name: "app.log_20261225205530-20261225205555.gz"}, {Name: "app.log.1.zip"}, {Name: "app.log_20261225205530", Link: true}, {Name: "extra.log", Size: 50}}
	for i := 0; i < 100; i++ {
		rows = append(rows, Entry{Name: fmt.Sprintf("APP%d.log", i), Size: 99})
	}
	read := 0
	sample := func(ctx context.Context, path string, item *Entry) ([]byte, []byte, error) {
		read++
		return []byte(logBody), nil, nil
	}
	for _, probe := range []bool{false, true} {
		spec.Probe = probe
		f, e := compileTimeFilter(spec)
		must(t, e)
		result, e := f.scan(context.Background(), "/logs", rows, nil, sample)
		must(t, e)
		want := 0
		if probe {
			want = maxSamples
		}
		if result.Sampled != want || read != want || len(result.Rows) != 102 || result.Rows[0].Source != "name" {
			t.Fatal(read, result.Sampled, len(result.Rows))
		}
		content := 0
		for _, row := range result.Rows {
			if row.Source == "content" {
				content++
			}
		}
		if content != want {
			t.Fatal(content)
		}
	}
	spec.Mode = "modified"
	f, e := compileTimeFilter(spec)
	must(t, e)
	modified, e := f.scan(context.Background(), "/logs", []Entry{{Name: "APP.log", Modified: f.window.start}, {Name: "app.log", Modified: f.window.end + 1}}, nil, nil)
	must(t, e)
	if len(modified.Rows) != 1 || modified.Rows[0].Source != "modified" {
		t.Fatal(modified)
	}
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	if _, e = f.scan(cancelled, "/", rows, nil, nil); !errors.Is(e, context.Canceled) {
		t.Fatal(e)
	}
	for _, bad := range []string{"../file", "../a/b", "/abs", "foo/../bar", "NUL", "a:b", "x\\y", "x//y", "dir/x."} {
		if validRelative(bad) {
			t.Fatal(bad)
		}
	}
}

func TestFilterFreshness(t *testing.T) {
	l := lab{T: t, Broker: NewBroker(tempStore(t)), dir: serveFixture(t)}
	defer l.Shutdown()
	l.pw = l.read("password")
	l.tlsRoots = x509.NewCertPool()
	l.tlsRoots.AppendCertsFromPEM([]byte(l.read("ca.pem")))
	const old = "2026-12-25 20:40:00 first\n2026-12-25 20:42:00 last\n"
	const latest = "2026-12-25 20:55:40 late error\n"
	const archive = "app.log_20261225205500-20261225205600.gz"
	for _, id := range []string{"sftp", "ftp", "ftps"} {
		t.Run(id, func(t *testing.T) {
			prompts := map[string][]string{"sftp": {"trust", "password"}, "ftp": {"plaintext", "password"}, "ftps": {"password"}}
			l.login(Connect{ID: id, Host: l.address(id)}, prompts[id]...)
			defer l.Close(id)
			base := filepath.Join(l.dir, "remote", id)
			must(t, os.MkdirAll(base, 0700))
			write := func(name, body string) { must(t, os.WriteFile(filepath.Join(base, name), []byte(body), 0600)) }
			write("app.log", old)
			write("empty.log", "")
			current, e := l.List(id, "/"+id)
			must(t, e)
			spec := logSpec()
			spec.Probe = true
			scan := func(spec FilterSpec) FilterResults {
				rows, e := l.FilterRemote(t.Context(), id, current.Path, spec, maxFilterRows)
				must(t, e)
				return rows
			}
			if len(scan(spec).Rows) != 0 {
				t.Fatal("unexpected old match")
			}
			write("app.log", old+latest)
			write(archive, "new")
			fresh := scan(spec)
			if len(fresh.Rows) != 2 || fresh.Sampled != 1 {
				t.Errorf("stale time results: %+v", fresh)
			}
			if byName := scan(FilterSpec{Name: ".gz"}); len(byName.Rows) != 1 || byName.Sampled != 0 {
				t.Errorf("stale names: %+v", byName)
			}
			write("empty.log", latest)
			for _, entry := range current.Entries {
				row := FilterRow{Entry: entry, Relative: entry.Name, Session: id}
				want := old + latest
				if entry.Name == "empty.log" {
					want = latest
				}
				reader, e := l.DragReader(current.Path, row)
				must(t, e)
				if reader.pipe != nil || reader.Size() != int64(len(want)) {
					t.Errorf("descriptor for %s: got %d want %d", entry.Name, reader.Size(), len(want))
				}
				// A later append must not move the boundary promised to the shell.
				write(entry.Name, want+"another record\n")
				body, e := io.ReadAll(reader)
				must(t, e)
				must(t, reader.Close())
				if string(body) != want {
					t.Errorf("dragged %q, want %q", body, want)
				}
				if entry.Name != "empty.log" {
					continue
				}
				write(entry.Name, latest)
				dest := t.TempDir()
				jobs, e := l.QueueFiltered(id, current.Path, dest, []FilterRow{row}, spec, true)
				must(t, e)
				done := l.until(id, func(f Frame) bool {
					return f.Kind == "progress" && f.Meta.(Transfer).ID == jobs[0] && f.Meta.(Transfer).Status != "running"
				}).Meta.(Transfer)
				if done.Status != "done" || done.Files != 1 {
					t.Errorf("empty log grew: %+v", done)
					continue
				}
				data, e := os.ReadFile(filepath.Join(dest, "empty.log.filtered.log"))
				must(t, e)
				if string(data) != latest {
					t.Error("missing new record")
				}
			}
		})
	}
}

func TestDragGroupedSnapshot(t *testing.T) {
	l := lab{T: t, Broker: NewBroker(tempStore(t)), dir: serveFixture(t)}
	defer l.Shutdown()
	l.pw = l.read("password")
	l.login(Connect{ID: "sftp", Host: l.address("sftp")}, "trust", "password")
	defer l.Close("sftp")
	base := filepath.Join(l.dir, "remote", "group")
	must(t, os.MkdirAll(base, 0700))
	var rows []FilterRow
	for i := 0; i < 17; i++ {
		name := fmt.Sprintf("log-%02d", i)
		must(t, os.WriteFile(filepath.Join(base, name), bytes.Repeat([]byte("a"), i+2), 0600))
		rows = append(rows, FilterRow{Entry: Entry{Name: name, Size: 1}, Relative: name, Session: "sftp"})
	}
	readers, err := l.DragReaders(t.Context(), "/group", rows)
	must(t, err)
	for i, reader := range readers {
		defer reader.Close()
		if reader.Size() != int64(i+2) || reader.pipe != nil {
			t.Fatalf("bad grouped descriptor %d", i)
		}
	}
	// A truncated file must fail the stream even after the shell has
	// received the descriptors. Other members remain independently usable.
	name := filepath.Join(base, rows[0].Name)
	must(t, os.Truncate(name, 0))
	if _, err := io.ReadAll(readers[0]); !errors.Is(err, errDragChanged) {
		t.Fatalf("truncated source: %v", err)
	}
	data, err := io.ReadAll(readers[1])
	must(t, err)
	if string(data) != "aaa" {
		t.Fatalf("sibling data: %q", data)
	}
	for _, kind := range []string{"shorter", "missing", "symlink"} {
		switch kind {
		case "missing":
			must(t, os.Remove(name))
		case "symlink":
			must(t, os.Symlink(rows[1].Name, name))
		}
		if r, err := l.DragReaders(t.Context(), "/group", rows); !errors.Is(err, errDragChanged) || r != nil {
			t.Fatalf("preflight accepted %s: %v", kind, err)
		}
	}
}

func TestFilterLoopback(t *testing.T) {
	l := lab{T: t, Broker: NewBroker(tempStore(t)), dir: serveFixture(t)}
	defer l.Shutdown()
	l.pw = l.read("password")
	l.tlsRoots = x509.NewCertPool()
	l.tlsRoots.AppendCertsFromPEM([]byte(l.read("ca.pem")))
	base := filepath.Join(l.dir, "remote", "cases")
	for _, sub := range []string{"a/x", "b/y"} {
		must(t, os.MkdirAll(filepath.Join(base, sub), 0700))
		must(t, os.WriteFile(filepath.Join(base, sub, "app.log"), []byte(logBody), 0600))
	}
	must(t, os.WriteFile(filepath.Join(base, "app.log_20261225205530-20261225205600.gz"), []byte("archive"), 0600))
	must(t, os.WriteFile(filepath.Join(base, "app.log_20261225120000-20261225123000.gz"), []byte("old"), 0600))
	big := logBody + strings.Repeat("2026-12-25T21:00:00Z comment\n", 100000)
	must(t, os.WriteFile(filepath.Join(base, "app-binary.log_20261225205530"), make([]byte, 1_000_000), 0600))
	must(t, os.WriteFile(filepath.Join(base, "app-long.log"), []byte(big), 0600))
	must(t, os.WriteFile(filepath.Join(base, "app.log.2"), []byte("no timestamp"), 0600))
	must(t, os.Symlink(filepath.Join(base, "a"), filepath.Join(base, "app.log.link")))
	for _, id := range []string{"sftp", "ftp", "ftps"} {
		prompts := []string{"password"}
		if id == "sftp" {
			prompts = []string{"trust", "password"}
		}
		if id == "ftp" {
			prompts = []string{"plaintext", "password"}
		}
		l.login(Connect{ID: id, Host: l.address(id)}, prompts...)
		current, e := l.List(id, "/cases")
		must(t, e)
		spec := logSpec()
		spec.Probe = true
		spec.Recursive = true
		result, e := l.FilterRemote(t.Context(), id, current.Path, spec, maxFilterRows)
		must(t, e)
		var matches []FilterRow
		for _, row := range result.Rows {
			if row.Source != "unknown" {
				matches = append(matches, row)
			}
		}
		if len(matches) != 5 || len(result.Rows) != 6 {
			t.Fatalf("%s %+v", id, result)
		}
		dest := t.TempDir()
		for _, row := range matches {
			if row.Name != "app.log" {
				continue
			}
			row.Session = id
			read, e := l.DragReader("/cases", row)
			must(t, e)
			if read.pipe != nil {
				t.Fatal("drag prefetch")
			}
			head := make([]byte, 6)
			_, e = io.ReadFull(read, head)
			must(t, e)
			if string(head) != "header" {
				t.Fatal(head)
			}
			_, e = read.Seek(-5, io.SeekEnd)
			must(t, e)
			clone := read.Clone()
			tail, e := io.ReadAll(clone)
			must(t, e)
			if string(tail) != logBody[len(logBody)-5:] {
				t.Fatal(string(tail))
			}
			must(t, clone.Close())
			must(t, read.Close())
			break
		}
		for _, extract := range []bool{true, false, true} {
			jobs, e := l.QueueFiltered(id, current.Path, dest, matches, spec, extract)
			must(t, e)
			done := l.until(id, func(f Frame) bool {
				if f.Kind != "progress" {
					return false
				}
				j := f.Meta.(Transfer)
				return j.ID == jobs[0] && j.Status != "running"
			}).Meta.(Transfer)
			if done.Status != "done" || done.Done != done.Total || extract && (done.Files != 3 || done.Skipped != 2) || !extract && done.Files != 5 || !done.Snapshot {
				t.Fatalf("%s %+v", id, done)
			}
		}
		out, e := os.ReadFile(filepath.Join(dest, "app-long.log.filtered.log"))
		must(t, e)
		if string(out) != logMatch {
			t.Fatalf("%s large filtered file %d", id, len(out))
		}
		for _, sub := range []string{"a/x", "b/y"} {
			for name, want := range map[string]string{"app.log": logBody, "app.log.filtered.log": logMatch, "app.log.filtered (2).log": logMatch} {
				content, e := os.ReadFile(filepath.Join(dest, sub, name))
				must(t, e)
				if string(content) != want {
					t.Fatal(id, name, string(content))
				}
			}
		}
		// Simulate rotation between filtering and transfer. A missing
		// file must not block its siblings or duplicate them on retry.
		var pair []FilterRow
		for _, r := range matches {
			if r.Name == "app.log" {
				pair = append(pair, r)
			}
		}
		moved := filepath.Join(base, pair[0].Relative)
		must(t, os.Remove(moved))
		retryDest := t.TempDir()
		jobs, e := l.QueueFiltered(id, current.Path, retryDest, pair, spec, true)
		must(t, e)
		waitJob := func() Transfer {
			return l.until(id, func(f Frame) bool {
				return f.Kind == "progress" && f.Meta.(Transfer).ID == jobs[0] && f.Meta.(Transfer).Status != "running"
			}).Meta.(Transfer)
		}
		if failed := waitJob(); failed.Status != "failed" || failed.Files != 1 || failed.Remaining != 1 || !failed.Snapshot {
			t.Fatal(failed)
		}
		if pending := l.PendingTransfers(); len(pending) != 1 || pending[0].Remaining != 1 {
			t.Fatal(pending)
		}
		if l.Retry(jobs[0], "other", false) == nil {
			t.Fatal("unrelated session accepted")
		}
		must(t, os.WriteFile(moved, []byte(logBody), 0600))
		must(t, l.Retry(jobs[0], id, false))
		if done := waitJob(); done.Status != "done" || done.Files != 1 || done.Count != 1 || !done.Snapshot {
			t.Fatal(done)
		}
		if len(l.PendingTransfers()) != 0 {
			t.Fatal("finished retry retained")
		}
		for _, r := range pair {
			files, e := os.ReadDir(filepath.Dir(filepath.Join(retryDest, r.Relative)))
			must(t, e)
			if len(files) != 1 || files[0].Name() != "app.log.filtered.log" {
				t.Fatal("duplicate output", files)
			}
			data, e := os.ReadFile(filepath.Join(retryDest, r.Relative) + ".filtered.log")
			must(t, e)
			if string(data) != logMatch {
				t.Fatal("retry lost time filter")
			}
		}
		l.Close(id)
	}
}

func TestFilterDirectoryLimit(t *testing.T) {
	f, e := compileTimeFilter(FilterSpec{Recursive: true})
	must(t, e)
	f.maxRows = 2
	list := func(path string) ([]Entry, error) {
		t.Fatalf("read a directory beyond the scan budget: %s", path)
		return nil, nil
	}
	v, err := f.scan(t.Context(), "/", []Entry{{Name: "one", Dir: true}, {Name: "two"}}, list, nil)
	must(t, err)
	if !v.Limited || v.Scanned != 2 || len(v.Rows) != 1 || v.Rows[0].Name != "two" {
		t.Fatal(v)
	}
}

func BenchmarkFilter50K(b *testing.B) {
	f, _ := compileTimeFilter(logSpec())
	rows := make([]Entry, 50000)
	for i := range rows {
		rows[i].Name = fmt.Sprintf("app%05d.log_20261225%02d%02d%02d-20261225%02d%02d%02d.gz", i, i/3600, i/60%60, i%60, (i+5)/3600, (i+5)/60%60, (i+5)%60)
	}
	b.ResetTimer()
	for b.Loop() {
		if _, e := f.scan(b.Context(), "/logs", rows, nil, nil); e != nil {
			b.Fatal(e)
		}
	}
}

func BenchmarkFilterAll50K(b *testing.B) {
	f, _ := compileTimeFilter(FilterSpec{})
	rows := make([]Entry, 50000)
	for i := range rows {
		rows[i].Name = fmt.Sprintf("events-%05d.log", i)
	}
	b.ResetTimer()
	for b.Loop() {
		v, e := f.scan(b.Context(), "/logs", rows, nil, nil)
		if e != nil || len(v.Rows) != 50000 || v.Sampled != 0 {
			b.Fatal("invalid result", e)
		}
	}
}

func BenchmarkFilterStreaming(b *testing.B) {
	f, _ := compileTimeFilter(logSpec())
	data := bytes.Repeat([]byte(logBody), 50000)
	b.SetBytes(int64(len(data)))
	b.ResetTimer()
	for b.Loop() {
		if _, e := f.extract(b.Context(), bytes.NewReader(data), io.Discard); e != nil {
			b.Fatal(e)
		}
	}
}
