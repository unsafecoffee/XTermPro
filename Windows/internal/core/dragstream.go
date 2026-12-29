package core

import (
	"context"
	"errors"
	"io"
	"math"
	"path"
	"sync"
	"time"
)

// DragReader is lazy: advertising a FILEDESCRIPTOR to the shell does not
// start a transfer. An io.Pipe provides backpressure and a seek closes the
// old channel before starting another one. No local staging or URL is needed.
type DragReader struct {
	mu           sync.Mutex
	t            *endpoint
	fs           *files
	path         string
	size, offset int64
	cancel       context.CancelFunc
	pipe         *io.PipeReader
	done         chan struct{}
	closed       bool
}

func (b *Broker) DragReader(dir string, row FilterRow) (*DragReader, error) {
	readers, e := b.DragReaders(context.Background(), dir, []FilterRow{row})
	if e != nil {
		return nil, e
	}
	return readers[0], nil
}

// Resolve sizes once per drag, before handing FileGroupDescriptorW to
// Explorer. Clones, seeks and FileContents all keep that same boundary.
// No file payload is opened here, including for a previously empty log.
func (b *Broker) DragReaders(parent context.Context, dir string, rows []FilterRow) ([]*DragReader, error) {
	if len(rows) < 1 || len(rows) > 4096 {
		return nil, errors.New("请拖动 1 至 4096 个文件")
	}
	root, e := cleanRemote(dir)
	if e != nil {
		return nil, e
	}
	ctx, cancel := context.WithTimeout(parent, 15*time.Second)
	defer cancel()
	readers := make([]*DragReader, len(rows))
	groups := make(map[string]map[string][]int)
	for i, row := range rows {
		if row.Dir || row.Link || row.Size < 0 || !validRelative(row.Relative) || row.Name != path.Base(row.Relative) || (row.Group != "" && !windowsComponent(row.Group)) {
			return nil, errors.New("请拖动可在 Windows 保存的普通文件")
		}
		dirs := groups[row.Session]
		if dirs == nil {
			dirs = make(map[string][]int)
			groups[row.Session] = dirs
		}
		p := path.Dir(path.Join(root, row.Relative))
		dirs[p] = append(dirs[p], i)
	}
	for id, dirs := range groups {
		t, f, err := b.fileTab(id)
		if err != nil {
			return nil, err
		}
		stop := context.AfterFunc(t.ctx, cancel)
		err = f.with(ctx, func(c fsClient) error {
			for parent, indices := range dirs {
				// One directory request for FTP or large sibling groups.
				// A small SFTP selection only needs a few LSTAT calls.
				var siblings map[string]Entry
				if c.s == nil || len(indices) >= 16 {
					list, err := c.listEntries(parent, math.MaxInt)
					if err != nil {
						return err
					}
					siblings = make(map[string]Entry, len(indices))
					for _, i := range indices {
						siblings[rows[i].Name] = Entry{Size: -1}
					}
					for _, entry := range list {
						if _, wanted := siblings[entry.Name]; wanted {
							siblings[entry.Name] = entry
						}
					}
				}
				for _, i := range indices {
					if ctx.Err() != nil {
						return ctx.Err()
					}
					row := rows[i]
					p := path.Join(parent, row.Name)
					entry := siblings[row.Name]
					if siblings == nil {
						info, err := c.info(p)
						if err != nil {
							return err
						}
						if info == nil {
							return errDragChanged
						}
						entry = *info
					}
					if entry.Link || entry.Dir || entry.Size < row.Size {
						return errDragChanged
					}
					readers[i] = &DragReader{t: t, fs: f, path: p, size: entry.Size}
				}
			}
			return nil
		})
		stop()
		if err != nil {
			return nil, err
		}
	}
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	return readers, nil
}

var errDragChanged = errors.New("源文件已变化，请刷新后再拖动")

func (r *DragReader) Clone() *DragReader {
	r.mu.Lock()
	defer r.mu.Unlock()
	return &DragReader{t: r.t, fs: r.fs, path: r.path, size: r.size, offset: r.offset, closed: r.closed}
}
func (r *DragReader) Size() int64 { return r.size }

func (r *DragReader) start() {
	ctx, cancel := context.WithCancel(r.t.ctx)
	pr, pw := io.Pipe()
	done := make(chan struct{})
	r.pipe, r.cancel, r.done = pr, cancel, done
	go func(off int64) {
		defer close(done)
		defer cancel()
		stop := context.AfterFunc(ctx, func() { _ = pr.CloseWithError(ctx.Err()) })
		defer stop()
		var err error
		select {
		case r.t.broker.slots <- struct{}{}:
			err = r.fs.with(ctx, func(c fsClient) error {
				entry, e := c.info(r.path)
				if e != nil {
					return e
				}
				if entry == nil || entry.Dir || entry.Link || entry.Size < r.size {
					return errDragChanged
				}
				return c.snapshot(ctx, r.path, off, r.size, nil, func(src io.Reader) error {
					_, e := stream(ctx, pw, src, nil)
					return e
				})
			})
			<-r.t.broker.slots
		case <-ctx.Done():
			err = ctx.Err()
		}
		_ = pw.CloseWithError(err)
	}(r.offset)
}
func (r *DragReader) stop() {
	if r.pipe != nil {
		r.cancel()
		_ = r.pipe.Close()
		<-r.done
		r.pipe = nil
	}
}
func (r *DragReader) Close() error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.closed = true
	r.stop()
	return nil
}
func (r *DragReader) Seek(off int64, whence int) (int64, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return 0, io.ErrClosedPipe
	}
	switch whence {
	case io.SeekCurrent:
		off += r.offset
	case io.SeekEnd:
		off += r.size
	case io.SeekStart:
	default:
		return r.offset, errors.New("无效的拖放偏移量")
	}
	if off < 0 || off > r.size {
		return r.offset, io.ErrUnexpectedEOF
	}
	if off != r.offset {
		r.stop()
		r.offset = off
	}
	return r.offset, nil
}
func (r *DragReader) Read(p []byte) (int, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return 0, io.ErrClosedPipe
	}
	if len(p) == 0 {
		return 0, nil
	}
	if r.offset == r.size {
		return 0, io.EOF
	}
	if r.pipe == nil {
		r.start()
	}
	n, e := r.pipe.Read(p)
	r.offset += int64(n)
	if r.offset == r.size && e == nil {
		// Observe the final protocol acknowledgement even if the consumer
		// does not make a trailing Read call.
		var check [1]byte
		if _, err := r.pipe.Read(check[:]); err != io.EOF {
			e = err
		}
	}
	return n, e
}
