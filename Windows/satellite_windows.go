//go:build windows && desktop

package main

import (
	"context"
	"errors"
	"github.com/wailsapp/wails/v2"
	"github.com/wailsapp/wails/v2/pkg/options"
	"github.com/wailsapp/wails/v2/pkg/options/assetserver"
	winopts "github.com/wailsapp/wails/v2/pkg/options/windows"
	wr "github.com/wailsapp/wails/v2/pkg/runtime"
	"golang.org/x/sys/windows"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"time"
	"unsafe"
)

func launchWindow() (*windowPeer, error) {
	self, err := os.Executable()
	if err != nil {
		return nil, err
	}
	childIn, send, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	defer childIn.Close()
	recv, childOut, err := os.Pipe()
	if err != nil {
		send.Close()
		return nil, err
	}
	defer childOut.Close()
	cmd := exec.Command(self, "--terminal-window")
	cmd.Stdin, cmd.Stdout = childIn, childOut
	if err = cmd.Start(); err != nil {
		send.Close()
		recv.Close()
		return nil, err
	}
	done := make(chan struct{})
	go func() { _ = cmd.Wait(); close(done) }()
	stop := func() {
		go func() {
			select {
			case <-done:
			case <-time.After(2200 * time.Millisecond):
				_ = cmd.Process.Kill()
			}
		}()
		_ = send.Close()
		_ = recv.Close()
	}
	return &windowPeer{input: recv, output: send, stop: stop}, nil
}

// Coordinates are fractions of the main client area in the calling
// process's DPI context, not screen pixels from another monitor.
func mainDropPosition() (float64, float64, bool) {
	user := windows.NewLazySystemDLL("user32.dll")
	class, _ := windows.UTF16PtrFromString("XTermProDesktop")
	hwnd, _, _ := user.NewProc("FindWindowW").Call(uintptr(unsafe.Pointer(class)), 0)
	var pid uint32
	if hwnd == 0 {
		return 0, 0, false
	}
	_, _ = windows.GetWindowThreadProcessId(windows.HWND(hwnd), &pid)
	if pid != uint32(os.Getpid()) {
		return 0, 0, false
	}
	if v, _, _ := user.NewProc("IsIconic").Call(hwnd); v != 0 {
		return 0, 0, false
	}
	var pt [2]int32
	var rect [4]int32
	if v, _, _ := user.NewProc("GetCursorPos").Call(uintptr(unsafe.Pointer(&pt))); v == 0 {
		return 0, 0, false
	}
	if v, _, _ := user.NewProc("ScreenToClient").Call(hwnd, uintptr(unsafe.Pointer(&pt))); v == 0 {
		return 0, 0, false
	}
	if v, _, _ := user.NewProc("GetClientRect").Call(hwnd, uintptr(unsafe.Pointer(&rect))); v == 0 {
		return 0, 0, false
	}
	if pt[0] < 0 || pt[1] < 0 || pt[0] >= rect[2] || pt[1] >= rect[3] {
		return 0, 0, false
	}
	return float64(pt[0]) / float64(rect[2]), float64(pt[1]) / float64(rect[3]), true
}

func satelliteWindow() error {
	in, out := os.Stdin, os.Stdout
	os.Stdout = os.Stderr
	for _, f := range []*os.File{in, out} {
		handle := windows.Handle(f.Fd())
		kind, e := windows.GetFileType(handle)
		if e != nil || kind != windows.FILE_TYPE_PIPE {
			return errors.New("独立窗口需要从主窗口打开")
		}
		if err := windows.SetHandleInformation(handle, windows.HANDLE_FLAG_INHERIT, 0); err != nil {
			return err
		}
	}
	s := newSatellite(in, out)
	base, err := os.UserCacheDir()
	if err != nil {
		return err
	}
	web, err := fs.Sub(assets, "frontend/dist")
	if err != nil {
		return err
	}
	return wails.Run(&options.App{
		Title: title + " · 独立终端", Width: 960, Height: 640, MinWidth: 430, MinHeight: 280,
		BackgroundColour: options.NewRGB(13, 24, 38),
		Bind:             []interface{}{s},
		OnDomReady:       func(ctx context.Context) { go func() { <-s.done; wr.Quit(ctx) }() },
		AssetServer:      &assetserver.Options{Assets: web},
		Windows:          &winopts.Options{WindowClassName: "XTermProTerminalView", DisablePinchZoom: true, WebviewUserDataPath: filepath.Join(base, "XTerm Pro", "WebView2"), DLLSearchPaths: winopts.DLLSearchSystem32, ResizeDebounceMS: 16},
	})
}
