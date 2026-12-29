package main

import (
	"context"
	"errors"
	"path"
	"strings"
	"unicode/utf16"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

// FILEGROUPDESCRIPTORW uses a DWORD count followed by 592-byte, packed
// descriptors. Directory entries must precede their children. Names are
// relative and must fit the Windows Shell buffer including its terminator.
type dragItem struct {
	name   []uint16
	reader *core.DragReader
}

// Start OLE immediately even over a slow connection. Only GetData needs
// to wait for the metadata. QueryGetData can use the immutable item count.
type dragSet struct {
	items []dragItem
	ready chan struct{}
	err   error
}

func (d *dragSet) wait() ([]dragItem, error) {
	<-d.ready
	return d.items, d.err
}

func dragManifest(ctx context.Context, b *core.Broker, dir string, rows []core.FilterRow) (*dragSet, error) {
	if len(rows) < 1 || len(rows) > 4096 {
		return nil, errors.New("请拖动 1 至 4096 个文件，更多文件可使用下载按钮")
	}
	var items []dragItem
	seen := map[string]string{}
	files := make([]int, 0, len(rows))
	add := func(p string, directory bool) error {
		key := strings.ToLower(p)
		if prior, ok := seen[key]; ok {
			if directory && p == prior {
				return nil
			}
			return errors.New("存在 Windows 同名路径，请分开拖放")
		}
		if directory {
			seen[key] = p
		} else {
			seen[key] = ""
			files = append(files, len(items))
		}
		name := utf16.Encode([]rune(strings.ReplaceAll(p, "/", "\\")))
		if len(name) > 259 || len(items) >= 8192 {
			return errors.New("路径过长或文件过多，请使用下载按钮")
		}
		items = append(items, dragItem{name: name})
		return nil
	}
	for _, row := range rows {
		name := row.OutputPath()
		parts := strings.Split(name, "/")
		sub := ""
		for _, component := range parts[:len(parts)-1] {
			sub = path.Join(sub, component)
			if e := add(sub, true); e != nil {
				return nil, e
			}
		}
		if e := add(name, false); e != nil {
			return nil, e
		}
	}
	d := &dragSet{items: items, ready: make(chan struct{})}
	go func() {
		defer close(d.ready)
		readers, err := b.DragReaders(ctx, dir, rows)
		if err != nil {
			d.err = err
			return
		}
		for i, index := range files {
			items[index].reader = readers[i]
		}
	}()
	return d, nil
}
