package core

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"io"
	"net/textproto"
	"path"
	"strings"
	"time"
)

const (
	sampleBytes   = 8 << 10
	maxSamples    = 32
	maxFilterRows = 50000
	maxFilterDirs = 512
	maxLineBytes  = 2 << 20
)

type FilterRow struct {
	Session string `json:"-"`
	Group   string `json:"group,omitempty"`
	Entry
	Relative string `json:"relative"`
	Source   string `json:"source"`
	From     int64  `json:"from,omitempty"`
	To       int64  `json:"to,omitempty"`
	Reason   string `json:"reason,omitempty"`
	Archive  bool   `json:"archive,omitempty"`
}
type FilterResults struct {
	Rows    []FilterRow `json:"rows"`
	Scanned int         `json:"scanned"`
	Sampled int         `json:"sampled"`
	Skipped int         `json:"skipped"`
	Limited bool        `json:"limited"`
}

func isArchive(name string) bool {
	switch strings.ToLower(path.Ext(name)) {
	case ".gz", ".bz2", ".xz", ".tar", ".zip", ".tgz", ".tbz", ".tbz2", ".txz", ".rar", ".7z", ".zst", ".zstd", ".lz4", ".z", ".bz", ".jar", ".lzma", ".br":
		return true
	}
	return false
}
func binaryText(b []byte) bool {
	return bytes.IndexByte(b, 0) >= 0 || bytes.HasPrefix(b, []byte{31, 139}) || bytes.HasPrefix(b, []byte("PK\x03\x04")) || bytes.HasPrefix(b, []byte("BZh")) || bytes.HasPrefix(b, []byte("\xfd7zXZ")) || bytes.HasPrefix(b, []byte("\x28\xb5\x2f\xfd"))
}

// A timestamp near the start of a record owns all following continuation
// lines. Arbitrary numbers deep inside a message should not split a stack.
func (f *timeFilter) record(line []byte) (timeSpan, bool) {
	if len(line) > 512 {
		line = line[:512]
	}
	stamp, _, ok := f.first(line)
	return stamp, ok
}
func (f *timeFilter) edges(head, tail []byte) (timeSpan, bool) {
	if binaryText(head) || bytes.IndexByte(tail, 0) >= 0 {
		return timeSpan{}, false
	}
	// Discard the cut line on each side of a gap.
	if tail != nil {
		h := bytes.LastIndexByte(head, '\n')
		t := bytes.IndexByte(tail, '\n')
		if h < 0 || t < 0 {
			return timeSpan{}, false
		}
		head = head[:h]
		tail = tail[t+1:]
	}
	var start, end timeSpan
	found, last := false, false
	for line := range bytes.SplitSeq(head, []byte{'\n'}) {
		if start, found = f.record(line); found {
			break
		}
	}
	if !found {
		return timeSpan{}, false
	}
	if tail == nil {
		tail = head
	}
	for {
		i := bytes.LastIndexByte(tail, '\n')
		if end, last = f.record(tail[i+1:]); last || i < 0 {
			break
		}
		tail = tail[:i]
	}
	return timeSpan{start.start, end.end}, last && end.end >= start.start
}

