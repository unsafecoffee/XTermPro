package core

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"
)

type sharedSSH struct {
	*ssh.Client
	mu   sync.Mutex
	refs int
	pids map[string]int
	done chan struct{}
}

// Only retry interruptions observed at the transport layer. In particular
// don't inspect server-provided error messages for retry hints.
type interrupted struct{ error }

func (e *interrupted) Unwrap() error { return e.error }
func isInterrupted(err error) bool {
	var e *interrupted
	return errors.As(err, &e)
}
func transportLoss(err error) error {
	if err == nil || errors.Is(err, context.Canceled) {
		return err
	}
	return &interrupted{fmt.Errorf("网络连接中断 · %w", err)}
}
func (r *sharedSSH) heartbeat(store *Store) {
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-r.done:
			return
		case <-ticker.C:
			if !store.Options().Reconnect {
				continue
			}
			// A negative request reply is still a sign of life.
			finished := make(chan struct{})
			go func() { defer close(finished); _, _, _ = r.SendRequest("keepalive@openssh.com", true, nil) }()
			select {
			case <-finished:
			case <-r.done:
				return
			case <-time.After(15 * time.Second):
				_ = r.Close()
				return
			}
		}
	}
}

func shared(c *ssh.Client) *sharedSSH {
	r := &sharedSSH{Client: c, refs: 1, pids: map[string]int{}, done: make(chan struct{})}
	go func() { _ = c.Wait(); close(r.done) }()
	return r
}
func (r *sharedSSH) acquire() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.refs == 0 {
		return false
	}
	r.refs++
	return true
}
func (r *sharedSSH) release(id string) {
	r.mu.Lock()
	delete(r.pids, id)
	r.refs--
	last := r.refs == 0
	r.mu.Unlock()
	if last {
		_ = r.Close()
	}
}

func (t *endpoint) getPassword(h Host) (string, bool, error) {
	s := t.broker.Store
	value, err := s.secret(h)
	if err != nil {
		t.emit("warning", err.Error(), nil)
	} else if value != "" {
		return value, false, nil
	}
	can := h.Credential == ""
	reply, err := t.ask(Prompt{Type: "password", Title: "身份验证", Hint: h.User + "@" + h.Address(), CanRemember: can, Remember: can && s.Options().Remember})
	if err != nil {
		return "", false, err
	}
	return reply.Value, can && reply.Remember, nil
}
func (t *endpoint) saveLogin(h Host, pass string, remember bool) Host {
	saved, err := t.broker.Store.succeeded(h, pass, remember)
	if err != nil {
		t.emit("warning", "已连接，但未保存登录资料 · "+err.Error(), nil)
		return h
	}
	return saved
}

func (t *endpoint) signer(file string) ([]ssh.Signer, error) {
	f, err := os.Open(file)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() > 1<<20 {
		return nil, errors.New("请选择小于 1 MB 的本地私钥文件")
	}
	b, err := io.ReadAll(io.LimitReader(f, 1<<20))
	if err != nil {
		return nil, err
	}
	defer clear(b)
	key, err := ssh.ParsePrivateKey(b)
	var pass *ssh.PassphraseMissingError
	if errors.As(err, &pass) {
		r, e := t.ask(Prompt{Type: "passphrase", Title: "解锁 SSH 私钥", Hint: "口令仅用于本次连接"})
		if e != nil {
			return nil, e
		}
		key, err = ssh.ParsePrivateKeyWithPassphrase(b, []byte(r.Value))
	}
	if err != nil {
		return nil, errors.New("无法读取私钥，请检查文件格式或口令")
	}
	return []ssh.Signer{key}, nil
}

