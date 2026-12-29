package core

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"sync/atomic"
	"time"
)

// Only display data crosses the bridge. A retry is tied to the original peer
// and to paths chosen in the native picker, never to a path supplied by JS.
type Transfer struct {
	Snapshot  bool   `json:"snapshot,omitempty"`
	Remaining int    `json:"remaining,omitempty"`
	ID        string `json:"id"`
	Session   string `json:"session"`
	Peer      string `json:"peer"`
	Name      string `json:"name"`
	Direction string `json:"direction"`
	Done      int64  `json:"done"`
	Total     int64  `json:"total"`
	Rate      int64  `json:"rate"`
	Files     int    `json:"files"`
	Count     int    `json:"count"`
	Skipped   int    `json:"skipped"`
	Resumed   int64  `json:"resumed"`
	Phase     string `json:"phase"`
	Status    string `json:"status"`
	Error     string `json:"error,omitempty"`
}
type CopyRequest struct {
	Session, Direction, Remote, Local, Conflict string
	// Set by the native directory picker, never inferred from a file name.
	Directory bool
}
type copyPlan struct {
	selection        *filterCopy
	tempID, parentID string
	progress         int64
	CopyRequest
	peer                  string
	key                   string
	nodes                 []copyNode
	next                  int
	temp                  string
	tempInfo              os.FileInfo
	done, total           int64
	count, files, skipped int
	removing              bool // guarded by Broker.mu while in the retry queue
}
type job struct {
	Transfer
	renamed     string // second destination reserved under Broker.mu while auto-renaming
	ctx         context.Context
	stop        context.CancelFunc
	tab         *endpoint
	fs          *files
	plan        *copyPlan
	intent      atomic.Int32 // 1 = pause, 2 = explicitly cancel, 3 = completing
	start, last time.Time
	sent        int64
}

func (j *job) report(n int) {
	j.Done += int64(n)
	j.sent += int64(n)
	if time.Since(j.last) < 150*time.Millisecond {
		return
	}
	j.last = time.Now()
	j.Rate = int64(float64(j.sent) / max(time.Since(j.start).Seconds(), .08))
	select {
	case j.tab.broker.frames <- Frame{ID: j.Session, Kind: "progress", Meta: j.Transfer}:
	default:
	}
}
func (b *Broker) Cancel(id string) { b.interrupt(id, 2) }
func (b *Broker) Pause(id string)  { b.interrupt(id, 1) }
func (b *Broker) interrupt(id string, how int32) {
	b.mu.Lock()
	if j := b.jobs[id]; j != nil && j.intent.CompareAndSwap(0, how) {
		j.stop()
	}
	b.mu.Unlock()
}
func (j *job) keepPartial() bool {
	return j.plan.Conflict != "fail" && j.intent.Load() != 2
}
func (b *Broker) Transfer(id, direction, remote, local string) (string, error) {
	ids, err := b.Queue([]CopyRequest{{Session: id, Direction: direction, Remote: remote, Local: local, Conflict: "fail"}})
	if err != nil {
		return "", err
	}
	return ids[0], nil
}
func peerKey(t *endpoint) string {
	t.mu.Lock()
	defer t.mu.Unlock()
	h := t.host
	return h.Protocol + " · " + h.User + "@" + h.Address()
}
func prepareCopy(req CopyRequest, t *endpoint) (*copyPlan, error) {
	var err error
	req.Remote, err = cleanRemote(req.Remote)
	if err != nil {
		return nil, err
	}
	if !filepath.IsAbs(req.Local) || !validComponent(filepath.Base(req.Local)) {
		return nil, errors.New("请在本机选择有效的绝对路径")
	}
	req.Local = filepath.Clean(req.Local)
	peer := peerKey(t)
	dest := req.Local
	if req.Direction == "up" {
		st, e := os.Lstat(req.Local)
		if e != nil {
			return nil, e
		}
		if !st.Mode().IsRegular() && !st.IsDir() {
			return nil, errors.New("仅可上传文件或目录，不能上传链接")
		}
		req.Directory = st.IsDir()
		req.Remote = path.Join(req.Remote, filepath.Base(req.Local))
		dest = peer + "\x00" + req.Remote
	} else if req.Direction != "down" || !validComponent(path.Base(req.Remote)) || !windowsComponent(filepath.Base(req.Local)) {
		return nil, errors.New("无效的下载请求")
	}
	switch req.Conflict {
	case "":
		req.Conflict = "rename"
	case "rename", "replace", "skip", "fail":
	default:
		return nil, errors.New("未知的同名处理方式")
	}
	return &copyPlan{CopyRequest: req, peer: peer, key: dest, parentID: identityAt(filepath.Dir(req.Local))}, nil
}

