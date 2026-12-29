package main

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"sync"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

// The page can select only a single component in the currently displayed
// directory. A location change invalidates actions still queued in the UI.
type localPanel struct {
	mu                  sync.Mutex
	root, dir, revision string
	rootInfo            os.FileInfo
	entries             map[string]bool
}
type localView struct {
	Path     string       `json:"path"`
	Entries  []core.Entry `json:"entries"`
	Revision string       `json:"revision"`
	CanUp    bool         `json:"canUp"`
}

var staleView = errors.New("本地目录已变化，请重新选择")

func panelName(v string) bool {
	return v != "" && v != "." && v != ".." && !strings.ContainsAny(v, "/\\:\x00\r\n") && filepath.IsLocal(v) && filepath.Base(v) == v
}
func verifyFolder(root, dir string, original os.FileInfo) error {
	st, e := os.Lstat(root)
	if e != nil || !st.IsDir() || st.Mode()&os.ModeSymlink != 0 || original == nil || !os.SameFile(original, st) {
		return staleView
	}
	r, e := os.OpenRoot(root)
	if e != nil {
		return e
	}
	defer r.Close()
	for d := dir; d != "." && d != ""; d = filepath.Dir(d) {
		if !filepath.IsLocal(d) {
			return staleView
		}
		v, e := r.Lstat(d)
		if e != nil || !v.IsDir() || v.Mode()&os.ModeSymlink != 0 {
			return staleView
		}
	}
	return nil
}
func (a *Desktop) localPanel(r request) (*localView, error) {
	p := &a.local
	var chosen string
	if r.Kind == "pick" {
		dirs, e := a.ui.pick("panel")
		if e != nil || len(dirs) == 0 || dirs[0] == "" {
			return nil, e
		}
		chosen = filepath.Clean(dirs[0])
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	root, dir, st := p.root, p.dir, p.rootInfo
	if chosen != "" {
		root = chosen
		dir = "."
		st, _ = os.Lstat(root)
	} else {
		if root == "" || p.revision == "" || p.revision != r.Revision {
			return nil, staleView
		}
		switch r.Kind {
		case "close":
			p.root, p.dir, p.revision, p.rootInfo, p.entries = "", "", "", nil, nil
			return nil, nil
		case "refresh":
		case "up":
			dir = filepath.Dir(dir)
		case "enter":
			if !panelName(r.Name) || !p.entries[r.Name] {
				return nil, staleView
			}
			dir = filepath.Join(dir, r.Name)
		default:
			return nil, errors.New("本地目录操作无效")
		}
	}
	if e := verifyFolder(root, dir, st); e != nil {
		return nil, e
	}
	handle, e := os.OpenRoot(root)
	if e != nil {
		return nil, e
	}
	defer handle.Close()
	f, e := handle.Open(dir)
	if e != nil {
		return nil, e
	}
	defer f.Close()
	files, e := f.ReadDir(30001)
	if e != nil && !errors.Is(e, io.EOF) {
		return nil, e
	}
	if len(files) > 30000 {
		return nil, errors.New("本地目录超过 30,000 项，请选择较小的子目录")
	}
	var nonce [16]byte
	_, _ = rand.Read(nonce[:])
	result := &localView{Entries: []core.Entry{}, Revision: hex.EncodeToString(nonce[:]), CanUp: dir != ".", Path: filepath.ToSlash(filepath.Join(filepath.Base(root), dir))}
	entries := map[string]bool{}
	for _, v := range files {
		if !panelName(v.Name()) || strings.HasPrefix(v.Name(), ".xtp-") && strings.HasSuffix(v.Name(), ".part") {
			continue
		}
		info, e := v.Info()
		if e != nil {
			continue
		}
		link := !info.IsDir() && !info.Mode().IsRegular() || info.Mode()&os.ModeSymlink != 0
		if !link {
			entries[v.Name()] = true
		}
		result.Entries = append(result.Entries, core.Entry{Name: v.Name(), Size: info.Size(), Dir: info.IsDir(), Link: link, Modified: info.ModTime().UnixMilli()})
	}
	sort.Slice(result.Entries, func(i, j int) bool {
		a, b := result.Entries[i], result.Entries[j]
		if a.Dir != b.Dir {
			return a.Dir
		}
		return a.Name < b.Name
	})
	p.root, p.dir, p.revision, p.rootInfo, p.entries = root, dir, result.Revision, st, entries
	return result, nil
}
func (p *localPanel) selected(revision, name string, upload bool) (string, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if revision == "" || p.revision != revision || !panelName(name) || upload && !p.entries[name] {
		return "", staleView
	}
	if e := verifyFolder(p.root, p.dir, p.rootInfo); e != nil {
		return "", e
	}
	return filepath.Join(p.root, p.dir, name), nil
}

type selectedItem struct {
	Name string `json:"name"`
	Dir  bool   `json:"dir"`
}

func (a *Desktop) panelBatch(r request, up bool) (any, error) {
	if len(r.Items) == 0 || len(r.Items) > 256 {
		return nil, errors.New("一次可选择 1 至 256 项")
	}
	var localDir string
	if !up && r.Revision == "" {
		dirs, err := a.ui.pick("destination")
		if err != nil || len(dirs) == 0 || dirs[0] == "" {
			return nil, err
		}
		localDir = dirs[0]
	}
	r.Targets = nil
	r.Paths = nil
	copies := make([]core.CopyRequest, 0, len(r.Items))
	seen := map[string]bool{}
	for _, item := range r.Items {
		key := strings.ToLower(item.Name)
		if !panelName(item.Name) || seen[key] || strings.TrimRight(item.Name, ". ") != item.Name || strings.ContainsAny(item.Name, `<>|"?*`) {
			return nil, errors.New("含 Windows 不支持的名称或同名项，请更名后重试")
		}
		seen[key] = true
		var local string
		if localDir == "" {
			var err error
			local, err = a.local.selected(r.Revision, item.Name, up)
			if err != nil {
				return nil, err
			}
		} else {
			local = filepath.Join(localDir, item.Name)
		}
		if up {
			r.Paths = append(r.Paths, local)
			continue
		}
		copies = append(copies, core.CopyRequest{Session: r.ID, Direction: "down", Remote: path.Join(r.Dir, item.Name), Local: local, Directory: item.Dir, Conflict: r.Conflict})
	}
	if up {
		return a.upload(r)
	}
	return a.engine.Queue(copies)
}
