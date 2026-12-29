package core

import (
	"errors"
	"golang.org/x/sys/windows"
	"os"
	"path/filepath"
	"unsafe"
)

// DPAPI defaults to the current Windows user. Never request machine-wide scope.
type DPAPI struct{}

func (DPAPI) Seal(b []byte) ([]byte, error) { return dpapi(b, true) }
func (DPAPI) Open(b []byte) ([]byte, error) { return dpapi(b, false) }
func dpapi(b []byte, seal bool) ([]byte, error) {
	if len(b) == 0 || len(b) > maxStore {
		return nil, errors.New("无效的加密数据长度")
	}
	in := windows.DataBlob{Size: uint32(len(b)), Data: &b[0]}
	var out windows.DataBlob
	var err error
	if seal {
		err = windows.CryptProtectData(&in, nil, nil, 0, nil, windows.CRYPTPROTECT_UI_FORBIDDEN, &out)
	} else {
		err = windows.CryptUnprotectData(&in, nil, nil, 0, nil, windows.CRYPTPROTECT_UI_FORBIDDEN, &out)
	}
	if err != nil {
		return nil, err
	}
	defer windows.LocalFree(windows.Handle(uintptr(unsafe.Pointer(out.Data))))
	data := unsafe.Slice(out.Data, out.Size)
	defer clear(data)
	return append([]byte(nil), data...), nil
}

func installDownload(tmp, target string) error {
	a, err := windows.UTF16PtrFromString(tmp)
	if err != nil {
		return err
	}
	b, err := windows.UTF16PtrFromString(target)
	if err != nil {
		return err
	}
	return windows.MoveFile(a, b)
}

func shellCommand(name string) (string, []string, error) {
	root, err := windows.GetSystemDirectory()
	if err != nil {
		return "", nil, err
	}
	switch name {
	case "cmd":
		return filepath.Join(root, "cmd.exe"), []string{"/D"}, nil
	case "pwsh":
		p := filepath.Join(os.Getenv("ProgramFiles"), "PowerShell", "7", "pwsh.exe")
		if _, err := os.Stat(p); err != nil || !filepath.IsAbs(p) {
			return "", nil, errors.New("未找到 PowerShell 7，请改用 Windows PowerShell 或 CMD")
		}
		return p, []string{"-NoLogo"}, nil
	default:
		return filepath.Join(root, "WindowsPowerShell", "v1.0", "powershell.exe"), []string{"-NoLogo"}, nil
	}
}

func publishSelection(root *os.Root, dir, tmp, dst string, original os.FileInfo) error {
	st, e := os.Lstat(dir)
	if e != nil || !os.SameFile(original, st) {
		return stalePath
	}
	if e = ensureSubdir(root, filepath.ToSlash(filepath.Dir(dst))); e != nil {
		return e
	}
	return installDownload(filepath.Join(dir, tmp), filepath.Join(dir, dst))
}
