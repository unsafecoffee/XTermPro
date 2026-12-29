package core

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// A recovery point is intentionally local to this Windows account. Unlike a
// portable backup it preserves IDs, key references, trust pins and the layout.
// Only Point (no credential or path data) is ever returned to the web view.
type Point struct {
	ID      string `json:"id"`
	Created int64  `json:"created"`
	Reason  string `json:"reason"`
	Hosts   int    `json:"hosts"`
}
type recovery struct {
	Point  Point         `json:"point"`
	Data   state         `json:"data"`
	Layout *WindowLayout `json:"layout"`
	Photo  bool          `json:"photo"`
}

const pointMagic = "XTP-POINT\x01"

var errPoint = errors.New("恢复点损坏或不属于当前 Windows 账号")

func (s *Store) pointDir() string  { return filepath.Join(filepath.Dir(s.file), "Recovery") }
func (s *Store) UpdateDir() string { return filepath.Join(filepath.Dir(s.file), "Updates") }
func (s *Store) CreatePoint(reason string) (Point, error) {
	s.recoveryMu.Lock()
	defer s.recoveryMu.Unlock()
	s.layoutMu.Lock()
	defer s.layoutMu.Unlock()
	s.mu.RLock()
	defer s.mu.RUnlock()
	w, e := s.loadLayoutLocked()
	if e != nil {
		return Point{}, e
	}
	return s.pointLocked(reason, w)
}
func (s *Store) pointLocked(reason string, w *WindowLayout) (Point, error) {
	p := Point{newID(), time.Now().UnixMilli(), reason, len(s.data.Hosts)}
	meta := recovery{p, s.data, w, s.data.Settings.Wallpaper == "custom"}
	data, e := json.Marshal(meta)
	if e != nil {
		return Point{}, e
	}
	defer clear(data)
	sealed, e := s.p.Seal(data)
	if e != nil {
		return Point{}, e
	}
	payload := append(binary.LittleEndian.AppendUint32([]byte(pointMagic), uint32(len(sealed))), sealed...)
	if meta.Photo {
		f, e := os.Open(s.imagePath(s.data.AlternateImage))
		if e != nil {
			return Point{}, e
		}
		photo, e := io.ReadAll(io.LimitReader(f, maxImage+1))
		f.Close()
		if e != nil {
			return Point{}, e
		}
		if _, e = ValidPhoto(photo); e != nil {
			return Point{}, e
		}
		block, e := s.p.Seal(append([]byte(p.ID), photo...))
		if e != nil {
			return Point{}, e
		}
		payload = append(payload, block...)
	}
	if e = os.MkdirAll(s.pointDir(), 0700); e != nil {
		return Point{}, e
	}
	name := filepath.Join(s.pointDir(), p.ID+".xtpr")
	if e = CreateBackupFile(name, payload); e != nil {
		return Point{}, e
	}
	if _, _, e = s.readPoint(p.ID); e != nil {
		_ = os.Remove(name)
		return Point{}, fmt.Errorf("恢复点回读失败 · %w", e)
	}
	return p, nil
}
func (s *Store) readPoint(id string) (recovery, []byte, error) {
	fail := func() (recovery, []byte, error) { return recovery{}, nil, errPoint }
	if !validRecordID(id) {
		return fail()
	}
	name := filepath.Join(s.pointDir(), id+".xtpr")
	st, e := os.Lstat(name)
	if e != nil || !st.Mode().IsRegular() || st.Size() > maxStore+maxImage+1<<20 {
		return fail()
	}
	f, e := os.Open(name)
	if e != nil {
		return fail()
	}
	defer f.Close()
	var h [len(pointMagic) + 4]byte
	if _, e = io.ReadFull(f, h[:]); e != nil || string(h[:len(pointMagic)]) != pointMagic {
		return fail()
	}
	n := binary.LittleEndian.Uint32(h[len(pointMagic):])
	if n == 0 || n > maxStore {
		return fail()
	}
	sealed := make([]byte, n)
	if _, e = io.ReadFull(f, sealed); e != nil {
		return fail()
	}
	data, e := s.p.Open(sealed)
	if e != nil {
		return fail()
	}
	defer clear(data)
	var rec recovery
	if json.Unmarshal(data, &rec) != nil || rec.Point.ID != id || rec.Point.Hosts != len(rec.Data.Hosts) || rec.Data.Settings.validate() != nil || rec.Data.Secrets == nil || rec.Data.Pins == nil || rec.Layout != nil && !rec.Layout.valid() || rec.Photo != (rec.Data.Settings.Wallpaper == "custom") {
		return fail()
	}
	tail, e := io.ReadAll(io.LimitReader(f, maxImage+1<<20))
	if e != nil {
		return fail()
	}
	if !rec.Photo {
		if len(tail) != 0 {
			return fail()
		}
		return rec, nil, nil
	}
	photo, e := s.p.Open(tail)
	if e != nil || !bytes.HasPrefix(photo, []byte(id)) {
		return fail()
	}
	photo = photo[len(id):]
	if _, e = ValidPhoto(photo); e != nil {
		return fail()
	}
	return rec, photo, nil
}
func (s *Store) Points() ([]Point, error) {
	s.recoveryMu.Lock()
	defer s.recoveryMu.Unlock()
	v := []Point{}
	entries, e := os.ReadDir(s.pointDir())
	if os.IsNotExist(e) {
		return v, nil
	}
	if e != nil {
		return nil, e
	}
	for _, entry := range entries {
		id, ok := strings.CutSuffix(entry.Name(), ".xtpr")
		if !ok || !validRecordID(id) || !entry.Type().IsRegular() {
			continue
		}
		rec, _, err := s.readPoint(id)
		if err == nil {
			v = append(v, rec.Point)
		}
	}
	sort.Slice(v, func(i, j int) bool { return v[i].Created > v[j].Created })
	return v, nil
}
func (s *Store) DeletePoint(id string) error {
	s.recoveryMu.Lock()
	defer s.recoveryMu.Unlock()
	if !validRecordID(id) {
		return errPoint
	}
	return os.Remove(filepath.Join(s.pointDir(), id+".xtpr"))
}
func (s *Store) RestorePoint(id string) (Point, error) {
	s.recoveryMu.Lock()
	defer s.recoveryMu.Unlock()
	rec, photo, e := s.readPoint(id)
	if e != nil {
		return Point{}, e
	}
	s.layoutMu.Lock()
	defer s.layoutMu.Unlock()
	s.mu.Lock()
	defer s.mu.Unlock()
	old, e := s.loadLayoutLocked()
	if e != nil {
		return Point{}, e
	}
	before, e := s.pointLocked("恢复前 · "+Version, old)
	if e != nil {
		return Point{}, e
	}
	layout := WindowLayout{}
	if rec.Layout != nil {
		layout = *rec.Layout
	}
	if e = s.saveLayoutLocked(layout); e != nil {
		return Point{}, e
	}
	e = s.commitLocked(photo, func(d *state) error {
		active := d.AlternateImage
		*d = rec.Data
		d.AlternateImage = active
		return nil
	})
	if e != nil {
		if old == nil {
			old = &WindowLayout{}
		}
		return Point{}, errors.Join(e, s.saveLayoutLocked(*old))
	}
	return before, nil
}

// Installers never edit user data. On the first launch of a different build,
// snapshot a pre-existing vault before the new UI has a chance to save it.
func (s *Store) FirstLaunch() error {
	marker := filepath.Join(filepath.Dir(s.file), "last-version.txt")
	prev, e := os.ReadFile(marker)
	if e != nil && !os.IsNotExist(e) {
		return e
	}
	if string(prev) == Version {
		return nil
	}
	if _, e = os.Stat(s.file); e == nil {
		if _, e = s.CreatePoint("首次启动 " + Version + " 前"); e != nil {
			return e
		}
	} else if !os.IsNotExist(e) {
		return e
	}
	return AtomicWrite(marker, []byte(Version))
}
