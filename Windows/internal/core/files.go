package core

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net"
	"os"
	"path"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/jlaffaye/ftp"
	"github.com/pkg/sftp"
)

type Entry struct {
	Mode     string `json:"mode,omitempty"`
	Name     string `json:"name"`
	Dir      bool   `json:"dir"`
	Link     bool   `json:"link"`
	Size     int64  `json:"size"`
	Modified int64  `json:"modified"`
}
type Directory struct {
	Path    string  `json:"path"`
	Entries []Entry `json:"entries"`
}

type files struct {
	ssh       *sharedSSH
	ftp       *ftp.ServerConn
	gate      chan struct{}
	transport *ftpTransport
}
type fsClient struct {
	s *sftp.Client
	f *ftp.ServerConn
}

type ftpTransport struct {
	mu      sync.Mutex
	control net.Conn
	data    net.Conn
	ctx     context.Context
	tls     *tls.Config
}

// The FTP client leaves a short deadline on the control socket after STOR
// and RETR. Refresh it for the next command even inside a long directory job.
type ftpControl struct{ net.Conn }

func (c ftpControl) Write(p []byte) (int, error) {
	_ = c.SetDeadline(time.Now().Add(30 * time.Second))
	return c.Conn.Write(p)
}

type ftpData struct{ net.Conn }

func (c ftpData) Read(p []byte) (int, error) {
	_ = c.SetReadDeadline(time.Now().Add(60 * time.Second))
	return c.Conn.Read(p)
}
func (c ftpData) Write(p []byte) (int, error) {
	_ = c.SetWriteDeadline(time.Now().Add(60 * time.Second))
	return c.Conn.Write(p)
}
func (c ftpData) Handshake() error {
	if h, ok := c.Conn.(interface{ Handshake() error }); ok {
		return h.Handshake()
	}
	return nil
}

// A write-only TLS data channel may still have post-handshake records
// queued from the server. Send close_notify and drain the peer's shutdown
// before closing the socket. Closing with unread data can reset TCP before
// the FTP server has sent the final transfer status on its control channel.
type ftpTLSData struct{ *tls.Conn }

