package core

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/pbkdf2"
	"crypto/sha256"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"
)

// Import only the v1 host inventory. The Mac archive may also contain
// passwords, private key attachments, commands and logs. Do not decode any
// of them, interpret local paths, or copy trust or login associations.
type MacImport struct {
	id          string
	protected   bool
	salt, frame []byte
	hosts       []Host
}

type MacPreview struct {
	ID        string   `json:"id"`
	Protected bool     `json:"protected"`
	Count     int      `json:"count"`
	Missing   int      `json:"missing"`
	Examples  []string `json:"examples"`
}

var badArchive = errors.New("会话清单损坏，或备份版本不受支持")

func ReadMacImport(reader io.Reader) (*MacImport, error) {
	var header [45]byte
	if _, e := io.ReadFull(reader, header[:]); e != nil || string(header[:8]) != "XTPro1\r\n" {
		return nil, badArchive
	}
	switch header[8] {
	case 0, 1:
	case 2:
		return nil, errors.New("这个恢复点仅限原 Mac 使用。请在原 Mac 的「备份与恢复」中创建带独立密码的备份")
	default:
		return nil, badArchive
	}
	n := binary.BigEndian.Uint32(header[41:])
	if n == 0 || n > 32<<20 {
		return nil, errors.New("清单为空或超过 32 MB，请在 Mac 上仅备份会话、分组和收藏")
	}
	frame := make([]byte, n)
	if _, e := io.ReadFull(reader, frame); e != nil {
		clear(frame)
		return nil, badArchive
	}
	// Never read the subsequent log segments.
	return &MacImport{id: newID(), protected: header[8] == 1, salt: header[9:41], frame: frame}, nil
}

func (m *MacImport) Discard() {
	clear(m.frame)
	m.frame = nil
	m.hosts = nil
}

func (m *MacImport) ID() string { return m.id }

func (m *MacImport) preview() MacPreview {
	p := MacPreview{ID: m.id, Protected: m.protected && m.hosts == nil, Count: len(m.hosts)}
	for _, h := range m.hosts {
		if h.User == "" {
			p.Missing++
		}
		if len(p.Examples) < 3 {
			p.Examples = append(p.Examples, h.Name+" · "+h.Address())
		}
	}
	return p
}

// The manifest is authenticated exactly as in ArchiveFile.swift and
// Storage.swift. The user's backup password is only needed for this call.
func (m *MacImport) Preview(password string) (MacPreview, error) {
	if m.hosts != nil || m.protected && password == "" {
		return m.preview(), nil
	}
	data := m.frame
	if m.protected {
		if len(password) > 16<<10 {
			return MacPreview{}, errors.New("备份密码过长")
		}
		k, e := pbkdf2.Key(sha256.New, password, m.salt, 600000, 32)
		if e != nil {
			return MacPreview{}, e
		}
		defer clear(k)
		block, e := aes.NewCipher(k)
		if e != nil {
			return MacPreview{}, e
		}
		box, e := cipher.NewGCM(block)
		if e != nil {
			return MacPreview{}, e
		}
		n := box.NonceSize()
		if len(data) < n+box.Overhead() {
			return MacPreview{}, badArchive
		}
		data, e = box.Open(nil, data[:n], data[n:], []byte("xtp.manifest.1"))
		if e != nil {
			return MacPreview{}, errors.New("备份密码不正确或文件已损坏")
		}
		defer clear(data)
	}
	hosts, err := readInventory(data, m.protected)
	if err != nil {
		return MacPreview{}, err
	}
	clear(m.frame)
	m.frame = nil
	m.hosts = hosts
	return m.preview(), nil
}

type macFolder struct{ ID, Name, Parent string }
type macLogin struct{ User string }
type macArchive struct {
	Schema   int
	Sections []string
	Library  struct {
		Schema      int
		Folders     []macFolder
		Credentials []struct {
			ID    string
			Login macLogin
		}
		Hosts []struct {
			Name, Host, Port, Folder, Transport, Tags, Credential string
			Login                                                 macLogin
			Favorite                                              bool
		}
	}
}

func readInventory(raw []byte, protected bool) ([]Host, error) {
	var manifest macArchive
	if !utf8.Valid(raw) || json.Unmarshal(raw, &manifest) != nil || manifest.Schema != 1 || manifest.Library.Schema != 1 {
		return nil, badArchive
	}
	lib := manifest.Library
	if !slices.Contains(manifest.Sections, "sessions") || len(lib.Hosts) == 0 {
		return nil, errors.New("此备份没有会话。请在 Mac 备份中勾选「会话、资产与工作区」")
	}
	if len(lib.Hosts) > 5000 || len(lib.Folders) > 10000 || len(lib.Credentials) > 5000 {
		return nil, errors.New("单次最多导入 5000 个会话，请分批导入")
	}
	groups := map[string]macFolder{}
	if slices.Contains(manifest.Sections, "folders") {
		for _, f := range lib.Folders {
			if f.ID == "" || groups[f.ID].ID != "" || strings.TrimSpace(f.Name) == "" || !validText(f.Name) {
				return nil, badArchive
			}
			groups[f.ID] = f
		}
	}
	users := map[string]string{}
	if protected && slices.Contains(manifest.Sections, "credentials") {
		for _, c := range lib.Credentials {
			if c.ID == "" {
				return nil, badArchive
			}
			if _, exists := users[c.ID]; exists {
				return nil, badArchive
			}
			users[c.ID] = c.Login.User
		}
	}
	starred := slices.Contains(manifest.Sections, "recents")
	var result []Host
	for i, item := range lib.Hosts {
		user := item.Login.User
		if item.Credential != "" {
			user = users[item.Credential]
		}
		h := Host{ID: newID(), Name: item.Name, Host: item.Host, User: user, Tags: item.Tags, Starred: item.Favorite && starred, Protocol: strings.ToLower(item.Transport)}
		if item.Port != "" {
			n, e := strconv.Atoi(item.Port)
			if e != nil || n < 1 || n > 65535 {
				return nil, fmt.Errorf("第 %d 个会话的端口无效", i+1)
			}
			h.Port = n
		}
		var names []string
		for id := item.Folder; id != ""; {
			f, ok := groups[id]
			if !ok {
				break
			}
			if len(names) >= 64 {
				return nil, errors.New("备份中的分组循环引用或层级过深")
			}
			names = append(names, f.Name)
			id = f.Parent
		}
		slices.Reverse(names)
		h.Group = strings.Join(names, " / ")
		if h.Protocol == "" || h.normalize() != nil {
			return nil, fmt.Errorf("第 %d 个会话的地址、用户名或协议无效", i+1)
		}
		result = append(result, h)
	}
	return result, nil
}

// Missing usernames are never guessed. The operator can fill them jointly
// or skip those entries. The merge rechecks duplicates at commit time.
func (m *MacImport) Import(s *Store, fallback string) (int, error) {
	fallback = strings.TrimSpace(fallback)
	if len(m.hosts) == 0 {
		return 0, errors.New("请先预览备份")
	}
	if !validUser(fallback) {
		return 0, errors.New("请检查补充的用户名")
	}
	entries := make([]Host, 0, len(m.hosts))
	for _, h := range m.hosts {
		if h.User == "" {
			h.User = fallback
		}
		if h.User != "" {
			entries = append(entries, h)
		}
	}
	if len(entries) == 0 {
		return 0, errors.New("所有会话都缺少用户名，请填写登录用户名")
	}
	return s.mergeInventory(entries)
}
