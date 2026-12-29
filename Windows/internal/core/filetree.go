package core

import (
	"errors"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"
)

type copyNode struct {
	remote, local string
	size          int64
	modified      int64
	dir           bool
}

// Enforce Windows rules on all hosts, including the cross-platform test lab.
// Do not turn remote separators, alternate streams or device names into files.
func windowsComponent(s string) bool {
	if !validComponent(s) || !filepath.IsLocal(s) || strings.ContainsAny(s, "<>:\"|?*") || strings.HasSuffix(s, ".") || strings.HasSuffix(s, " ") {
		return false
	}
	stem, _, _ := strings.Cut(strings.ToUpper(s), ".")
	stem = strings.TrimRight(stem, " ")
	switch stem {
	case "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$":
		return false
	}
	if (strings.HasPrefix(stem, "COM") || strings.HasPrefix(stem, "LPT")) && len([]rune(stem)) == 4 && strings.ContainsAny(stem[3:], "123456789¹²³") {
		return false
	}
	return true
}
func localInfo(name string) (*Entry, error) {
	st, e := os.Lstat(name)
	if os.IsNotExist(e) {
		return nil, nil
	}
	if e != nil {
		return nil, e
	}
	return &Entry{Name: st.Name(), Dir: st.IsDir(), Link: !st.IsDir() && !st.Mode().IsRegular(), Size: st.Size(), Modified: st.ModTime().UnixMilli()}, nil
}
func (c fsClient) info(name string) (*Entry, error) {
	if c.s != nil {
		st, e := c.s.Lstat(name)
		if os.IsNotExist(e) {
			return nil, nil
		}
		if e != nil {
			return nil, e
		}
		return &Entry{Name: path.Base(name), Dir: st.IsDir(), Link: !st.IsDir() && !st.Mode().IsRegular(), Size: st.Size(), Modified: st.ModTime().UnixMilli()}, nil
	}
	a, e := c.entries(path.Dir(name))
	if e != nil {
		return nil, e
	}
	for _, v := range a {
		if v.Name == path.Base(name) {
			return &v, nil
		}
	}
	return nil, nil
}
func (j *job) scan(c fsClient) error {
	p := j.plan
	var nodes []copyNode
	var count, skipped int
	var total int64
	var walk func(string, string, *Entry, int) error
	walk = func(remote, local string, st *Entry, depth int) error {
		if e := j.ctx.Err(); e != nil {
			return e
		}
		if depth > 80 || len(nodes) >= 50000 || !validDir(remote) {
			return errors.New("单次目录传输最多 50,000 项、80 层，请分批传输")
		}
		if st == nil {
			return errors.New("源文件不存在")
		}
		if st.Link {
			if depth == 0 {
				return errors.New("不能传输链接或特殊文件")
			}
			skipped++
			return nil
		}
		if depth == 0 && st.Dir != p.Directory {
			return errors.New("源文件的类型已变化，请重新选择")
		}
		n := copyNode{remote: remote, local: local, dir: st.Dir, size: st.Size, modified: st.Modified}
		nodes = append(nodes, n)
		if !st.Dir {
			if st.Size < 0 || total+st.Size < total {
				return errors.New("文件大小无效")
			}
			count++
			total += st.Size
			return nil
		}
		if j.Direction == "up" {
			list, e := os.ReadDir(local)
			if e != nil {
				return e
			}
			for _, v := range list {
				if !validComponent(v.Name()) {
					return errors.New("目录中有无法传输的文件名")
				}
				child := filepath.Join(local, v.Name())
				info, e := localInfo(child)
				if e != nil {
					return e
				}
				if e := walk(path.Join(remote, v.Name()), child, info, depth+1); e != nil {
					return e
				}
			}
		} else {
			list, e := c.entries(remote)
			if e != nil {
				return e
			}
			seen := map[string]bool{}
			for _, v := range list {
				if v.Link {
					skipped++
					continue
				}
				key := strings.ToLower(v.Name)
				if !windowsComponent(v.Name) || seen[key] {
					return fmt.Errorf("Windows 无法安全保存名称 %q，请先在远端改名", v.Name)
				}
				seen[key] = true
				if e := walk(path.Join(remote, v.Name), filepath.Join(local, v.Name), &v, depth+1); e != nil {
					return e
				}
			}
		}
		return nil
	}
	var root *Entry
	var err error
	if j.Direction == "up" {
		root, err = localInfo(p.Local)
	} else {
		root, err = c.info(p.Remote)
	}
	if err != nil {
		return err
	}
	if err = walk(p.Remote, p.Local, root, 0); err != nil {
		return err
	}
	p.nodes = nodes
	p.count, p.total, p.skipped = count, total, skipped
	j.Count, j.Total, j.Skipped = count, total, skipped
	return nil
}
func (j *job) execute(c fsClient) error {
	p := j.plan
	if p.parentID != "" && identityAt(filepath.Dir(p.Local)) != p.parentID {
		return errors.New("本地父目录已变化，请重新选择")
	}
	if e := p.checkPart(); e != nil {
		return e
	}
	if p.nodes == nil {
		j.Phase = "扫描中"
		if p.Directory {
			j.tab.emit("progress", "", j.Transfer)
		}
		if e := j.scan(c); e != nil {
			return e
		}
	}
	j.Phase = "传输中"
	defer func() {
		if !j.keepPartial() && p.temp != "" {
			if j.Direction == "up" {
				_ = c.removePart(p.temp)
			} else {
				_ = p.removeLocalPart()
			}
		}
	}()
	for ; p.next < len(p.nodes); p.next++ {
		if err := j.ctx.Err(); err != nil {
			return err
		}
		n := p.nodes[p.next]
		// Recheck ancestors when an interrupted directory job is resumed.
		if err := j.checkParents(c, n); err != nil {
			return err
		}
		if err := j.copyEntry(c, n); err != nil {
			return fmt.Errorf("%s · %w", path.Base(n.remote), err)
		}
		p.done, p.files, p.skipped = j.Done, j.Files, j.Skipped
		p.temp = ""
		p.tempInfo = nil
		p.tempID = ""
	}
	return nil
}
func (j *job) checkParents(c fsClient, n copyNode) error {
	p := j.plan
	for cur := n.local; cur != p.Local; {
		cur = filepath.Dir(cur)
		st, e := os.Lstat(cur)
		if e != nil || !st.IsDir() || st.Mode()&os.ModeSymlink != 0 {
			return errors.New("本地父目录已变化，停止传输")
		}
	}
	// For remote uploads also reject a replaced subdirectory after a pause.
	if p.Directory && j.Direction == "up" && n.remote != p.Remote {
		for cur := n.remote; cur != p.Remote; {
			cur = path.Dir(cur)
			st, e := c.info(cur)
			if e != nil || st == nil || st.Link || !st.Dir {
				return errors.New("远端父目录已变化，停止传输")
			}
		}
	}
	return nil
}
func numbered(name string, i int) string {
	ext := path.Ext(name)
	if ext == name {
		ext = ""
	}
	return fmt.Sprintf("%s (%d)%s", strings.TrimSuffix(name, ext), i, ext)
}

