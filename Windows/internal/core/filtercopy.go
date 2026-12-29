package core

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"path"
	"path/filepath"
	"strings"
)

// A selection uses one existing queue slot and a single SFTP channel, even
// when it spans thousands of directories. It never re-expands directories
// or overwrites a previously collected file.
type filterCopy struct {
	rows   []FilterRow
	filter *timeFilter
	root   os.FileInfo
}

func (s *filterCopy) title() string {
	if s.filter != nil {
		return fmt.Sprintf("按时间导出 · %d 项", len(s.rows))
	}
	return fmt.Sprintf("下载原文件 · %d 项", len(s.rows))
}

func validRelative(v string) bool {
	if len(v) > 4096 || strings.Count(v, "/") > 32 || !filepath.IsLocal(filepath.FromSlash(v)) {
		return false
	}
	for _, component := range strings.Split(v, "/") {
		if !windowsComponent(component) {
			return false
		}
	}
	return true
}
func (b *Broker) QueueFiltered(id, dir, destination string, rows []FilterRow, spec FilterSpec, extract bool) ([]string, error) {
	if len(rows) == 0 || len(rows) > maxFilterRows || !filepath.IsAbs(destination) {
		return nil, errors.New("请选择文件和本地目录")
	}
	dir, e := cleanRemote(dir)
	if e != nil {
		return nil, e
	}
	t, fs, e := b.fileTab(id)
	if e != nil {
		return nil, e
	}
	destination = filepath.Clean(destination)
	st, e := os.Lstat(destination)
	if e != nil || !st.IsDir() || st.Mode()&os.ModeSymlink != 0 {
		return nil, errors.New("本地目录已变化")
	}
	copy := &filterCopy{rows: rows, root: st}
	if extract {
		if spec.Mode == "" || spec.Mode == "none" {
			return nil, errors.New("请先按时间筛选")
		}
		copy.filter, e = compileTimeFilter(spec)
		if e != nil {
			return nil, e
		}
	}
	key := newID()
	plan := &copyPlan{CopyRequest: CopyRequest{Session: id, Direction: "down", Remote: dir, Local: destination, Conflict: "fail"}, key: "filter/" + key, peer: peerKey(t), count: len(rows), selection: copy}
	for _, r := range rows {
		if r.Dir || r.Link || !validRelative(r.Relative) || (r.Group != "" && !windowsComponent(r.Group)) || path.Base(r.Relative) != r.Name || r.Size < 0 || plan.total+r.Size < plan.total {
			return nil, fmt.Errorf("Windows 无法保存 %q，请检查相对路径和文件名", r.Relative)
		}
		plan.total += r.Size
	}
	j := makeJob(key, t, fs, plan)
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.ctx.Err() != nil || len(b.jobs)+len(b.retries) >= 256 {
		return nil, errors.New("传输队列已满")
	}
	b.enqueue(j)
	return []string{key}, nil
}

func ensureSubdir(root *os.Root, sub string) error {
	if sub == "." {
		return nil
	}
	sofar := ""
	for _, s := range strings.Split(sub, "/") {
		if !windowsComponent(s) {
			return stalePath
		}
		sofar = filepath.Join(sofar, s)
		info, e := root.Lstat(sofar)
		if os.IsNotExist(e) {
			if err := root.Mkdir(sofar, 0700); err != nil && !os.IsExist(err) {
				return err
			}
			info, e = root.Lstat(sofar)
		}
		if e != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
			return stalePath
		}
	}
	return nil
}

var stalePath = errors.New("目标目录已变化或包含链接")

func (j *job) runSelection(c fsClient) error {
	p := j.plan
	task := p.selection
	root, e := os.OpenRoot(p.Local)
	if e != nil {
		return e
	}
	defer root.Close()
	st, e := root.Stat(".")
	if e != nil || !os.SameFile(st, task.root) {
		return stalePath
	}
	j.Phase = "下载中"
	if task.filter != nil {
		j.Phase = "按时间导出"
	}
	j.tab.emit("progress", "", j.Transfer)
	// LIST is a directory operation. Keep the current parent only, so
	// selecting N siblings doesn't issue and parse N identical listings.
	var parent string
	var siblings map[string]Entry
	inspect := func(name string) (*Entry, error) {
		if c.f == nil {
			return c.info(name)
		}
		if dir := path.Dir(name); dir != parent {
			list, e := c.entries(dir)
			if e != nil {
				return nil, e
			}
			parent = dir
			siblings = make(map[string]Entry, len(list))
			for _, file := range list {
				siblings[file.Name] = file
			}
		}
		file, ok := siblings[path.Base(name)]
		if !ok {
			return nil, nil
		}
		return &file, nil
	}
	// Only failed and not-yet-attempted items survive a failed attempt.
	// A renamed successful output must never be created a second time.
	var missing []FilterRow
	next := 0
	defer func() {
		task.rows = append(missing, task.rows[next:]...)
		p.count, p.total = len(task.rows), 0
		for _, row := range task.rows {
			p.total += row.Size
		}
	}()
	for ; next < len(task.rows); next++ {
		item := task.rows[next]
		if j.ctx.Err() != nil {
			return j.ctx.Err()
		}
		if task.filter != nil && isArchive(item.Name) {
			j.Skipped++
			j.Total -= item.Size
			continue
		}
		name := path.Join(p.Remote, item.Relative)
		info, e := inspect(name)
		if e != nil {
			return e
		}
		if info == nil || info.Dir || info.Link || info.Size < 0 {
			missing = append(missing, item)
			continue
		}
		if j.Total-item.Size+info.Size < 0 {
			return fmt.Errorf("%s · 文件大小无效", item.Relative)
		}
		otherBytes := j.Total - item.Size
		j.Total = otherBytes + info.Size
		if task.filter != nil && info.Size == 0 {
			j.Skipped++
			continue
		}
		before := j.Done
		saved, e := j.saveSnapshot(c, root, name, item.OutputPath(), info.Size)
		if e != nil {
			return fmt.Errorf("%s · %w", item.Relative, e)
		}
		if saved {
			j.Files++
		} else {
			// A binary input can be identified before its last byte.
			j.Total = otherBytes + (j.Done - before)
			j.Skipped++
		}
	}
	if len(missing) > 0 {
		return fmt.Errorf("%s · 源文件已变化", missing[0].Relative)
	}
	if task.filter != nil && j.Files == 0 {
		return errors.New("没有可导出的匹配记录，已跳过压缩包、二进制和无匹配的文件")
	}
	return nil
}