func (c *ftpTLSData) Close() error {
	if c.ConnectionState().HandshakeComplete {
		if err := c.CloseWrite(); err == nil {
			if tcp, ok := c.NetConn().(*net.TCPConn); ok {
				_ = tcp.CloseWrite()
			}
			_ = c.SetReadDeadline(time.Now().Add(1500 * time.Millisecond))
			var b [1]byte
			_, _ = c.Read(b[:])
		}
	}
	return c.Conn.Close()
}
func (f *ftpTransport) dial(network, address string) (net.Conn, error) {
	d := net.Dialer{Timeout: 12 * time.Second, KeepAlive: 30 * time.Second}
	c, err := d.DialContext(f.ctx, network, address)
	if err != nil {
		return nil, err
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.ctx.Err() != nil {
		c.Close()
		return nil, f.ctx.Err()
	}
	if f.control == nil {
		f.control = c
		_ = c.SetDeadline(time.Now().Add(20 * time.Second))
		return ftpControl{c}, nil
	}
	f.data = c
	_ = c.SetDeadline(time.Now().Add(time.Minute))
	// jlaffaye/ftp delegates data-channel TLS to a custom dialer. The control
	// channel is separately upgraded by DialWithExplicitTLS after AUTH TLS.
	if f.tls != nil {
		return ftpData{&ftpTLSData{tls.Client(c, f.tls)}}, nil
	}
	return ftpData{c}, nil
}
func (f *ftpTransport) abort() {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.data != nil {
		_ = f.data.Close()
	}
	if f.control != nil {
		_ = f.control.Close()
	}
}

func (t *endpoint) ftpLogin(h Host) error {
	if h.Protocol == "ftp" {
		if _, err := t.ask(Prompt{Type: "plaintext", Title: "连接明文 FTP？", Hint: h.Address() + "\nFTP 会以明文传输账号、密码和文件。请优先使用 SFTP 或显式 FTPS。"}); err != nil {
			return err
		}
	}
	p, remember, err := t.getPassword(h)
	if err != nil {
		return err
	}
	if strings.ContainsAny(p, "\x00\r\n") {
		return errors.New("FTP 密码不能含有换行符")
	}
	tr := &ftpTransport{ctx: t.ctx}
	stop := context.AfterFunc(t.ctx, tr.abort)
	defer stop()
	defer tr.abort()
	// Some MLSD servers silently report a symlink as the target file or
	// directory. Prefer LIST so recursive operations can see the link itself.
	opts := []ftp.DialOption{ftp.DialWithDisabledMLSD(true), ftp.DialWithDialFunc(tr.dial), ftp.DialWithShutTimeout(5 * time.Second), ftp.DialWithTrustPasvIP(false)}
	if h.Protocol == "ftps" {
		tr.tls = &tls.Config{ServerName: h.Host, RootCAs: t.broker.tlsRoots, MinVersion: tls.VersionTLS12, ClientSessionCache: tls.NewLRUClientSessionCache(8)}
		opts = append(opts, ftp.DialWithExplicitTLS(tr.tls))
	}
	server, err := ftp.Dial(h.Address(), opts...)
	if err != nil {
		return err
	}
	if err := server.Login(h.User, p); err != nil {
		return fmt.Errorf("FTP 登录失败 · %w", err)
	}
	_ = tr.control.SetDeadline(time.Time{})
	h = t.saveLogin(h, p, remember)
	p = ""
	t.online(nil, nil, h, nil, &files{ftp: server, gate: make(chan struct{}, 1), transport: tr})
	<-t.ctx.Done()
	return t.ctx.Err()
}

// Give the copy loop time to close its handle and remove its own temporary
// file on cancellation. Only interrupt the channel if remote I/O is stuck.
// The callback must be quiescent before the FTP gate admits the next job.
func interruptOnCancel(ctx context.Context, interrupt func()) func() {
	finished := make(chan struct{})
	done := make(chan struct{})
	stop := context.AfterFunc(ctx, func() {
		defer close(done)
		select {
		case <-finished:
		case <-time.After(750 * time.Millisecond):
			interrupt()
		}
	})
	return func() {
		close(finished)
		if !stop() {
			<-done
		}
	}
}

func (f *files) with(ctx context.Context, op func(fsClient) error) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if f.ssh != nil {
		// Each operation owns its own SFTP channel. Cancelling a transfer cannot
		// close a shell or affect another tab sharing the SSH connection.
		sess, err := f.ssh.NewSession()
		if err != nil {
			return err
		}
		// Hold the authenticated connection until the file operation has
		// cleaned up, even if the owner tab was the last open shell.
		if !f.ssh.acquire() {
			_ = sess.Close()
			return context.Canceled
		}
		defer f.ssh.release("")
		defer sess.Close()
		stop := interruptOnCancel(ctx, func() { _ = sess.Close() })
		defer stop()
		in, err := sess.StdinPipe()
		if err != nil {
			return err
		}
		out, err := sess.StdoutPipe()
		if err != nil {
			return err
		}
		if err := sess.RequestSubsystem("sftp"); err != nil {
			return fmt.Errorf("SFTP 子系统不可用 · %w", err)
		}
		// RequestSubsystem owns the channel directly. SSH Session.Wait is
		// only valid after Shell or Start.
		s, err := sftp.NewClientPipe(out, in)
		if err != nil {
			return err
		}
		defer s.Close()
		return op(fsClient{s: s})
	}
	select {
	case f.gate <- struct{}{}:
		defer func() { <-f.gate }()
	case <-ctx.Done():
		return ctx.Err()
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	// The FTP library sets a deadline during each transfer's final
	// response. A later transfer must not inherit that old deadline.
	d, ok := ctx.Deadline()
	if !ok {
		d = time.Now().Add(30 * time.Second)
	}
	_ = f.transport.control.SetDeadline(d)
	defer f.transport.control.SetDeadline(time.Time{})
	stop := interruptOnCancel(ctx, func() {
		f.transport.mu.Lock()
		if f.transport.data != nil {
			_ = f.transport.data.Close()
		}
		_ = f.transport.control.SetDeadline(time.Now())
		f.transport.mu.Unlock()
	})
	defer stop()
	return op(fsClient{f: f.ftp})
}
func (f *files) probe(ctx context.Context) error {
	timeout, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	return f.with(timeout, func(c fsClient) error { _, e := c.cwd(); return e })
}
func (c fsClient) cwd() (string, error) {
	if c.s != nil {
		return c.s.Getwd()
	}
	return c.f.CurrentDir()
}
func (c fsClient) entries(dir string) ([]Entry, error) {
	return c.listEntries(dir, 0)
}

// Filter scans sort only when requested in the result table. Bound the
// projection even when the remote library returns a very large directory.
func (c fsClient) listEntries(dir string, limit int) ([]Entry, error) {
	result := []Entry{}
	if c.s != nil {
		list, err := c.s.ReadDir(dir)
		if err != nil {
			return nil, err
		}
		for _, f := range list {
			if limit > 0 && len(result) >= limit {
				break
			}
			if !validComponent(f.Name()) {
				continue
			}
			item := Entry{Name: f.Name(), Dir: f.IsDir(), Link: !f.IsDir() && !f.Mode().IsRegular(), Size: f.Size(), Modified: f.ModTime().UnixMilli()}
			if limit == 0 {
				item.Mode = fmt.Sprintf("%03o", f.Mode().Perm())
			}
			result = append(result, item)
		}
	} else {
		list, err := c.f.List(dir)
		if err != nil {
			return nil, err
		}
		for _, f := range list {
			if limit > 0 && len(result) >= limit {
				break
			}
			if !validComponent(f.Name) {
				continue
			}
			result = append(result, Entry{Name: f.Name, Dir: f.Type == ftp.EntryTypeFolder, Link: f.Type == ftp.EntryTypeLink, Size: int64(f.Size), Modified: f.Time.UnixMilli()})
		}
	}
	if limit > 0 {
		return result, nil
	}
	sort.Slice(result, func(i, j int) bool {
		a, b := result[i], result[j]
		if a.Dir != b.Dir {
			return a.Dir
		}
		return a.Name < b.Name
	})
	return result, nil
}
func validComponent(s string) bool {
	return s != "" && s != "." && s != ".." && validText(s) && !strings.ContainsAny(s, "/\\")
}
func cleanRemote(s string) (string, error) {
	if strings.HasPrefix(s, "/") {
		s = path.Clean(s)
	}
	if !validDir(s) {
		return "", errors.New("请输入有效的绝对路径")
	}
	return s, nil
}
func (c fsClient) size(filename string) (int64, bool, error) {
	if c.s != nil {
		st, e := c.s.Lstat(filename)
		if os.IsNotExist(e) {
			return 0, false, nil
		}
		if e != nil {
			return 0, false, e
		}
		return st.Size(), true, nil
	}
	// Some servers report the same FTP status for missing files and denied
	// access. A failed directory listing must never authorize an overwrite.
	rows, err := c.entries(path.Dir(filename))
	if err != nil {
		return 0, false, err
	}
	for _, e := range rows {
		if e.Name == path.Base(filename) {
			return e.Size, true, nil
		}
	}
	return 0, false, nil
}
func (c fsClient) mkdir(dir string) error {
	if c.s != nil {
		return c.s.Mkdir(dir)
	}
	return c.f.MakeDir(dir)
}
func (c fsClient) rename(a, b string) error {
	if _, found, err := c.size(b); err != nil {
		return err
	} else if found {
		return errors.New("远端已有同名文件，请先改名")
	}
	if c.s != nil {
		return c.s.Rename(a, b)
	}
	return c.f.Rename(a, b)
}
func (b *Broker) fileTab(id string) (*endpoint, *files, error) {
	t, err := b.lookup(id)
	if err != nil {
		return nil, nil, err
	}
	t.mu.Lock()
	f := t.files
	t.mu.Unlock()
	if f == nil {
		return nil, nil, errors.New("请先连接 SSH、SFTP 或 FTP 会话")
	}
	return t, f, nil
}

// WorkingDirectory is queried only on a user's file action. A shell without
// a live directory can still supply a validated OSC 7 hint.
func (b *Broker) WorkingDirectory(id, hint string) (string, error) {
	t, f, err := b.fileTab(id)
	if err != nil {
		return "", err
	}
	t.mu.Lock()
	shell := t.host.Protocol == "ssh"
	t.mu.Unlock()
	if !shell || f.ssh == nil {
		return "", nil
	}
	return f.ssh.directory(t.ctx, t.id, hint), nil
}

// UploadTarget displays the authenticated peer rather than renderer-supplied
// account labels in the native drop confirmation.
func (b *Broker) UploadTarget(id, dir string) (string, error) {
	t, _, err := b.fileTab(id)
	if err != nil {
		return "", err
	}
	dir, err = cleanRemote(dir)
	if err != nil {
		return "", err
	}
	t.mu.Lock()
	h := t.host
	t.mu.Unlock()
	return h.User + "@" + h.Address() + "  " + dir, nil
}

func (b *Broker) List(id, dir string) (Directory, error) {
	var result Directory
	t, f, err := b.fileTab(id)
	if err != nil {
		return result, err
	}
	ctx, cancel := context.WithTimeout(t.ctx, 20*time.Second)
	defer cancel()
	err = f.with(ctx, func(c fsClient) error {
		var e error
		if dir == "" {
			dir, e = c.cwd()
			if e != nil {
				return e
			}
		}
		result.Path, e = cleanRemote(dir)
		if e != nil {
			return e
		}
		result.Entries, e = c.entries(result.Path)
		return e
	})
	return result, err
}
func (b *Broker) ChangeFile(id, op, dir, name, target string) error {
	t, f, err := b.fileTab(id)
	if err != nil {
		return err
	}
	dir, err = cleanRemote(dir)
	if err != nil {
		return err
	}
	if !validComponent(name) {
		return errors.New("名称无效")
	}
	ctx, cancel := context.WithTimeout(t.ctx, 20*time.Second)
	defer cancel()
	return f.with(ctx, func(c fsClient) error {
		switch op {
		case "chmod":
			if c.s == nil {
				return errors.New("权限修改需要 SFTP")
			}
			n, e := strconv.ParseUint(target, 8, 9)
			if e != nil || len(target) != 3 {
				return errors.New("请输入 3 位八进制权限，例如 640")
			}
			file := path.Join(dir, name)
			st, e := c.s.Lstat(file)
			if e != nil {
				return e
			}
			if !st.IsDir() && !st.Mode().IsRegular() {
				return errors.New("不能修改链接或特殊文件")
			}
			return c.s.Chmod(file, os.FileMode(n))
		case "mkdir":
			return c.mkdir(path.Join(dir, name))
		case "rename":
			if !validComponent(target) {
				return errors.New("新名称无效")
			}
			return c.rename(path.Join(dir, name), path.Join(dir, target))
		}
		return errors.New("不支持的文件操作")
	})
}

// Directory favorites are bound to protocol, account and endpoint. Recent
// paths are transient and live in the UI only.
func (b *Broker) Bookmarks(id, dir, kind string) ([]string, error) {
	t, _, e := b.fileTab(id)
	if e != nil {
		return nil, e
	}
	key := peerKey(t)
	s := b.Store
	if kind != "" {
		dir, e = cleanRemote(dir)
		if e != nil {
			return nil, e
		}
		e = s.change(func(d *state) error {
			if d.Bookmarks == nil {
				d.Bookmarks = map[string][]string{}
			}
			names := slices.Clone(d.Bookmarks[key])
			switch kind {
			case "add":
				if !slices.Contains(names, dir) {
					if len(names) >= 60 {
						return errors.New("每个账号在同一服务器上最多收藏 60 个目录")
					}
					names = append(names, dir)
				}
			case "remove":
				names = slices.DeleteFunc(names, func(p string) bool { return p == dir })
			default:
				return errors.New("目录操作无效")
			}
			if len(names) == 0 {
				delete(d.Bookmarks, key)
			} else {
				d.Bookmarks[key] = names
			}
			return nil
		})
		if e != nil {
			return nil, e
		}
	}
	s.mu.RLock()
	defer s.mu.RUnlock()
	return append([]string{}, s.data.Bookmarks[key]...), nil
}