func (t *endpoint) dialSSH(h Host) (*sharedSSH, Host, error) {
	d := net.Dialer{Timeout: 12 * time.Second, KeepAlive: 30 * time.Second}
	conn, err := d.DialContext(t.ctx, "tcp", h.Address())
	if err != nil {
		return nil, h, transportLoss(err)
	}
	stop := context.AfterFunc(t.ctx, func() { _ = conn.Close() })
	defer stop()
	_ = conn.SetDeadline(time.Now().Add(3*time.Minute + 20*time.Second))
	var pass string
	var remember bool
	var loginErr error
	cfg := &ssh.ClientConfig{User: h.User, HostKeyCallback: func(_ string, _ net.Addr, key ssh.PublicKey) error {
		fp := ssh.FingerprintSHA256(key)
		addr := h.Address()
		store := t.broker.Store
		store.mu.RLock()
		old := store.data.Pins[addr]
		store.mu.RUnlock()
		if old != "" {
			if old != fp {
				return fmt.Errorf("%s 的主机密钥已改变。请向管理员核对后再到设置中移除旧指纹。新指纹 %s", addr, fp)
			}
			return nil
		}
		_, e := t.ask(Prompt{Type: "trust", Title: "确认 SSH 主机指纹", Hint: addr + "\n" + key.Type() + "\n" + fp + "\n请与服务器管理员核对指纹。"})
		if e != nil {
			return e
		}
		return t.broker.Store.pin(addr, fp)
	}}
	if h.Key != "" {
		cfg.Auth = append(cfg.Auth, ssh.PublicKeysCallback(func() ([]ssh.Signer, error) { k, e := t.signer(h.Key); loginErr = e; return k, e }))
	} else {
		cfg.Auth = append(cfg.Auth, ssh.PasswordCallback(func() (string, error) {
			pass, remember, loginErr = t.getPassword(h)
			return pass, loginErr
		}))
	}
	cfg.Auth = append(cfg.Auth, ssh.KeyboardInteractive(func(_ string, instruction string, q []string, echo []bool) ([]string, error) {
		remember = false
		if len(q) > 8 || len(q) != len(echo) {
			return nil, errors.New("服务器的交互认证请求无效")
		}
		answers := make([]string, len(q))
		for i, item := range q {
			if loginErr != nil {
				return nil, loginErr
			}
			kind := "challenge"
			if echo[i] {
				kind = "visible"
			}
			a, e := t.ask(Prompt{Type: kind, Title: "交互验证 · " + h.Address(), Hint: strings.TrimSpace(instruction + "\n" + item)})
			if e != nil {
				loginErr = e
				return nil, e
			}
			answers[i] = a.Value
		}
		return answers, nil
	}))
	connSSH, ch, req, err := ssh.NewClientConn(conn, h.Address(), cfg)
	if err != nil {
		_ = conn.Close()
		if loginErr != nil {
			return nil, h, loginErr
		}
		if strings.Contains(err.Error(), "unable to authenticate") {
			return nil, h, errors.New("认证未通过，请检查用户名、密码或私钥。已保存的账号可在「编辑会话」或「公共凭据」中修改")
		}
		return nil, h, err
	}
	if !stop() {
		_ = connSSH.Close()
		return nil, h, context.Canceled
	}
	_ = conn.SetDeadline(time.Time{})
	// A server which required a challenge after a password attempt may have
	// rejected that password. Only remember a simple successful password login.
	h = t.saveLogin(h, pass, remember)
	r := shared(ssh.NewClient(connSSH, ch, req))
	go r.heartbeat(t.broker.Store)
	return r, h, nil
}

