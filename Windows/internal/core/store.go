package core

import (
	"bytes"
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

type Snapshot struct {
	Groups      []string          `json:"groups,omitempty"`
	Settings    Settings          `json:"settings"`
	Hosts       []Host            `json:"hosts"`
	Credentials []Credential      `json:"credentials"`
	Pins        map[string]string `json:"pins"`
}

type state struct {
	Forwards  []Forward           `json:"forwards,omitempty"`
	Bookmarks map[string][]string `json:"bookmarks,omitempty"`
	Spaces    []NamedLayout       `json:"spaces,omitempty"`
	Snapshot
	Secrets        map[string]string `json:"secrets"`
	AlternateImage bool              `json:"alternateImage,omitempty"`
}

type Store struct {
	colors     ColorCache
	recoveryMu sync.Mutex
	layoutMu   sync.Mutex
	mu         sync.RWMutex
	file       string
	p          Protector
	data       state
	revision   uint64
}

const maxStore = 32 << 20
const header = "XTPW\x01"

func OpenStore(dir string, p Protector) (*Store, error) {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	s := &Store{file: filepath.Join(dir, "profiles.dat"), p: p}
	f, err := os.Open(s.file)
	if errors.Is(err, os.ErrNotExist) {
		s.data = state{Snapshot: Snapshot{Settings: defaults(), Hosts: []Host{}, Credentials: []Credential{}, Pins: map[string]string{}}, Secrets: map[string]string{}}
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, maxStore+1))
	if err != nil {
		return nil, err
	}
	if len(b) > maxStore || !bytes.HasPrefix(b, []byte(header)) {
		return nil, errors.New("资料库格式无法识别，已保留原文件")
	}
	b, err = p.Open(b[len(header):])
	if err != nil {
		return nil, errors.New("当前 Windows 账号无法打开本机资料库，原文件已保留")
	}
	defer clear(b)
	if json.Unmarshal(b, &s.data) != nil || s.data.Settings.validate() != nil || s.data.Pins == nil || s.data.Secrets == nil {
		return nil, errors.New("无法读取资料库，已保留原文件")
	}
	return s, nil
}

func (s Snapshot) clone() Snapshot {
	s.Groups = slices.Clone(s.Groups)
	s.Hosts = slices.Clone(s.Hosts)
	s.Credentials = slices.Clone(s.Credentials)
	s.Pins = maps.Clone(s.Pins)
	s.Settings.Commands = slices.Clone(s.Settings.Commands)
	s.Settings.Hotkeys = maps.Clone(s.Settings.Hotkeys)
	s.Settings.Rules = slices.Clone(s.Settings.Rules)
	return s
}
func (s *Store) Snapshot() Snapshot {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.data.Snapshot.clone()
}

// Avoid cloning thousands of host records to read a single preference.
func (s *Store) Options() Settings {
	s.mu.RLock()
	defer s.mu.RUnlock()
	v := s.data.Settings
	v.Hotkeys = maps.Clone(v.Hotkeys)
	v.Commands = slices.Clone(v.Commands)
	v.Rules = slices.Clone(v.Rules)
	return v
}

// Apply to a private copy so a failed disk write cannot change the active vault.
func (s *Store) change(apply func(*state) error) error {
	return s.changeWithImage(nil, apply)
}

// Put the new photo in the inactive slot before committing the profile. Cleanup
// stays under the same lock, so a concurrent save cannot remove the active slot.
func (s *Store) changeWithImage(photo []byte, apply func(*state) error) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.commitLocked(photo, apply)
}
func (s *Store) commitLocked(photo []byte, apply func(*state) error) error {
	next := s.data
	next.Forwards = slices.Clone(s.data.Forwards)
	next.Bookmarks = maps.Clone(s.data.Bookmarks)
	next.Snapshot = s.data.Snapshot.clone()
	next.Secrets = maps.Clone(s.data.Secrets)
	next.Spaces = slices.Clone(s.data.Spaces)
	if err := apply(&next); err != nil {
		return err
	}
	oldPath := ""
	if len(photo) > 0 && next.Settings.Wallpaper == "custom" {
		oldPath = s.imagePath(next.AlternateImage)
		next.AlternateImage = !next.AlternateImage
		path := s.imagePath(next.AlternateImage)
		if err := AtomicWrite(path, photo); err != nil {
			return err
		}
		defer func() {
			if s.data.AlternateImage == next.AlternateImage {
				_ = os.Remove(oldPath)
			} else {
				_ = os.Remove(path)
			}
		}()
	}
	plain, err := json.Marshal(next)
	if err != nil {
		return err
	}
	defer clear(plain)
	sealed, err := s.p.Seal(plain)
	if err != nil {
		return fmt.Errorf("保存资料失败 · %w", err)
	}
	if len(sealed)+len(header) > maxStore {
		return errors.New("资料库太大")
	}
	if err := AtomicWrite(s.file, append([]byte(header), sealed...)); err != nil {
		return err
	}
	s.data = next
	s.revision++
	return nil
}
func AtomicWrite(name string, b []byte) error {
	return stageFile(name, b, os.Rename)
}

