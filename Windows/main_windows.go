//go:build windows && desktop

package main

import (
	"context"
	"embed"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
	"github.com/wailsapp/go-webview2/webviewloader"
	"github.com/wailsapp/wails/v2"
	"github.com/wailsapp/wails/v2/pkg/options"
	"github.com/wailsapp/wails/v2/pkg/options/assetserver"
	winopts "github.com/wailsapp/wails/v2/pkg/options/windows"
	wr "github.com/wailsapp/wails/v2/pkg/runtime"
	"golang.org/x/sys/windows"
)

//go:embed all:frontend/dist
var assets embed.FS

const title = "XTerm Pro"

type native struct {
	mu  sync.RWMutex
	ctx context.Context
}

func (n *native) context() context.Context { n.mu.RLock(); defer n.mu.RUnlock(); return n.ctx }
func (n *native) pick(kind string) ([]string, error) {
	opts := wr.OpenDialogOptions{Title: map[string]string{"files": "选择上传文件", "key": "选择 SSH 私钥", "csv": "导入服务器 CSV 或 Excel", "xtp": "选择 Mac 版 XTerm Pro 备份", "image": "选择终端背景"}[kind]}
	switch kind {
	case "files":
		return wr.OpenMultipleFilesDialog(n.context(), opts)
	case "folder", "destination", "panel":
		opts.Title = map[string]string{"panel": "选择本地面板的根目录", "folder": "选择要上传的目录", "destination": "选择下载目录的保存位置"}[kind]
		dir, err := wr.OpenDirectoryDialog(n.context(), opts)
		if dir == "" {
			return nil, err
		}
		return []string{dir}, err
	case "xtpw":
		opts.Title = "选择 Windows 版 XTerm Pro 加密备份"
		opts.Filters = []wr.FileFilter{{DisplayName: "XTerm Pro Windows", Pattern: "*.xtpw"}}
	case "xtp":
		opts.Filters = []wr.FileFilter{{DisplayName: "XTerm Pro", Pattern: "*.xtp"}}
	case "csv":
		opts.Title = "导入服务器清单"
		opts.Filters = []wr.FileFilter{{DisplayName: "Excel 或 CSV", Pattern: "*.xlsx;*.csv"}}
	case "image":
		opts.Filters = []wr.FileFilter{{DisplayName: "PNG / JPEG", Pattern: "*.png;*.jpg;*.jpeg"}}
	}
	name, err := wr.OpenFileDialog(n.context(), opts)
	if name == "" {
		return nil, err
	}
	return []string{name}, err
}
func (n *native) save(kind, suggestion string) (string, error) {
	opts := wr.SaveDialogOptions{Title: "另存为", DefaultFilename: suggestion}
	if kind == "backup" || kind == "backupWithPasswords" {
		opts.Title = "保存 Windows 加密备份"
		if kind == "backupWithPasswords" {
			opts.Title += "（含登录密码）"
		}
		opts.Filters = []wr.FileFilter{{DisplayName: "XTerm Pro Windows", Pattern: "*.xtpw"}}
	}
	if kind == "export" {
		opts.Filters = []wr.FileFilter{{DisplayName: "CSV", Pattern: "*.csv"}}
	}
	if kind == "saveText" {
		opts.Filters = []wr.FileFilter{{DisplayName: "Text", Pattern: "*.txt"}}
	}
	return wr.SaveFileDialog(n.context(), opts)
}

func message(s string, flags uint32) bool {
	body, _ := windows.UTF16PtrFromString(strings.ReplaceAll(s, "\x00", ""))
	caption, _ := windows.UTF16PtrFromString(title)
	var owner windows.HWND
	if fg := windows.GetForegroundWindow(); fg != 0 {
		var pid uint32
		_, _ = windows.GetWindowThreadProcessId(fg, &pid)
		if pid == uint32(os.Getpid()) {
			owner = fg
		}
	}
	answer, err := windows.MessageBox(owner, body, caption, flags|windows.MB_SETFOREGROUND)
	return err == nil && answer == 6 // IDYES
}

func (n *native) approveUpload(files []string, remote string) bool {
	var b strings.Builder
	fmt.Fprintf(&b, "确认将 %d 项内容上传到以下位置？\n%s\n", len(files), remote)
	for _, f := range files[:min(len(files), 8)] {
		b.WriteString("\n" + f)
	}
	if len(files) > 8 {
		b.WriteString("\n…")
	}
	return message(b.String(), windows.MB_YESNO|windows.MB_DEFBUTTON2|windows.MB_ICONQUESTION)
}

