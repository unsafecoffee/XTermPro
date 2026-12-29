package core

import (
	"context"
	"errors"
	"io"
	"os"
	"path"
	"path/filepath"
	"time"
)

type Transfer struct {
	ID        string `json:"id"`
	Session   string `json:"session"`
	Name      string `json:"name"`
	Direction string `json:"direction"`
	Done      int64  `json:"done"`
	Total     int64  `json:"total"`
	Status    string `json:"status"`
	Error     string `json:"error,omitempty"`
}
type job struct {
	Transfer
	ctx  context.Context
	stop context.CancelFunc
	tab  *endpoint
	last time.Time
}

func (j *job) report(n int) {
	j.Done += int64(n)
	if time.Since(j.last) < 120*time.Millisecond {
		return
	}
	j.last = time.Now()
	select {
	case j.tab.broker.frames <- Frame{ID: j.Session, Kind: "progress", Meta: j.Transfer}:
	default:
	}
}

type meter struct {
	j *job
	f *os.File
}

func (m meter) Read(p []byte) (int, error) {
	if m.j.ctx.Err() != nil {
		return 0, m.j.ctx.Err()
	}
	n, e := m.f.Read(p)
	m.j.report(n)
	if e == io.EOF && m.j.Total != m.j.Done {
		return n, errors.New("上传期间文件大小发生变化")
	}
	return n, e
}
func (m meter) Write(p []byte) (int, error) {
	if m.j.ctx.Err() != nil {
		return 0, m.j.ctx.Err()
	}
	n, e := m.f.Write(p)
	m.j.report(n)
	return n, e
}

func (b *Broker) Cancel(id string) {
	b.mu.Lock()
	if j := b.jobs[id]; j != nil {
		j.stop()
	}
	b.mu.Unlock()
}

func (b *Broker) Transfer(id, direction, remote, local string) (string, error) {
	t, files, err := b.fileTab(id)
	if err != nil {
		return "", err
	}
	remote, err = cleanRemote(remote)
	if err != nil {
		return "", err
	}
	if direction == "up" {
		if !validComponent(filepath.Base(local)) {
			return "", errors.New("无效文件名")
		}
		remote = path.Join(remote, filepath.Base(local))
	} else if direction != "down" || !validComponent(path.Base(remote)) {
		return "", errors.New("无效的下载请求")
	}
	if !filepath.IsAbs(local) {
		return "", errors.New("请选择本地绝对路径")
	}
	ctx, cancel := context.WithCancel(t.ctx)
	j := &job{Transfer: Transfer{ID: newID(), Session: id, Name: path.Base(remote), Direction: direction, Status: "running"}, ctx: ctx, stop: cancel, tab: t}
	b.mu.Lock()
	if b.ctx.Err() != nil || len(b.jobs) >= 32 {
		b.mu.Unlock()
		cancel()
		return "", errors.New("传输队列已满，请稍后再试")
	}
	b.jobs[j.ID] = j
	b.workers.Add(1)
	b.mu.Unlock()
	go func() {
		defer b.workers.Done()
		defer cancel()
		defer func() { b.mu.Lock(); delete(b.jobs, j.ID); b.mu.Unlock() }()
		t.emit("progress", "", j.Transfer)
		err := files.with(ctx, func(c fsClient) error {
			if direction == "up" {
				return j.upload(c, remote, local)
			}
			return j.download(c, remote, local)
		})
		if err == nil {
			j.Status = "done"
		} else if ctx.Err() != nil {
			j.Status = "cancelled"
		} else {
			j.Status = "failed"
			j.Error = err.Error()
		}
		t.emit("progress", "", j.Transfer)
	}()
	return j.ID, nil
}
func (j *job) upload(c fsClient, remote, local string) error {
	st, err := os.Lstat(local)
	if err != nil {
		return err
	}
	if !st.Mode().IsRegular() {
		return errors.New("请选择普通文件，每次可多选")
	}
	src, err := os.Open(local)
	if err != nil {
		return err
	}
	defer src.Close()
	j.Total = st.Size()
	return c.upload(j.ctx, remote, meter{j, src}, j.Total)
}
func (j *job) download(c fsClient, remote, local string) error {
	n, ok, err := c.size(remote)
	if err != nil {
		return err
	}
	if !ok {
		return errors.New("未找到远端文件")
	}
	j.Total = n
	if _, e := os.Lstat(local); !os.IsNotExist(e) {
		return errors.New("本地已有同名文件，请另存为新文件")
	}
	dst, err := os.CreateTemp(filepath.Dir(local), ".xtp-*.part")
	if err != nil {
		return err
	}
	defer os.Remove(dst.Name())
	err = c.download(remote, meter{j, dst})
	if e := dst.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	if j.ctx.Err() != nil {
		return j.ctx.Err()
	}
	if j.Total != j.Done {
		return errors.New("下载的文件大小不一致，请重试")
	}
	return installDownload(dst.Name(), local)
}
