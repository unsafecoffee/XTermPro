package core

import (
	"archive/zip"
	"bytes"
	"encoding/csv"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"path"
	"slices"
	"strconv"
	"strings"
)

type HostChanges struct {
	Port       *int    `json:"port"`
	User       *string `json:"user"`
	Credential *string `json:"credential"`
	Tags       *string `json:"tags"`
	Group      *string `json:"group"`
}

func cleanGroup(value string) string {
	var parts []string
	for _, p := range strings.Split(value, "/") {
		if v := strings.TrimSpace(p); v != "" {
			parts = append(parts, v)
		}
	}
	return strings.Join(parts, " / ")
}
func (s *Store) Group(from, to string) error {
	from, to = cleanGroup(from), cleanGroup(to)
	if !validText(to) || (from == "" && to == "") {
		return errors.New("请填写有效的分组名称")
	}
	return s.change(func(d *state) error {
		var groups []string
		remap := func(name string) string {
			k := cleanGroup(name)
			if from != "" && (k == from || strings.HasPrefix(k, from+" / ")) {
				return cleanGroup(to + strings.TrimPrefix(k, from))
			}
			return name
		}
		for i, h := range d.Hosts {
			v := remap(h.Group)
			if !validText(v) {
				return errors.New("子分组名称过长")
			}
			d.Hosts[i].Group = v
		}
		for _, name := range append(slices.Clone(d.Groups), to) {
			v := remap(name)
			if name == to {
				v = to
			}
			if !validText(v) {
				return errors.New("子分组名称过长")
			}
			if v != "" && !slices.Contains(groups, v) {
				groups = append(groups, v)
			}
		}
		if len(groups) > 5000 {
			return errors.New("分组数量超出上限")
		}
		d.Groups = groups
		return nil
	})
}

// Commit the entire selection in one transaction. Independent passwords
// are bound to the original peer, login and authentication method.
func (s *Store) EditHosts(ids []string, c HostChanges) error {
	if len(ids) == 0 || len(ids) > 5000 {
		return errors.New("请先选择会话（最多 5000 个）")
	}
	chosen := map[string]bool{}
	for _, id := range ids {
		chosen[id] = true
	}
	return s.change(func(d *state) error {
		for i, old := range d.Hosts {
			if !chosen[old.ID] {
				continue
			}
			h := old
			if c.Group != nil {
				h.Group = cleanGroup(*c.Group)
			}
			if c.Tags != nil {
				h.Tags = strings.TrimSpace(*c.Tags)
			}
			if c.Port != nil {
				if *c.Port < 1 || *c.Port > 65535 {
					return errors.New("端口必须在 1 到 65535 之间")
				}
				h.Port = *c.Port
			}
			if c.Credential != nil {
				h.Credential = *c.Credential
				if h.Credential != "" {
					v, ok := d.cred(h.Credential)
					if !ok {
						return errors.New("公共凭据不存在")
					}
					h.User = v.User
					h.Key = ""
				}
			}
			if c.User != nil {
				if h.Credential != "" {
					return errors.New("要单独修改用户名，请同时选择独立登录")
				}
				h.User = *c.User
			}
			if e := h.normalize(); e != nil {
				return fmt.Errorf("%s · %w", old.Name, e)
			}
			if h.User == "" {
				return errors.New("用户名不能为空")
			}
			if !sameLogin(h, old) {
				delete(d.Secrets, h.ID)
				h.Saved = false
			}
			d.Hosts[i] = h
			delete(chosen, h.ID)
		}
		if len(chosen) > 0 {
			return errors.New("会话列表已变化，请重新选择")
		}
		return nil
	})
}

var aliases = map[string]string{
	"名称": "name", "会话名": "name", "会话名称": "name", "主机名": "name", "地址": "host", "主机": "host", "服务器": "host", "服务器地址": "host", "ip": "host", "ip地址": "host", "主机地址": "host", "端口": "port", "用户名": "user", "账号": "user", "用户": "user", "username": "user", "协议": "protocol", "分组": "group", "标签": "tags", "设备型号": "model", "型号": "model", "备注": "note", "机房": "room", "机柜": "rack", "编码": "encoding",
}

func columnName(s string) string {
	k := strings.TrimSpace(strings.ToLower(s))
	if v := aliases[k]; v != "" {
		return v
	}
	return k
}

var errSheet = errors.New("请使用有效的 .xlsx 文件，第一张工作表需包含表头和服务器数据")

type xText struct {
	Value string `xml:"t"`
	Runs  []struct {
		Text string `xml:"t"`
	} `xml:"r"`
}

func (x xText) value() string {
	var b strings.Builder
	b.WriteString(x.Value)
	for _, r := range x.Runs {
		b.WriteString(r.Text)
	}
	return b.String()
}

type xCell struct {
	Ref     string  `xml:"r,attr"`
	Type    string  `xml:"t,attr"`
	Value   string  `xml:"v"`
	Inline  xText   `xml:"is"`
	Formula *string `xml:"f"`
}