// The read length is fixed at open. Appending to an active log cannot
// keep the transfer running forever. Short reads (e.g. rotation) fail.
func (c fsClient) snapshot(ctx context.Context, name string, offset, size int64, choose func(io.ReaderAt) (int64, int64, error), fn func(io.Reader) error) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if offset < 0 || size < offset {
		return io.ErrUnexpectedEOF
	}
	if size == offset {
		return fn(bytes.NewReader(nil))
	}
	var reader io.ReadCloser
	if c.s != nil {
		f, err := c.s.Open(name)
		if err != nil {
			return err
		}
		defer f.Close()
		if choose != nil {
			// Probes and the final stream must use the very same open handle
			// even if the path is rotated between two reads.
			start, end, e := choose(f)
			if e != nil {
				return e
			}
			if start < offset || end < start || end > size {
				return io.ErrUnexpectedEOF
			}
			offset, size = start, end
		}
		// Larger ReadAt calls let pkg/sftp pipeline up to eight 32 KiB
		// requests. Keep the section inside the buffer so read-ahead never
		// goes past the promised size, even if the file is still growing.
		var src io.Reader = io.NewSectionReader(f, offset, size-offset)
		if size-offset >= 256<<10 {
			src = bufio.NewReaderSize(src, 256<<10)
		}
		r := &io.LimitedReader{R: src, N: size - offset}
		if e := fn(r); e != nil {
			return e
		}
		if r.N != 0 {
			return io.ErrUnexpectedEOF
		}
		return nil
	}
	reader, e := c.f.RetrFrom(name, uint64(offset))
	if e != nil {
		return e
	}
	r := &io.LimitedReader{R: reader, N: size - offset}
	err := fn(r)
	closeErr := reader.Close()
	if err != nil {
		return err
	}
	if r.N != 0 {
		return io.ErrUnexpectedEOF
	}
	return closeErr
}
func (j *job) saveSnapshot(c fsClient, root *os.Root, remote, relative string, n int64) (bool, error) {
	task := j.plan.selection
	// Stage in the authorised root. No empty subtrees are created for
	// files without records in the selected time window.
	tmp := ".xtp-" + newID() + ".part"
	out, e := root.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_RDWR, 0600)
	if e != nil {
		return false, e
	}
	defer root.Remove(tmp)
	defer out.Close()
	sum := sha256.New()
	matched := 1
	var choose func(io.ReaderAt) (int64, int64, error)
	if task.filter != nil && task.filter.spec.Ordered && n >= orderedLogMin && c.s != nil {
		choose = func(file io.ReaderAt) (int64, int64, error) {
			lo, hi, read, err := task.filter.orderedRange(j.ctx, file, n)
			if err != nil {
				return 0, 0, err
			}
			planned := j.Total - n + (hi - lo)
			if planned > math.MaxInt64-int64(read) {
				return 0, 0, errors.New("文件大小无效")
			}
			j.Total = planned + int64(read)
			j.report(read)
			return lo, hi, nil
		}
	}
	e = c.snapshot(j.ctx, remote, 0, n, choose, func(r io.Reader) error {
		w := io.MultiWriter(out, sum)
		if task.filter != nil {
			var err error
			matched, err = task.filter.extract(j.ctx, watchedReader{j.ctx, r, j.report}, w)
			return err
		}
		_, err := stream(j.ctx, w, r, j.report)
		return err
	})
	if errors.Is(e, errBinaryInput) {
		return false, nil
	}
	if e != nil || matched == 0 {
		return false, e
	}
	if e = out.Sync(); e != nil {
		return false, e
	}
	if _, e = out.Seek(0, io.SeekStart); e != nil {
		return false, e
	}
	verify := sha256.New()
	if _, e = stream(j.ctx, verify, out, nil); e != nil {
		return false, e
	}
	if !bytes.Equal(sum.Sum(nil), verify.Sum(nil)) {
		return false, errDifferent
	}
	opened, e := out.Stat()
	if e != nil {
		return false, e
	}
	if e = out.Close(); e != nil {
		return false, e
	}
	if j.ctx.Err() != nil {
		return false, j.ctx.Err()
	}
	if e = ensureSubdir(root, path.Dir(relative)); e != nil {
		return false, e
	}
	name := path.Base(relative)
	if task.filter != nil {
		name += ".filtered.log"
	}
	for i := 1; i <= 1000; i++ {
		filename := name
		if i > 1 {
			filename = numbered(name, i)
		}
		dst := filepath.Join(filepath.FromSlash(path.Dir(relative)), filename)
		check, e := root.Lstat(tmp)
		if e != nil || !os.SameFile(check, opened) {
			return false, errChangedPart
		}
		// Atomic no-replace within the user-selected root. The Windows
		// installer uses MoveFile (also works on volumes without hard links).
		e = publishSelection(root, j.plan.Local, tmp, dst, task.root)
		if e == nil {
			return true, nil
		}
		if !os.IsExist(e) {
			return false, e
		}
	}
	return false, errors.New("同名文件过多")
}
