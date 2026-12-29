//go:build windows

package core

import (
	"fmt"
	"os"

	"golang.org/x/sys/windows"
)

// A Windows file index must be interpreted in the context of its volume.
func fileIdentity(f *os.File) string {
	var info windows.ByHandleFileInformation
	if windows.GetFileInformationByHandle(windows.Handle(f.Fd()), &info) != nil || info.NumberOfLinks != 1 && info.FileAttributes&windows.FILE_ATTRIBUTE_DIRECTORY == 0 {
		return ""
	}
	return fmt.Sprintf("%x-%x-%x-%x", info.VolumeSerialNumber, info.FileIndexHigh, info.FileIndexLow, info.CreationTime.Nanoseconds())
}