func excelColumn(ref string) int {
	n := 0
	for _, c := range ref {
		if c < 'A' || c > 'Z' {
			break
		}
		n = n*26 + int(c-'A'+1)
		if n > 256 {
			return -1
		}
	}
	return n - 1
}

// Read only bounded in-archive XML. Never evaluate formulas, resolve
// external workbook links, or extract paths onto disk.
func (s *Store) ImportExcel(data []byte) (int, error) {
	if len(data) > 4<<20 {
		return 0, errors.New("Excel 文件超过 4 MB")
	}
	z, e := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if e != nil || len(z.File) > 2048 {
		return 0, errSheet
	}
	files := map[string]*zip.File{}
	for _, f := range z.File {
		files[f.Name] = f
	}
	read := func(name string) (*xml.Decoder, error) {
		f := files[name]
		if f == nil || f.UncompressedSize64 > 16<<20 {
			return nil, errSheet
		}
		stream, e := f.Open()
		if e != nil {
			return nil, e
		}
		defer stream.Close()
		p, e := io.ReadAll(io.LimitReader(stream, (16<<20)+1))
		if e != nil || len(p) > 16<<20 {
			return nil, errSheet
		}
		return xml.NewDecoder(bytes.NewReader(p)), nil
	}
	sheet := "xl/worksheets/sheet1.xml"
	if files["xl/workbook.xml"] != nil && files["xl/_rels/workbook.xml.rels"] != nil {
		var w struct {
			Sheets []struct {
				ID string `xml:"id,attr"`
			} `xml:"sheets>sheet"`
		}
		var rel struct {
			R []struct {
				ID     string `xml:"Id,attr"`
				Target string `xml:"Target,attr"`
				Mode   string `xml:"TargetMode,attr"`
			} `xml:"Relationship"`
		}
		a, err := read("xl/workbook.xml")
		if err != nil || a.Decode(&w) != nil || len(w.Sheets) == 0 {
			return 0, errSheet
		}
		r, err := read("xl/_rels/workbook.xml.rels")
		if err != nil || r.Decode(&rel) != nil {
			return 0, errSheet
		}
		sheet = ""
		for _, v := range rel.R {
			if v.ID == w.Sheets[0].ID && v.Mode != "External" {
				sheet = path.Join("xl", v.Target)
				if strings.HasPrefix(v.Target, "/") {
					sheet = path.Clean(v.Target)[1:]
				}
				break
			}
		}
		if !strings.HasPrefix(sheet, "xl/worksheets/") {
			return 0, errSheet
		}
	}
	var shared []string
	if files["xl/sharedStrings.xml"] != nil {
		dec, err := read("xl/sharedStrings.xml")
		if err != nil {
			return 0, err
		}
		for {
			tok, err := dec.Token()
			if err == io.EOF {
				break
			}
			if err != nil {
				return 0, errSheet
			}
			if t, ok := tok.(xml.StartElement); ok && t.Name.Local == "si" {
				var x xText
				if len(shared) > 140000 || dec.DecodeElement(&x, &t) != nil {
					return 0, errSheet
				}
				shared = append(shared, x.value())
			}
		}
	}
	d, err := read(sheet)
	if err != nil {
		return 0, err
	}
	var b bytes.Buffer
	cw := csv.NewWriter(&b)
	width, rows := 0, 0
	for {
		tok, err := d.Token()
		if err == io.EOF {
			break
		}
		if err != nil {
			return 0, errSheet
		}
		t, ok := tok.(xml.StartElement)
		if !ok || t.Name.Local != "row" {
			continue
		}
		var fields struct {
			Cells []xCell `xml:"c"`
		}
		if d.DecodeElement(&fields, &t) != nil || len(fields.Cells) > 256 {
			return 0, errSheet
		}
		var cols [256]string
		last, filled := -1, 0
		for _, c := range fields.Cells {
			i := last + 1
			if c.Ref != "" {
				i = excelColumn(c.Ref)
			}
			if i < 0 || i >= len(cols) || i <= last {
				return 0, errSheet
			}
			last = i
			if c.Formula != nil {
				return 0, errors.New("为避免导入错误，请先把 Excel 公式粘贴为值")
			}
			v := c.Value
			switch c.Type {
			case "inlineStr":
				v = c.Inline.value()
			case "s":
				ix, err := strconv.Atoi(v)
				if err != nil || ix < 0 || ix >= len(shared) {
					return 0, errSheet
				}
				v = shared[ix]
			}
			if len(v) > 8192 {
				return 0, errSheet
			}
			if strings.TrimSpace(v) != "" {
				filled = i + 1
				cols[i] = v
			}
		}
		if filled == 0 {
			continue
		}
		if width == 0 {
			width = filled
		}
		rows++
		if rows > 5001 || b.Len() > 4<<20 {
			return 0, errors.New("表格超过 5000 行或内容过大")
		}
		if cw.Write(cols[:width]) != nil {
			return 0, errSheet
		}
	}
	cw.Flush()
	if rows < 2 || cw.Error() != nil {
		return 0, errSheet
	}
	return s.ImportCSV(b.Bytes())
}
