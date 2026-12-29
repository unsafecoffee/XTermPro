package core

import (
	"context"
	"crypto/x509"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"strings"
	"sync"
	"time"
)

type Frame struct {
	ID   string `json:"id"`
	Kind string `json:"kind"`
	Data string `json:"data,omitempty"`
	Meta any    `json:"meta,omitempty"`
}

type Connect struct {
	ID         string `json:"id"`
	Profile    string `json:"profile"`
	From       string `json:"from"`
	Directory  string `json:"directory"`
	Host       Host   `json:"host"`
	Choice     string `json:"choice"`
	Shell      string `json:"shell"`
	Local      bool   `json:"local"`
	Cols       int    `json:"cols"`
	Rows       int    `json:"rows"`
	Recovering bool   `json:"recovering"`
}

type Reply struct {
	Token    string `json:"token"`
	Value    string `json:"value"`
	Accept   bool   `json:"accept"`
	Remember bool   `json:"remember"`
}

type Prompt struct {
	Token       string `json:"token"`
	Type        string `json:"type"`
	Title       string `json:"title"`
	Hint        string `json:"hint"`
	Remember    bool   `json:"remember"`
	CanRemember bool   `json:"canRemember"`
}

type endpoint struct {
	ctx        context.Context
	cancel     context.CancelFunc
	broker     *Broker
	id         string
	mu         sync.Mutex
	writer     io.Writer
	resize     func(int, int) error
	cols, rows int
	host       Host
	remote     *sharedSSH
	files      *files
	input      chan []byte
	ready      bool
}

type pending struct {
	reply   chan Reply
	session *endpoint
}

type Broker struct {
	check      *checkRun
	forwarding forwarding
	Logs       *Recordings
	tlsRoots   *x509.CertPool // nil uses the system trust store
	ctx        context.Context
	stop       context.CancelFunc
	Store      *Store
	mu         sync.Mutex
	tabs       map[string]*endpoint
	prompts    map[string]pending
	jobs       map[string]*job
	retries    map[string]*copyPlan
	slots      chan struct{}
	frames     chan Frame
	workers    sync.WaitGroup
}

func NewBroker(s *Store) *Broker {
	ctx, cancel := context.WithCancel(context.Background())
	b := &Broker{ctx: ctx, stop: cancel, Store: s, Logs: newRecordings(s), tabs: map[string]*endpoint{}, prompts: map[string]pending{}, jobs: map[string]*job{}, retries: map[string]*copyPlan{}, slots: make(chan struct{}, 4), frames: make(chan Frame, 96)}
	if s != nil {
		b.loadTransfers()
	}
	return b
}

// The bounded channel provides backpressure when WebView2 is rendering a
// flood of output. Idle terminals wait for data instead of polling on a timer.
func (b *Broker) Poll() []Frame {
	var first Frame
	select {
	case first = <-b.frames:
	case <-b.ctx.Done():
		return nil
	case <-time.After(25 * time.Second):
		return []Frame{}
	}
	out := []Frame{first}
	n := len(first.Data)
	for len(out) < 64 && n < 192<<10 {
		select {
		case f := <-b.frames:
			out = append(out, f)
			n += len(f.Data)
		default:
			return out
		}
	}
	return out
}

func (t *endpoint) emit(kind, data string, meta any) bool {
	select {
	case t.broker.frames <- Frame{t.id, kind, data, meta}:
		return true
	case <-t.ctx.Done():
		return false
	}
}

func (t *endpoint) ask(p Prompt) (Reply, error) {
	b := t.broker
	p.Token = newID()
	q := pending{make(chan Reply, 1), t}
	b.mu.Lock()
	b.prompts[p.Token] = q
	b.mu.Unlock()
	defer func() { b.mu.Lock(); delete(b.prompts, p.Token); b.mu.Unlock() }()
	t.emit("prompt", "", p)
	select {
	case <-t.ctx.Done():
		return Reply{}, context.Canceled
	case r := <-q.reply:
		if !r.Accept {
			return Reply{}, context.Canceled
		}
		return r, nil
	case <-time.After(3 * time.Minute):
		return Reply{}, errors.New("等待确认超时")
	}
}

