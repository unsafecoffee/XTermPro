package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"sync"
	"sync/atomic"
	"time"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

// Each child gets exactly two redirected anonymous pipes. There is no
// listener, authentication database or session selector in that process.
type windowPeer struct {
	input  io.Reader
	output io.Writer
	stop   func()
}
type windowPool struct {
	sync.Mutex
	launch func() (*windowPeer, error)
	cursor func() (float64, float64, bool)
	active map[string]*windowLink
	closed bool
}
type windowLink struct {
	id, token string
	ctx       context.Context
	cancel    context.CancelFunc
	initial   chan core.Frame
	live      chan core.Frame
	queued    atomic.Int64
	primed    bool
	streaming bool
}
type windowInput struct {
	Op   string `json:"op"`
	Text string `json:"text,omitempty"`
	Cols int    `json:"cols,omitempty"`
	Rows int    `json:"rows,omitempty"`
}

func (p *windowPool) start(b *core.Broker, id, token string) error {
	if p.launch == nil {
		return errors.New("此环境不能打开独立窗口")
	}
	if token == "" || len(token) > 80 || !b.WindowEvent(id, token, "", 0, 0) {
		return errors.New("请先连接一个终端")
	}
	p.Lock()
	if p.closed || len(p.active) >= 8 || p.active[id] != nil {
		p.Unlock()
		return errors.New("窗口已打开或已达 8 个独立窗口的上限")
	}
	if p.active == nil {
		p.active = make(map[string]*windowLink)
	}
	ctx, cancel := context.WithCancel(context.Background())
	link := &windowLink{id: id, token: token, ctx: ctx, cancel: cancel, initial: make(chan core.Frame, 1), live: make(chan core.Frame, 256)}
	p.active[id] = link
	p.Unlock()
	peer, err := p.launch()
	if err != nil {
		cancel()
		p.Lock()
		delete(p.active, id)
		p.Unlock()
		return errors.New("无法启动独立窗口，原标签已保留")
	}
	timer := time.AfterFunc(20*time.Second, cancel)
	go func() {
		defer timer.Stop()
		defer cancel()
		enc := json.NewEncoder(peer.output)
		select {
		case <-ctx.Done():
			return
		case f := <-link.initial:
			if enc.Encode(f) != nil {
				return
			}
			timer.Stop()
		}
		for {
			select {
			case <-ctx.Done():
				return
			case f := <-link.live:
				if enc.Encode(f) != nil {
					return
				}
				link.queued.Add(-int64(len(f.Data)))
			}
		}
	}()
	go func() {
		<-ctx.Done()
		p.Lock()
		delete(p.active, id)
		shutdown := p.closed
		p.Unlock()
		if !shutdown {
			b.WindowEvent(id, token, "return", -1, -1)
		}
		peer.stop()
	}()
	go func() {
		defer cancel()
		reader := bufio.NewScanner(peer.input)
		reader.Buffer(make([]byte, 8192), 14<<20)
		online := false
		for reader.Scan() {
			var msg windowInput
			if json.Unmarshal(reader.Bytes(), &msg) != nil || ctx.Err() != nil {
				return
			}
			if !online {
				if msg.Op != "online" || !b.WindowEvent(id, token, "open", 0, 0) {
					return
				}
				online = true
				continue
			}
			switch msg.Op {
			case "input":
				if err := b.Input(id, msg.Text); err != nil {
					link.offer(core.Frame{Kind: "warning", Data: err.Error()})
				}
			case "resize":
				if !b.WindowEvent(id, token, "resize", float64(msg.Cols), float64(msg.Rows)) {
					return
				}
			case "drop":
				if p.cursor != nil {
					if x, y, ok := p.cursor(); ok && b.WindowEvent(id, token, "dock", x, y) {
						return
					}
				}
				link.offer(core.Frame{Kind: "warning", Data: "请将标签拖到主窗口内，或点击「收回」"})
			case "dock":
				return
			default:
				return
			}
		}
	}()
	return nil
}

func (p *windowPool) update(id, token, op, text string) error {
	p.Lock()
	defer p.Unlock()
	l := p.active[id]
	if l == nil || l.token != token {
		return errors.New("独立窗口已关闭")
	}
	if op == "windowClose" {
		l.cancel()
		return nil
	}
	if l.primed || !l.streaming || text == "" {
		return errors.New("无法初始化窗口")
	}
	l.primed = true
	l.initial <- core.Frame{Kind: "init", Data: text}
	return nil
}

// Never let a stalled child block the main window or an unrelated SSH
// channel. The parent still has the entire xterm buffer on fallback.
func (l *windowLink) offer(f core.Frame) {
	if l.queued.Add(int64(len(f.Data))) > 4<<20 {
		l.cancel()
		return
	}
	select {
	case l.live <- f:
	default:
		l.cancel()
	}
}
func (p *windowPool) mirror(frames []core.Frame) {
	p.Lock()
	defer p.Unlock()
	if len(p.active) == 0 {
		return
	}
	for _, f := range frames {
		l := p.active[f.ID]
		if l == nil {
			continue
		}
		switch f.Kind {
		case "window":
			if meta, ok := f.Meta.(map[string]any); ok && meta["action"] == "open" && f.Data == l.token {
				l.streaming = true
			}
		case "output":
			if l.streaming {
				l.offer(f)
			}
		case "end":
			l.cancel()
		}
	}
}
func (p *windowPool) shutdown() {
	p.Lock()
	defer p.Unlock()
	p.closed = true
	for _, l := range p.active {
		l.cancel()
	}
}

// Satellite is the child window's entire native API. It cannot change the
// recipient session, look up credentials, open files or launch processes.
type Satellite struct {
	mu     sync.Mutex
	out    io.Writer
	frames chan core.Frame
	done   chan struct{}
	colors core.ColorCache
}

func newSatellite(in io.Reader, out io.Writer) *Satellite {
	s := &Satellite{out: out, frames: make(chan core.Frame, 32), done: make(chan struct{})}
	go func() {
		defer close(s.done)
		defer close(s.frames)
		dec := json.NewDecoder(in)
		for {
			var f core.Frame
			if dec.Decode(&f) != nil {
				return
			}
			s.frames <- f
		}
	}()
	return s
}
func (s *Satellite) Poll() []core.Frame {
	f, ok := <-s.frames
	if !ok {
		return nil
	}
	a := []core.Frame{f}
	size := len(f.Data)
	for len(a) < 32 && size < 192<<10 {
		select {
		case next, ok := <-s.frames:
			if !ok {
				return a
			}
			size += len(next.Data)
			a = append(a, next)
		default:
			return a
		}
	}
	return a
}
func (s *Satellite) Call(action, raw string) (any, error) {
	var r request
	if len(raw) > 14<<20 || json.Unmarshal([]byte(raw), &r) != nil {
		return nil, errors.New("无效的终端请求")
	}
	msg := windowInput{Op: action}
	switch action {
	case "input":
		if len(r.Text) > 2<<20 {
			return nil, errors.New("单次粘贴最多 2 MB")
		}
		msg.Text = r.Text
	case "resize":
		msg.Cols = min(max(r.Cols, 2), 1000)
		msg.Rows = min(max(r.Rows, 1), 1000)
	case "online", "dock", "drop":
	case "word":
		return core.Word(r.Name, r.Text, r.Cols)
	case "highlights":
		return s.colors.Spans(r.Settings.Rules, r.Lines)
	default:
		return nil, errors.New("独立窗口只接受终端操作")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return nil, json.NewEncoder(s.out).Encode(msg)
}