func main() {
	if len(os.Args) == 2 && os.Args[1] == "--self-test" {
		check()
		return
	}
	if err := start(); err != nil {
		message(err.Error(), windows.MB_ICONERROR)
	}
}
func start() error {
	base, err := os.UserCacheDir()
	if err != nil {
		return err
	}
	dir := filepath.Join(base, "XTerm Pro")
	store, err := core.OpenStore(dir, core.DPAPI{})
	if err != nil {
		return err
	}
	web, err := fs.Sub(assets, "frontend/dist")
	if err != nil {
		return err
	}
	ui := &native{}
	var warning string
	if e := store.FirstLaunch(); e != nil {
		warning = "未能自动创建升级恢复点，原资料已保留 · " + e.Error()
	}
	broker := core.NewBroker(store)
	self, err := os.Executable()
	if err != nil {
		return err
	}
	u := newUpdater(store, !strings.EqualFold(filepath.Clean(self), filepath.Join(base, "Programs", "XTerm Pro", "XTerm Pro.exe")))
	u.approve = func(version string) bool {
		return message(fmt.Sprintf("退出 XTerm Pro 并打开 %s 安装程序？\n将断开 %d 个活动会话，正在运行的任务和文件传输可能中断。\n安装包已与 GitHub 的 SHA-256 核对，预览版未使用代码签名。", version, broker.Count()), windows.MB_YESNO|windows.MB_DEFBUTTON2|windows.MB_ICONQUESTION)
	}
	u.quit = func() { go wr.Quit(ui.context()) }
	u.reveal = func(file string) error {
		root, err := windows.GetWindowsDirectory()
		if err != nil {
			return err
		}
		cmd := exec.Command(filepath.Join(root, "explorer.exe"), "/select,", file)
		if err = cmd.Start(); err != nil {
			return err
		}
		return cmd.Process.Release()
	}
	alerts := &alertIcon{}
	defer alerts.close()
	desk := &Desktop{notify: alerts.show, engine: broker, ui: ui, checkEnvironment: checkEnvironment, updates: u, startupWarning: warning}
	messages := winopts.DefaultMessages()
	messages.DownloadPage = "XTerm Pro 需要 Microsoft Edge WebView2 Runtime。是否打开微软官方下载页？请安装最新版后重新打开 XTerm Pro。\n运行库基线 "
	messages.MissingRequirements = "请安装或更新 WebView2 Runtime"
	messages.FailedToInstall = "请先安装 Microsoft Edge WebView2 Runtime，再重新打开 XTerm Pro。"
	messages.WebView2ProcessCrash = "WebView2 进程已退出，请重新打开应用。"
	err = wails.Run(&options.App{
		Title: title, Width: 1380, Height: 880, MinWidth: 920, MinHeight: 600, Frameless: true,
		BackgroundColour: options.NewRGB(13, 24, 38),
		AssetServer:      &assetserver.Options{Assets: web},
		OnStartup:        func(ctx context.Context) { ui.mu.Lock(); ui.ctx = ctx; ui.mu.Unlock() },
		OnBeforeClose: func(context.Context) bool {
			if u.pending.Load() {
				return false
			}
			count := broker.Count()
			if count == 0 || !store.Options().ConfirmClose {
				return false
			}
			return !message(fmt.Sprintf("退出并关闭 %d 个活动会话？\n正在运行的命令和文件传输将中断。", count), windows.MB_YESNO|windows.MB_ICONWARNING|windows.MB_DEFBUTTON2)
		},
		OnShutdown: func(context.Context) { broker.Shutdown() },
		SingleInstanceLock: &options.SingleInstanceLock{UniqueId: "cf519118-0456-4358-842e-9273a127e6ef", OnSecondInstanceLaunch: func(options.SecondInstanceData) {
			if ctx := ui.context(); ctx != nil {
				wr.WindowUnminimise(ctx)
				wr.WindowShow(ctx)
			}
		}},
		Bind:        []interface{}{desk},
		DragAndDrop: &options.DragAndDrop{EnableFileDrop: true, DisableWebViewDrop: false},
		Windows:     &winopts.Options{Messages: messages, WindowClassName: "XTermProDesktop", DisablePinchZoom: true, WebviewUserDataPath: filepath.Join(dir, "WebView2"), DLLSearchPaths: winopts.DLLSearchSystem32, ResizeDebounceMS: 16},
	})
	if err != nil || !u.pending.Load() {
		return err
	}
	file, e := u.verifiedPath()
	if e != nil {
		return e
	}
	cmd := exec.Command(file)
	cmd.Dir = filepath.Dir(file)
	if e = cmd.Start(); e != nil {
		return e
	}
	return cmd.Process.Release()
}

func checkEnvironment() (string, bool) {
	var lines []string
	failed := false
	result := func(name string, e error) {
		if e != nil {
			failed = true
			// Reports can be copied to the clipboard. Don't include files or
			// home directory paths in OS error messages.
			var pathErr *os.PathError
			if errors.As(e, &pathErr) {
				e = pathErr.Err
			}
			if errors.Is(e, context.DeadlineExceeded) {
				e = errors.New("检查超时")
			}
			lines = append(lines, name+"  ·  "+e.Error())
		} else {
			lines = append(lines, name+"  ·  通过")
		}
	}
	version, err := webviewloader.GetAvailableCoreWebView2BrowserVersionString("")
	if version == "" && err == nil {
		err = fmt.Errorf("请安装 Microsoft Edge WebView2 Runtime")
	}
	result("WebView2 "+version, err)
	protector := core.DPAPI{}
	b, e := protector.Seal([]byte("xterm-pro-check"))
	if e == nil {
		b, e = protector.Open(b)
		if e == nil && string(b) != "xterm-pro-check" {
			e = fmt.Errorf("读取结果异常")
		}
	}
	result("Windows DPAPI", e)
	result("会话和密码保存后重读", core.CheckProfile(protector))
	console := func(name string, run func(context.Context) error) {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		done := make(chan error, 1)
		go func() { done <- run(ctx) }()
		select {
		case e := <-done:
			result(name, e)
		case <-ctx.Done():
			result(name, ctx.Err())
		}
	}
	console("ConPTY / CMD", core.SelfCheck)
	console("ConPTY / Windows PowerShell 中文输出", core.CheckPowerShell)
	arch := runtime.GOARCH
	if arch == "amd64" {
		arch = "x64"
	}
	msg := fmt.Sprintf("XTerm Pro  %s  ·  %s  ·  Windows Build %d\n\n%s", core.Version, arch, windows.RtlGetVersion().BuildNumber, strings.Join(lines, "\n"))
	return msg, failed
}
func check() {
	msg, failed := checkEnvironment()
	if failed {
		message(msg, windows.MB_ICONWARNING)
		os.Exit(1)
	}
	message(msg, windows.MB_ICONINFORMATION)
}
