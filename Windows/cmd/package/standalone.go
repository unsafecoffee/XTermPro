package main

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"debug/pe"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
	"github.com/unsafecoffee/XTermPro/windows/internal/fixed"
)

const standaloneTags = "desktop,production,wv2runtime.error"

func fileSHA256(path string) string {
	f, err := os.Open(path)
	check(err)
	defer f.Close()
	h := sha256.New()
	_, err = io.Copy(h, f)
	check(err)
	return fmt.Sprintf("%x", h.Sum(nil))
}

// Keep the common trial instructions, replacing the normal distribution's
// startup, update, and profile sections. Fail if those section markers change.
func standaloneHelp() []byte {
	intro := strings.NewReplacer("{{VERSION}}", core.Version, "{{RUNTIME}}", fixed.Version).Replace(string(read("installer/standalone.txt")))
	var out bytes.Buffer
	out.WriteString("\ufeff" + strings.TrimSpace(intro) + "\n\n")
	start, end := false, false
	for _, line := range strings.Split(strings.ReplaceAll(string(read("installer/README.txt")), "\r\n", "\n"), "\n") {
		if strings.HasSuffix(line, " 快速试用") {
			start = true
		}
		if !start {
			continue
		}
		switch {
		case strings.HasPrefix(line, "• 「设置 → 关于」可以手动查询"):
			continue
		case strings.HasPrefix(line, "1. 安装版双击"):
			line = "1. 完整解压，保留 Runtime 文件夹，打开 XTerm Pro.exe。"
		case strings.HasPrefix(line, "资料目录为 "):
			end = true
			line = "资料目录为程序旁的 Data。会话、密码、工作区、历史日志与本机恢复点由当前 Windows 用户的 DPAPI 保护。自定义图片副本、导出的日志文本和 CSV 为普通文件。"
		}
		out.WriteString(line + "\n")
	}
	if !start || !end || strings.Contains(out.String(), "%LOCALAPPDATA%") || strings.Contains(out.String(), "setup.exe") {
		panic("review standalone instructions")
	}
	return []byte(strings.ReplaceAll(strings.ReplaceAll(out.String(), "\r\n", "\n"), "\n", "\r\n"))
}

// Only package an authenticated, pinned fixed distribution, never an
// installed browser or arbitrary local directory. All CAB members stay intact.
func standalone(cab string) {
	if fileSHA256(cab) != fixed.CabinetSHA256 {
		panic("unexpected WebView2 cabinet SHA-256 for x64 " + fixed.Version)
	}
	cab, err := filepath.Abs(cab)
	check(err)
	tmp, err := os.MkdirTemp("out", "standalone-")
	check(err)
	defer os.RemoveAll(tmp)
	seven, err := exec.LookPath("7zz")
	if err != nil {
		seven, err = exec.LookPath("7z")
		check(err)
	}
	fmt.Println("Extracting Microsoft Fixed Version", fixed.Version)
	cmd := exec.Command(seven, "x", "-o"+tmp, cab)
	if output, err := cmd.CombinedOutput(); err != nil && cmd.ProcessState.ExitCode() != 1 {
		panic(string(output))
	}
	browser := filepath.Join(tmp, "Microsoft.WebView2.FixedVersionRuntime."+fixed.Version+".x64")
	check(fixed.Check(browser, true))
	check(fixed.Check(browser, false))
	env := target("amd64")
	app := filepath.Join(tmp, exe)
	run(env, "go", "build", "-trimpath", "-buildvcs=false", "-tags", standaloneTags, "-ldflags=-H windowsgui -s -w -X main.bundledVersion="+fixed.Version, "-o", app, ".")
	verifyPE(app, pe.IMAGE_FILE_MACHINE_AMD64)
	write(filepath.Join(tmp, "LICENSE.txt"), read("../LICENSE"))
	write(filepath.Join(tmp, "README.txt"), standaloneHelp())
	extra := fmt.Sprintf("\nMicrosoft Edge WebView2 Fixed Version Runtime %s x64\nCopyright Microsoft Corporation. All rights reserved.\nThe unmodified files in Runtime are governed by Microsoft's separate terms, not the XTerm Pro license.\nhttps://developer.microsoft.com/microsoft-edge/webview2/\nhttps://learn.microsoft.com/microsoft-edge/webview2/concepts/distribution\nMicrosoft includes third-party credits in Runtime. See show_third_party_software_licenses.bat.\nOriginal CAB SHA-256 %s\n", fixed.Version, fixed.CabinetSHA256)
	write(filepath.Join(tmp, "THIRD-PARTY.txt"), append(notices(env, standaloneTags), extra...))

	fmt.Println("Packaging XTerm Pro x64", core.Version)
	name := "XTerm-Pro-" + core.Version + "-windows-x64-standalone.zip"
	archive := filepath.Join(tmp, name)
	f, err := os.Create(archive)
	check(err)
	z := zip.NewWriter(f)
	date := time.Now().UTC()
	add := func(file, rel string) {
		h := &zip.FileHeader{Name: "XTerm Pro Portable/" + filepath.ToSlash(rel), Method: zip.Deflate}
		h.SetModTime(date)
		w, e := z.CreateHeader(h)
		check(e)
		src, e := os.Open(file)
		check(e)
		defer src.Close()
		_, e = io.Copy(w, src)
		check(e)
	}
	for _, entry := range names {
		add(filepath.Join(tmp, entry), entry)
	}
	check(filepath.WalkDir(browser, func(path string, d fs.DirEntry, e error) error {
		if e != nil || d.IsDir() {
			return e
		}
		rel, e := filepath.Rel(browser, path)
		if e != nil {
			return e
		}
		add(path, filepath.Join("Runtime", rel))
		return nil
	}))
	check(z.Close())
	check(f.Close())
	sum := fmt.Sprintf("%s  %s\n", fileSHA256(archive), name)
	check(os.Rename(archive, filepath.Join("out", name)))
	write("out/STANDALONE-SHA256.txt", []byte(sum))
	fmt.Print(sum)
}
