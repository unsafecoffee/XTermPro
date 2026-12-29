// Generate native icon, version and per-monitor DPI resources for both builds.
package main

import (
	"image/png"
	"os"
	"path/filepath"

	"github.com/tc-hib/winres"
	"github.com/tc-hib/winres/version"
	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func main() {
	f, e := os.Open("../Docs/Images/icon.png")
	must(e)
	img, e := png.Decode(f)
	must(e)
	must(f.Close())
	icon, e := winres.NewIconFromResizedImage(img, nil)
	must(e)
	must(os.MkdirAll("out", 0755))
	outIcon, err := os.Create("out/XTermPro.ico")
	must(err)
	must(icon.SaveICO(outIcon))
	must(outIcon.Close())
	for _, folder := range os.Args[1:] {
		var rs winres.ResourceSet
		must(rs.SetIcon(winres.ID(1), icon))
		ver := [4]uint16{2, 0, 0, 3}
		label := "XTerm Pro"
		identity := "unsafecoffee.XTermPro"
		if folder != "." {
			label += " Setup"
			identity += ".Setup"
		}
		vi := version.Info{FileVersion: ver, ProductVersion: ver}
		for _, field := range [][2]string{
			{version.ProductName, "XTerm Pro"}, {version.ProductVersion, core.Version}, {version.FileDescription, label},
			{version.FileVersion, core.Version}, {version.CompanyName, "unsafecoffee"}, {version.OriginalFilename, label + ".exe"},
			{version.LegalCopyright, "Copyright © 2026 unsafecoffee"},
		} {
			must(vi.Set(0x409, field[0], field[1]))
		}
		rs.SetVersionInfo(vi)
		rs.SetManifest(winres.AppManifest{Identity: winres.AssemblyIdentity{Name: identity, Version: ver},
			Description: label, ExecutionLevel: winres.AsInvoker, DPIAwareness: winres.DPIPerMonitorV2,
			UseCommonControlsV6: true, LongPathAware: true, Compatibility: winres.Win10AndAbove})
		for _, arch := range []winres.Arch{winres.ArchAMD64, winres.ArchARM64} {
			out, e := os.Create(filepath.Join(folder, "resources_windows_"+string(arch)+".syso"))
			must(e)
			must(rs.WriteObject(out, arch))
			must(out.Close())
		}
	}
}
