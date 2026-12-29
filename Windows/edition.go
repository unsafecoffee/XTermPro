package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/unsafecoffee/XTermPro/windows/internal/fixed"
)

// Only the standalone packaging command sets this link-time value. An adjacent
// Runtime folder must never change how an existing installation starts.
var bundledVersion string

type clientLayout struct {
	data, browser, instance string
	portable                bool
}

func desktopClass() string {
	if bundledVersion != "" {
		return "XTermProStandalone"
	}
	return "XTermProDesktop"
}

func localLayout() (clientLayout, error) {
	self, err := os.Executable()
	if err != nil {
		return clientLayout{}, err
	}
	return layoutFor(self, bundledVersion, os.UserCacheDir)
}

func layoutFor(self, version string, cache func() (string, error)) (clientLayout, error) {
	if version != "" {
		if version != fixed.Version {
			return clientLayout{}, errors.New(fixed.Invalid)
		}
		root := filepath.Dir(self)
		if !filepath.IsAbs(root) || strings.HasPrefix(root, "\\\\") || strings.HasPrefix(root, "//") {
			return clientLayout{}, errors.New("请将完整绿色版解压到本机的个人可写文件夹")
		}
		return clientLayout{
			data: filepath.Join(root, "Data"), browser: filepath.Join(root, "Runtime"),
			instance: "47f00350-22cf-42c8-b5b0-1b47527bd91c", portable: true,
		}, nil
	}
	base, err := cache()
	if err != nil {
		return clientLayout{}, err
	}
	installed := filepath.Join(base, "Programs", "XTerm Pro", "XTerm Pro.exe")
	return clientLayout{data: filepath.Join(base, "XTerm Pro"), instance: "cf519118-0456-4358-842e-9273a127e6ef", portable: !strings.EqualFold(filepath.Clean(self), installed)}, nil
}

func (p clientLayout) webData() string { return filepath.Join(p.data, "WebView2") }

// Never follow a relocated Data directory into another edition's profile.
// A read-only ZIP preview or locked-down directory must fail visibly.
func (p clientLayout) prepareData() error {
	if p.browser == "" {
		return nil
	}
	invalid := errors.New("完整绿色版需要可写的本机 Data 文件夹。请先完整解压到个人目录，不要从压缩包、网络盘或只读位置启动。")
	for _, dir := range []string{p.data, p.webData()} {
		if err := os.Mkdir(dir, 0700); err != nil && !os.IsExist(err) {
			return invalid
		}
		info, err := os.Lstat(dir)
		if err != nil || !info.IsDir() || !fixed.Plain(info) {
			return invalid
		}
		f, err := os.CreateTemp(dir, ".write-check-*")
		if err != nil {
			return invalid
		}
		closeErr := f.Close()
		if err := os.Remove(f.Name()); err != nil || closeErr != nil {
			return invalid
		}
	}
	return nil
}