// Validate the entire request before starting any writes. A distribution
// cannot be half queued just because one destination has disconnected.
func (b *Broker) Queue(reqs []CopyRequest) ([]string, error) {
	if len(reqs) < 1 || len(reqs) > 256 {
		return nil, errors.New("一次可安排 1 到 256 项传输")
	}
	var jobs []*job
	var ids []string
	keys := map[string]bool{}
	for _, req := range reqs {
		t, f, e := b.fileTab(req.Session)
		if e != nil {
			return nil, e
		}
		p, e := prepareCopy(req, t)
		if e != nil {
			return nil, e
		}
		if keys[p.key] {
			return nil, errors.New("同一目标已被选中，请去掉重复会话或同名文件")
		}
		keys[p.key] = true
		id := newID()
		ids = append(ids, id)
		jobs = append(jobs, makeJob(id, t, f, p))
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.ctx.Err() != nil || len(b.jobs)+len(b.retries)+len(jobs) > 256 {
		return nil, errors.New("传输队列已满，请完成或移除部分任务")
	}
	for _, v := range b.jobs {
		if keys[v.plan.key] || keys[v.renamed] {
			return nil, errors.New("此目标已有任务在运行")
		}
	}
	for _, v := range b.retries {
		if keys[v.key] {
			return nil, errors.New("请先继续或移除此目标的未完成任务")
		}
	}
	for _, j := range jobs {
		b.enqueue(j)
	}
	return ids, nil
}
func makeJob(id string, t *endpoint, f *files, p *copyPlan) *job {
	j := &job{Transfer: Transfer{ID: id, Session: t.id, Peer: p.peer, Name: path.Base(p.Remote), Direction: p.Direction, Phase: "排队中", Status: "running", Done: p.done, Total: p.total, Files: p.files, Count: p.count, Skipped: p.skipped}, tab: t, fs: f, plan: p}
	if p.selection != nil {
		j.Snapshot = true
		j.Name = p.selection.title()
	}
	return j
}
func (b *Broker) enqueue(j *job) {
	j.ctx, j.stop = context.WithCancel(j.tab.ctx)
	b.jobs[j.ID] = j
	b.workers.Add(1)
	go j.run()
}
func (b *Broker) Retry(id, session string, discard bool) (err error) {
	b.mu.Lock()
	p := b.retries[id]
	if p == nil || p.removing || b.ctx.Err() != nil {
		b.mu.Unlock()
		return errors.New("任务已移除或正在处理")
	}
	p.removing = discard
	b.mu.Unlock()
	if discard {
		// Reserve the target until cleanup finishes. A locked file or a
		// disconnected FTP server must leave the queue entry usable.
		defer func() {
			b.mu.Lock()
			if err == nil && p.selection == nil {
				err = b.Store.forgetTransfer(id)
			}
			if err == nil {
				delete(b.retries, id)
			}
			p.removing = false
			b.mu.Unlock()
		}()
		if p.temp == "" {
			return nil
		}
		if p.Direction == "down" {
			if e := p.checkPart(); e != nil {
				if errors.Is(e, errChangedPart) {
					return nil
				}
				return e
			}
			err := p.removeLocalPart()
			if errors.Is(err, errChangedPart) {
				// The original part is gone. Forget the job without deleting
				// a different file now occupying the same name.
				return nil
			}
			return err
		}
	}
	t, f, e := b.fileTab(session)
	if e != nil {
		return e
	}
	if peerKey(t) != p.peer {
		return errors.New("请重新连接原服务器，并使用相同协议和账号")
	}
	if discard {
		ctx, cancel := context.WithTimeout(t.ctx, 12*time.Second)
		defer cancel()
		return f.with(ctx, func(c fsClient) error { return c.removePart(p.temp) })
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.retries[id] != p || p.removing || b.ctx.Err() != nil {
		return errors.New("任务状态已变化")
	}
	delete(b.retries, id)
	b.enqueue(makeJob(id, t, f, p))
	return nil
}
func (j *job) run() {
	b := j.tab.broker
	defer b.workers.Done()
	defer j.stop()
	j.tab.emit("progress", "", j.Transfer)
	var err error
	select {
	case b.slots <- struct{}{}:
		j.start = time.Now()
		if j.plan.selection != nil {
			err = j.fs.with(j.ctx, j.runSelection)
		} else {
			err = j.fs.with(j.ctx, j.execute)
		}
		<-b.slots
	case <-j.ctx.Done():
		err = j.ctx.Err()
	}

	// Freeze pause/cancel before persisting. A click during the disk write
	// must not leave a cancelled entry to reappear on the next launch.
	j.intent.CompareAndSwap(0, 3)
	var saveErr error
	if err != nil && j.keepPartial() {
		j.plan.progress = max(j.plan.done, min(j.Done, j.plan.total))
		saveErr = j.checkpoint()
		if saveErr != nil {
			_ = b.Store.forgetTransfer(j.ID)
		}
	} else if !j.Snapshot {
		_ = b.Store.forgetTransfer(j.ID)
	}
	b.mu.Lock()
	delete(b.jobs, j.ID)
	j.Rate = 0
	switch {
	case err == nil:
		j.Status = "done"
		j.Phase = "已校验"
	case !j.keepPartial() && j.ctx.Err() != nil && (!j.Snapshot || j.intent.Load() == 2 || b.ctx.Err() != nil):
		j.Status = "cancelled"
	case j.intent.Load() == 1:
		j.Status = "paused"
	default:
		j.Status = "failed"
		j.Error = err.Error()
		if j.tab.ctx.Err() != nil {
			j.Error = "连接中断，重新连接后可以继续"
		}
	}
	// A filtered job is memory-only and retried at file boundaries.
	// Share one search budget across retained manifests to bound memory.
	if j.Snapshot && j.Status == "failed" && j.plan.count > 0 {
		used := j.plan.count
		for _, p := range b.retries {
			if p.selection != nil {
				used += p.count
			}
		}
		if used <= maxFilterRows {
			j.Remaining = j.plan.count
			j.Error = fmt.Sprintf("%d 个未完成 · %s", j.Remaining, j.Error)
			b.retries[j.ID] = j.plan
		} else {
			j.Error = "请重新筛选 · " + j.Error
		}
	}
	if err != nil && j.keepPartial() {
		if saveErr != nil {
			j.Error = "无法保存断点，仅本次运行可继续"
		}
		b.retries[j.ID] = j.plan
	}
	b.mu.Unlock()
	// Send on the broker even when the original tab has already gone away.
	select {
	case b.frames <- Frame{ID: j.Session, Kind: "progress", Meta: j.Transfer}:
	case <-b.ctx.Done():
	}
}