// CreateBackupFile commits to a previously unused name. In particular a
// suffix added after a save dialog must not overwrite an unconfirmed file.
func CreateBackupFile(name string, b []byte) error {
	err := stageFile(name, b, installDownload)
	if errors.Is(err, os.ErrExist) {
		return errors.New("同名备份已存在，请选择其他文件名")
	}
	return err
}

func stageFile(name string, b []byte, commit func(string, string) error) error {
	f, err := os.CreateTemp(filepath.Dir(name), ".xtp-*.part")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(b)
	if err == nil {
		err = f.Sync()
	}
	if e := f.Close(); err == nil {
		err = e
	}
	if err != nil {
		return err
	}
	return commit(f.Name(), name)
}
func (s *Store) imagePath(alternate bool) string {
	name := "background.bin"
	if alternate {
		name = "background-alt.bin"
	}
	return filepath.Join(filepath.Dir(s.file), name)
}
func (s *Store) BackgroundPath() string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.imagePath(s.data.AlternateImage)
}

func (s *Store) Preferences(v Settings, image []byte) error {
	if err := v.validate(); err != nil {
		return err
	}
	return s.changeWithImage(image, func(d *state) error {
		v.Commands = slices.Clone(v.Commands)
		v.Hotkeys = maps.Clone(v.Hotkeys)
		v.Rules = slices.Clone(v.Rules)
		d.Settings = v
		return nil
	})
}
func (d Snapshot) host(id string) (Host, bool) {
	for _, h := range d.Hosts {
		if h.ID == id {
			return h, true
		}
	}
	return Host{}, false
}
func (d Snapshot) cred(id string) (Credential, bool) {
	for _, c := range d.Credentials {
		if c.ID == id {
			return c, true
		}
	}
	return Credential{}, false
}
func (s *Store) password(d *state, id, pass string, forget bool) error {
	if forget {
		delete(d.Secrets, id)
	}
	if pass != "" {
		enc, err := protect(s.p, pass)
		if err != nil {
			return err
		}
		d.Secrets[id] = enc
	}
	return nil
}
func sameLogin(a, b Host) bool {
	return a.Address() == b.Address() && a.User == b.User && a.Protocol == b.Protocol && a.Credential == b.Credential && a.Key == b.Key
}
func (s *Store) SaveHost(h Host, pass string, forget bool) (Host, error) {
	if err := h.normalize(); err != nil {
		return Host{}, err
	}
	err := s.change(func(d *state) error {
		if h.Credential != "" {
			c, ok := d.cred(h.Credential)
			if !ok {
				return errors.New("公共凭据不存在")
			}
			h.User = c.User
			h.Key = ""
			pass = ""
			forget = true
		}
		if h.User == "" {
			return errors.New("请填写用户名")
		}
		if h.Key != "" {
			pass = ""
			forget = true
		}
		idx := -1
		if h.ID != "" {
			idx = slices.IndexFunc(d.Hosts, func(x Host) bool { return x.ID == h.ID })
			if idx < 0 {
				return errors.New("会话已删除")
			}
			h.Last = d.Hosts[idx].Last
			// Never carry a password across edited endpoints or users.
			if !sameLogin(h, d.Hosts[idx]) {
				forget = true
			}
		} else {
			h.ID = newID()
			h.Last = 0
		}
		if err := s.password(d, h.ID, pass, forget); err != nil {
			return err
		}
		h.Saved = d.Secrets[h.ID] != ""
		if idx < 0 {
			d.Hosts = append(d.Hosts, h)
		} else {
			d.Hosts[idx] = h
		}
		return nil
	})
	return h, err
}
func (s *Store) SaveCredential(c Credential, pass string, forget bool) error {
	c.Name = strings.TrimSpace(c.Name)
	c.User = strings.TrimSpace(c.User)
	if c.Name == "" || c.User == "" || !validText(c.Name) || !validUser(c.User) || !validText(c.Key) || len(c.Ranges) > 4096 {
		return errors.New("请填写有效的凭据名和用户名")
	}
	if _, err := prefixes(c.Ranges); err != nil {
		return err
	}
	return s.change(func(d *state) error {
		idx := -1
		for i, old := range d.Credentials {
			if old.ID == c.ID {
				idx = i
				if old.User != c.User || old.Key != c.Key {
					forget = true
				}
			} else if strings.EqualFold(old.Name, c.Name) {
				return errors.New("凭据名已存在")
			}
			if c.Default {
				d.Credentials[i].Default = false
			}
		}
		if c.ID == "" {
			c.ID = newID()
		} else if idx < 0 {
			return errors.New("凭据已删除")
		}
		if c.Key != "" {
			forget = true
			pass = ""
		}
		if err := s.password(d, c.ID, pass, forget); err != nil {
			return err
		}
		c.Saved = d.Secrets[c.ID] != ""
		if idx < 0 {
			d.Credentials = append(d.Credentials, c)
		} else {
			d.Credentials[idx] = c
		}
		for i, h := range d.Hosts {
			if h.Credential == c.ID {
				d.Hosts[i].User = c.User
			}
		}
		return nil
	})
}
func (s *Store) Remove(kind, id string) error {
	if id == "" {
		return errors.New("未选择项目")
	}
	return s.change(func(d *state) error {
		switch kind {
		case "host":
			if _, ok := d.host(id); !ok {
				return errors.New("会话不存在")
			}
			d.Hosts = slices.DeleteFunc(d.Hosts, func(h Host) bool { return h.ID == id })
		case "credential":
			if _, ok := d.cred(id); !ok {
				return errors.New("凭据不存在")
			}
			for i, h := range d.Hosts {
				if h.Credential == id {
					d.Hosts[i].Credential = ""
				}
			}
			d.Credentials = slices.DeleteFunc(d.Credentials, func(c Credential) bool { return c.ID == id })
		case "pin":
			delete(d.Pins, id)
			return nil
		default:
			return errors.New("不支持的操作")
		}
		delete(d.Secrets, id)
		return nil
	})
}
func (s *Store) pin(addr, fingerprint string) error {
	return s.change(func(d *state) error {
		if old := d.Pins[addr]; old != "" && old != fingerprint {
			return errors.New("主机密钥发生变化，连接已停止")
		}
		d.Pins[addr] = fingerprint
		return nil
	})
}
func (s *Store) secret(h Host) (string, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	id := h.ID
	if h.Credential != "" {
		c, ok := s.data.cred(h.Credential)
		if !ok || c.User != h.User || c.Key != h.Key {
			return "", errors.New("公共凭据已变更，请重新连接")
		}
		id = c.ID
	} else if h.ID != "" {
		old, ok := s.data.host(h.ID)
		if !ok || !sameLogin(old, h) {
			return "", errors.New("会话已变更，请重新连接")
		}
	}
	return reveal(s.p, s.data.Secrets[id])
}