func (t *endpoint) connect(c Connect) error {
	var h Host
	var r *sharedSSH
	var err error
	if c.From != "" {
		source, e := t.broker.lookup(c.From)
		if e != nil {
			return e
		}
		source.mu.Lock()
		r = source.remote
		h = source.host
		live := source.ready
		source.mu.Unlock()
		if !live || r == nil || h.Protocol != "ssh" || !r.acquire() {
			return errors.New("请先连接原标签再复制")
		}
	} else {
		h, err = t.resolve(c)
		if err != nil {
			return err
		}
		if c.Recovering && (h.Address() != c.Host.Address() || h.User != c.Host.User || h.Protocol != c.Host.Protocol || h.Credential != c.Host.Credential) {
			return errors.New("会话地址或登录信息已变化，请手动连接")
		}
		if h.Protocol == "ftp" || h.Protocol == "ftps" {
			return t.ftpLogin(h)
		}
		r, h, err = t.dialSSH(h)
		if err != nil {
			return err
		}
	}
	defer r.release(t.id)
	if t.ctx.Err() != nil {
		return t.ctx.Err()
	}
	files := &files{ssh: r}
	if h.Protocol == "sftp" {
		if err := files.probe(t.ctx); err != nil {
			return err
		}
		t.online(nil, nil, h, r, files)
		select {
		case <-r.done:
			return transportLoss(io.ErrUnexpectedEOF)
		case <-t.ctx.Done():
			return t.ctx.Err()
		}
	}
	var start, token string
	if c.From != "" {
		dir := r.directory(t.ctx, c.From, c.Directory)
		if dir == "" {
			t.emit("warning", "服务器未报告当前目录，新标签将使用登录目录。", nil)
		} else {
			start, token = launch(dir)
		}
	}
	shell, err := r.NewSession()
	if err != nil {
		return err
	}
	defer shell.Close()
	stop := context.AfterFunc(t.ctx, func() { _ = shell.Close() })
	defer stop()
	t.mu.Lock()
	cols, rows := t.cols, t.rows
	t.mu.Unlock()
	if err = shell.RequestPty("xterm-256color", rows, cols, ssh.TerminalModes{ssh.ECHO: 1, ssh.TTY_OP_ISPEED: 38400, ssh.TTY_OP_OSPEED: 38400}); err != nil {
		return err
	}
	writer, err := shell.StdinPipe()
	if err != nil {
		return err
	}
	sink := &shellOutput{t: t, remote: r, token: token}
	t.mu.Lock()
	t.host = h
	t.mu.Unlock()
	// Keep separate decoders so a partial multibyte sequence can never
	// consume a byte from the other SSH stream.
	stdout, flushOut := decodeStream(sink, h.Encoding)
	stderr, flushErr := decodeStream(sink, h.Encoding)
	shell.Stdout = stdout
	shell.Stderr = stderr
	if start != "" {
		err = shell.Start(start)
	} else {
		err = shell.Shell()
	}
	if err != nil {
		return err
	}
	t.online(writer, func(x, y int) error { return shell.WindowChange(y, x) }, h, r, files)
	err = shell.Wait()
	flushOut()
	flushErr()
	var missing *ssh.ExitMissingError
	var netErr *net.OpError
	if errors.As(err, &missing) || errors.As(err, &netErr) || errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		// A channel may close with no exit status while its transport is
		// still healthy. Wait briefly for the connection's definitive signal.
		select {
		case <-r.done:
			return transportLoss(err)
		case <-t.ctx.Done():
			return t.ctx.Err()
		case <-time.After(400 * time.Millisecond):
		}
	}
	var exit *ssh.ExitError
	if start != "" && errors.As(err, &exit) && exit.ExitStatus() == 72 {
		return errors.New("原目录已失效，请在原标签切换目录后重试")
	}
	return err
}

type shellOutput struct {
	mu          sync.Mutex
	t           *endpoint
	remote      *sharedSSH
	token, tail string
}

func (o *shellOutput) Write(buf []byte) (int, error) {
	o.mu.Lock()
	defer o.mu.Unlock()
	if o.token != "" {
		o.readPID(buf)
	}
	n := len(buf)
	for len(buf) > 0 {
		step := min(24<<10, len(buf))
		o.t.record(buf[:step])
		if !o.t.emit("output", base64.StdEncoding.EncodeToString(buf[:step]), nil) {
			return 0, context.Canceled
		}
		buf = buf[step:]
	}
	return n, nil
}
