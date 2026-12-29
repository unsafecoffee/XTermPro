package main

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"unicode/utf8"
)

// Store local temporary paths only in the native layer. Neither the remote
// file name nor renderer content can become an editor flag or executable.
type editSessions struct {
	mu       sync.Mutex
	files    map[string]scratchFile
	tempBase string
	launch   func(string) (bool, error)
	closed   bool
}
type scratchFile struct {
	root       *os.Root
	path, name string
}

func (f scratchFile) clean() {
	_ = f.root.Remove(f.name)
	_ = f.root.Close()
	_ = os.Remove(f.path)
}
func (m *editSessions) open(name, text string) (string, error) {
	if m.launch == nil {
		return "", errors.New("请在 Windows 桌面版中选择外部编辑器")
	}
	if len(text) > 1<<20 || strings.ContainsRune(text, 0) || !utf8.ValidString(text) {
		return "", errors.New("只支持 1 MB 以内的 UTF-8 文本")
	}
	ext := strings.ToLower(filepath.Ext(name))
	switch ext {
	case ".txt", ".log", ".conf", ".cfg", ".ini", ".toml", ".xml", ".yaml", ".yml", ".json", ".md", ".css", ".csv", ".properties":
	default:
		ext = ".txt"
	}
	dir, e := os.MkdirTemp(m.tempBase, "XTermPro-Edit-")
	if e != nil {
		return "", errors.New("无法创建编辑临时目录")
	}
	root, e := os.OpenRoot(dir)
	if e != nil {
		_ = os.Remove(dir)
		return "", errors.New("无法打开编辑临时目录")
	}
	s := scratchFile{root, dir, "document" + ext}
	kept := false
	defer func() {
		if !kept {
			s.clean()
		}
	}()
	f, e := root.OpenFile(s.name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if e != nil {
		return "", errors.New("无法创建临时副本")
	}
	_, e = f.WriteString(text)
	if c := f.Close(); e != nil || c != nil {
		return "", errors.New("无法写入临时副本")
	}
	var nonce [16]byte
	_, _ = rand.Read(nonce[:])
	id := hex.EncodeToString(nonce[:])
	if ok, e := m.launch(filepath.Join(dir, s.name)); !ok || e != nil {
		return "", e
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed || len(m.files) >= 12 {
		return "", errors.New("请先关闭已有的编辑标签")
	}
	if m.files == nil {
		m.files = make(map[string]scratchFile)
	}
	m.files[id] = s
	kept = true
	return id, nil
}
func (m *editSessions) read(id string) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	s, ok := m.files[id]
	if !ok {
		return "", errors.New("临时副本已失效")
	}
	st, err := s.root.Lstat(s.name)
	if err != nil || !st.Mode().IsRegular() || st.Size() > 1<<20 {
		return "", errors.New("请保存为 1 MB 以内的普通文件")
	}
	f, err := s.root.Open(s.name)
	if err != nil {
		return "", errors.New("无法打开临时副本，请确认已保存")
	}
	defer f.Close()
	current, err := f.Stat()
	if err != nil || !os.SameFile(st, current) {
		return "", errors.New("本地文件正在更新，请重试")
	}
	data, err := io.ReadAll(io.LimitReader(f, (1<<20)+1))
	if err != nil || int64(len(data)) != st.Size() || len(data) > 1<<20 || !utf8.Valid(data) || strings.ContainsRune(string(data), 0) {
		return "", errors.New("请保存为 1 MB 以内的 UTF-8 文本")
	}
	return strings.ReplaceAll(strings.TrimPrefix(string(data), "\ufeff"), "\r\n", "\n"), nil
}
func (m *editSessions) forget(id string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if f, ok := m.files[id]; ok {
		delete(m.files, id)
		f.clean()
	}
}
func (m *editSessions) shutdown() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.closed = true
	for id, f := range m.files {
		delete(m.files, id)
		f.clean()
	}
}
