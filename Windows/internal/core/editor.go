package core

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"path"
	"strings"
	"time"
	"unicode/utf8"
)

const maxEditBytes = 1 << 20

var errEditType = errors.New("仅支持 1 MB 以内的 UTF-8 文本文件，请下载后编辑其他格式")
var errEditConflict = errors.New("远端文件已被修改，未覆盖。请复制保留你的改动，再重新打开文件")

type TextFile struct {
	Text     string `json:"text"`
	Revision string `json:"revision"`
	Ending   string `json:"ending"`
	BOM      bool   `json:"bom"`
}
type textBuffer struct{ bytes.Buffer }

func (b *textBuffer) Write(data []byte) (int, error) {
	if b.Len()+len(data) > maxEditBytes {
		return 0, errEditType
	}
	return b.Buffer.Write(data)
}
func parseDocument(data []byte) (TextFile, error) {
	if len(data) > maxEditBytes || !utf8.Valid(data) || bytes.IndexByte(data, 0) >= 0 {
		return TextFile{}, errEditType
	}
	hash := sha256.Sum256(data)
	raw := string(data)
	text := strings.TrimPrefix(raw, "\ufeff")
	end := "LF"
	switch {
	case strings.Contains(text, "\r\n"):
		end = "CRLF"
		if strings.ContainsAny(strings.ReplaceAll(text, "\r\n", ""), "\r\n") {
			end = "mixed"
		}
	case strings.Contains(text, "\r"):
		end = "mixed"
	}
	return TextFile{Text: strings.ReplaceAll(text, "\r\n", "\n"), BOM: raw != text, Ending: end, Revision: hex.EncodeToString(hash[:])}, nil
}
func (c fsClient) readText(ctx context.Context, name string) (TextFile, *Entry, error) {
	st, e := c.info(name)
	if e != nil {
		return TextFile{}, nil, e
	}
	if st == nil || st.Dir || st.Link || st.Size > maxEditBytes {
		return TextFile{}, nil, errEditType
	}
	var b textBuffer
	if _, e = c.readAt(ctx, name, 0, &b, nil); e != nil {
		return TextFile{}, nil, e
	}
	if int64(b.Len()) != st.Size {
		return TextFile{}, nil, errEditConflict
	}
	doc, e := parseDocument(b.Bytes())
	return doc, st, e
}
func (b *Broker) EditText(id, dir, name, revision, text string, save bool) (TextFile, error) {
	var result TextFile
	t, f, e := b.fileTab(id)
	if e != nil {
		return result, e
	}
	if !validDir(dir) || !validComponent(name) {
		return result, errors.New("路径无效")
	}
	target := path.Join(dir, name)
	ctx, cancel := context.WithTimeout(t.ctx, time.Minute)
	defer cancel()
	e = f.with(ctx, func(c fsClient) error {
		doc, st, e := c.readText(ctx, target)
		if e != nil {
			return e
		}
		if !save {
			result = doc
			return nil
		}
		if revision != doc.Revision {
			return errEditConflict
		}
		if doc.Ending == "mixed" {
			return errors.New("包含混合换行符，已只读打开，请下载后编辑")
		}
		text = strings.ReplaceAll(text, "\r\n", "\n")
		if doc.Ending == "CRLF" {
			text = strings.ReplaceAll(text, "\n", "\r\n")
		}
		if doc.BOM {
			text = "\ufeff" + text
		}
		result, e = parseDocument([]byte(text))
		if e != nil {
			return e
		}
		if result.Revision == doc.Revision {
			return nil
		}
		tmp := staged(target)
		defer c.removePart(tmp)
		if e = c.writeAt(ctx, tmp, 0, strings.NewReader(text), nil); e != nil {
			return e
		}
		hash, e := c.digest(ctx, tmp, int64(len(text)))
		if e != nil {
			return e
		}
		if hex.EncodeToString(hash) != result.Revision {
			return errDifferent
		}
		again, e := c.digest(ctx, target, st.Size)
		if e != nil {
			return e
		}
		if hex.EncodeToString(again) != doc.Revision {
			return errEditConflict
		}
		return c.publish(ctx, tmp, target, st)
	})
	return result, e
}
