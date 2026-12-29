package core

import (
	"bytes"
	"path/filepath"
	"slices"
	"testing"
)

func TestDesktopDensityAndSavedTerminalSize(t *testing.T) {
	s := tempStore(t)
	v := s.Options()
	if v.Density != "compact" || v.Size != 13 {
		t.Fatalf("new profile: density %q, size %d", v.Density, v.Size)
	}

	// Older profiles omit density. Opening them must preserve both a previous
	// default and an explicitly selected terminal font size.
	for _, tc := range []struct {
		density string
		size    int
	}{{"", 15}, {"", 17}, {"standard", 17}, {"compact", 17}} {
		v.Density, v.Size = tc.density, tc.size
		must(t, s.Preferences(v, nil))
		reopened, err := OpenStore(filepath.Dir(s.file), s.p)
		must(t, err)
		must(t, reopened.FirstLaunch())
		got := reopened.Options()
		if got.Density != tc.density || got.Size != tc.size {
			t.Fatalf("%+v reopened as density %q, size %d", tc, got.Density, got.Size)
		}
	}
	v.Density = "invalid"
	if s.Preferences(v, nil) == nil || s.Options().Density != "compact" {
		t.Fatal("invalid density must not replace the last saved setting")
	}
}

func TestGBKFragmented(t *testing.T) {
	data := "开始 A\r\n你好，世界\x1b[31m错误\x1b[0m"
	raw, e := encodeKeys("gbk", data)
	must(t, e)
	if string(raw) == data {
		t.Fatal("encoding")
	}
	for i := 1; i <= len(raw); i++ {
		var b bytes.Buffer
		w, close := decodeStream(&b, "gbk")
		_, e = w.Write(raw[:i])
		must(t, e)
		_, e = w.Write(raw[i:])
		must(t, e)
		close()
		if b.String() != data {
			t.Fatal(i, b.String())
		}
	}
	if p, e := encodeKeys("gbk", "测试🫶"); e == nil || len(p) != 0 {
		t.Fatal("unsafe partial input")
	}
}
func TestUnicodeColors(t *testing.T) {
	s := tempStore(t)
	v := s.Options()
	v.Highlight = true
	v.Font = "consolas"
	v.LineHeight = 120
	v.Cursor = "bar"
	v.Rules = []HighlightRule{{"E.*", "#cceeee", false}, {`(?i)\bwarn(ing)?\b`, "#00ffaa", true}}
	must(t, s.Preferences(v, nil))
	v.Rules[0].Pattern = "changed"
	m, e := s.Highlights([]string{"错误 E.*  😊", "Warning WARN"})
	must(t, e)
	if !slices.Equal(m, [][4]int{{0, 3, 6, 0}, {1, 0, 7, 1}, {1, 8, 12, 1}}) {
		t.Fatal(m)
	}
	v.Rules[0].Pattern = "("
	v.Rules[0].Regex = true
	if s.Preferences(v, nil) == nil {
		t.Fatal("invalid regex")
	}
	v.Highlight = false
	v.Rules = nil
	must(t, s.Preferences(v, nil))
	if m, _ := s.Highlights([]string{"Warning"}); len(m) != 0 {
		t.Fatal("disabled")
	}
}
func TestNamedLayoutStore(t *testing.T) {
	s := tempStore(t)
	w := WindowLayout{Tabs: []WindowTab{{Shell: "cmd"}, {Shell: "powershell"}}, Active: 1, Root: &Pane{Axis: "x", Ratio: .42, A: &Pane{Tabs: []int{0}}, B: &Pane{Tabs: []int{1}, Current: 1}}}
	must(t, s.SaveSpace("开发", w, false))
	if s.SaveSpace("开发", w, false) == nil {
		t.Fatal("unconfirmed overwrite")
	}
	w.Root.Ratio = .64
	must(t, s.SaveSpace("开发", w, true))
	w.Root.B.Tabs[0] = 0
	if s.SaveSpace("bad", w, false) == nil {
		t.Fatal("invalid tree")
	}
	spaces := s.Spaces()
	if len(spaces) != 1 {
		t.Fatal(len(spaces))
	}
	spaces[0].Layout.Tabs[1].Shell = "bogus"
	must(t, s.Group("", "testing"))
	s, e := OpenStore(filepath.Dir(s.file), s.p)
	must(t, e)
	saved := s.Spaces()
	if len(saved) != 1 || saved[0].Layout.Root.Ratio != .64 || !saved[0].Layout.valid() {
		t.Fatal("layout not isolated")
	}
	must(t, s.RemoveSpace("开发"))
	if len(s.Spaces()) != 0 {
		t.Fatal("still present")
	}
}
