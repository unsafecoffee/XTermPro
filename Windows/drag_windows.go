//go:build windows

package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"runtime"
	"sync"
	"sync/atomic"
	"syscall"
	"unsafe"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
	"golang.org/x/sys/windows"
)

// Native Windows virtual-file drag source for WebView2. IDataObject exposes
// only FileGroupDescriptorW and indexed FileContents, never a server URL,
// local staging path or credentials. All callbacks run on the OLE apartment.
// https://learn.microsoft.com/windows/win32/shell/clipboard
var (
	oleDLL     = windows.NewLazySystemDLL("ole32.dll")
	dragUI     = windows.NewLazySystemDLL("user32.dll")
	dragKernel = windows.NewLazySystemDLL("kernel32.dll")
	dragEnum   = windows.NewLazySystemDLL("shell32.dll").NewProc("SHCreateStdEnumFmtEtc")
	dragActive sync.Mutex
	oleLive    sync.Map
)

const (
	oleNoInterface    = 0x80004002
	oleNotImplemented = 0x80004001
	olePointer        = 0x80004003
	oleBadFormat      = 0x80040064
	oleBadIndex       = 0x80040068
	oleAccessDenied   = 0x80030005
	oleReadFault      = 0x8003001e
	oleInvalidSeek    = 0x80030019
	oleDrop           = 0x40100
	oleCancel         = 0x40101
	oleDefaultCursor  = 0x40102
	iidData           = 0x10e
	iidSource         = 0x121
	iidStream         = 0xc
	mediumMemory      = 1
	mediumStream      = 4
)

type oleFormat struct {
	id     uint16
	device uintptr
	aspect uint32
	index  int32
	medium uint32
}
type oleMedium struct {
	kind         uint32
	value, owner uintptr
}
type oleStat struct {
	name            uintptr
	kind            uint32
	size            int64
	times           [3]windows.Filetime
	mode, locks     uint32
	cls             windows.GUID
	state, reserved uint32
}
type oleDrag struct {
	*dragSet
	descriptor, contents uint16
	dropped              atomic.Bool
}
type oleObject struct {
	table  *uintptr
	refs   atomic.Int32
	iid    uint32
	drag   *oleDrag
	reader *core.DragReader
}

func newOleObject(d *oleDrag, iid uint32, table []uintptr, reader *core.DragReader) *oleObject {
	x := &oleObject{table: &table[0], iid: iid, drag: d, reader: reader}
	x.refs.Store(1)
	// COM retains these pointers after a callback has returned.
	oleLive.Store(x, struct{}{})
	return x
}
func oleAdd(x *oleObject) uintptr { return uintptr(x.refs.Add(1)) }
func oleRelease(x *oleObject) uintptr {
	n := x.refs.Add(-1)
	if n == 0 {
		if x.reader != nil {
			_ = x.reader.Close()
		}
		oleLive.Delete(x)
	}
	return uintptr(n)
}
func oleQuery(x *oleObject, iid *windows.GUID, out **oleObject) uintptr {
	if out == nil || iid == nil {
		return olePointer
	}
	*out = nil
	base := windows.GUID{Data4: [8]byte{0xc0, 0, 0, 0, 0, 0, 0, 0x46}}
	seq := windows.GUID{Data1: 0x0c733a30, Data2: 0x2a1c, Data3: 0x11ce, Data4: [8]byte{0xad, 0xe5, 0, 0xaa, 0, 0x44, 0x77, 0x3d}}
	own := base
	own.Data1 = x.iid
	if *iid != base && *iid != own && !(x.iid == iidStream && *iid == seq) {
		return oleNoInterface
	}
	oleAdd(x)
	*out = x
	return 0
}
func oleTable(functions ...any) []uintptr {
	t := []uintptr{windows.NewCallback(oleQuery), windows.NewCallback(oleAdd), windows.NewCallback(oleRelease)}
	for _, f := range functions {
		t = append(t, windows.NewCallback(f))
	}
	return t
}

// Resolve system functions and register the COM vtables on the first drag.
var sourceTable = sync.OnceValue(func() []uintptr {
	return oleTable(func(x *oleObject, escape, keys uintptr) uintptr {
		if uint32(escape) != 0 || keys&2 != 0 {
			return oleCancel
		}
		if keys&1 == 0 {
			x.drag.dropped.Store(true)
			return oleDrop
		}
		return 0
	}, func(_, _ uintptr) uintptr { return oleDefaultCursor })
})

