package core

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"
)

// A run captures only existing explicit SSH endpoints. It cannot initiate a
// connection, resolve a credential, or append text to an interactive terminal.
type Execution struct {
	ID        string `json:"id"`
	Label     string `json:"label"`
	Address   string `json:"address"`
	Status    string `json:"status"`
	Millis    int64  `json:"millis"`
	Code      int    `json:"code"`
	Output    string `json:"output"`
	Stderr    string `json:"stderr"`
	Detail    string `json:"detail"`
	Truncated bool   `json:"truncated"`
}
type execTarget struct {
	tab    *endpoint
	client *sharedSSH
	host   Host
	cmd    string
	item   Execution
}

type checkRun struct {
	id     string
	cancel context.CancelFunc
}
type cappedText struct {
	buf       bytes.Buffer
	truncated bool
}

func (w *cappedText) Write(data []byte) (int, error) {
	// Keep draining the stream after truncation, otherwise the remote process
	// blocks on a full channel and an exit status can never be delivered.
	n := min(len(data), 32<<10-w.buf.Len())
	_, _ = w.buf.Write(data[:n])
	if n < len(data) {
		w.truncated = true
	}
	return len(data), nil
}
func (a execTarget) execute(parent context.Context, timeout time.Duration) Execution {
	result := a.item
	start := time.Now()
	ctx, stop := context.WithTimeout(parent, timeout)
	defer stop()
	onEnd := context.AfterFunc(a.tab.ctx, stop)
	defer onEnd()
	if a.tab.ctx.Err() != nil {
		stop()
	}
	done := make(chan Execution, 1)
	if ctx.Err() == nil {
		go func(r Execution) {
			r.Status = "failed"
			shell, err := a.client.NewSession()
			if err != nil {
				r.Detail = "无法打开独立执行通道"
				done <- r
				return
			}
			defer shell.Close()
			if ctx.Err() != nil {
				return
			}
			cancel := context.AfterFunc(ctx, func() { _ = shell.Close() })
			defer cancel()
			var out, log cappedText
			stdout, flush := decodeStream(&out, a.host.Encoding)
			stderr, flushErr := decodeStream(&log, a.host.Encoding)
			shell.Stdout = stdout
			shell.Stderr = stderr
			err = shell.Run(a.cmd)
			flush()
			flushErr()
			r.Output = strings.ToValidUTF8(out.buf.String(), "�")
			r.Stderr = strings.ToValidUTF8(log.buf.String(), "�")
			r.Truncated = out.truncated || log.truncated
			var status *ssh.ExitError
			switch {
			case err == nil:
				r.Status = "ok"
				r.Code = 0
			case errors.As(err, &status):
				r.Code = status.ExitStatus()
				r.Detail = err.Error()
			default:
				r.Detail = "执行通道中断或服务器未返回退出码"
			}
			done <- r
		}(result)
	}
	select {
	case result = <-done:
	case <-ctx.Done():
		switch {
		case parent.Err() != nil:
			result.Status = "cancelled"
			result.Detail = "已停止等待"
		case a.tab.ctx.Err() != nil:
			result.Status = "failed"
			result.Detail = "会话已断开"
		default:
			result.Status = "timeout"
			result.Detail = "超过等待时间，请核对远端状态"
		}
	}
	result.Millis = time.Since(start).Milliseconds()
	return result
}
func (b *Broker) RunSelected(token string, ids []string, text string, seconds int) error {
	if !taskID.MatchString(token) || len(ids) < 1 || len(ids) > 128 || len(text) > 16384 || strings.TrimSpace(text) == "" || strings.ContainsRune(text, 0) || seconds < 1 || seconds > 600 {
		return errors.New("请检查所选终端、命令和超时时间")
	}
	var tasks []execTarget
	seen := map[string]bool{}
	for _, id := range ids {
		t, e := b.lookup(id)
		if e != nil {
			return e
		}
		t.mu.Lock()
		h, r, ok := t.host, t.remote, t.ready
		t.mu.Unlock()
		if !ok || h.Protocol != "ssh" || r == nil {
			return errors.New("仅可选择已连接的 SSH 终端")
		}
		addr := h.User + "@" + h.Address()
		if seen[addr] {
			return errors.New("同一地址和账号只需选择一次")
		}
		seen[addr] = true
		cmd, e := encodeKeys(h.Encoding, text)
		if e != nil {
			return e
		}
		tasks = append(tasks, execTarget{t, r, h, string(cmd), Execution{ID: id, Address: addr, Label: h.Name, Code: -1}})
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.check != nil {
		return errors.New("请先等待本轮批量执行结束")
	}
	if b.ctx.Err() != nil {
		return b.ctx.Err()
	}
	for _, t := range tasks {
		if b.tabs[t.item.ID] != t.tab || t.tab.ctx.Err() != nil {
			return errors.New("连接已变化，未执行命令")
		}
	}
	ctx, cancel := context.WithCancel(b.ctx)
	b.check = &checkRun{token, cancel}
	b.workers.Add(1)
	go func() {
		defer b.workers.Done()
		defer cancel()
		push := func(kind string, v any) {
			select {
			case b.frames <- Frame{ID: token, Kind: kind, Meta: v}:
			case <-b.ctx.Done():
			}
		}
		pending := make(chan execTarget, len(tasks))
		for _, t := range tasks {
			pending <- t
		}
		close(pending)
		var group sync.WaitGroup
		for range min(4, len(tasks)) {
			group.Go(func() {
				for a := range pending {
					if ctx.Err() == nil {
						a.item.Status = "running"
						push("result", a.item)
					}
					push("result", a.execute(ctx, time.Duration(seconds)*time.Second))
				}
			})
		}
		group.Wait()
		b.mu.Lock()
		b.check = nil
		b.mu.Unlock()
		push("runDone", nil)
	}()
	return nil
}
func (b *Broker) StopRun(token string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.check != nil && b.check.id == token {
		b.check.cancel()
	}
}
