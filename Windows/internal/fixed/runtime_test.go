package fixed

import (
	"os"
	"path/filepath"
	"testing"
)

func TestFingerprint(t *testing.T) {
	root := t.TempDir()
	write := func(name, contents string) {
		t.Helper()
		if e := os.WriteFile(filepath.Join(root, name), []byte(contents), 0600); e != nil {
			t.Fatal(e)
		}
	}
	must := func(full bool) string {
		t.Helper()
		v, e := fingerprint(root, full)
		if e != nil {
			t.Fatal(e)
		}
		return v
	}
	if Check(root, false) == nil || Check(root, true) == nil {
		t.Fatal("empty runtime passed")
	}
	write("msedgewebview2.exe", "exe")
	write("data.pak", "abc")
	a, b := must(false), must(true)
	write("data.pak", "bad")
	if must(false) != a || must(true) == b {
		t.Fatal("fast and full checks should have different read budgets")
	}
	write("msedgewebview2.exe", "BAD")
	if must(false) == a {
		t.Fatal("changed bootstrap")
	}
	write("msedgewebview2.exe", "exe")
	write("data.pak", "longer")
	if must(false) == a {
		t.Fatal("size")
	}
	write("data.pak", "abc")
	write("extra", "unexpected")
	if must(false) == a || must(true) == b {
		t.Fatal("unexpected file")
	}
}

func TestRejectLinkedContent(t *testing.T) {
	outside := t.TempDir()
	file := filepath.Join(outside, "private")
	if e := os.WriteFile(file, []byte("outside"), 0600); e != nil {
		t.Fatal(e)
	}
	for name, link := range map[string]func(string, string) error{"symlink": os.Symlink, "hardlink": os.Link} {
		t.Run(name, func(t *testing.T) {
			root := t.TempDir()
			if e := link(file, filepath.Join(root, "msedgewebview2.exe")); e != nil {
				t.Skip(e)
			}
			if _, e := fingerprint(root, true); e == nil {
				t.Fatal("followed link")
			}
		})
	}
}
func TestOfficialRuntime(t *testing.T) {
	path := os.Getenv("XTP_FIXED_RUNTIME_TEST")
	if path == "" {
		t.Skip("optional Fixed Version CAB fixture")
	}
	for _, full := range []bool{false, true} {
		if err := Check(path, full); err != nil {
			digest, e := fingerprint(path, full)
			t.Fatalf("full=%t digest=%s err=%v", full, digest, e)
		}
	}
}

// Shares the actual extracted package with TestOfficialRuntime, never a
// user's installation or a synthetic benchmark-sized replacement.
func BenchmarkRuntimeCheck(b *testing.B) {
	path := os.Getenv("XTP_FIXED_RUNTIME_TEST")
	if path == "" {
		b.Skip("optional Fixed Version CAB fixture")
	}
	for _, c := range []struct {
		name string
		full bool
	}{{"launch", false}, {"self-test", true}} {
		b.Run(c.name, func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				if err := Check(path, c.full); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}