// Renaming "a.txt" to "a (2).txt" must not race a second download of
// "a (2).txt". Reserve candidates before checking the filesystem; no
// filesystem/network access takes place while the scheduler is locked.
func (j *job) reserveName(n copyNode) bool {
	b := j.tab.broker
	target := n.local
	if j.Direction == "up" {
		target = j.plan.peer + "\x00" + n.remote
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	for _, v := range b.jobs {
		if v != j && (v.plan.key == target || v.renamed == target) {
			return false
		}
	}
	for _, p := range b.retries {
		if p.key == target {
			return false
		}
	}
	j.renamed = target
	return true
}
func (j *job) releaseName() {
	b := j.tab.broker
	b.mu.Lock()
	j.renamed = ""
	b.mu.Unlock()
}
func (j *job) copyEntry(c fsClient, n copyNode) error {
	up := j.Direction == "up"
	var e error
	var source *Entry
	if up {
		source, e = localInfo(n.local)
	} else {
		source, e = c.info(n.remote)
	}
	if e != nil {
		return e
	}
	if source == nil || source.Link || source.Dir != n.dir || (!n.dir && (source.Size != n.size || source.Modified != n.modified)) {
		return errors.New("源文件已变化，请重新发起传输")
	}
	dest := func() (*Entry, error) {
		if up {
			return c.info(n.remote)
		}
		return localInfo(n.local)
	}
	v, e := dest()
	if e != nil {
		return e
	}
	if n.dir {
		if v != nil {
			if v.Link || !v.Dir {
				return errors.New("已有同名文件或链接，无法合并目录")
			}
			return nil
		}
		if up {
			return c.mkdir(n.remote)
		}
		return os.Mkdir(n.local, 0700)
	}
	if v != nil {
		switch j.plan.Conflict {
		case "skip":
			if j.plan.temp != "" {
				if up {
					e = c.removePart(j.plan.temp)
				} else {
					e = j.plan.removeLocalPart()
				}
				if e != nil {
					return e
				}
			}
			j.Skipped++
			j.Total -= n.size
			j.plan.total = j.Total
			return nil
		case "rename":
			r, l := n.remote, n.local
			defer j.releaseName()
			for i := 2; v != nil; i++ {
				if i > 1000 {
					return errors.New("同名文件过多，请改名")
				}
				if err := j.ctx.Err(); err != nil {
					return err
				}
				if up {
					n.remote = path.Join(path.Dir(r), numbered(path.Base(r), i))
				} else {
					n.local = filepath.Join(filepath.Dir(l), numbered(filepath.Base(l), i))
				}
				if !j.reserveName(n) {
					continue
				}
				v, e = dest()
				if e != nil {
					return e
				}
			}
			if !j.plan.Directory {
				if up {
					j.Name = path.Base(n.remote)
				} else {
					j.Name = filepath.Base(n.local)
				}
			}
		case "replace":
			if v.Dir || v.Link {
				return errors.New("不能覆盖目录或链接")
			}
		default:
			return errors.New("已有同名文件，请改名")
		}
	}
	if up {
		e = j.send(c, n, v)
	} else {
		e = j.receive(c, n, v)
	}
	if e == nil {
		j.Files++
	}
	return e
}
