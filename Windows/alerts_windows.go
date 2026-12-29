//go:build windows && desktop

package main

import (
	"errors"
	"sync"
	"time"
	"unicode/utf16"
	"unsafe"

	"golang.org/x/sys/windows"
)

// NOTIFYICONDATAW for 64-bit Windows. Use a temporary notification-area
// icon owned by our main window. No child process or registry entries.
type alertData struct {
	size               uint32
	hwnd               windows.HWND
	id, flags, message uint32
	icon               uintptr
	tip                [128]uint16
	state, mask        uint32
	text               [256]uint16
	version            uint32
	title              [64]uint16
	kind               uint32
	guid               windows.GUID
	balloon            uintptr
}
type alertIcon struct {
	mu     sync.Mutex
	data   alertData
	timer  *time.Timer
	serial int
}

var notifyIconProc = windows.NewLazySystemDLL("shell32.dll").NewProc("Shell_NotifyIconW")

func (a *alertIcon) call(code uintptr) bool {
	r, _, _ := notifyIconProc.Call(code, uintptr(unsafe.Pointer(&a.data)))
	return r != 0
}
func (a *alertIcon) show(msg string) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	user := windows.NewLazySystemDLL("user32.dll")
	name, _ := windows.UTF16PtrFromString("XTermProDesktop")
	w, _, _ := user.NewProc("FindWindowW").Call(uintptr(unsafe.Pointer(name)), 0)
	var pid uint32
	if _, err := windows.GetWindowThreadProcessId(windows.HWND(w), &pid); w == 0 || err != nil || pid != windows.GetCurrentProcessId() {
		return errors.New("未找到通知窗口")
	}
	icon, _, _ := user.NewProc("LoadIconW").Call(0, 32515)
	a.data = alertData{size: uint32(unsafe.Sizeof(a.data)), hwnd: windows.HWND(w), id: 0x5854, flags: 2 | 4 | 16, icon: icon, kind: 2}
	copy(a.data.tip[:], utf16.Encode([]rune("XTerm Pro")))
	copy(a.data.title[:], utf16.Encode([]rune("XTerm Pro · 监控告警")))
	text := utf16.Encode([]rune(msg))
	if len(text) > 255 {
		text = text[:254]
		if text[253] >= 0xD800 && text[253] <= 0xDBFF {
			text = text[:253]
		}
		text = append(text, '…')
	}
	copy(a.data.text[:], text)
	if !a.call(1) && !a.call(0) {
		return errors.New("Windows 通知不可用")
	}
	a.serial++
	gen := a.serial
	if a.timer != nil {
		a.timer.Stop()
	}
	a.timer = time.AfterFunc(40*time.Second, func() {
		a.mu.Lock()
		defer a.mu.Unlock()
		if a.serial == gen {
			a.remove()
		}
	})
	return nil
}
func (a *alertIcon) remove() {
	if a.timer != nil {
		a.timer.Stop()
		a.timer = nil
		a.call(2)
	}
}
func (a *alertIcon) close() { a.mu.Lock(); defer a.mu.Unlock(); a.remove() }
