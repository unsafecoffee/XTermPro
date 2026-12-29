package core

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Presets hold no key material and no enabled bit. A user must select and
// start a preset on an existing, authenticated, matching SSH shell.
type Forward struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Peer   string `json:"peer"`
	Kind   string `json:"kind"`
	Port   int    `json:"port"`
	Target string `json:"target"`
	To     int    `json:"to"`
}
type ForwardState struct {
	Forward
	Session string `json:"session,omitempty"`
}
type listenerTask struct {
	session string
	ctx     context.Context
	cancel  context.CancelFunc
	ended   chan struct{}
}
type forwarding struct {
	mu   sync.Mutex
	live map[string]*listenerTask
}

func validDestination(host string, port int) bool {
	if port < 1 || port > 65535 || len(host) > 253 || host == "" {
		return false
	}
	if net.ParseIP(host) != nil {
		return true
	}
	for _, k := range strings.TrimSuffix(host, ".") {
		if k >= 'a' && k <= 'z' || k >= 'A' && k <= 'Z' || k >= '0' && k <= '9' || k == '-' || k == '.' || k == '_' {
			continue
		}
		return false
	}
	return host != "." && !strings.HasPrefix(host, ".") && !strings.Contains(host, "..")
}
func (f Forward) valid() bool {
	if !validText(f.Name) || len([]rune(f.Name)) > 64 || f.Name == "" || f.Port < 1 || f.Port > 65535 {
		return false
	}
	switch f.Kind {
	case "local", "remote":
		return validDestination(f.Target, f.To)
	case "dynamic":
		return f.Target == "" && f.To == 0
	default:
		return false
	}
}
func (b *Broker) forwardHost(id string) (*endpoint, *sharedSSH, string, error) {
	t, e := b.lookup(id)
	if e != nil {
		return nil, nil, "", e
	}
	t.mu.Lock()
	live := t.ready && t.host.Protocol == "ssh"
	r := t.remote
	t.mu.Unlock()
	if r == nil || !live {
		return nil, nil, "", errors.New("请选择已连接的 SSH 终端")
	}
	return t, r, peerKey(t), nil
}
func (b *Broker) Forwards() []ForwardState {
	m := &b.forwarding
	m.mu.Lock()
	defer m.mu.Unlock()
	s := b.Store
	s.mu.RLock()
	defer s.mu.RUnlock()
	result := []ForwardState{}
	for _, p := range s.data.Forwards {
		f := ForwardState{Forward: p}
		if run := m.live[p.ID]; run != nil {
			f.Session = run.session
		}
		result = append(result, f)
	}
	return result
}
func (b *Broker) SaveForward(session string, p Forward) (Forward, error) {
	_, _, peer, err := b.forwardHost(session)
	if err != nil {
		return Forward{}, err
	}
	p.Peer = peer
	p.Name = strings.TrimSpace(p.Name)
	p.Target = strings.TrimSpace(p.Target)
	if strings.HasPrefix(p.Target, "[") && strings.HasSuffix(p.Target, "]") {
		p.Target = p.Target[1 : len(p.Target)-1]
	}
	if !p.valid() {
		return Forward{}, errors.New("请检查名称、监听端口和目标地址")
	}
	m := &b.forwarding
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.live[p.ID] != nil {
		return Forward{}, errors.New("请先停止转发")
	}
	err = b.Store.change(func(d *state) error {
		if p.ID != "" {
			for i, v := range d.Forwards {
				if v.ID == p.ID && v.Peer == p.Peer {
					d.Forwards[i] = p
					return nil
				}
			}
			return errors.New("原转发配置不存在或服务器已更改")
		}
		if len(d.Forwards) >= 128 {
			return errors.New("最多保存 128 条转发配置")
		}
		p.ID = newID()
		d.Forwards = append(d.Forwards, p)
		return nil
	})
	return p, err
}
func (b *Broker) DeleteForward(id string) error {
	m := &b.forwarding
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.live[id] != nil {
		return errors.New("请先停止转发")
	}
	return b.Store.change(func(d *state) error {
		d.Forwards = slices.DeleteFunc(d.Forwards, func(p Forward) bool { return p.ID == id })
		return nil
	})
}
func (b *Broker) StopForward(id string) error {
	m := &b.forwarding
	m.mu.Lock()
	run := m.live[id]
	m.mu.Unlock()
	if run == nil {
		return nil
	}
	run.cancel()
	select {
	case <-run.ended:
		return nil
	case <-time.After(3 * time.Second):
		return errors.New("正在等待服务器释放端口")
	}
}
func (b *Broker) StartForward(session, id string) error {
	t, r, peer, e := b.forwardHost(session)
	if e != nil {
		return e
	}
	m := &b.forwarding
	m.mu.Lock()
	if m.live == nil {
		m.live = map[string]*listenerTask{}
	}
	if m.live[id] != nil || len(m.live) >= 32 {
		m.mu.Unlock()
		return errors.New("该规则已启动或监听数量达到上限")
	}
	var f Forward
	s := b.Store
	s.mu.RLock()
	for _, v := range s.data.Forwards {
		if v.ID == id {
			f = v
			break
		}
	}
	s.mu.RUnlock()
	if !f.valid() || f.Peer != peer {
		m.mu.Unlock()
		return errors.New("请连接转发配置对应的服务器和账号")
	}
	ctx, cancel := context.WithCancel(t.ctx)
	run := &listenerTask{session, ctx, cancel, make(chan struct{})}
	b.mu.Lock()
	if t.ctx.Err() != nil || b.tabs[session] != t || b.ctx.Err() != nil {
		b.mu.Unlock()
		m.mu.Unlock()
		cancel()
		return errors.New("SSH 连接已关闭")
	}
	b.workers.Add(1)
	m.live[id] = run
	b.mu.Unlock()
	m.mu.Unlock()
	started := make(chan error, 1)
	go func() {
		defer b.workers.Done()
		defer func() { cancel(); m.mu.Lock(); delete(m.live, id); close(run.ended); m.mu.Unlock() }()
		addr := net.JoinHostPort("127.0.0.1", strconv.Itoa(f.Port))
		var listener net.Listener
		var err error
		if f.Kind == "remote" {
			listener, err = r.Listen("tcp", addr)
		} else {
			var lc net.ListenConfig
			listener, err = lc.Listen(ctx, "tcp4", addr)
		}
		if err != nil {
			started <- fmt.Errorf("无法监听 %s，请检查端口占用和服务器转发策略 · %w", addr, err)
			return
		}
		closeOnce := sync.OnceFunc(func() { _ = listener.Close() })
		stop := context.AfterFunc(ctx, closeOnce)
		defer stop()
		defer closeOnce()
		started <- ctx.Err()
		// Keep the number of simultaneous channels bounded per listener.
		slots := make(chan struct{}, 32)
		var channels sync.WaitGroup
		defer channels.Wait()
		defer cancel()
		for ctx.Err() == nil {
			c, err := listener.Accept()
			if err != nil {
				return
			}
			select {
			case slots <- struct{}{}:
				channels.Go(func() { defer func() { <-slots }(); f.bridge(ctx, c, r) })
			default:
				_ = c.Close()
			}
		}
	}()
	select {
	case err := <-started:
		if err != nil {
			<-run.ended
		}
		return err
	case <-ctx.Done():
		// A failed bind also cancels the task. Prefer its actionable error.
		select {
		case err := <-started:
			if err != nil {
				return err
			}
		default:
		}
		return errors.New("SSH 转发已停止")
	case <-time.After(12 * time.Second):
		cancel()
		return errors.New("服务器未及时响应，已取消启动")
	}
}