// Only an authenticated login may create a quick-connect entry or remember a
// prompted password. An older attempt must never overwrite a later edit.
func (s *Store) succeeded(h Host, pass string, remember bool) (Host, error) {
	if h.ID == "" && !remember {
		return h, nil
	}
	err := s.change(func(d *state) error {
		idx := -1
		if h.ID != "" {
			idx = slices.IndexFunc(d.Hosts, func(v Host) bool { return v.ID == h.ID })
			if idx < 0 {
				return nil
			}
			old := d.Hosts[idx]
			if old.Credential != "" {
				h.Key = ""
			}
			if !sameLogin(h, old) {
				return nil
			}
			h = old
		} else {
			if h.Credential != "" {
				c, ok := d.cred(h.Credential)
				if !ok || c.User != h.User {
					return nil
				}
				h.Key = ""
			}
			h.ID = newID()
		}
		h.Last = time.Now().UnixMilli()
		if remember && h.Credential == "" && pass != "" && d.Secrets[h.ID] == "" {
			if err := s.password(d, h.ID, pass, false); err != nil {
				return err
			}
			h.Saved = true
		}
		if idx < 0 {
			d.Hosts = append(d.Hosts, h)
		} else {
			d.Hosts[idx] = h
		}
		return nil
	})
	return h, err
}

