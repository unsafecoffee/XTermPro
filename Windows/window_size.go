package main

import (
	"encoding/json"
	"io"
	"os"
	"path/filepath"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

// A device-local preference independent of session backups. Remember the
// restored size in logical pixels, never absolute monitor coordinates.
type windowSize struct {
	Width     int  `json:"width"`
	Height    int  `json:"height"`
	Maximized bool `json:"maximized"`
}

func (s windowSize) valid() bool {
	return s.Width >= 320 && s.Height >= 240 && s.Width <= 32768 && s.Height <= 32768
}

func logicalPixels(pixels int32, dpi uintptr) int {
	if dpi < 48 || dpi > 960 || pixels <= 0 {
		return 0
	}
	return (int(pixels)*96 + int(dpi)/2) / int(dpi)
}

// Leave some room on first launch. Restored windows may fill the entire
// work area, but must still fit after a cloud desktop resolution change.
func initialSize(workW, workH int, saved windowSize) (normal, minimum windowSize) {
	if workW <= 0 || workH <= 0 {
		workW, workH = 1280, 680
	}
	minimum = windowSize{Width: min(640, workW), Height: min(400, workH)}
	if !saved.valid() {
		saved = windowSize{
			Width:  min(960, max(720, workW*5/8), workW*9/10),
			Height: min(600, max(448, workH*7/10), workH*9/10),
		}
	}
	saved.Width = min(workW, max(minimum.Width, saved.Width))
	saved.Height = min(workH, max(minimum.Height, saved.Height))
	return saved, minimum
}

func readWindowSize(dir string) windowSize {
	f, err := os.Open(filepath.Join(dir, "window.json"))
	if err != nil {
		return windowSize{}
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, 1025))
	var saved windowSize
	if err != nil || len(data) > 1024 || json.Unmarshal(data, &saved) != nil || !saved.valid() {
		return windowSize{}
	}
	return saved
}

func saveWindowSize(dir string, size windowSize) error {
	if !size.valid() || size == readWindowSize(dir) {
		return nil
	}
	b, err := json.Marshal(size)
	if err != nil {
		return err
	}
	return core.AtomicWrite(filepath.Join(dir, "window.json"), b)
}