func descriptorMemory(items []dragItem) uintptr {
	// FILEGROUPDESCRIPTORW is packed, with a 4-byte count followed by an
	// array of FILEDESCRIPTORW. Field offsets are identical on x64/ARM64.
	type descriptor struct {
		flags       uint32
		class       windows.GUID
		size, point [2]int32
		attrs       uint32
		times       [3]windows.Filetime
		high, low   uint32
		name        [260]uint16
	}
	total := 4 + int(unsafe.Sizeof(descriptor{}))*len(items)
	buf := make([]byte, total)
	*(*uint32)(unsafe.Pointer(&buf[0])) = uint32(len(items))
	entries := unsafe.Slice((*descriptor)(unsafe.Pointer(&buf[4])), len(items))
	for i, item := range items {
		v := &entries[i]
		v.flags = 0x80000000 | 0x4000 | 4 // UNICODE, PROGRESSUI, ATTRIBUTES
		v.attrs = 0x10
		if item.reader != nil {
			v.flags |= 0x40
			v.attrs = 0x80
			v.high = uint32(item.reader.Size() >> 32)
			v.low = uint32(item.reader.Size())
		}
		copy(v.name[:], item.name)
	}
	h, _, _ := dragKernel.NewProc("GlobalAlloc").Call(0x42, uintptr(total))
	if h == 0 {
		return 0
	}
	ptr, _, _ := dragKernel.NewProc("GlobalLock").Call(h)
	if ptr == 0 {
		dragKernel.NewProc("GlobalFree").Call(h)
		return 0
	}
	dragKernel.NewProc("RtlMoveMemory").Call(ptr, uintptr(unsafe.Pointer(&buf[0])), uintptr(total))
	dragKernel.NewProc("GlobalUnlock").Call(h)
	return h
}
func queryFileData(x *oleObject, f *oleFormat) uintptr {
	if f == nil || f.aspect != 1 {
		return oleBadFormat
	}
	d := x.drag
	if f.id == d.descriptor && f.medium&mediumMemory != 0 {
		return 0
	}
	if f.id == d.contents && f.medium&mediumStream != 0 {
		if f.index < -1 || int(f.index) >= len(d.items) {
			return oleBadIndex
		}
		return 0
	}
	return oleBadFormat
}
func getFileData(x *oleObject, f *oleFormat, out *oleMedium) uintptr {
	if out == nil {
		return olePointer
	}
	*out = oleMedium{}
	if hr := queryFileData(x, f); hr != 0 {
		return hr
	}
	if _, err := x.drag.wait(); err != nil {
		return oleReadFault
	}
	if f.id == x.drag.descriptor {
		p := descriptorMemory(x.drag.items)
		if p == 0 {
			return 0x8007000e
		}
		*out = oleMedium{kind: mediumMemory, value: p}
		return 0
	}
	i := int(f.index)
	if i < 0 && len(x.drag.items) == 1 {
		i = 0
	}
	if i < 0 || x.drag.items[i].reader == nil {
		return oleBadIndex
	}
	stream := newOleObject(x.drag, iidStream, streamTable(), x.drag.items[i].reader.Clone())
	*out = oleMedium{kind: mediumStream, value: uintptr(unsafe.Pointer(stream))}
	return 0
}
func enumFileData(x *oleObject, direction uintptr, out *uintptr) uintptr {
	if out == nil {
		return olePointer
	}
	*out = 0
	if direction != 1 {
		return oleNotImplemented
	}
	items := []oleFormat{{id: x.drag.descriptor, aspect: 1, index: -1, medium: mediumMemory}, {id: x.drag.contents, aspect: 1, index: -1, medium: mediumStream}}
	hr, _, _ := dragEnum.Call(2, uintptr(unsafe.Pointer(&items[0])), uintptr(unsafe.Pointer(out)))
	return hr
}

var dataTable = sync.OnceValue(func() []uintptr {
	return oleTable(getFileData,
		func(_, _, _ uintptr) uintptr { return oleNotImplemented },
		queryFileData,
		func(_, _, _ uintptr) uintptr { return oleNotImplemented },
		func(_, _, _, _ uintptr) uintptr { return oleNotImplemented },
		enumFileData,
		func(_, _, _, _, _ uintptr) uintptr { return 0x80040003 },
		func(_, _ uintptr) uintptr { return 0x80040003 },
		func(_, _ uintptr) uintptr { return 0x80040003 })
})

func readFileStream(x *oleObject, p *byte, requested uintptr, n *uint32) uintptr {
	if n != nil {
		*n = 0
	}
	if !x.drag.dropped.Load() {
		return oleAccessDenied
	}
	size := int(uint32(requested))
	if size == 0 {
		return 0
	}
	if p == nil {
		return olePointer
	}
	// ReadFull discards the last error if it also fills the buffer. The
	// final FTP acknowledgement is required even for an exact-size read.
	dst := unsafe.Slice(p, size)
	for got := 0; got < size; {
		count, e := x.reader.Read(dst[got:])
		got += count
		if n != nil {
			*n = uint32(got)
		}
		if e == io.EOF {
			if cur, err := x.reader.Seek(0, io.SeekCurrent); err == nil && cur == x.reader.Size() {
				return 1
			}
		}
		if e != nil || count == 0 {
			return oleReadFault
		}
	}
	return 0
}
func seekFileStream(x *oleObject, off, origin uintptr, position *uint64) uintptr {
	pos, e := x.reader.Seek(int64(off), int(uint32(origin)))
	if e != nil {
		return oleInvalidSeek
	}
	if position != nil {
		*position = uint64(pos)
	}
	return 0
}

