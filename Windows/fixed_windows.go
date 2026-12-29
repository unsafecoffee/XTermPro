//go:build windows && desktop

package main

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"unsafe"

	"github.com/unsafecoffee/XTermPro/windows/internal/fixed"
	"github.com/wailsapp/go-webview2/webviewloader"
	"golang.org/x/sys/windows"
)

var errRuntimeAccess = errors.New("无法确认内置 WebView2 目录的沙盒权限。请使用本机个人目录。若设备由单位管理，请联系管理员。")

func (p clientLayout) inspectRuntime(full bool) error {
	if runtime.GOARCH != "amd64" || p.browser == "" {
		return errors.New(fixed.Invalid)
	}
	volume, err := windows.UTF16PtrFromString(filepath.VolumeName(p.browser) + string(os.PathSeparator))
	if err != nil || windows.GetDriveType(volume) == windows.DRIVE_REMOTE {
		return errors.New("请将完整绿色版解压到本机个人目录，内置 WebView2 不支持网络位置")
	}
	if e := fixed.Check(p.browser, full); e != nil {
		return e
	}
	version, err := webviewloader.GetAvailableCoreWebView2BrowserVersionString(p.browser)
	if err != nil || version != fixed.Version {
		return errors.New(fixed.Invalid)
	}
	return nil
}

// Microsoft requires two inherited RX grants for the renderer's AppContainer
// on Windows 10 with Fixed Version >= 120. The read-only self-test and child
// windows never request a write handle. No policy, system component, or data
// directory is changed. Do not fall back to disabling the browser sandbox.
// https://learn.microsoft.com/microsoft-edge/webview2/concepts/distribution#the-fixed-version-runtime-distribution-mode
func (p clientLayout) prepareRuntime(parent bool) (bool, error) {
	if p.browser == "" {
		return true, nil
	}
	if err := p.inspectRuntime(false); err != nil {
		return false, err
	}
	ready, err := p.sandboxReady()
	if err != nil || ready {
		return ready, err
	}
	if !parent {
		return false, errRuntimeAccess
	}
	if !message("Windows 10 需要允许应用沙盒读取并执行内置 WebView2 文件。\n\n仅为以下 Runtime 文件夹及其内容向“所有应用程序包”和“所有受限制的应用程序包”添加读取和执行权限。不会授予写入权限，也不会修改 Data、安装组件或请求管理员权限。\n\n"+p.browser+"\n\n请仅在单位允许时选择“是”。选择“否”将退出。", windows.MB_YESNO|windows.MB_ICONQUESTION|windows.MB_DEFBUTTON2) {
		return false, nil
	}
	if err := p.grantRuntimeRead(); err != nil {
		return false, err
	}
	ready, err = p.sandboxReady()
	if err != nil || !ready {
		return false, errRuntimeAccess
	}
	return true, nil
}

func (p clientLayout) sandboxReady() (bool, error) {
	if windows.RtlGetVersion().BuildNumber >= 22000 {
		return true, nil
	}
	sd, err := windows.GetNamedSecurityInfo(p.browser, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		return false, errRuntimeAccess
	}
	missing, _, err := runtimeGrants(sd)
	return len(missing) == 0, err
}

const (
	readExecute = windows.FILE_GENERIC_READ | windows.FILE_GENERIC_EXECUTE
	inheritRX   = windows.OBJECT_INHERIT_ACE | windows.CONTAINER_INHERIT_ACE
)

// Refuse to merge into a directory with a deny rule. Existing grants are
// preserved, and a second launch must not write permissions again.
func runtimeGrants(sd *windows.SECURITY_DESCRIPTOR) ([]windows.EXPLICIT_ACCESS, *windows.ACL, error) {
	acl, _, err := sd.DACL()
	if err != nil || acl == nil {
		return nil, nil, errRuntimeAccess
	}
	have := make(map[string]bool)
	for i := uint32(0); i < uint32(acl.AceCount); i++ {
		var a *windows.ACCESS_ALLOWED_ACE
		if windows.GetAce(acl, i, &a) != nil || a == nil || a.Header.AceType != windows.ACCESS_ALLOWED_ACE_TYPE {
			return nil, nil, errRuntimeAccess
		}
		flags := a.Header.AceFlags
		if flags&inheritRX == inheritRX && flags&(windows.INHERIT_ONLY_ACE|windows.NO_PROPAGATE_INHERIT_ACE) == 0 && a.Mask&readExecute == readExecute {
			have[(*windows.SID)(unsafe.Pointer(&a.SidStart)).String()] = true
		}
	}
	var entries []windows.EXPLICIT_ACCESS
	for _, id := range []string{"S-1-15-2-1", "S-1-15-2-2"} {
		if have[id] {
			continue
		}
		sid, err := windows.StringToSid(id)
		if err != nil {
			return nil, nil, errRuntimeAccess
		}
		entries = append(entries, windows.EXPLICIT_ACCESS{AccessPermissions: readExecute, AccessMode: windows.GRANT_ACCESS, Inheritance: inheritRX,
			Trustee: windows.TRUSTEE{TrusteeForm: windows.TRUSTEE_IS_SID, TrusteeType: windows.TRUSTEE_IS_WELL_KNOWN_GROUP, TrusteeValue: windows.TrusteeValueFromSID(sid)}})
	}
	return entries, acl, nil
}

func (p clientLayout) grantRuntimeRead() error {
	name, err := windows.UTF16PtrFromString(p.browser)
	if err != nil || filepath.Base(p.browser) != "Runtime" {
		return errRuntimeAccess
	}
	// Re-read the descriptor under a handle which disallows renaming the
	// directory, and validate all contents after confirmation, before writing.
	h, err := windows.CreateFile(name, windows.READ_CONTROL|windows.WRITE_DAC, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_BACKUP_SEMANTICS|windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return errRuntimeAccess
	}
	defer windows.CloseHandle(h)
	var fileInfo windows.ByHandleFileInformation
	if windows.GetFileInformationByHandle(h, &fileInfo) != nil || fileInfo.FileAttributes&(windows.FILE_ATTRIBUTE_DIRECTORY|windows.FILE_ATTRIBUTE_REPARSE_POINT) != windows.FILE_ATTRIBUTE_DIRECTORY {
		return errRuntimeAccess
	}
	if err := fixed.Check(p.browser, true); err != nil {
		return err
	}
	sd, err := windows.GetSecurityInfo(h, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		return errRuntimeAccess
	}
	entries, acl, err := runtimeGrants(sd)
	if err != nil || len(entries) == 0 {
		return err
	}
	merged, err := windows.ACLFromEntries(entries, acl)
	if err != nil || windows.SetSecurityInfo(h, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION, nil, nil, merged, nil) != nil {
		return errRuntimeAccess
	}
	return nil
}
