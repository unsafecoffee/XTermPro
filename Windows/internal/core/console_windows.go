package core

import (
	"context"
	"fmt"
	"os"
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
)

func checkLine() string { return "set XTP_CHECK=CONPTY\r\necho XTP-%XTP_CHECK%-OK\r\nexit /b 0\r\n" }

// CheckPowerShell runs the built-in shell without any user startup files.
// Generate the Unicode marker in the child so input echo cannot pass the test.
func CheckPowerShell(ctx context.Context) error {
	name, args, err := shellCommand("powershell")
	if err != nil {
		return err
	}
	const command = "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8;[Console]::WriteLine('XTP-'+[char]0x4E2D+[char]0x6587+'-OK')"
	args = append(args, "-NoProfile", "-NonInteractive", "-Command", command)
	return checkConsole(ctx, name, args, "", "XTP-中文-OK")
}

var updateConsole = windows.NewLazySystemDLL("kernel32.dll").NewProc("UpdateProcThreadAttribute")

func openConsole(program string, args []string, home string, cols, rows int) (*console, error) {
	childIn, in, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	defer childIn.Close()
	out, childOut, err := os.Pipe()
	if err != nil {
		in.Close()
		return nil, err
	}
	defer childOut.Close()
	var h windows.Handle
	var mu sync.Mutex
	closePipes := func() {
		mu.Lock()
		defer mu.Unlock()
		if h != 0 {
			windows.ClosePseudoConsole(h)
			h = 0
		}
		_ = in.Close()
		_ = out.Close()
	}
	started := false
	defer func() {
		if !started {
			closePipes()
		}
	}()
	size := func(x, y int) windows.Coord { return windows.Coord{X: int16(x), Y: int16(y)} }
	if err = windows.CreatePseudoConsole(size(cols, rows), windows.Handle(childIn.Fd()), windows.Handle(childOut.Fd()), 0, &h); err != nil {
		return nil, fmt.Errorf("无法创建 Windows 伪控制台 · %w", err)
	}
	attr, err := windows.NewProcThreadAttributeList(1)
	if err != nil {
		return nil, err
	}
	defer attr.Delete()
	// Unlike other attributes HPCON is itself the value, not &h. Keep it a
	// uintptr throughout the Win32 call. It is not a Go heap pointer.
	ok, _, callErr := updateConsole.Call(uintptr(unsafe.Pointer(attr.List())), 0, windows.PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, uintptr(h), unsafe.Sizeof(h), 0, 0)
	if ok == 0 {
		return nil, callErr
	}
	si := windows.StartupInfoEx{ProcThreadAttributeList: attr.List()}
	si.Cb = uint32(unsafe.Sizeof(si))
	app, err := windows.UTF16PtrFromString(program)
	if err != nil {
		return nil, err
	}
	line, err := windows.UTF16PtrFromString(windows.ComposeCommandLine(append([]string{program}, args...)))
	if err != nil {
		return nil, err
	}
	dir, err := windows.UTF16PtrFromString(home)
	if err != nil {
		return nil, err
	}
	var pi windows.ProcessInformation
	if err = windows.CreateProcess(app, line, nil, nil, false, windows.EXTENDED_STARTUPINFO_PRESENT, nil, dir, &si.StartupInfo, &pi); err != nil {
		return nil, err
	}
	_ = windows.CloseHandle(pi.Thread)
	started = true
	return &console{in: in, out: out, close: closePipes, resize: func(x, y int) error {
		mu.Lock()
		defer mu.Unlock()
		if h == 0 {
			return os.ErrClosed
		}
		return windows.ResizePseudoConsole(h, size(x, y))
	}, wait: func() error {
		defer windows.CloseHandle(pi.Process)
		_, err := windows.WaitForSingleObject(pi.Process, windows.INFINITE)
		if err != nil {
			return err
		}
		var code uint32
		if err = windows.GetExitCodeProcess(pi.Process, &code); err != nil {
			return err
		}
		if code != 0 {
			return fmt.Errorf("终端进程退出，代码 %d", code)
		}
		return nil
	}}, nil
}
