package core

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"os"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// A portable archive is independent of profiles.dat and the current user's
// DPAPI keys. The entire manifest (including names and imagery) is sealed.
const MaxBackup = 64 << 20
const backupHeader = "XTP-WIN\x01"
const saltSize = 32
const maxImage = 16 << 20

var errBackup = errors.New("Windows 备份损坏或版本不受支持，请选择 .xtpw 文件")

type portable struct {
	Extras      portableExtras `json:"extras,omitempty"`
	Created     int64
	Hosts       []Host
	Credentials []Credential
	Settings    Settings
	Photo       []byte
	Passwords   map[string][]byte
	KeyRefs     int
}

func (b *portable) clearPasswords() {
	for _, value := range b.Passwords {
		clear(value)
	}
	b.Passwords = nil
}

func ValidPhoto(data []byte) (string, error) {
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if len(data) > maxImage || err != nil || (format != "jpeg" && format != "png") ||
		cfg.Width < 1 || cfg.Height < 1 || int64(cfg.Width)*int64(cfg.Height) > 32e6 {
		return "", errors.New("请选择不超过 16 MB、3200 万像素的 PNG 或 JPEG 图片")
	}
	return format, nil
}

func (s *Store) portableCopy() (*portable, map[string]string, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	data := s.data.Snapshot.clone()
	p := &portable{Created: time.Now().UnixMilli(), Hosts: data.Hosts, Credentials: data.Credentials, Settings: data.Settings}
	p.Extras = extrasFrom(s.data)
	for i := range p.Hosts {
		if p.Hosts[i].Key != "" {
			p.KeyRefs++
		}
		p.Hosts[i].Key = ""
		p.Hosts[i].Saved = false
	}
	for i := range p.Credentials {
		if p.Credentials[i].Key != "" {
			p.KeyRefs++
			p.Credentials[i].Ranges = ""
			p.Credentials[i].Default = false
		}
		p.Credentials[i].Key = ""
		p.Credentials[i].Saved = false
	}
	if p.Settings.Wallpaper == "custom" {
		f, e := os.Open(s.imagePath(s.data.AlternateImage))
		if e != nil {
			return nil, nil, errors.New("无法读取当前自定义背景，请重新选择背景后再备份")
		}
		defer f.Close()
		p.Photo, e = io.ReadAll(io.LimitReader(f, maxImage+1))
		if e != nil {
			return nil, nil, e
		}
		if _, e = ValidPhoto(p.Photo); e != nil {
			return nil, nil, e
		}
	}
	// change() always swaps maps, so this snapshot stays immutable after unlock.
	return p, s.data.Secrets, nil
}

func backupCipher(password string, salt []byte) (cipher.AEAD, error) {
	if utf8.RuneCountInString(password) < 8 || len(password) > 1024 || strings.TrimSpace(password) == "" {
		return nil, errors.New("备份密码至少需要 8 个字符，最长 1024 字节")
	}
	key, e := pbkdf2.Key(sha256.New, password, salt, 600000, 32)
	if e != nil {
		return nil, e
	}
	defer clear(key)
	c, e := aes.NewCipher(key)
	if e != nil {
		return nil, e
	}
	return cipher.NewGCMWithRandomNonce(c)
}

// Backup never includes local key paths, key files, SSH trust pins or logs.
func (s *Store) Backup(password string, withPasswords bool) ([]byte, error) {
	header := make([]byte, len(backupHeader)+saltSize)
	copy(header, backupHeader)
	salt := header[len(backupHeader):]
	if _, e := rand.Read(salt); e != nil {
		return nil, e
	}
	box, e := backupCipher(password, salt)
	if e != nil {
		return nil, e
	}
	p, secrets, e := s.portableCopy()
	if e != nil {
		return nil, e
	}
	defer p.clearPasswords()
	if withPasswords {
		p.Passwords = make(map[string][]byte, len(secrets))
		for id, value := range secrets {
			blob, err := base64.StdEncoding.DecodeString(value)
			if err != nil {
				return nil, errBackup
			}
			raw, err := s.p.Open(blob)
			if err != nil {
				return nil, errors.New("当前账号无法读取部分登录密码，可取消包含密码后备份")
			}
			p.Passwords[id] = raw
		}
	}
	if e := p.validate(); e != nil {
		return nil, e
	}
	plain, e := json.Marshal(p)
	if e != nil {
		return nil, e
	}
	defer clear(plain)
	if len(plain)+len(header)+box.Overhead() > MaxBackup {
		return nil, errors.New("备份超过 64 MB")
	}
	return append(header, box.Seal(nil, nil, plain, header)...), nil
}