type forwardDialer interface {
	DialContext(context.Context, string, string) (net.Conn, error)
}

func (f Forward) bridge(ctx context.Context, in net.Conn, ssh forwardDialer) {
	defer in.Close()
	stopIn := context.AfterFunc(ctx, func() { _ = in.Close() })
	defer stopIn()
	dest := net.JoinHostPort(f.Target, strconv.Itoa(f.To))
	if f.Kind == "dynamic" {
		_ = in.SetDeadline(time.Now().Add(12 * time.Second))
		var err error
		if dest, err = socksConnect(in); err != nil {
			return
		}
	}
	dialCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
	var dial forwardDialer = ssh
	if f.Kind == "remote" {
		dial = &net.Dialer{}
	}
	out, err := dial.DialContext(dialCtx, "tcp", dest)
	cancel()
	if err != nil {
		if f.Kind == "dynamic" {
			_ = socksReply(in, 5)
		}
		return
	}
	defer out.Close()
	stopOut := context.AfterFunc(ctx, func() { _ = out.Close() })
	defer stopOut()
	if f.Kind == "dynamic" {
		if socksReply(in, 0) != nil {
			return
		}
		_ = in.SetDeadline(time.Time{})
	}
	// Preserve half-close semantics for protocols where EOF triggers a response.
	copySide := func(dst, src net.Conn) {
		_, e := io.Copy(dst, src)
		if half, ok := dst.(interface{ CloseWrite() error }); ok && e == nil {
			_ = half.CloseWrite()
		} else {
			_ = dst.Close()
		}
	}
	done := make(chan struct{})
	go func() { defer close(done); copySide(out, in) }()
	copySide(in, out)
	<-done
}
func socksReply(c net.Conn, code byte) error {
	_, e := c.Write([]byte{5, code, 0, 1, 0, 0, 0, 0, 0, 0})
	return e
}

// Only a loopback TCP listener supports SOCKS5 CONNECT. Host names are
// passed to the SSH server intact. No UDP, bind, or public listener.
func socksConnect(c net.Conn) (string, error) {
	bad := errors.New("SOCKS5 请求无效")
	var buf [256]byte
	read := func(n int) bool { _, e := io.ReadFull(c, buf[:n]); return e == nil }
	if !read(2) || buf[0] != 5 {
		return "", bad
	}
	n := int(buf[1])
	if !read(n) || !slices.Contains(buf[:n], byte(0)) {
		_, _ = c.Write([]byte{5, 255})
		return "", bad
	}
	if _, e := c.Write([]byte{5, 0}); e != nil || !read(4) || buf[0] != 5 || buf[2] != 0 {
		return "", bad
	}
	if buf[1] != 1 {
		_ = socksReply(c, 7)
		return "", bad
	}
	var host string
	switch buf[3] {
	case 1:
		if !read(4) {
			return "", bad
		}
		host = net.IP(buf[:4]).String()
	case 4:
		if !read(16) {
			return "", bad
		}
		host = net.IP(buf[:16]).String()
	case 3:
		if !read(1) {
			return "", bad
		}
		n = int(buf[0])
		if !read(n) {
			return "", bad
		}
		host = string(buf[:n])
	default:
		_ = socksReply(c, 8)
		return "", bad
	}
	if !read(2) {
		return "", bad
	}
	port := int(binary.BigEndian.Uint16(buf[:2]))
	if !validDestination(host, port) {
		_ = socksReply(c, 8)
		return "", bad
	}
	return net.JoinHostPort(host, strconv.Itoa(port)), nil
}
