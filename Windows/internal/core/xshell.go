package core

import (
	"bytes"
	"errors"
	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/encoding/unicode"
	"io"
	"io/fs"
	"os"
	"path"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

type XSession struct {
	File    string `json:"file"`
	Host    Host   `json:"host"`
	Problem string `json:"problem"`
}
type XImport struct {
	ID    string     `json:"id"`
	Items []XSession `json:"items"`
	until time.Time
}

func sessionText(v []byte) (string, error) {
	utfLE := bytes.HasPrefix(v, []byte{255, 254}) || bytes.HasPrefix(v, []byte{'[', 0})
	utfBE := bytes.HasPrefix(v, []byte{254, 255}) || bytes.HasPrefix(v, []byte{0, '['})
	var err error
	switch {
	case utfLE:
		v, err = unicode.UTF16(unicode.LittleEndian, unicode.UseBOM).NewDecoder().Bytes(v)
	case utfBE:
		v, err = unicode.UTF16(unicode.BigEndian, unicode.UseBOM).NewDecoder().Bytes(v)
	case !utf8.Valid(v):
		v, err = simplifiedchinese.GBK.NewDecoder().Bytes(v)
	}
	if err != nil || bytes.ContainsRune(v, 0) || bytes.ContainsRune(v, '�') {
		return "", errors.New("无法识别文本编码")
	}
	return strings.TrimPrefix(string(v), "\ufeff"), nil
}

// Only read non-secret address metadata in connection sections. Never
// import passwords, proxy settings, file references, or logon scripts.
func xSession(file string, data []byte) (Host, error) {
	text, e := sessionText(data)
	if e != nil {
		return Host{}, e
	}
	group := path.Dir(file)
	if group == "." {
		group = ""
	}
	h := Host{ID: newID(), Name: strings.TrimSuffix(path.Base(file), path.Ext(file)), Group: cleanGroup(group)}
	var section string
	for line := range strings.SplitSeq(strings.ReplaceAll(text, "\r", "\n"), "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "[") {
			section = strings.ToLower(strings.TrimSpace(strings.Trim(line, "[]")))
			continue
		}
		if section != "connection" && section != "connection:authentication" && section != "authentication" && section != "connection:ssh" {
			continue
		}
		key, val, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		key = strings.ToLower(strings.TrimSpace(key))
		val = strings.TrimSpace(val)
		if len(val) >= 2 && val[0] == '"' && val[len(val)-1] == '"' {
			val = val[1 : len(val)-1]
		}
		if key == "username" || key == "user name" || key == "user" {
			if val != "" {
				h.User = strings.Clone(val)
			}
			continue
		}
		if section != "connection" {
			continue
		}
		switch key {
		case "host", "hostname":
			h.Host = strings.Clone(val)
		case "protocol":
			h.Protocol = strings.ToLower(strings.TrimSpace(val))
			if h.Protocol == "ssh2" {
				h.Protocol = "ssh"
			}
		case "port":
			if val != "" {
				h.Port, e = strconv.Atoi(val)
				if e != nil || h.Port < 1 || h.Port > 65535 {
					return Host{}, errors.New("端口无效")
				}
			}
		}
	}
	if h.Host == "" {
		return Host{}, errors.New("缺少可读取的主机地址")
	}
	if h.Protocol == "" {
		return Host{}, errors.New("缺少协议，已跳过")
	}
	if err := h.normalize(); err != nil {
		return Host{}, err
	}
	return h, nil
}
func (s *Store) PreviewX(dir string) (*XImport, error) {
	root, e := os.OpenRoot(dir)
	if e != nil {
		return nil, errors.New("无法读取所选目录")
	}
	defer root.Close()
	preview := &XImport{ID: newID(), until: time.Now().Add(5 * time.Minute)}
	seen := map[string]bool{}
	key := func(h Host) string { return h.Protocol + "\x00" + h.Address() + "\x00" + h.User }
	for _, h := range s.Snapshot().Hosts {
		seen[key(h)] = true
	}
	budget := int64(96 << 20)
	walked := 0
	e = fs.WalkDir(root.FS(), ".", func(name string, d fs.DirEntry, err error) error {
		walked++
		if walked > 30000 || strings.Count(name, "/") > 64 || len(preview.Items) >= 5000 && strings.EqualFold(path.Ext(name), ".xsh") {
			return errors.New("所选目录过大，请分组导入，每次最多 5000 个会话")
		}
		if err != nil {
			if name == "." {
				return errors.New("读取目录失败")
			}
			preview.Items = append(preview.Items, XSession{File: name, Problem: "无法读取"})
			return nil
		}
		if d.IsDir() || !strings.EqualFold(path.Ext(name), ".xsh") {
			return nil
		}
		item := XSession{File: name}
		defer func() { preview.Items = append(preview.Items, item) }()
		info, e := d.Info()
		if e != nil || !info.Mode().IsRegular() {
			item.Problem = "跳过链接或特殊文件"
			return nil
		}
		if info.Size() > 2<<20 {
			item.Problem = "超过单文件 2 MiB"
			return nil
		}
		if info.Size() > budget {
			return errors.New("会话清单过大，请分组导入")
		}
		file, e := root.Open(name)
		if e != nil {
			item.Problem = "无法打开"
			return nil
		}
		defer file.Close()
		buf, e := io.ReadAll(io.LimitReader(file, info.Size()+1))
		defer clear(buf)
		if e != nil || int64(len(buf)) != info.Size() {
			item.Problem = "读取失败或文件已变化"
			return nil
		}
		budget -= int64(len(buf))
		h, e := xSession(name, buf)
		if e != nil {
			item.Problem = e.Error()
			return nil
		}
		item.Host = h
		if seen[key(h)] {
			item.Problem = "已存在或重复"
		} else {
			seen[key(h)] = true
		}
		return nil
	})
	if e != nil {
		return nil, e
	}
	if len(preview.Items) == 0 {
		return nil, errors.New("未发现 .xsh 会话，请选择包含会话文件的目录")
	}
	return preview, nil
}
func (x *XImport) Apply(s *Store, token string, ids []string, fallback string) (int, error) {
	if x == nil || x.ID != token || time.Now().After(x.until) {
		return 0, errors.New("预览已失效，请重新选择目录")
	}
	fallback = strings.TrimSpace(fallback)
	if !validUser(fallback) {
		return 0, errors.New("请检查用户名")
	}
	chosen := map[string]bool{}
	for _, id := range ids {
		chosen[id] = true
	}
	var entries []Host
	for _, i := range x.Items {
		h := i.Host
		if i.Problem != "" || !chosen[h.ID] {
			continue
		}
		delete(chosen, h.ID)
		if h.User == "" {
			h.User = fallback
		}
		if h.User != "" {
			entries = append(entries, h)
		}
	}
	if len(chosen) > 0 || len(entries) == 0 {
		return 0, errors.New("请先选择有效会话并补充用户名")
	}
	return s.mergeInventory(entries)
}
