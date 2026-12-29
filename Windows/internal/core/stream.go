package core

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"time"
)

type watchedReader struct {
	ctx    context.Context
	r      io.Reader
	report func(int)
}

func (w watchedReader) Read(p []byte) (int, error) {
	if err := w.ctx.Err(); err != nil {
		return 0, err
	}
	n, err := w.r.Read(p)
	if n > 0 && w.report != nil {
		w.report(n)
	}
	return n, err
}
func stream(ctx context.Context, out io.Writer, in io.Reader, cb func(int)) (int64, error) {
	return io.CopyBuffer(struct{ io.Writer }{out}, watchedReader{ctx, in, cb}, make([]byte, 64<<10))
}
func (c fsClient) readAt(ctx context.Context, name string, offset int64, w io.Writer, cb func(int)) (int64, error) {
	var r io.ReadCloser
	if c.s != nil {
		f, e := c.s.Open(name)
		if e != nil {
			return 0, e
		}
		if offset > 0 {
			if _, e = f.Seek(offset, io.SeekStart); e != nil {
				f.Close()
				return 0, e
			}
		}
		r = f
	} else {
		f, e := c.f.RetrFrom(name, uint64(offset))
		if e != nil {
			return 0, e
		}
		r = f
	}
	n, e := stream(ctx, w, r, cb)
	if closer := r.Close(); e == nil {
		e = closer
	}
	return n, e
}
func (c fsClient) writeAt(ctx context.Context, name string, offset int64, r io.Reader, cb func(int)) error {
	if c.s == nil {
		return c.f.StorFrom(name, watchedReader{ctx, r, cb}, uint64(offset))
	}
	flags := os.O_WRONLY
	if offset == 0 {
		flags |= os.O_CREATE | os.O_EXCL
	}
	f, e := c.s.OpenFile(name, flags)
	if e != nil {
		return e
	}
	if offset > 0 {
		_, e = f.Seek(offset, io.SeekStart)
	}
	if e == nil {
		_, e = stream(ctx, f, r, cb)
	}
	if closer := f.Close(); e == nil {
		e = closer
	}
	return e
}
func (c fsClient) digest(ctx context.Context, name string, size int64) ([]byte, error) {
	h := sha256.New()
	n, e := c.readAt(ctx, name, 0, h, nil)
	if e != nil {
		return nil, e
	}
	if n != size {
		return nil, errors.New("远端文件大小已变化")
	}
	return h.Sum(nil), nil
}
func (c fsClient) removePart(name string) error {
	if c.s != nil {
		err := c.s.Remove(name)
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	st, e := c.info(name)
	if e != nil || st == nil {
		return e
	}
	if st.Dir || st.Link {
		return errors.New("远端临时文件已被替换")
	}
	return c.f.Delete(name)
}
func staged(dst string) string { return path.Join(path.Dir(dst), ".xtp-"+newID()+".part") }
func sameEntry(a, b *Entry) bool {
	if a == nil || b == nil {
		return a == b
	}
	return !a.Link && !a.Dir && !b.Link && !b.Dir && a.Modified == b.Modified && a.Size == b.Size
}
func (c fsClient) publish(ctx context.Context, tmp, dest string, old *Entry) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if old == nil {
		return c.rename(tmp, dest)
	}
	v, e := c.info(dest)
	if e != nil {
		return e
	}
	if !sameEntry(v, old) {
		return errors.New("目标文件已变化，已停止替换")
	}
	if c.s != nil {
		st, e := c.s.Lstat(dest)
		if e != nil {
			return e
		}
		if e = c.s.Chmod(tmp, st.Mode().Perm()); e != nil {
			return fmt.Errorf("无法保留文件权限，已停止替换 · %w", e)
		}
		if _, ok := c.s.HasExtension("posix-rename@openssh.com"); ok {
			return c.s.PosixRename(tmp, dest)
		}
	}
	// Leave the original recoverable on servers without POSIX rename.
	backup := staged(dest) + ".bak"
	if e = c.rename(dest, backup); e != nil {
		return e
	}
	if e = c.rename(tmp, dest); e != nil {
		if rollback := c.rename(backup, dest); rollback != nil {
			return fmt.Errorf("回滚失败，原件保留在 %s · %w", backup, e)
		}
		return e
	}
	if e = c.removePart(backup); e != nil {
		return fmt.Errorf("已写入，但未能移除原件 %s · %w", backup, e)
	}
	return nil
}

var errDifferent = errors.New("SHA-256 校验不一致，未替换目标文件")
var errChangedPart = errors.New("临时文件已变化，未删除")

