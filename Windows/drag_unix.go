//go:build !windows

package main

import (
	"errors"
	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

func (a *Desktop) dragOut(_ string, _ []core.FilterRow) error {
	return errors.New("系统拖放需要 Windows 桌面环境")
}
