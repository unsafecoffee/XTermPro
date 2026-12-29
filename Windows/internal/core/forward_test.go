package core

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"golang.org/x/crypto/ssh"
	"io"
	"net"
	"strconv"
	"testing"
	"time"
)

// Only accepts the one synthetic destination and echoes bytes in-process.
// The fixture never opens outbound sockets.
func echoSSH(t *testing.T) *sharedSSH {
	t.Helper()
	_, k, e := ed25519.GenerateKey(rand.Reader)
	must(t, e)
	signer, e := ssh.NewSignerFromKey(k)
	must(t, e)
	server := &ssh.ServerConfig{NoClientAuth: true}
	server.AddHostKey(signer)
	ln, e := net.Listen("tcp4", "127.0.0.1:0")
	must(t, e)
	defer ln.Close()
	go func() {
		c, e := ln.Accept()
		if e != nil {
			return
		}
		defer c.Close()
		conn, chans, reqs, e := ssh.NewServerConn(c, server)
		if e != nil {
			return
		}
		defer conn.Close()
		go ssh.DiscardRequests(reqs)
		for req := range chans {
			var dest struct {
				Host   string
				Port   uint32
				Origin string
				From   uint32
			}
			if req.ChannelType() != "direct-tcpip" || ssh.Unmarshal(req.ExtraData(), &dest) != nil || dest.Host != "127.0.0.1" || dest.Port != 5331 {
				_ = req.Reject(ssh.Prohibited, "unexpected destination")
				continue
			}
			ch, rs, e := req.Accept()
			if e != nil {
				return
			}
			go ssh.DiscardRequests(rs)
			go func() { defer ch.Close(); _, _ = io.Copy(ch, ch) }()
		}
	}()
	cl, e := ssh.Dial("tcp", ln.Addr().String(), &ssh.ClientConfig{User: "test", HostKeyCallback: ssh.FixedHostKey(signer.PublicKey()), Timeout: 3 * time.Second})
	must(t, e)
	t.Cleanup(func() { _ = cl.Close() })
	return shared(cl)
}
func testPort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	must(t, err)
	defer ln.Close()
	return ln.Addr().(*net.TCPAddr).Port
}
func verifyEcho(t *testing.T, f Forward) net.Conn {
	t.Helper()
	c, e := net.DialTimeout("tcp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(f.Port)), 2*time.Second)
	must(t, e)
	t.Cleanup(func() { _ = c.Close() })
	_ = c.SetDeadline(time.Now().Add(3 * time.Second))
	buf := make([]byte, 10)
	if f.Kind == "dynamic" {
		_, e = c.Write([]byte{5, 1, 0})
		must(t, e)
		_, e = io.ReadFull(c, buf[:2])
		must(t, e)
		if buf[1] != 0 {
			t.Fatal("socks negotiation")
		}
		_, e = c.Write([]byte{5, 1, 0, 1, 127, 0, 0, 1, 0x14, 0xd3})
		must(t, e)
		_, e = io.ReadFull(c, buf)
		must(t, e)
		if buf[1] != 0 {
			t.Fatal("socks failure", buf)
		}
	}
	_, e = io.WriteString(c, "echo test!")
	must(t, e)
	_, e = io.ReadFull(c, buf)
	must(t, e)
	if string(buf) != "echo test!" {
		t.Fatal("non-matching echo")
	}
	return c
}
func TestLocalAndDynamic(t *testing.T) {
	s := tempStore(t)
	b := NewBroker(s)
	defer b.Shutdown()
	r := echoSSH(t)
	for _, id := range []string{"one", "two"} {
		ctx, stop := context.WithCancel(b.ctx)
		b.tabs[id] = &endpoint{ctx: ctx, cancel: stop, broker: b, id: id, remote: r, ready: true, host: Host{Protocol: "ssh", Host: "127.0.0.1", Port: 22, User: id}}
	}
	for i, kind := range []string{"local", "dynamic"} {
		f := Forward{Name: "test", Kind: kind, Port: testPort(t)}
		if i == 0 {
			f.Target = "127.0.0.1"
			f.To = 5331
		}
		f, e := b.SaveForward("one", f)
		must(t, e)
		if b.StartForward("two", f.ID) == nil {
			t.Fatal("wrong peer")
		}
		if b.Forwards()[i].Session != "" {
			t.Fatal("automatic listener")
		}
		must(t, b.StartForward("one", f.ID))
		if b.StartForward("one", f.ID) == nil || b.DeleteForward(f.ID) == nil {
			t.Fatal("duplicate or live removal")
		}
		c := verifyEcho(t, f)
		if i == 0 {
			must(t, b.StopForward(f.ID))
		} else {
			b.Close("one")
		}
		if _, e = c.Read(make([]byte, 4)); e == nil {
			t.Fatal("channel not closed")
		}
		must(t, b.StopForward(f.ID))
		if b.Forwards()[i].Session != "" {
			t.Fatal("stale active state")
		}
	}
	b2 := NewBroker(s)
	defer b2.Shutdown()
	if len(b2.Forwards()) != 2 || b2.Forwards()[0].Session != "" {
		t.Fatal("restart")
	}
}
func TestRemoteForward(t *testing.T) {
	l := lab{T: t, Broker: NewBroker(tempStore(t)), dir: serveFixture(t)}
	defer l.Shutdown()
	l.pw = l.read("password")
	l.login(Connect{ID: "one", Host: l.address("ssh")}, "trust", "password")
	listener, e := net.Listen("tcp4", "127.0.0.1:0")
	must(t, e)
	defer listener.Close()
	go func() {
		c, e := listener.Accept()
		if e == nil {
			defer c.Close()
			_, _ = io.Copy(c, c)
		}
	}()
	port, e := strconv.Atoi(l.read("forward"))
	must(t, e)
	f, e := l.SaveForward("one", Forward{Name: "reverse", Kind: "remote", Port: port, Target: "127.0.0.1", To: listener.Addr().(*net.TCPAddr).Port})
	must(t, e)
	must(t, l.StartForward("one", f.ID))
	c := verifyEcho(t, f)
	_ = c.Close()
	must(t, l.StopForward(f.ID))
	must(t, l.DeleteForward(f.ID))
	if len(l.Forwards()) != 0 {
		t.Fatal("not deleted")
	}
	must(t, l.Input("one", "pwd\r"))
	l.output("one", "tester@lab")
}