func (c fsClient) sample(ctx context.Context, name string, item *Entry) ([]byte, []byte, error) {
	n := item.Size
	if n <= 0 {
		return nil, nil, io.EOF
	}
	if c.s == nil {
		// Read the tail first with REST so servers without random access
		// never have to stream a whole file to reach it. Close consumes
		// the FTP completion response, including an expected 426 when
		// we deliberately stop a large RETR after the prefix.
		read := func(offset, length int64) ([]byte, error) {
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			r, err := c.f.RetrFrom(name, uint64(offset))
			if err != nil {
				return nil, err
			}
			data := make([]byte, length)
			_, err = io.ReadFull(r, data)
			end := r.Close()
			if err != nil {
				return nil, err
			}
			if end != nil {
				var reply *textproto.Error
				if offset+length >= n || !errors.As(end, &reply) || reply.Code != 426 {
					return nil, end
				}
			}
			return data, nil
		}
		if n <= 2*sampleBytes {
			data, err := read(0, n)
			return data, nil, err
		}
		tail, err := read(n-sampleBytes, sampleBytes)
		if err != nil {
			return nil, nil, err
		}
		head, err := read(0, sampleBytes)
		return head, tail, err
	}
	file, e := c.s.Open(name)
	if e != nil {
		return nil, nil, e
	}
	defer file.Close()
	// Directory reads and content reads may be seconds apart on a busy
	// server. Resolve the end on this handle, not on another pathname.
	info, e := file.Stat()
	if e != nil {
		return nil, nil, e
	}
	if !info.Mode().IsRegular() || info.Size() <= 0 {
		return nil, nil, io.ErrUnexpectedEOF
	}
	item.Size = info.Size()
	item.Modified = info.ModTime().UnixMilli()
	n = item.Size
	if n <= 2*sampleBytes {
		data := make([]byte, n)
		_, e = file.ReadAt(data, 0)
		return data, nil, e
	}
	head, tail := make([]byte, sampleBytes), make([]byte, sampleBytes)
	if ctx.Err() != nil {
		return nil, nil, ctx.Err()
	}
	// At most two independent reads, both joined before closing the handle.
	first := make(chan error, 1)
	go func() { _, err := file.ReadAt(head, 0); first <- err }()
	_, e = file.ReadAt(tail, n-sampleBytes)
	if err := <-first; err != nil {
		return nil, nil, err
	}
	return head, tail, e
}

type listFn func(string) ([]Entry, error)
type probeFn func(context.Context, string, *Entry) ([]byte, []byte, error)

func (f *timeFilter) scan(ctx context.Context, root string, initial []Entry, list listFn, probe probeFn) (FilterResults, error) {
	result := FilterResults{Rows: []FilterRow{}}
	queue := []string{""}
	for d := 0; d < len(queue); d++ {
		if result.Scanned >= f.maxRows {
			result.Limited = true
			break
		}
		if ctx.Err() != nil {
			return result, ctx.Err()
		}
		rel := queue[d]
		entries := initial
		if d > 0 || entries == nil {
			var e error
			entries, e = list(path.Join(root, rel))
			if e != nil {
				if ctx.Err() != nil {
					return result, ctx.Err()
				}
				if d == 0 {
					return result, e
				}
				result.Skipped++
				continue
			}
		}
		if d == 0 && f.name == nil && (f.spec.Mode == "" || f.spec.Mode == "none") {
			result.Rows = make([]FilterRow, 0, min(f.maxRows, len(entries)))
		}
		for _, item := range entries {
			if ctx.Err() != nil {
				return result, ctx.Err()
			}
			if result.Scanned >= f.maxRows {
				result.Limited = true
				return result, nil
			}
			result.Scanned++
			if item.Link || !validComponent(item.Name) || item.Size < 0 {
				continue
			}
			relative := item.Name
			if rel != "" {
				relative = rel + "/" + item.Name
			}
			if item.Dir {
				if f.spec.Recursive {
					if len(queue) >= maxFilterDirs || strings.Count(relative, "/") >= 32 || !validDir(path.Join(root, relative)) {
						result.Limited = true
					} else {
						queue = append(queue, relative)
					}
				}
				continue
			}
			if f.name != nil && !f.name.MatchString(item.Name) {
				continue
			}
			row := FilterRow{Entry: item, Relative: relative, Source: "name", Archive: isArchive(item.Name)}
			var span timeSpan
			var ok bool
			switch f.spec.Mode {
			case "", "none":
				row.Source = "file"
				result.Rows = append(result.Rows, row)
				continue
			case "modified":
				row.Source = "modified"
				span, ok = timeSpan{item.Modified, item.Modified}, item.Modified > 0
			case "name", "auto":
				span, ok = f.fileSpan(item.Name)
			}
			if !ok && (f.spec.Mode == "content" || f.spec.Mode == "auto" && f.spec.Probe) {
				switch {
				case row.Archive:
					row.Reason = "压缩文件未解包"
				case item.Size == 0:
					row.Reason = "空文件"
				case result.Sampled >= maxSamples:
					row.Reason = "超过抽样上限"
				default:
					result.Sampled++
					measured := item
					head, tail, e := probe(ctx, path.Join(root, relative), &measured)
					if ctx.Err() != nil {
						return result, ctx.Err()
					}
					if e != nil {
						row.Reason = "未能抽样，可尝试导出"
					} else {
						row.Entry = measured
						span, ok = f.edges(head, tail)
						row.Source = "content"
						if !ok {
							row.Reason = "首尾未识别或时间乱序"
						}
					}
				}
			}
			if !ok {
				row.Source = "unknown"
				if row.Reason == "" {
					row.Reason = "未识别时间"
				}
			} else if !f.window.intersects(span) {
				continue
			} else {
				row.From, row.To = span.start, span.end
			}
			result.Rows = append(result.Rows, row)
		}
	}
	return result, nil
}

