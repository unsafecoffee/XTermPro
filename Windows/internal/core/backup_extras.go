package core

import (
	"maps"
	"slices"
	"strings"
	"unicode"
)

// No running state, live session ID, local filesystem path or transfer
// belongs in these records. Old archives decode to an empty set.
type portableExtras struct {
	Groups    []string
	Spaces    []NamedLayout
	Forwards  []Forward
	Bookmarks map[string][]string
}

func extrasFrom(d state) portableExtras {
	return portableExtras{slices.Clone(d.Groups), slices.Clone(d.Spaces), slices.Clone(d.Forwards), maps.Clone(d.Bookmarks)}
}
func (p portableExtras) valid() bool {
	if len(p.Groups) > 5000 || len(p.Spaces) > 64 || len(p.Forwards) > 128 || len(p.Bookmarks) > 50000 {
		return false
	}
	peer := func(k string) bool { return k != "" && len(k) <= 1024 && strings.IndexFunc(k, unicode.IsControl) < 0 }
	for _, name := range p.Groups {
		if name == "" || !validText(name) {
			return false
		}
	}
	for _, v := range p.Spaces {
		if !v.Layout.valid() || v.Layout.Root == nil || !validText(v.Name) || strings.TrimSpace(v.Name) == "" || len([]rune(v.Name)) > 64 {
			return false
		}
	}
	for _, f := range p.Forwards {
		if !f.valid() || !peer(f.Peer) || !strings.HasPrefix(f.Peer, "ssh · ") {
			return false
		}
	}
	for k, list := range p.Bookmarks {
		if !peer(k) || len(list) > 60 {
			return false
		}
		for _, dir := range list {
			clean, e := cleanRemote(dir)
			if e != nil || clean != dir {
				return false
			}
		}
	}
	return true
}
func (r *RestorePlan) planExtras(from, to portableExtras, hosts, creds map[string]string) {
	v := &r.Preview
	x := &r.extras
	groups := map[string]bool{}
	for _, name := range to.Groups {
		groups[name] = true
	}
	for _, name := range from.Groups {
		if !groups[name] && len(groups) < 5000 {
			x.Groups = append(x.Groups, name)
			groups[name] = true
		} else {
			v.Ignored++
		}
	}
	spaces := map[string]bool{}
	for _, s := range to.Spaces {
		spaces[credentialNameKey(s.Name)] = true
	}
	for _, s := range from.Spaces {
		k := credentialNameKey(s.Name)
		if spaces[k] || len(spaces) >= 64 {
			v.Ignored++
			continue
		}
		s.Layout = s.Layout.clone()
		usable := false
		for i := range s.Layout.Tabs {
			tab := &s.Layout.Tabs[i]
			if tab.Shell != "" {
				usable = true
				continue
			}
			if tab.Profile != "" {
				local := hosts[tab.Profile]
				if local == "" {
					tab.Profile = newID()
					continue
				}
				tab.Profile = local
			}
			if tab.Credential != "" {
				old := tab.Credential
				tab.Credential = creds[old]
				// Preserve an unmatched marker. Never start a session automatically
				// with a namesake local account after a credential conflict.
				if tab.Credential == "" {
					tab.Credential = newID()
				}
			}
			usable = true
		}
		if !usable {
			v.Ignored++
			continue
		}
		spaces[k] = true
		x.Spaces = append(x.Spaces, s)
	}
	x.Bookmarks = map[string][]string{}
	for key, dirs := range from.Bookmarks {
		list := slices.Clone(to.Bookmarks[key])
		for _, dir := range dirs {
			if slices.Contains(list, dir) || len(list) >= 60 {
				v.Ignored++
				continue
			}
			list = append(list, dir)
			x.Bookmarks[key] = append(x.Bookmarks[key], dir)
			v.Bookmarks++
		}
	}
	for _, f := range from.Forwards {
		if len(to.Forwards) >= 128 || slices.ContainsFunc(to.Forwards, func(other Forward) bool {
			return f.Peer == other.Peer && (strings.EqualFold(f.Name, other.Name) || f.Kind == other.Kind && f.Port == other.Port && f.Target == other.Target && f.To == other.To)
		}) {
			v.Ignored++
			continue
		}
		f.ID = newID()
		x.Forwards = append(x.Forwards, f)
		to.Forwards = append(to.Forwards, f)
	}
	v.Forwards = len(x.Forwards)
	v.Spaces = len(x.Spaces)
	v.Groups = len(x.Groups)
}
func (p portableExtras) merge(d *state) {
	d.Groups = append(d.Groups, p.Groups...)
	d.Spaces = append(d.Spaces, p.Spaces...)
	d.Forwards = append(d.Forwards, p.Forwards...)
	if len(p.Bookmarks) != 0 && d.Bookmarks == nil {
		d.Bookmarks = map[string][]string{}
	}
	for k, dirs := range p.Bookmarks {
		d.Bookmarks[k] = append(slices.Clone(d.Bookmarks[k]), dirs...)
	}
}
