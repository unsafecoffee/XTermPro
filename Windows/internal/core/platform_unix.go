//go:build !windows

package core

import "os"

func installDownload(tmp, target string) error { return os.Link(tmp, target) }

// Development harness only. No non-Windows desktop binary uses this shell.
func shellCommand(string) (string, []string, error) { return "/bin/sh", []string{"-i"}, nil }