// Inventory interchange is deliberately allow-listed. Never export passwords,
// machine-specific private key paths, fingerprints or credential references.
func (s *Store) CSV() ([]byte, error) {
	b := bytes.NewBufferString("\ufeff")
	w := csv.NewWriter(b)
	_ = w.Write([]string{"name", "host", "port", "user", "protocol", "group", "tags", "room", "rack", "model", "note", "encoding"})
	for _, h := range s.Snapshot().Hosts {
		row := []string{h.Name, h.Host, strconv.Itoa(h.Port), h.User, h.Protocol, h.Group, h.Tags, h.Room, h.Rack, h.Model, h.Note, h.Encoding}
		for i, x := range row {
			if strings.ContainsAny(first(x), "=+-@'") {
				row[i] = "'" + x
			}
		}
		if err := w.Write(row); err != nil {
			return nil, err
		}
	}
	w.Flush()
	return b.Bytes(), w.Error()
}
func first(x string) string {
	x = strings.TrimSpace(x)
	if len(x) > 0 {
		return x[:1]
	}
	return ""
}
func (s *Store) ImportCSV(data []byte) (int, error) {
	if len(data) > 4<<20 {
		return 0, errors.New("CSV 超过 4 MB")
	}
	r := csv.NewReader(bytes.NewReader(bytes.TrimPrefix(data, []byte("\ufeff"))))
	header, err := r.Read()
	if err != nil {
		return 0, errors.New("无法读取 CSV 表头")
	}
	cols := map[string]int{}
	for i, item := range header {
		key := columnName(item)
		if _, ok := cols[key]; ok && key != "" {
			return 0, fmt.Errorf("表头重复 · %s", key)
		}
		cols[key] = i
	}
	_, hasHost := cols["host"]
	_, hasUser := cols["user"]
	if !hasHost || !hasUser {
		return 0, errors.New("表格必须有服务器地址和用户名两列（host、user）")
	}
	var entries []Host
	for line := 2; ; line++ {
		row, e := r.Read()
		if e == io.EOF {
			break
		}
		if e != nil || line > 5001 {
			return 0, fmt.Errorf("CSV 第 %d 行无效或超过 5000 行", line)
		}
		col := func(k string) string {
			if i, ok := cols[k]; ok {
				v := strings.TrimSpace(row[i])
				if strings.HasPrefix(v, "'") && strings.ContainsAny(first(v[1:]), "=+-@'") {
					return v[1:]
				}
				return v
			}
			return ""
		}
		h := Host{ID: newID(), Host: col("host"), Name: col("name"), User: col("user"), Group: col("group"), Tags: col("tags"), Protocol: strings.ToLower(col("protocol"))}
		h.Note, h.Room, h.Rack, h.Model, h.Encoding = col("note"), col("room"), col("rack"), col("model"), strings.ReplaceAll(strings.ToLower(col("encoding")), "-", "")
		if col("port") != "" {
			h.Port, e = strconv.Atoi(col("port"))
			if e != nil || h.Port == 0 {
				return 0, fmt.Errorf("CSV 第 %d 行端口错误", line)
			}
		}
		if e := h.normalize(); e != nil || h.User == "" {
			return 0, fmt.Errorf("CSV 第 %d 行主机、协议或账号无效", line)
		}
		entries = append(entries, h)
	}
	return s.mergeInventory(entries)
}

func (s *Store) mergeInventory(entries []Host) (int, error) {
	n := 0
	err := s.change(func(d *state) error {
		type key struct{ addr, protocol, user string }
		seen := map[key]bool{}
		for _, h := range d.Hosts {
			seen[key{h.Address(), h.Protocol, h.User}] = true
		}
		for _, h := range entries {
			k := key{h.Address(), h.Protocol, h.User}
			if !seen[k] {
				seen[k] = true
				d.Hosts = append(d.Hosts, h)
				n++
			}
		}
		return nil
	})
	if err != nil {
		return 0, err
	}
	return n, nil
}