// Use the same Unicode equivalence as strings.EqualFold in SaveCredential.
// A lowercase comparison alone would treat the two Greek sigmas differently.
func credentialNameKey(name string) string {
	return strings.Map(func(r rune) rune {
		for {
			next := unicode.SimpleFold(r)
			if next <= r {
				return next
			}
			r = next
		}
	}, name)
}

func (p *portable) validate() error {
	if !p.Extras.valid() {
		return errBackup
	}
	if p.Created <= 0 || p.Created > 253402300799999 || p.Settings.validate() != nil || p.Settings.Commands == nil ||
		len(p.Hosts) > 50000 || len(p.Credentials) > 10000 || p.KeyRefs < 0 || p.KeyRefs > len(p.Hosts)+len(p.Credentials) {
		return errBackup
	}
	if _, e := Word(p.Settings.WordPattern, "", 0); e != nil {
		return errBackup
	}
	if p.Settings.Wallpaper == "custom" {
		if _, e := ValidPhoto(p.Photo); e != nil {
			return errBackup
		}
	} else if len(p.Photo) != 0 {
		return errBackup
	}
	ids := map[string]bool{}
	unique := func(id string) bool {
		if len(id) != 32 || ids[id] {
			return false
		}
		if _, e := hex.DecodeString(id); e != nil {
			return false
		}
		ids[id] = true
		return true
	}
	users := map[string]string{}
	names := map[string]bool{}
	hasDefault := false
	for _, c := range p.Credentials {
		name := credentialNameKey(c.Name)
		if !unique(c.ID) || c.Key != "" || c.Saved || c.User == "" || !validUser(c.User) ||
			c.Name == "" || strings.TrimSpace(c.Name) != c.Name || !validText(c.Name) || names[name] || c.Default && hasDefault ||
			len(c.Ranges) > 4096 {
			return errBackup
		}
		if _, e := prefixes(c.Ranges); e != nil {
			return errBackup
		}
		hasDefault = hasDefault || c.Default
		names[name] = true
		users[c.ID] = c.User
	}
	for i := range p.Hosts {
		h := &p.Hosts[i]
		if !unique(h.ID) || h.normalize() != nil || h.User == "" || h.Key != "" || h.Saved || h.Last < 0 ||
			h.Credential != "" && (users[h.Credential] != h.User || p.Passwords[h.ID] != nil) {
			return errBackup
		}
	}
	for k, v := range p.Passwords {
		if !ids[k] || len(v) == 0 || len(v) > 8192 || !utf8.Valid(v) {
			return errBackup
		}
	}
	return nil
}

// BackupPreview is the only part of an opened archive exposed to the UI.
type BackupPreview struct {
	Spaces      int   `json:"spaces"`
	Forwards    int   `json:"forwards"`
	Bookmarks   int   `json:"bookmarks"`
	Groups      int   `json:"groups"`
	Ignored     int   `json:"ignored"`
	Created     int64 `json:"created"`
	Hosts       int   `json:"hosts"`
	Skipped     int   `json:"skipped"`
	Credentials int   `json:"credentials"`
	Unlinked    int   `json:"unlinked"`
	Passwords   int   `json:"passwords"`
	Keys        int   `json:"keys"`
	Commands    int   `json:"commands"`
	Custom      bool  `json:"custom"`
	Rules       bool  `json:"rules"`
}

type RestorePlan struct {
	extras   portableExtras
	Preview  BackupPreview
	store    *Store
	revision uint64
	hosts    []Host
	creds    []Credential
	settings Settings
	photo    []byte
	secrets  map[string]string
}

