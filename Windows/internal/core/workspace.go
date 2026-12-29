package core

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
)

// Only store identities and proportions. Neither terminal output, command
// contents, executable paths, input targets nor authentication data belong here.
type WindowLayout struct {
	Root   *Pane       `json:"root"`
	Active int         `json:"active"`
	Tabs   []WindowTab `json:"tabs"`
}
type WindowTab struct {
	Profile    string `json:"profile,omitempty"`
	Shell      string `json:"shell,omitempty"`
	Host       string `json:"host,omitempty"`
	User       string `json:"user,omitempty"`
	Protocol   string `json:"protocol,omitempty"`
	Port       int    `json:"port,omitempty"`
	Credential string `json:"credential,omitempty"`
}
type Pane struct {
	Axis    string  `json:"axis,omitempty"`
	Ratio   float64 `json:"ratio,omitempty"`
	A       *Pane   `json:"a,omitempty"`
	B       *Pane   `json:"b,omitempty"`
	Tabs    []int   `json:"tabs,omitempty"`
	Current int     `json:"current"`
}

func (w WindowLayout) valid() bool {
	if len(w.Tabs) == 0 {
		return w.Root == nil
	}
	if len(w.Tabs) > 128 || w.Active < 0 || w.Active >= len(w.Tabs) {
		return false
	}
	for _, t := range w.Tabs {
		if t.Shell != "" {
			if t.Shell != "cmd" && t.Shell != "powershell" && t.Shell != "pwsh" {
				return false
			}
			if t != (WindowTab{Shell: t.Shell}) {
				return false
			}
		} else {
			h := Host{Host: t.Host, Port: t.Port, Protocol: t.Protocol, User: t.User, Credential: t.Credential}
			if h.normalize() != nil || t.Host != h.Host || t.Port != h.Port || t.Protocol != h.Protocol || !validText(t.Profile) || !validText(t.Credential) {
				return false
			}
		}
	}
	seen := map[int]bool{}
	panes := 0
	var walk func(*Pane, int) bool
	walk = func(p *Pane, depth int) bool {
		if p == nil || depth > 12 {
			return false
		}
		if p.Axis != "" {
			return (p.Axis == "x" || p.Axis == "y") && p.Ratio > 0 && p.Ratio < 1 && len(p.Tabs) == 0 && walk(p.A, depth+1) && walk(p.B, depth+1)
		}
		panes++
		if p.A != nil || p.B != nil || panes > 12 || len(p.Tabs) == 0 {
			return false
		}
		found := false
		for _, i := range p.Tabs {
			if i < 0 || i >= len(w.Tabs) || seen[i] {
				return false
			}
			seen[i] = true
			if i == p.Current {
				found = true
			}
			if i == w.Active && i != p.Current {
				return false
			}
		}
		return found
	}
	return walk(w.Root, 1) && len(seen) == len(w.Tabs)
}

const layoutMagic = "XTP-LAYOUT\x01"

var errLayout = errors.New("工作区布局无效，请重新保存")

func (s *Store) layoutFile() string { return filepath.Join(filepath.Dir(s.file), "workspace.dat") }
func (s *Store) SaveLayout(w WindowLayout) error {
	if !w.valid() {
		return errLayout
	}
	s.layoutMu.Lock()
	defer s.layoutMu.Unlock()
	return s.saveLayoutLocked(w)
}
func (s *Store) saveLayoutLocked(w WindowLayout) error {
	if len(w.Tabs) == 0 {
		if err := os.Remove(s.layoutFile()); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		return nil
	}
	data, err := json.Marshal(w)
	if err != nil {
		return err
	}
	defer clear(data)
	sealed, err := s.p.Seal(append([]byte(layoutMagic), data...))
	if err != nil {
		return err
	}
	return AtomicWrite(s.layoutFile(), sealed)
}
func (s *Store) LoadLayout() (*WindowLayout, error) {
	s.layoutMu.Lock()
	defer s.layoutMu.Unlock()
	return s.loadLayoutLocked()
}
func (s *Store) loadLayoutLocked() (*WindowLayout, error) {
	f, e := os.Open(s.layoutFile())
	if errors.Is(e, os.ErrNotExist) {
		return nil, nil
	}
	if e != nil {
		return nil, e
	}
	defer f.Close()
	raw, e := io.ReadAll(io.LimitReader(f, (1<<20)+1))
	if e != nil || len(raw) > 1<<20 {
		return nil, errLayout
	}
	data, e := s.p.Open(raw)
	if e != nil || !bytes.HasPrefix(data, []byte(layoutMagic)) {
		return nil, errLayout
	}
	defer clear(data)
	var w WindowLayout
	if json.Unmarshal(data[len(layoutMagic):], &w) != nil || !w.valid() {
		return nil, errLayout
	}
	return &w, nil
}
