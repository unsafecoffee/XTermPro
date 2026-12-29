// Package the Windows release from a fresh frontend build. Work only from an
// allow-list, never by archiving the working directory or any profile path.
package main

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"debug/pe"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

const tag = "desktop,production,wv2runtime.browser"
const exe = "XTerm Pro.exe"

var names = []string{exe, "LICENSE.txt", "README.txt", "THIRD-PARTY.txt"}

func check(err error) {
	if err != nil {
		panic(err)
	}
}
func read(filename string) []byte     { b, e := os.ReadFile(filename); check(e); return b }
func write(filename string, b []byte) { check(os.WriteFile(filename, b, 0644)) }
func run(env []string, bin string, args ...string) []byte {
	c := exec.Command(bin, args...)
	c.Stderr = os.Stderr
	c.Env = env
	out, err := c.Output()
	if err != nil {
		fmt.Println(string(out))
		panic(fmt.Errorf("%s failed: %w", bin, err))
	}
	return out
}
func target(arch string) []string {
	return append(os.Environ(), "GOOS=windows", "GOARCH="+arch, "CGO_ENABLED=0")
}
func notices(env []string, tags string) []byte {
	var out bytes.Buffer
	out.WriteString("XTerm Pro · Windows\nThird-party notices\n\n")
	appendText := func(name, file string) {
		fmt.Fprintf(&out, "\n%s\n%s\n\n", name, strings.Repeat("=", 60))
		out.Write(read(file))
		out.WriteString("\n")
	}
	appendText(runtime.Version(), filepath.Join(runtime.GOROOT(), "LICENSE"))
	used := string(run(env, "go", "list", "-deps", "-tags", tags, "-f", "{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}}\t{{.Dir}}{{end}}{{end}}", "."))
	seen := map[string]bool{}
	lines := strings.Split(used, "\n")
	sort.Strings(lines)
	for _, line := range lines {
		line = strings.TrimSpace(line)
		name, dir, ok := strings.Cut(line, "\t")
		if !ok || seen[name] {
			continue
		}
		seen[name] = true
		found := false
		for _, file := range []string{"LICENSE", "LICENSE.md", "LICENSE.txt", "NOTICE", "NOTICE.txt", "webviewloader/LICENSE"} {
			full := filepath.Join(dir, file)
			if _, e := os.Stat(full); e == nil {
				appendText(name, full)
				found = true
			}
		}
		if !found {
			panic("missing license: " + name)
		}
	}
	var pkg struct {
		Dependencies map[string]string `json:"dependencies"`
	}
	check(json.Unmarshal(read("package.json"), &pkg))
	var deps []string
	for d := range pkg.Dependencies {
		deps = append(deps, d)
	}
	sort.Strings(deps)
	for _, d := range deps {
		name := d + " " + pkg.Dependencies[d]
		file := filepath.Join("node_modules", d, "LICENSE")
		// The 0.14.0 tarball omits LICENSE. Include the source file and
		// typings notices with the MIT license shipped by the parent project.
		if _, err := os.Stat(file); os.IsNotExist(err) && name == "@xterm/addon-serialize 0.14.0" {
			name += "\nCopyright (c) 2019 The xterm.js authors. All rights reserved.\nCopyright (c) 2017 The xterm.js authors. All rights reserved."
			file = filepath.Join("node_modules", "@xterm", "xterm", "LICENSE")
		}
		appendText(name, file)
	}
	for _, item := range []string{"main.js.LEGAL.txt", "main.css.LEGAL.txt"} {
		file := filepath.Join("frontend", "dist", item)
		if _, err := os.Stat(file); err == nil {
			appendText("Bundled notices", file)
		}
	}
	return out.Bytes()
}
func verifyPE(file string, machine uint16) {
	p, err := pe.Open(file)
	check(err)
	defer p.Close()
	if p.Machine != machine || p.Section(".rsrc") == nil {
		panic("wrong machine or no resource section: " + file)
	}
	switch h := p.OptionalHeader.(type) {
	case *pe.OptionalHeader64:
		if h.Subsystem != pe.IMAGE_SUBSYSTEM_WINDOWS_GUI {
			panic("not Windows GUI")
		}
	case *pe.OptionalHeader32:
		if h.Subsystem != pe.IMAGE_SUBSYSTEM_WINDOWS_GUI {
			panic("not Windows installer GUI")
		}
	default:
		panic("missing PE optional header")
	}
}
func portable(base, name string) {
	f, e := os.Create(name)
	check(e)
	z := zip.NewWriter(f)
	for _, entry := range names {
		h := &zip.FileHeader{Name: "XTerm Pro/" + entry, Method: zip.Deflate}
		h.SetModTime(time.Now().UTC())
		w, e := z.CreateHeader(h)
		check(e)
		_, e = w.Write(read(filepath.Join(base, entry)))
		check(e)
	}
	check(z.Close())
	check(f.Close())
}
func main() {
	if !bytes.Contains(read("frontend/dist/index.html"), []byte("main.js")) {
		panic("build frontend first")
	}
	run(nil, "go", "run", "./cmd/resources", ".")
	if len(os.Args) > 1 {
		if len(os.Args) != 3 || os.Args[1] != "-standalone" {
			panic("usage: go run ./cmd/package [-standalone path-to-FixedVersionRuntime.x64.cab]")
		}
		standalone(os.Args[2])
		return
	}
	var manifest bytes.Buffer
	for _, cpu := range []struct {
		label, arch string
		machine     uint16
	}{{"x64", "amd64", pe.IMAGE_FILE_MACHINE_AMD64}, {"arm64", "arm64", pe.IMAGE_FILE_MACHINE_ARM64}} {
		fmt.Println("Building", cpu.label)
		env := target(cpu.arch)
		dir := "out/pkg-" + cpu.label
		check(os.MkdirAll(dir, 0755))
		app := filepath.Join(dir, exe)
		run(env, "go", "build", "-trimpath", "-buildvcs=false", "-tags", tag, "-ldflags=-H windowsgui -s -w", "-o", app, ".")
		verifyPE(app, cpu.machine)
		write(filepath.Join(dir, "README.txt"), append([]byte{0xef, 0xbb, 0xbf}, read("installer/README.txt")...))
		write(filepath.Join(dir, "LICENSE.txt"), read("../LICENSE"))
		write(filepath.Join(dir, "THIRD-PARTY.txt"), notices(env, tag))
		base := "XTerm-Pro-" + core.Version + "-windows-" + cpu.label
		zipFile := base + "-portable.zip"
		setup := base + "-setup.exe"
		portable(dir, filepath.Join("out", zipFile))
		// NSIS uses an x86 bootstrapper on both architectures. The payload is native.
		switchPrefix := "-"
		if runtime.GOOS == "windows" {
			switchPrefix = "/"
		}
		fmt.Print(string(run(nil, "makensis", switchPrefix+"V2", switchPrefix+"DVER="+core.Version, switchPrefix+"DCPU="+cpu.label, "installer/windows.nsi")))
		verifyPE(filepath.Join("out", setup), pe.IMAGE_FILE_MACHINE_I386)
		for _, filename := range []string{setup, zipFile} {
			b := read(filepath.Join("out", filename))
			fmt.Fprintf(&manifest, "%x  %s\n", sha256.Sum256(b), filename)
			fmt.Printf("  %.1f MiB  %s\n", float64(len(b))/(1<<20), filename)
		}
	}
	write("out/SHA256SUMS.txt", manifest.Bytes())
}
