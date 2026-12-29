package core

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
)

// The job ledger is separate from settings, backups and session profiles.
// A checkpoint never starts network traffic or exposes a local path to JS.
const resumeMagic = "XTP-TRANSFER\x01"
const maxResumeBytes = 32 << 20

var taskID = regexp.MustCompile(`^[0-9a-f]{32}$`)

type savedNode struct {
	Name           string
	Size, Modified int64
	Dir            bool
}
type checkpoint struct {
	ID                           string
	Request                      CopyRequest
	Peer, Part, Identity, Parent string
	Next, Files, Skipped, Count  int
	Done, Total, Progress        int64
	Nodes                        []savedNode
}

func (s *Store) transferDir() string           { return filepath.Join(filepath.Dir(s.file), "Transfers") }
func (s *Store) transferFile(id string) string { return filepath.Join(s.transferDir(), id+".dat") }
func (s *Store) forgetTransfer(id string) error {
	if !taskID.MatchString(id) {
		return nil
	}
	if e := os.Remove(s.transferFile(id)); e != nil && !os.IsNotExist(e) {
		return e
	}
	return nil
}
func identityAt(file string) string {
	f, e := os.Open(file)
	if e != nil {
		return ""
	}
	defer f.Close()
	return fileIdentity(f)
}
func (j *job) checkpoint() error {
	p := j.plan
	if p.Conflict == "fail" || !taskID.MatchString(j.ID) {
		return nil
	}
	s := j.tab.broker.Store
	if p.parentID == "" {
		return errors.New("本地路径不可识别，无法保存断点")
	}
	rec := checkpoint{ID: j.ID, Request: p.CopyRequest, Peer: p.peer, Part: p.temp, Identity: p.tempID, Parent: p.parentID, Next: p.next, Files: p.files, Skipped: p.skipped, Count: p.count, Done: p.done, Total: p.total, Progress: min(j.Done, p.total)}
	rec.Request.Session = ""
	if rec.Part != "" && p.Direction == "down" && rec.Identity == "" {
		return errors.New("无法保存临时文件标识")
	}
	for _, n := range p.nodes {
		sub := ""
		if n.remote != p.Remote {
			sub = strings.TrimPrefix(n.remote, p.Remote+"/")
		}
		rec.Nodes = append(rec.Nodes, savedNode{sub, n.size, n.modified, n.dir})
	}
	data, err := json.Marshal(rec)
	if err != nil {
		return err
	}
	defer clear(data)
	if len(data) > maxResumeBytes-(1<<20) {
		return errors.New("断点信息过大")
	}
	raw, err := s.p.Seal(append([]byte(resumeMagic), data...))
	if err != nil {
		return err
	}
	if err = os.MkdirAll(s.transferDir(), 0700); err != nil {
		return err
	}
	return AtomicWrite(s.transferFile(j.ID), raw)
}
func (s *Store) readCheckpoint(id string) *copyPlan {
	if !taskID.MatchString(id) {
		return nil
	}
	f, e := os.Open(s.transferFile(id))
	if e != nil {
		return nil
	}
	defer f.Close()
	raw, e := io.ReadAll(io.LimitReader(f, maxResumeBytes+1))
	if e != nil || len(raw) > maxResumeBytes {
		return nil
	}
	data, e := s.p.Open(raw)
	if e != nil {
		return nil
	}
	defer clear(data)
	var c checkpoint
	if !bytes.HasPrefix(data, []byte(resumeMagic)) || json.Unmarshal(data[len(resumeMagic):], &c) != nil || id != c.ID {
		return nil
	}
	p := &copyPlan{CopyRequest: c.Request, peer: c.Peer, temp: c.Part, tempID: c.Identity, parentID: c.Parent, next: c.Next, count: c.Count, files: c.Files, skipped: c.Skipped, done: c.Done, total: c.Total, progress: c.Progress}
	if p.peer == "" || p.parentID == "" || len(c.Nodes) > 50000 || p.next < 0 || p.next > len(c.Nodes) || p.done < 0 || p.done > p.total || p.progress < 0 || p.progress > p.total {
		return nil
	}
	if p.Conflict != "rename" && p.Conflict != "skip" && p.Conflict != "replace" {
		return nil
	}
	remote, e := cleanRemote(p.Remote)
	if e != nil || remote != p.Remote || !filepath.IsAbs(p.Local) || filepath.Clean(p.Local) != p.Local {
		return nil
	}
	switch p.Direction {
	case "up":
		p.key = p.peer + "\x00" + p.Remote
	case "down":
		p.key = p.Local
	default:
		return nil
	}
	for i, v := range c.Nodes {
		if (i == 0) != (v.Name == "") || strings.Contains(v.Name, "\\") || v.Name != "" && (!filepath.IsLocal(filepath.FromSlash(v.Name)) || path.Clean(v.Name) != v.Name || v.Name == ".") {
			return nil
		}
		// The two paths are derived from one relative name, never independently.
		p.nodes = append(p.nodes, copyNode{remote: path.Join(p.Remote, v.Name), local: filepath.Join(p.Local, filepath.FromSlash(v.Name)), size: v.Size, modified: v.Modified, dir: v.Dir})
	}
	if p.temp != "" {
		if p.next >= len(p.nodes) || p.nodes[p.next].dir {
			return nil
		}
		n := p.nodes[p.next]
		if p.Direction == "down" {
			if p.tempID == "" || filepath.Dir(p.temp) != filepath.Dir(n.local) {
				return nil
			}
		} else if path.Dir(p.temp) != path.Dir(n.remote) {
			return nil
		}
		base := filepath.Base(p.temp)
		if !strings.HasPrefix(base, ".xtp-") || !strings.HasSuffix(base, ".part") {
			return nil
		}
	}
	return p
}
func (b *Broker) loadTransfers() {
	entries, _ := os.ReadDir(b.Store.transferDir())
	var total int64
	for _, ent := range entries {
		if len(b.retries) >= 256 || total > 128<<20 {
			break
		}
		if ent.Type().IsRegular() && strings.HasSuffix(ent.Name(), ".dat") {
			if st, e := ent.Info(); e != nil || st.Size() > maxResumeBytes {
				continue
			} else {
				total += st.Size()
			}
			id := strings.TrimSuffix(ent.Name(), ".dat")
			if plan := b.Store.readCheckpoint(id); plan != nil {
				b.retries[id] = plan
			}
		}
	}
}
func (b *Broker) PendingTransfers() []Transfer {
	b.mu.Lock()
	defer b.mu.Unlock()
	list := []Transfer{}
	for id, p := range b.retries {
		if p.selection != nil {
			list = append(list, Transfer{ID: id, Name: p.selection.title(), Peer: p.peer, Direction: p.Direction,
				Status: "failed", Snapshot: true, Phase: "等待重试", Remaining: p.count, Count: p.count, Total: p.total,
				Error: "连接原服务器后可重试未完成的文件"})
			continue
		}
		list = append(list, Transfer{ID: id, Name: path.Base(p.Remote), Peer: p.peer, Direction: p.Direction, Status: "paused", Phase: "等待继续", Done: max(p.progress, p.done), Total: p.total, Files: p.files, Count: p.count, Skipped: p.skipped, Error: "连接原服务器后可继续"})
	}
	return list
}
func (p *copyPlan) checkPart() error {
	if p.temp == "" || p.Direction != "down" || p.tempID == "" {
		return nil
	}
	v, err := os.Lstat(p.temp)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	if !v.Mode().IsRegular() || identityAt(p.temp) != p.tempID {
		return errChangedPart
	}
	if p.tempInfo == nil {
		p.tempInfo = v
	}
	return nil
}