// Each explicit search gets a fresh root listing. The browsing cache is
// intentionally not an input: new files and appended log records must show up.
func (b *Broker) FilterRemote(parent context.Context, id, dir string, spec FilterSpec, budget int) (FilterResults, error) {
	var r FilterResults
	f, err := compileTimeFilter(spec)
	if err != nil {
		return r, err
	}
	if budget <= 0 {
		return FilterResults{Limited: true}, nil
	}
	f.maxRows = min(f.maxRows, budget)
	root, err := cleanRemote(dir)
	if err != nil {
		return r, err
	}
	t, files, err := b.fileTab(id)
	if err != nil {
		return r, err
	}
	ctx, cancel := context.WithTimeout(parent, 2*time.Minute)
	defer cancel()
	stop := context.AfterFunc(t.ctx, cancel)
	defer stop()
	err = files.with(ctx, func(c fsClient) error {
		var e error
		list := func(dir string) ([]Entry, error) {
			return c.listEntries(dir, f.maxRows+1)
		}
		r, e = f.scan(ctx, root, nil, list, c.sample)
		return e
	})
	return r, err
}

var errBinaryInput = errors.New("含二进制内容，请下载原文件")

// Retain original bytes (including CRLF and invalid UTF-8 in messages).
// Never commit a partial output on cancellation, binary input or a long line.
func (f *timeFilter) extract(ctx context.Context, r io.Reader, w io.Writer) (int, error) {
	in := bufio.NewReaderSize(r, 64<<10)
	out := bufio.NewWriterSize(w, 64<<10)
	count := 0
	keep, first := false, true
	var pending []byte
	for {
		if ctx.Err() != nil {
			return 0, ctx.Err()
		}
		line, err := in.ReadSlice('\n')
		if err != nil && err != io.EOF && err != bufio.ErrBufferFull {
			return 0, err
		}
		if len(line)+len(pending) > maxLineBytes {
			return 0, errors.New("单行超过 2 MiB，建议下载原文件")
		}
		if err == bufio.ErrBufferFull {
			pending = append(pending, line...)
			continue
		}
		if len(pending) > 0 {
			line = append(pending, line...)
			pending = pending[:0]
		}
		if len(line) > 0 {
			if first && binaryText(line) || !first && bytes.IndexByte(line, 0) >= 0 {
				return 0, errBinaryInput
			}
			first = false
			if stamp, ok := f.record(line); ok {
				keep = f.window.intersects(stamp)
				if keep {
					count++
				}
			}
			if keep {
				if _, e := out.Write(line); e != nil {
					return 0, e
				}
			}
		}
		if err == io.EOF {
			break
		}
	}
	return count, out.Flush()
}

func (b *Broker) FilterLabel(id string) string {
	t, _, e := b.fileTab(id)
	if e != nil {
		return ""
	}
	t.mu.Lock()
	name := strings.ReplaceAll(t.host.Host, ":", "-")
	t.mu.Unlock()
	if !windowsComponent(name) || len(name) > 128 {
		return ""
	}
	return name
}

func (r FilterRow) OutputPath() string {
	if r.Group == "" {
		return r.Relative
	}
	return r.Group + "/" + r.Relative
}
