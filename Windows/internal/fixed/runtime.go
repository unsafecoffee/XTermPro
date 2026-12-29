// Package fixed validates the unmodified Microsoft x64 Fixed Version payload.
// The packager and client use the same pins. Do not discover runtimes by
// probing the current working directory or a machine-wide installation.
package fixed

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
)

const (
	Version       = "159.0.4402.78"
	CabinetSHA256 = "d54077f554cd2c9091184320396a4264dc21507c21c5985b487287ab9840682a"
	quickSHA256   = "8cabc7911bb3cdc1e714e050fc8650ceb6af238f30d975af51b4e4b214042725"
	fullSHA256    = "dd155be6b7f0d92edb89723e19f34699222676988864c966ec35df9f1c1578ab"
	Loader        = "EBWebView/x64/EmbeddedBrowserWebView.dll"
	Invalid       = "内置 WebView2 无法使用。请将完整绿色版 ZIP 全部解压到本机的新文件夹，保留 Runtime 目录。若文件被策略阻止，请联系管理员。"
)

// Check fingerprints names and lengths in lexical walk order. Normal startup
// reads only the bootstrap binaries. Self-test, packaging and the optional
// Windows 10 folder permission step additionally hash every byte.
func Check(root string, full bool) error {
	expected := quickSHA256
	if full {
		expected = fullSHA256
	}
	digest, err := fingerprint(root, full)
	if err != nil || digest != expected {
		return errors.New(Invalid)
	}
	return nil
}

func fingerprint(root string, full bool) (string, error) {
	h := sha256.New()
	n := 0
	buf := make([]byte, 128<<10)
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		fi, err := d.Info()
		if err != nil {
			return err
		}
		if !Plain(fi) || (path == root && !fi.IsDir()) {
			return fs.ErrInvalid
		}
		if path == root {
			return nil
		}
		n++
		name, err := filepath.Rel(root, path)
		if err != nil || n > 274 || len(name) > 96 {
			return fs.ErrInvalid
		}
		name = filepath.ToSlash(name)
		if d.IsDir() {
			fmt.Fprintf(h, "D %s\n", name)
			return nil
		}
		fmt.Fprintf(h, "F %s %d\n", name, fi.Size())
		if !full && name != "msedgewebview2.exe" && name != "msedge_elf.dll" && name != Loader {
			return nil
		}
		f, err := os.Open(path)
		if err != nil {
			return err
		}
		defer f.Close()
		if !singleFile(f) {
			return fs.ErrInvalid
		}
		fileHash := sha256.New()
		if _, err := io.CopyBuffer(fileHash, f, buf); err != nil {
			return err
		}
		_, err = h.Write(fileHash.Sum(nil))
		return err
	})
	return fmt.Sprintf("%x", h.Sum(nil)), err
}

func Plain(info fs.FileInfo) bool {
	return (info.IsDir() || info.Mode().IsRegular()) && !reparse(info)
}