func (s *Store) PreviewBackup(data []byte, password string) (*RestorePlan, error) {
	n := len(backupHeader) + saltSize
	if len(data) <= n || len(data) > MaxBackup || !bytes.HasPrefix(data, []byte(backupHeader)) {
		return nil, errBackup
	}
	box, e := backupCipher(password, data[len(backupHeader):n])
	if e != nil {
		return nil, e
	}
	plain, e := box.Open(nil, nil, data[n:], data[:n])
	if e != nil {
		return nil, errors.New("备份密码不正确或文件已损坏")
	}
	defer clear(plain)
	var p portable
	defer p.clearPasswords()
	dec := json.NewDecoder(bytes.NewReader(plain))
	dec.DisallowUnknownFields()
	if !utf8.Valid(plain) || dec.Decode(&p) != nil || dec.Decode(&struct{}{}) != io.EOF || p.validate() != nil {
		return nil, errBackup
	}
	return s.plan(&p)
}

// Build an append-only plan and re-protect each imported password for this
// account before displaying counts. Never silently bind to a namesake login.
func (s *Store) plan(p *portable) (*RestorePlan, error) {
	s.mu.RLock()
	current, revision := s.data.Snapshot.clone(), s.revision
	extras := extrasFrom(s.data)
	s.mu.RUnlock()
	r := &RestorePlan{store: s, revision: revision, settings: p.Settings, photo: p.Photo, secrets: map[string]string{}}
	v := &r.Preview
	v.Created = p.Created
	v.Keys = p.KeyRefs
	v.Commands = len(p.Settings.Commands)
	v.Custom = p.Settings.Wallpaper == "custom"
	type login struct{ address, user, protocol string }
	key := func(h Host) login { return login{h.Address(), h.User, h.Protocol} }
	// Only deduplicate against the pre-restore inventory. Multiple saved
	// profiles for the same login may have distinct credentials or themes.
	existing := make(map[login]string, len(current.Hosts))
	renamed := map[string]string{}
	names := make(map[string]bool, len(current.Credentials))
	for _, h := range current.Hosts {
		existing[key(h)] = h.ID
	}
	for _, c := range current.Credentials {
		names[credentialNameKey(c.Name)] = true
	}
	attach := func(id, old string) (bool, error) {
		if value := p.Passwords[old]; len(value) > 0 {
			sealed, e := s.p.Seal(value)
			if e != nil {
				return false, errors.New("无法为当前 Windows 账号保存密码")
			}
			r.secrets[id] = base64.StdEncoding.EncodeToString(sealed)
			return true, nil
		}
		return false, nil
	}
	links := map[string]string{}
	for _, c := range p.Credentials {
		if names[credentialNameKey(c.Name)] {
			continue
		}
		old := c.ID
		c.ID = newID()
		links[old] = c.ID
		var e error
		c.Saved, e = attach(c.ID, old)
		if e != nil {
			return nil, e
		}
		if c.Default || c.Ranges != "" {
			v.Rules = true
		}
		r.creds = append(r.creds, c)
	}
	// Auto-match rules may only be explicitly enabled on a fresh inventory.
	v.Rules = v.Rules && len(current.Hosts) == 0 && len(current.Credentials) == 0
	for _, h := range p.Hosts {
		if local := existing[key(h)]; local != "" {
			renamed[h.ID] = local
			v.Skipped++
			continue
		}
		old := h.ID
		h.ID = newID()
		renamed[old] = h.ID
		if h.Credential != "" {
			h.Credential = links[h.Credential]
			if h.Credential == "" {
				v.Unlinked++
			}
		}
		var e error
		h.Saved, e = attach(h.ID, old)
		if e != nil {
			return nil, e
		}
		r.hosts = append(r.hosts, h)
	}
	v.Hosts = len(r.hosts)
	v.Credentials = len(r.creds)
	v.Passwords = len(r.secrets)
	r.planExtras(p.Extras, extras, renamed, links)
	return r, nil
}

func (r *RestorePlan) Apply(settings, rules bool) error {
	if rules && !r.Preview.Rules {
		return errors.New("当前资料库不能直接导入自动匹配规则")
	}
	var photo []byte
	if settings {
		photo = r.photo
	}
	return r.store.changeWithImage(photo, func(d *state) error {
		if r.store.revision != r.revision {
			return errors.New("本机资料在预览后发生变化，请重新打开备份核对")
		}
		for _, c := range r.creds {
			if !rules {
				c.Ranges = ""
				c.Default = false
			}
			d.Credentials = append(d.Credentials, c)
		}
		d.Hosts = append(d.Hosts, r.hosts...)
		r.extras.merge(d)
		for id, secret := range r.secrets {
			d.Secrets[id] = secret
		}
		if settings {
			d.Settings = r.settings
		}
		return nil
	})
}