func (b *Broker) Reply(r Reply) error {
	b.mu.Lock()
	q, ok := b.prompts[r.Token]
	delete(b.prompts, r.Token)
	b.mu.Unlock()
	if !ok {
		return errors.New("确认请求已失效")
	}
	q.reply <- r
	return nil
}
func safeSize(cols, rows int) (int, int) { return min(800, max(2, cols)), min(400, max(1, rows)) }
func (b *Broker) Start(c Connect) error {
	if len(c.ID) == 0 || len(c.ID) > 80 || !validText(c.ID) {
		return errors.New("无效的标签标识")
	}
	b.mu.Lock()
	if b.tabs[c.ID] != nil || len(b.tabs) >= 128 || b.ctx.Err() != nil {
		b.mu.Unlock()
		return errors.New("标签已打开或超过上限")
	}
	ctx, cancel := context.WithCancel(b.ctx)
	cols, rows := safeSize(c.Cols, c.Rows)
	t := &endpoint{ctx: ctx, cancel: cancel, broker: b, id: c.ID, cols: cols, rows: rows, input: make(chan []byte, 128)}
	b.tabs[c.ID] = t
	b.workers.Add(1)
	b.mu.Unlock()
	go func() {
		defer b.workers.Done()
		defer cancel()
		var err error
		if c.Local {
			err = t.local(c)
		} else {
			err = t.connect(c)
		}
		t.mu.Lock()
		t.ready = false
		t.writer = nil
		t.resize = nil
		t.mu.Unlock()
		msg := ""
		if err != nil && !errors.Is(err, io.EOF) {
			if errors.Is(err, context.Canceled) {
				msg = "已取消连接"
			} else {
				msg = err.Error()
			}
		}
		b.Logs.finish(t.id)
		t.emit("end", msg, map[string]bool{"retryable": !c.Local && t.ctx.Err() == nil && isInterrupted(err)})
		b.mu.Lock()
		if b.tabs[t.id] == t {
			delete(b.tabs, t.id)
		}
		b.mu.Unlock()
	}()
	return nil
}

func (b *Broker) lookup(id string) (*endpoint, error) {
	b.mu.Lock()
	t := b.tabs[id]
	b.mu.Unlock()
	if t == nil || t.ctx.Err() != nil {
		return nil, errors.New("会话已断开")
	}
	return t, nil
}
func (b *Broker) Count() int { b.mu.Lock(); defer b.mu.Unlock(); return len(b.tabs) }

// A detached renderer gets a view of an existing terminal, never a new
// connection or access to the session inventory. Fence its first frame in
// the same FIFO as terminal output to make snapshot + live replay gapless.
func (b *Broker) WindowEvent(id, token, action string, x, y float64) bool {
	t, err := b.lookup(id)
	if err != nil {
		return false
	}
	t.mu.Lock()
	ready := t.ready && t.writer != nil
	t.mu.Unlock()
	if !ready {
		return false
	}
	if action == "" {
		return true
	}
	return t.emit("window", token, map[string]any{"action": action, "x": x, "y": y})
}
func (b *Broker) Close(id string) {
	b.mu.Lock()
	t := b.tabs[id]
	delete(b.tabs, id)
	b.mu.Unlock()
	if t != nil {
		t.cancel()
	}
}
func (b *Broker) Shutdown() {
	b.mu.Lock()
	b.stop()
	b.mu.Unlock()
	done := make(chan struct{})
	go func() { b.workers.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
	}
	b.Logs.close()
}

func (t *endpoint) online(w io.Writer, resize func(int, int) error, h Host, r *sharedSSH, f *files) {
	t.mu.Lock()
	t.writer = w
	t.resize = resize
	t.host = h
	t.remote = r
	t.files = f
	t.ready = true
	cols, rows := t.cols, t.rows
	t.mu.Unlock()
	if resize != nil {
		_ = resize(cols, rows)
	}
	if w != nil {
		go func() {
			for {
				select {
				case <-t.ctx.Done():
					return
				case p := <-t.input:
					if _, err := w.Write(p); err != nil {
						t.emit("warning", "输入失败 · "+err.Error(), nil)
						return
					}
				}
			}
		}()
	}
	t.emit("ready", "", h)
}