type writableCOM struct{ methods *[5]uintptr }

func copyFileStream(x *oleObject, to *writableCOM, count uintptr, read, written *uint64) uintptr {
	if to == nil {
		return olePointer
	}
	if !x.drag.dropped.Load() {
		return oleAccessDenied
	}
	if read != nil {
		*read = 0
	}
	if written != nil {
		*written = 0
	}
	buf := make([]byte, 64<<10)
	for count > 0 {
		n, e := x.reader.Read(buf[:min(count, uintptr(len(buf)))])
		if n > 0 {
			if read != nil {
				*read += uint64(n)
			}
			var done uint32
			hr, _, _ := syscall.SyscallN(to.methods[4], uintptr(unsafe.Pointer(to)), uintptr(unsafe.Pointer(&buf[0])), uintptr(n), uintptr(unsafe.Pointer(&done)))
			if written != nil {
				*written += uint64(done)
			}
			if int32(hr) < 0 {
				return hr
			}
			if int(done) != n {
				return 0x8003001d
			}
			count -= uintptr(n)
		}
		if e == io.EOF {
			return 1
		}
		if e != nil || n == 0 {
			return oleReadFault
		}
	}
	return 0
}
func cloneFileStream(x *oleObject, out **oleObject) uintptr {
	if out == nil {
		return olePointer
	}
	*out = newOleObject(x.drag, iidStream, unsafe.Slice(x.table, 14), x.reader.Clone())
	return 0
}

var streamTable = sync.OnceValue(func() []uintptr {
	return oleTable(readFileStream,
		func(_, _, _, _ uintptr) uintptr { return oleAccessDenied },
		seekFileStream, func(_, _ uintptr) uintptr { return oleAccessDenied },
		copyFileStream, func(_, _ uintptr) uintptr { return 0 },
		func(_ uintptr) uintptr { return oleNotImplemented },
		func(_, _, _, _ uintptr) uintptr { return oleNotImplemented },
		func(_, _, _, _ uintptr) uintptr { return oleNotImplemented },
		func(x *oleObject, out *oleStat, _ uintptr) uintptr {
			if out == nil {
				return olePointer
			}
			*out = oleStat{kind: 2, size: x.reader.Size()}
			return 0
		}, cloneFileStream)
})

func (a *Desktop) dragOut(dir string, rows []core.FilterRow) error {
	if !dragActive.TryLock() {
		return errors.New("另一次拖放尚未结束")
	}
	defer dragActive.Unlock()
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	pressed, _, _ := dragUI.NewProc("GetAsyncKeyState").Call(1)
	if pressed&0x8000 == 0 {
		return errors.New("拖动时请按住鼠标左键")
	}
	hr, _, _ := oleDLL.NewProc("OleInitialize").Call(0)
	if int32(hr) < 0 {
		return fmt.Errorf("无法启动 Windows 拖放 (%08x)", uint32(hr))
	}
	defer oleDLL.NewProc("OleUninitialize").Call()
	register := func(name string) uint16 {
		p, _ := windows.UTF16PtrFromString(name)
		id, _, _ := dragUI.NewProc("RegisterClipboardFormatW").Call(uintptr(unsafe.Pointer(p)))
		return uint16(id)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	set, err := dragManifest(ctx, a.engine, dir, rows)
	if err != nil {
		return err
	}
	d := &oleDrag{dragSet: set, descriptor: register("FileGroupDescriptorW"), contents: register("FileContents")}
	if d.descriptor == 0 || d.contents == 0 {
		return errors.New("无法注册拖放格式")
	}
	source := newOleObject(d, iidSource, sourceTable(), nil)
	defer oleRelease(source)
	data := newOleObject(d, iidData, dataTable(), nil)
	defer oleRelease(data)
	var effect uint32
	hr, _, _ = oleDLL.NewProc("DoDragDrop").Call(uintptr(unsafe.Pointer(data)), uintptr(unsafe.Pointer(source)), 1, uintptr(unsafe.Pointer(&effect)))
	if d.dropped.Load() {
		if _, err := d.wait(); err != nil {
			return fmt.Errorf("未能核对远端文件，请刷新后重试或使用下载按钮 · %w", err)
		}
	}
	if int32(hr) < 0 {
		return fmt.Errorf("Windows 拖放失败 (%08x)，可用下载按钮重试", uint32(hr))
	}
	return nil
}
