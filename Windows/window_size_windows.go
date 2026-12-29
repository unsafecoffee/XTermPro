//go:build windows && desktop

package main

import (
	"unsafe"

	"github.com/wailsapp/wails/v2/pkg/options"
	"golang.org/x/sys/windows"
)

var windowAPI = windows.NewLazySystemDLL("user32.dll")

func mainHandle() uintptr {
	class, _ := windows.UTF16PtrFromString(desktopClass())
	hwnd, _, _ := windowAPI.NewProc("FindWindowW").Call(uintptr(unsafe.Pointer(class)), 0)
	var pid uint32
	if hwnd != 0 {
		_, _ = windows.GetWindowThreadProcessId(windows.HWND(hwnd), &pid)
	}
	if pid != windows.GetCurrentProcessId() {
		return 0
	}
	return hwnd
}

func startupWindow(dir string) (windowSize, windowSize, options.WindowStartState) {
	// Wails sizes the initial window in DIPs. SPI_GETWORKAREA returns
	// the primary monitor work area in physical pixels without the taskbar.
	var area windows.Rect
	const spiGetWorkArea = 0x30
	windowAPI.NewProc("SystemParametersInfoW").Call(spiGetWorkArea, 0, uintptr(unsafe.Pointer(&area)), 0)
	dpi, _, _ := windowAPI.NewProc("GetDpiForSystem").Call()
	size, minimum := initialSize(logicalPixels(area.Right-area.Left, dpi), logicalPixels(area.Bottom-area.Top, dpi), readWindowSize(dir))
	state := options.Normal
	if size.Maximized {
		state = options.Maximised
	}
	return size, minimum, state
}

// Capture the normal frame only after exit is confirmed. No disk writes on
// resize and no maximized screen dimensions replacing the restored size.
func rememberWindow(dir string) {
	hwnd := mainHandle()
	if hwnd == 0 {
		return
	}
	var pos struct { // WINDOWPLACEMENT
		Length, Flags, ShowCmd uint32
		Min, Max               [2]int32
		Normal                 windows.Rect
	}
	pos.Length = uint32(unsafe.Sizeof(pos))
	if ok, _, _ := windowAPI.NewProc("GetWindowPlacement").Call(hwnd, uintptr(unsafe.Pointer(&pos))); ok == 0 {
		return
	}
	dpi, _, _ := windowAPI.NewProc("GetDpiForWindow").Call(hwnd)
	_ = saveWindowSize(dir, windowSize{
		Width:     logicalPixels(pos.Normal.Right-pos.Normal.Left, dpi),
		Height:    logicalPixels(pos.Normal.Bottom-pos.Normal.Top, dpi),
		Maximized: pos.ShowCmd == windows.SW_SHOWMAXIMIZED,
	})
}
