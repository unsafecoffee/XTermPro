package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestInitialWindowSize(t *testing.T) {
	for _, tt := range []struct {
		name        string
		w, h        int
		saved, want windowSize
	}{
		{"small desktop", 1280, 680, windowSize{}, windowSize{800, 476, false}},
		{"large desktop", 2560, 1400, windowSize{}, windowSize{960, 600, false}},
		{"low resolution", 800, 480, windowSize{}, windowSize{720, 432, false}},
		{"unavailable desktop", 0, 0, windowSize{}, windowSize{800, 476, false}},
		{"maximize with restored dimensions", 1920, 1040, windowSize{911, 532, true}, windowSize{911, 532, true}},
		{"smaller remote desktop", 1024, 700, windowSize{1800, 851, false}, windowSize{1024, 700, false}},
		{"old size below minimum", 1200, 800, windowSize{400, 320, false}, windowSize{640, 400, false}},
		{"very small work area", 586, 362, windowSize{}, windowSize{586, 362, false}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			actual, minimum := initialSize(tt.w, tt.h, tt.saved)
			if actual != tt.want || minimum.Width > actual.Width || minimum.Height > actual.Height {
				t.Fatalf("size %+v, minimum %+v, want %+v", actual, minimum, tt.want)
			}
		})
	}
	for _, dpi := range []uintptr{96, 120, 144, 168, 192, 240, 288} {
		width := logicalPixels(int32(1280*dpi/96), dpi)
		height := logicalPixels(int32(680*dpi/96), dpi)
		size, _ := initialSize(width, height, windowSize{})
		if size.Width != 800 || size.Height != 476 || logicalPixels(int32(802*dpi/96), dpi) != 802 {
			t.Fatalf("window drift at %d dpi: %+v", dpi, size)
		}
	}
	if logicalPixels(-1, 96) != 0 || logicalPixels(1024, 0) != 0 {
		t.Fatal("accepted invalid dimensions or DPI")
	}
}

func TestWindowPreference(t *testing.T) {
	dir := t.TempDir()
	other := t.TempDir()
	for _, b := range []string{"{", `{"width":-20,"height":640}`, `{"width":700,"height":654321}`, `{"width":800,"height":500}` + strings.Repeat(" ", 1024)} {
		if err := os.WriteFile(filepath.Join(dir, "window.json"), []byte(b), 0600); err != nil {
			t.Fatal(err)
		}
		if readWindowSize(dir).valid() {
			t.Fatal("accepted invalid window.json")
		}
	}
	for _, want := range []windowSize{{802, 476, false}, {871, 531, true}, {930, 700, false}} {
		if err := saveWindowSize(dir, want); err != nil {
			t.Fatal(err)
		}
		if err := saveWindowSize(dir, windowSize{}); err != nil {
			t.Fatal(err)
		}
		if readWindowSize(dir) != want || readWindowSize(other).valid() {
			t.Fatal("window preference lost or leaked between data folders")
		}
	}
}
