package core

import (
	"context"
	"fmt"
	"io/fs"
	"testing"
)

func TestRemoteSearch(t *testing.T) {
	calls := 0
	r, err := searchTree(context.Background(), "/srv", "日志.LOG", func(dir string) ([]Entry, error) {
		calls++
		switch dir {
		case "/srv":
			return []Entry{{Name: "sub", Dir: true}, {Name: "private", Dir: true}, {Name: "shortcut", Dir: true, Link: true}, {Name: "..", Dir: true}}, nil
		case "/srv/sub":
			return []Entry{{Name: "日志.log"}}, nil
		case "/srv/private":
			return nil, fs.ErrPermission
		default:
			t.Fatal(dir)
			return nil, nil
		}
	})
	if err != nil || r.Skipped != 1 || len(r.Items) != 1 || calls != 3 || r.Items[0].Parent != "/srv/sub" {
		t.Fatal(r, calls, err)
	}
	r, err = searchTree(context.Background(), "/", "abc", func(dir string) ([]Entry, error) {
		a := make([]Entry, 999)
		for i := range a {
			a[i].Name = fmt.Sprintf("abc%d", i)
		}
		return a, nil
	})
	if err != nil || !r.Limited || len(r.Items) != 500 {
		t.Fatal(r.Scanned, err)
	}
}
