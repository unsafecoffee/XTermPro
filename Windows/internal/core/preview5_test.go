package core

import (
	"strings"
	"testing"
)

func TestResourceRows(t *testing.T) {
	data := "unrelated output\nXT|UP|172840.93\nXT|PS|32|9.0|1.5|ssh-agent\nXT|FS|2097152|524288|1572864|25%|/home\nXT|IF|eth0|901234|5678\nXT|IF|bad\nXT|PS|1|2|3|\x00bad\n"
	r, e := parseResources(data)
	must(t, e)
	if r.Uptime != 172840 || len(r.Processes) != 1 || r.Processes[0][3] != "ssh-agent" || len(r.Volumes) != 1 || r.Volumes[0][4] != "/home" || len(r.Interfaces) != 1 || r.Interfaces[0][1] != "901234" {
		t.Fatalf("invalid resource view %+v", r)
	}
	r, e = parseResources(strings.Repeat(data, 100))
	must(t, e)
	if len(r.Processes) != 15 || len(r.Interfaces) != 32 || len(r.Volumes) != 40 {
		t.Fatal("unenforced display limits")
	}
	if _, e = parseResources("XT|UP|NaN\nXT|PS|??\nXT|IF|" + strings.Repeat("a", 513) + "|1|2"); e == nil {
		t.Fatal("invalid system info")
	}
}

func TestSessionAppearanceAndHotkeys(t *testing.T) {
	s := tempStore(t)
	for _, key := range []map[string]string{{"local": "Ctrl W"}, {"local": "Ctrl V"}, {"local": "Ctrl C"}, {"local": "Ctrl Shift ="}, {"local": "Alt V"}, {"unknown": "Ctrl B"}} {
		v := s.Options()
		v.Hotkeys = key
		if s.Preferences(v, nil) == nil {
			t.Fatalf("invalid binding: %v", key)
		}
	}
	v := s.Options()
	v.Hotkeys = map[string]string{"local": "Ctrl Shift J", "quick": ""}
	v.MonitorBar = true
	v.Commands[0].Group = "日常"
	must(t, s.Preferences(v, nil))
	v.Hotkeys["local"] = "Ctrl T"
	s.Options().Hotkeys["local"] = "Ctrl B"
	s.Snapshot().Settings.Hotkeys["local"] = "Ctrl X"
	if s.Options().Hotkeys["local"] != "Ctrl Shift J" {
		t.Fatal("hotkey edits escaped the draft")
	}
	first := Host{Host: "lab.invalid", Name: "A", User: "operator", Palette: "light", LabelColor: "#f87171", Wallpaper: "pine"}
	second := first
	second.Name = "B"
	second.Palette = "dark"
	second.LabelColor = "#55b4f7"
	second.Wallpaper = "none"
	a, e := s.SaveHost(first, "fixture-a", false)
	must(t, e)
	b, e := s.SaveHost(second, "fixture-b", false)
	must(t, e)
	w := WindowLayout{Tabs: []WindowTab{{Profile: a.ID, Protocol: a.Protocol, Host: a.Host, User: a.User, Port: a.Port, Alias: "重点", Pinned: true, TagColor: "#f87171"}, {Profile: b.ID, Protocol: b.Protocol, Host: b.Host, User: b.User, Port: b.Port}}, Root: &Pane{Tabs: []int{0, 1}}}
	must(t, s.SaveLayout(w))
	must(t, s.SaveSpace("样例", w, false))
	current, e := s.LoadLayout()
	must(t, e)
	if current == nil || !current.Tabs[0].Pinned || current.Tabs[0].Alias != "重点" {
		t.Fatal("lost tab metadata")
	}
	z, e := s.Backup(fixturePassword, true)
	must(t, e)
	other := tempStore(t)
	plan, e := other.PreviewBackup(z, fixturePassword)
	must(t, e)
	must(t, plan.Apply(true, false))
	got := other.Snapshot()
	if len(got.Hosts) != 2 || len(other.Spaces()) != 1 || got.Settings.Hotkeys["local"] != "Ctrl Shift J" || !got.Settings.MonitorBar || got.Settings.Commands[0].Group != "日常" {
		t.Fatal("incomplete profile restore")
	}
	tabs := other.Spaces()[0].Layout.Tabs
	if !tabs[0].Pinned || tabs[0].TagColor != "#f87171" || tabs[0].Alias != "重点" || tabs[0].Profile == tabs[1].Profile {
		t.Fatal("ambiguous tab mapping")
	}
	for i, h := range got.Hosts {
		want := []Host{first, second}[i]
		if tabs[i].Profile != h.ID || h.Palette != want.Palette || h.LabelColor != want.LabelColor || h.Wallpaper != want.Wallpaper {
			t.Fatalf("profile mismatch at %d", i)
		}
		pw, e := other.secret(h)
		must(t, e)
		if pw != []string{"fixture-a", "fixture-b"}[i] {
			t.Fatal("wrong profile password")
		}
	}
	plan, e = other.PreviewBackup(z, fixturePassword)
	must(t, e)
	if plan.Preview.Hosts != 0 || plan.Preview.Skipped != 2 || plan.Preview.Spaces != 0 {
		t.Fatal("second restore shouldn't replace local data")
	}
}
