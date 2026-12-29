// Reuse the macOS artwork without shipping multiple decoders or loading a
// full wallpaper for every tile. Sources/Wallpapers remains read-only.
package main

import (
	"fmt"
	"image"
	"image/jpeg"
	"image/png"
	"os"
	"path/filepath"

	"golang.org/x/image/draw"
)

func check(e error) {
	if e != nil {
		panic(e)
	}
}
func write(filename string, im image.Image, quality int) {
	f, e := os.Create(filename)
	check(e)
	check(jpeg.Encode(f, im, &jpeg.Options{Quality: quality}))
	check(f.Close())
}
func main() {
	dir := "frontend/dist/walls"
	check(os.MkdirAll(dir, 0755))
	ids := []string{"liyue", "inazuma", "kazuha", "childe", "hutao", "ganyu", "nahida", "furina", "console", "school", "courtyard", "newyear", "aurora", "mist", "cape", "forest", "dunes", "canal", "train", "reef"}
	for _, id := range ids {
		src := filepath.Join("..", "Sources", "Wallpapers", id+".png")
		dest := filepath.Join(dir, id+".jpg")
		thumb := filepath.Join(dir, id+"-sm.jpg")
		info, e := os.Stat(src)
		check(e)
		a, e1 := os.Stat(dest)
		b, e2 := os.Stat(thumb)
		if e1 == nil && e2 == nil && a.ModTime().After(info.ModTime()) && b.ModTime().After(info.ModTime()) {
			continue
		}
		f, e := os.Open(src)
		check(e)
		picture, e := png.Decode(f)
		check(e)
		check(f.Close())
		write(dest, picture, 94)
		t := image.NewRGBA(image.Rect(0, 0, 320, 180))
		draw.CatmullRom.Scale(t, t.Bounds(), picture, picture.Bounds(), draw.Src, nil)
		write(thumb, t, 85)
	}
	fmt.Println("20 wallpapers and thumbnails. The 8 solid colors use CSS.")
}