func (b *Broker) Input(id, data string) error {
	if len(data) > 2<<20 {
		return errors.New("单次粘贴最多 2 MB")
	}
	t, err := b.lookup(id)
	if err != nil {
		return err
	}
	t.mu.Lock()
	w := t.writer
	enc := t.host.Encoding
	t.mu.Unlock()
	if w == nil {
		return errors.New("终端尚未就绪")
	}
	payload, err := encodeKeys(enc, data)
	if err != nil {
		return err
	}
	select {
	case t.input <- payload:
		return nil
	case <-t.ctx.Done():
		return context.Canceled
	case <-time.After(2 * time.Second):
		return errors.New("终端输入繁忙，请稍后重试")
	}
}
func (b *Broker) Resize(id string, cols, rows int) error {
	t, err := b.lookup(id)
	if err != nil {
		return err
	}
	cols, rows = safeSize(cols, rows)
	t.mu.Lock()
	same := cols == t.cols && rows == t.rows
	t.cols, t.rows = cols, rows
	resize := t.resize
	t.mu.Unlock()
	if same || resize == nil {
		return nil
	}
	return resize(cols, rows)
}

func (t *endpoint) pump(reader io.Reader) {
	buf := make([]byte, 24<<10)
	for {
		n, err := reader.Read(buf)
		if n > 0 && t.ctx.Err() == nil {
			t.record(buf[:n])
			t.emit("output", base64.StdEncoding.EncodeToString(buf[:n]), nil)
		}
		if err != nil {
			return
		}
	}
}
func (t *endpoint) resolve(c Connect) (Host, error) {
	// Store changes swap immutable snapshots. Login only reads the current
	// one, avoiding a copy of the entire inventory for each restored tab.
	store := t.broker.Store
	store.mu.RLock()
	d := store.data.Snapshot
	store.mu.RUnlock()
	if c.Profile != "" {
		h, ok := d.host(c.Profile)
		if !ok {
			return Host{}, errors.New("未找到已保存的会话")
		}
		if h.Credential != "" {
			v, ok := d.cred(h.Credential)
			if !ok {
				return Host{}, errors.New("请重新选择公共凭据")
			}
			h.User = v.User
			h.Key = v.Key
		}
		return h, nil
	}
	h := c.Host
	h.ID = ""
	h.Credential = ""
	h.Saved = false
	h.Last = 0
	h.Key = ""
	if err := h.normalize(); err != nil {
		return Host{}, err
	}
	if c.Choice == "" {
		// Quick connect can reuse an existing explicit login, but never guesses
		// among different accounts at the same endpoint.
		match := ""
		for _, x := range d.Hosts {
			if x.Port != h.Port || x.Protocol != h.Protocol || !strings.EqualFold(x.Host, h.Host) || (h.User != "" && x.User != h.User) {
				continue
			}
			if match != "" {
				match = ""
				break
			}
			match = x.ID
		}
		if match != "" {
			return t.resolve(Connect{Profile: match})
		}
		v, confirm := matchCredential(d.Credentials, h)
		if v.ID != "" && confirm {
			reply, e := t.ask(Prompt{Type: "default", Title: "使用默认凭据？", Hint: fmt.Sprintf("即将使用「%s」以 %s 登录 %s", v.Name, v.User, h.Address())})
			if e != nil {
				return Host{}, e
			}
			if reply.Value == "independent" {
				v = Credential{}
			}
		}
		if v.ID != "" {
			c.Choice = v.ID
		}
	}
	if c.Choice != "" && c.Choice != "independent" {
		v, ok := d.cred(c.Choice)
		if !ok || (h.Protocol != "ssh" && h.Protocol != "sftp") {
			return Host{}, errors.New("该凭据无法用于此连接")
		}
		if h.User == "" || h.User == v.User {
			h.Credential = v.ID
			h.User = v.User
			h.Key = v.Key
		}
	}
	if h.User == "" {
		reply, e := t.ask(Prompt{Type: "user", Title: "登录 " + h.Address(), Hint: "输入服务器用户名"})
		if e != nil {
			return Host{}, e
		}
		h.User = reply.Value
	}
	if h.User == "" || h.normalize() != nil {
		return Host{}, errors.New("请检查登录信息")
	}
	return h, nil
}