func (j *job) phase(name string) {
	j.Phase = name
	// Keep short files in a large tree from flooding the UI with phase changes.
	// Large file read-back can take minutes; show that phase immediately.
	if j.plan.next < len(j.plan.nodes) && j.plan.nodes[j.plan.next].size >= 1<<20 {
		j.last = time.Time{}
	}
	j.report(0)
}
func (j *job) send(c fsClient, n copyNode, old *Entry) error {
	p := j.plan
	src, e := os.Open(n.local)
	if e != nil {
		return e
	}
	defer src.Close()
	var off int64
	if p.temp != "" {
		v, e := c.info(p.temp)
		if e != nil {
			return e
		}
		if v != nil {
			if v.Dir || v.Link {
				return errors.New("临时文件已变化，不能续传")
			}
			if v.Size > 0 && v.Size <= n.size {
				off = v.Size
			} else if e = c.removePart(p.temp); e != nil {
				return e
			}
		}
	}
	if p.temp == "" {
		p.temp = staged(n.remote)
	}
	if n.size >= 8<<20 && j.keepPartial() {
		_ = j.checkpoint()
	}
	for {
		j.Done = p.done + off
		j.Phase = "上传中"
		if _, e = src.Seek(0, io.SeekStart); e != nil {
			return e
		}
		h := sha256.New()
		if off > 0 {
			j.phase("读取断点")
			if k, e := stream(j.ctx, h, io.LimitReader(src, off), nil); e != nil || k != off {
				return errors.New("无法读取本地文件的断点")
			}
			j.Phase = "续传中"
		}
		if off == 0 || off < n.size {
			e = c.writeAt(j.ctx, p.temp, off, io.TeeReader(src, h), j.report)
		}
		if e == nil {
			j.phase("校验中")
			var sum []byte
			sum, e = c.digest(j.ctx, p.temp, n.size)
			if e == nil && !bytes.Equal(sum, h.Sum(nil)) {
				e = errDifferent
			}
		}
		if e == nil {
			if j.Done != p.done+n.size {
				return errors.New("上传期间源文件已变化")
			}
			if e = c.publish(j.ctx, p.temp, n.remote, old); e != nil {
				return e
			}
			j.Resumed += off
			return nil
		}
		// Some FTP servers refuse REST or silently truncate resumed uploads.
		// Retry once from byte zero only if the user has not paused/cancelled.
		if off == 0 || j.ctx.Err() != nil {
			return e
		}
		if e = c.removePart(p.temp); e != nil {
			return e
		}
		off = 0
	}
}
func (p *copyPlan) removeLocalPart() error {
	v, e := os.Lstat(p.temp)
	if os.IsNotExist(e) {
		return nil
	}
	if e != nil {
		return e
	}
	if p.tempInfo == nil || !v.Mode().IsRegular() || !os.SameFile(v, p.tempInfo) {
		return errChangedPart
	}
	return os.Remove(p.temp)
}
func (p *copyPlan) openPart(n copyNode) (*os.File, int64, error) {
	if p.temp != "" {
		st, e := os.Lstat(p.temp)
		if e == nil {
			if p.tempInfo == nil || !st.Mode().IsRegular() || !os.SameFile(st, p.tempInfo) {
				return nil, 0, errors.New("本地临时文件已变化")
			}
			f, e := os.OpenFile(p.temp, os.O_RDWR, 0600)
			if e != nil {
				return nil, 0, e
			}
			v, e := f.Stat()
			if e != nil || !os.SameFile(st, v) {
				f.Close()
				return nil, 0, errors.New("本地临时文件已变化")
			}
			return f, v.Size(), nil
		}
		if !os.IsNotExist(e) {
			return nil, 0, e
		}
	}
	f, e := os.CreateTemp(filepath.Dir(n.local), ".xtp-*.part")
	if e != nil {
		return nil, 0, e
	}
	p.temp = f.Name()
	p.tempID = fileIdentity(f)
	p.tempInfo, e = f.Stat()
	if e != nil {
		f.Close()
		return nil, 0, e
	}
	return f, 0, nil
}
func (j *job) receive(c fsClient, n copyNode, old *Entry) error {
	p := j.plan
	f, off, e := p.openPart(n)
	if e != nil {
		return e
	}
	defer f.Close()
	if n.size >= 8<<20 && j.keepPartial() {
		_ = j.checkpoint()
	}
	if off > n.size {
		off = 0
	}
	for {
		if e = f.Truncate(off); e != nil {
			return e
		}
		if _, e = f.Seek(off, io.SeekStart); e != nil {
			return e
		}
		j.Done = p.done + off
		j.Phase = "下载中"
		if off > 0 {
			j.Phase = "续传中"
		}
		h := sha256.New()
		if off == 0 || off < n.size {
			_, e = c.readAt(j.ctx, n.remote, off, io.MultiWriter(f, h), j.report)
		}
		if e == nil {
			j.phase("校验中")
			expected := h.Sum(nil)
			// On resumed downloads independently verify the entire remote version,
			// including the prefix that was already present locally.
			if off > 0 {
				expected, e = c.digest(j.ctx, n.remote, n.size)
			}
			if e == nil {
				if e = f.Sync(); e != nil {
					return e
				}
				if _, e = f.Seek(0, io.SeekStart); e != nil {
					return e
				}
				h.Reset()
				k, err := stream(j.ctx, h, f, nil)
				if err != nil {
					return err
				}
				if k != n.size || !bytes.Equal(h.Sum(nil), expected) {
					e = errDifferent
				}
			}
		}
		if e == nil {
			break
		}
		if off == 0 || j.ctx.Err() != nil {
			return e
		}
		off = 0
	}
	if e = f.Close(); e != nil {
		return e
	}
	if j.ctx.Err() != nil {
		return j.ctx.Err()
	}
	if old != nil {
		v, e := localInfo(n.local)
		if e != nil {
			return e
		}
		if !sameEntry(old, v) {
			return errors.New("本地目标已变化，已停止替换")
		}
		if e = os.Rename(p.temp, n.local); e != nil {
			return e
		}
	} else {
		if e = installDownload(p.temp, n.local); e != nil {
			return e
		}
		_ = p.removeLocalPart()
	}
	j.Resumed += off
	return nil
}
