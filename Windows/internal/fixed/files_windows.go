package fixed

import (
	"io/fs"
	"os"
	"syscall"

	"golang.org/x/sys/windows"
)

func reparse(info fs.FileInfo) bool {
	attrs, ok := info.Sys().(*syscall.Win32FileAttributeData)
	return !ok || attrs.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0
}

func singleFile(f *os.File) bool {
	var info windows.ByHandleFileInformation
	return windows.GetFileInformationByHandle(windows.Handle(f.Fd()), &info) == nil &&
		info.NumberOfLinks == 1 && info.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT == 0
}
