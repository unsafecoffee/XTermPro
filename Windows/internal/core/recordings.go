package core

import (
	"bytes"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const logMagic = "XTPLOG\x01"
const maxBlock = 512 << 10
const maxClip = 2 << 20

type Clip struct {
	ID      string `json:"id"`
	Server  string `json:"server"`
	Started int64  `json:"started"`
	Size    int64  `json:"size"`
	Hit     int64  `json:"hit,omitempty"`
}
type Moment struct {
	MS   int64  `json:"ms"`
	Cols int    `json:"cols"`
	Rows int    `json:"rows"`
	Data []byte `json:"data"`
}
type block struct {
	Clip    Clip     `json:"clip"`
	Moments []Moment `json:"moments"`
}
type LogResult struct {
	Clips   []Clip `json:"clips"`
	Enabled bool   `json:"enabled"`
	Total   int    `json:"total"`
	Size    int64  `json:"size"`
	Warning string `json:"warning"`
}
type logEvent struct {
	id, server string
	ms         int64
	cols, rows int
	data       []byte
	finish     bool
	barrier    func() error
	reply      chan error
}
type pendingLog struct {
	block
	size    int
	written int64
	last    int64
}
type Recordings struct {
	store   *Store
	folder  string
	enabled atomic.Bool
	control sync.Mutex
	events  chan logEvent
	done    chan struct{}
	once    sync.Once
	problem atomic.Value
	query   sync.Mutex
	// The following fields are only mutated on the writer goroutine.
	accepting bool
	open      map[string]*pendingLog
	days      int
	quota     int64
	unpruned  int64
	lastPrune time.Time
}

func newRecordings(s *Store) *Recordings {
	if s == nil {
		return nil
	}
	r := &Recordings{store: s, folder: filepath.Join(filepath.Dir(s.file), "Recordings"), events: make(chan logEvent, 64), done: make(chan struct{}), open: make(map[string]*pendingLog)}
	go r.loop()
	r.Configure()
	return r
}
func (r *Recordings) Configure() {
	r.control.Lock()
	defer r.control.Unlock()
	opts := r.store.Options()
	// Stop admission immediately on opt-out, but drain the output already
	// queued ahead of this barrier. Unrelated settings must not interrupt it.
	if !opts.LogOutput {
		r.enabled.Store(false)
	}
	err := r.syncWrite(func() error {
		r.accepting = opts.LogOutput
		r.days = opts.LogDays
		if r.days == 0 {
			r.days = 30
		}
		r.quota = int64(opts.LogMB) << 20
		if r.quota == 0 {
			r.quota = 256 << 20
		}
		if !opts.LogOutput {
			clear(r.open)
		}
		return nil
	})
	if err == nil {
		r.problem.Store("")
		r.enabled.Store(opts.LogOutput)
	} else {
		r.enabled.Store(false)
		r.problem.Store(err.Error())
	}
}
func (r *Recordings) syncWrite(fn func() error) error {
	reply := make(chan error, 1)
	select {
	case <-r.done:
		return errors.New("日志已关闭")
	case r.events <- logEvent{barrier: fn, reply: reply}:
	}
	select {
	case <-r.done:
		return errors.New("日志已关闭")
	case e := <-reply:
		return e
	}
}
func (r *Recordings) close() {
	if r == nil {
		return
	}
	r.once.Do(func() {
		r.control.Lock()
		defer r.control.Unlock()
		r.enabled.Store(false)
		_ = r.syncWrite(func() error {
			r.accepting = false
			clear(r.open)
			return nil
		})
		close(r.done)
	})
}
func (t *endpoint) record(data []byte) {
	r := t.broker.Logs
	if r == nil || !r.enabled.Load() {
		return
	}
	t.mu.Lock()
	h, x, y := t.host, t.cols, t.rows
	t.mu.Unlock()
	name := "本地 · " + h.Name
	if h.Protocol != "local" {
		name = h.Name + " · " + h.User + "@" + h.Address()
	}
	// Input, prompts and the credential store never enter this channel.
	item := logEvent{id: t.id, server: name, ms: time.Now().UnixMilli(), cols: x, rows: y, data: bytes.Clone(data)}
	select {
	case r.events <- item:
	case <-t.ctx.Done():
	case <-r.done:
	}
}
func (r *Recordings) finish(id string) {
	if r == nil || !r.enabled.Load() {
		return
	}
	select {
	case r.events <- logEvent{id: id, finish: true}:
	case <-r.done:
	}
}
func (r *Recordings) loop() {
	// No periodic disk access while idle. A short timer groups interactive
	// output into encrypted blocks instead of sealing every key echo.
	var flush <-chan time.Time
	report := func(e error) {
		if e != nil {
			r.problem.Store("日志写入已停止 · " + e.Error())
			r.accepting = false
			r.enabled.Store(false)
			clear(r.open)
		}
	}
	for {
		select {
		case <-r.done:
			return
		case <-flush:
			flush = nil
			report(r.flushAll(false))
		case ev := <-r.events:
			switch {
			case ev.barrier != nil:
				e := r.flushAll(false)
				report(e)
				if e == nil {
					e = ev.barrier()
				}
				if e == nil {
					e = r.prune()
					report(e)
				}
				ev.reply <- e
			case ev.finish:
				if part := r.open[ev.id]; part != nil {
					report(r.flush(part))
					delete(r.open, ev.id)
					if r.unpruned > 0 {
						report(r.prune())
					}
				}
			case r.accepting:
				report(r.add(ev))
				if flush == nil {
					flush = time.After(4 * time.Second)
				}
			}
		}
	}
}
func (r *Recordings) add(e logEvent) error {
	p := r.open[e.id]
	if p != nil && (p.written+int64(p.size*2) >= min(int64(maxClip), r.quota/2) || time.UnixMilli(p.Clip.Started).YearDay() != time.UnixMilli(e.ms).YearDay()) {
		if err := r.flush(p); err != nil {
			return err
		}
		p = nil
	}
	if p == nil {
		p = &pendingLog{block: block{Clip: Clip{ID: newID(), Server: e.server, Started: e.ms}}}
		r.open[e.id] = p
	}
	x, y := safeSize(e.cols, e.rows)
	ms := max(p.last, e.ms-p.Clip.Started)
	p.last = ms
	last := len(p.Moments) - 1
	if last >= 0 && p.Moments[last].Cols == x && p.Moments[last].Rows == y && ms-p.Moments[last].MS <= 40 {
		p.Moments[last].Data = append(p.Moments[last].Data, e.data...)
	} else {
		p.Moments = append(p.Moments, Moment{ms, x, y, e.data})
	}
	p.size += len(e.data) + 32
	if p.size >= 96<<10 || len(p.Moments) >= 512 {
		return r.flush(p)
	}
	return nil
}
func (r *Recordings) flushAll(force bool) error {
	for _, p := range r.open {
		if e := r.flush(p); e != nil {
			return e
		}
	}
	if force || r.unpruned > 0 && time.Since(r.lastPrune) > time.Minute {
		return r.prune()
	}
	return nil
}
func (r *Recordings) flush(p *pendingLog) error {
	if p.size == 0 {
		return nil
	}
	if e := os.MkdirAll(r.folder, 0700); e != nil {
		return e
	}
	plain, e := json.Marshal(p.block)
	if e != nil {
		return e
	}
	sealed, e := r.store.p.Seal(plain)
	clear(plain)
	if e != nil {
		return e
	}
	if len(sealed) > maxBlock {
		return errors.New("加密日志块过大")
	}
	name := filepath.Join(r.folder, p.Clip.ID+".xlog")
	flags := os.O_WRONLY | os.O_APPEND
	if p.written == 0 {
		flags |= os.O_CREATE | os.O_EXCL
	}
	f, e := os.OpenFile(name, flags, 0600)
	if e != nil {
		return e
	}
	var prefix []byte
	if p.written == 0 {
		prefix = []byte(logMagic)
	}
	record := append(binary.LittleEndian.AppendUint32(prefix, uint32(len(sealed))), sealed...)
	_, e = f.Write(record)
	if err := f.Close(); e == nil {
		e = err
	}
	if e != nil {
		return e
	}
	p.written += int64(len(record))
	r.unpruned += int64(len(record))
	p.Moments = nil
	p.size = 0
	if r.unpruned >= min(r.quota/4, 2<<20) {
		return r.prune()
	}
	return nil
}
func validRecordID(id string) bool {
	if len(id) != 32 {
		return false
	}
	_, e := hex.DecodeString(id)
	return e == nil
}

type logPath struct {
	id    string
	mtime time.Time
	size  int64
}

func (r *Recordings) paths() ([]logPath, error) {
	entries, e := os.ReadDir(r.folder)
	if os.IsNotExist(e) {
		return nil, nil
	}
	if e != nil {
		return nil, e
	}
	var files []logPath
	for _, entry := range entries {
		id, ok := strings.CutSuffix(entry.Name(), ".xlog")
		if !ok || !validRecordID(id) || !entry.Type().IsRegular() {
			continue
		}
		st, e := entry.Info()
		if e != nil || !st.Mode().IsRegular() {
			continue
		}
		files = append(files, logPath{id, st.ModTime(), st.Size()})
	}
	sort.Slice(files, func(i, j int) bool { return files[i].mtime.After(files[j].mtime) })
	return files, nil
}
func (r *Recordings) prune() error {
	entries, e := r.paths()
	if e != nil {
		return e
	}
	cutoff := time.Now().AddDate(0, 0, -r.days)
	var used int64
	for _, f := range entries {
		if f.mtime.Before(cutoff) || used+f.size > r.quota {
			if e = r.remove(f.id); e != nil {
				return e
			}
		} else {
			used += f.size
		}
	}
	r.unpruned = 0
	r.lastPrune = time.Now()
	return nil
}
func (r *Recordings) remove(id string) error {
	if !validRecordID(id) {
		return errors.New("无效的日志标识")
	}
	for k, p := range r.open {
		if p.Clip.ID == id {
			delete(r.open, k)
		}
	}
	err := os.Remove(filepath.Join(r.folder, id+".xlog"))
	if os.IsNotExist(err) {
		return nil
	}
	return err
}
func (r *Recordings) Delete(id string) error {
	return r.syncWrite(func() error { return r.remove(id) })
}
func (r *Recordings) read(id string, headerOnly bool) (block, error) {
	bad := errors.New("日志损坏或当前账号无法解密")
	if !validRecordID(id) {
		return block{}, bad
	}
	name := filepath.Join(r.folder, id+".xlog")
	st, e := os.Lstat(name)
	if e != nil || !st.Mode().IsRegular() || st.Size() > maxClip+maxBlock {
		return block{}, bad
	}
	f, e := os.Open(name)
	if e != nil {
		return block{}, e
	}
	defer f.Close()
	magic := make([]byte, len(logMagic))
	if _, e = io.ReadFull(f, magic); e != nil || string(magic) != logMagic {
		return block{}, bad
	}
	var out block
	reader := io.LimitReader(f, st.Size()-int64(len(logMagic)))
	for {
		var n uint32
		e = binary.Read(reader, binary.LittleEndian, &n)
		if e == io.EOF && out.Clip.ID != "" {
			break
		}
		if e != nil || n == 0 || n > maxBlock {
			return block{}, bad
		}
		sealed := make([]byte, n)
		if _, e = io.ReadFull(reader, sealed); e != nil {
			return block{}, bad
		}
		plain, e := r.store.p.Open(sealed)
		if e != nil {
			return block{}, bad
		}
		var b block
		e = json.Unmarshal(plain, &b)
		clear(plain)
		if e != nil || b.Clip.ID != id || len(b.Moments) == 0 || len(b.Moments) > 512 {
			return block{}, bad
		}
		out.Clip = b.Clip
		out.Clip.Size = st.Size()
		if headerOnly {
			break
		}
		out.Moments = append(out.Moments, b.Moments...)
	}
	return out, nil
}
func (r *Recordings) Replay(id string) ([]Moment, error) {
	if e := r.syncWrite(func() error { return nil }); e != nil {
		return nil, e
	}
	b, e := r.read(id, false)
	return b.Moments, e
}

// Keep search strings out of the unencrypted filesystem. Strip ANSI control
// sequences for matching but keep the original bytes for read-only playback.
var ansiCode = regexp.MustCompile("\x1b(?:\\[[0-?]*[ -/]*[@-~]|\\][^\x07\x1b]*(?:\x07|\x1b\\\\)|[@-_])")

func searchMoment(moments []Moment, keyword string) (int64, bool) {
	carry := ""
	for _, m := range moments {
		s := carry + ansiCode.ReplaceAllString(string(m.Data), "")
		if strings.Contains(strings.ToLower(s), keyword) {
			return m.MS, true
		}
		carry = s[max(0, len(s)-max(len(keyword)*2, 256)):]
	}
	return 0, false
}
func (r *Recordings) Search(server, day, keyword string, offset int) (LogResult, error) {
	if !r.query.TryLock() {
		return LogResult{}, errors.New("正在检索日志，请稍后重试")
	}
	defer r.query.Unlock()
	v := LogResult{Clips: []Clip{}, Enabled: r.enabled.Load()}
	if w := r.problem.Load(); w != nil {
		v.Warning = w.(string)
	}
	if len(server) > 1024 || len(keyword) > 512 || offset < 0 {
		return v, errors.New("搜索范围无效")
	}
	if day != "" {
		if _, e := time.Parse("2006-01-02", day); e != nil {
			return v, errors.New("日期格式无效")
		}
	}
	if e := r.syncWrite(func() error { return nil }); e != nil {
		return v, e
	}
	files, e := r.paths()
	if e != nil {
		return v, e
	}
	server = strings.ToLower(strings.TrimSpace(server))
	keyword = strings.ToLower(keyword)
	for _, file := range files {
		v.Size += file.size
		rec, e := r.read(file.id, true)
		if e != nil {
			v.Warning = "部分日志无法读取，原文件已保留"
			continue
		}
		c := rec.Clip
		if !strings.Contains(strings.ToLower(c.Server), server) || day != "" && time.UnixMilli(c.Started).Format("2006-01-02") != day {
			continue
		}
		if keyword != "" {
			rec, e = r.read(file.id, false)
			if e != nil {
				v.Warning = "部分日志无法读取"
				continue
			}
			var hit bool
			if c.Hit, hit = searchMoment(rec.Moments, keyword); !hit {
				continue
			}
		}
		if v.Total >= offset && len(v.Clips) < 50 {
			v.Clips = append(v.Clips, c)
		}
		v.Total++
	}
	return v, nil
}
