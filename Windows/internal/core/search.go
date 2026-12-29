package core

import (
	"context"
	"errors"
	"path"
	"strings"
	"time"
)

type FoundEntry struct {
	Entry
	Parent string `json:"parent"`
}
type SearchResults struct {
	Items   []FoundEntry `json:"items"`
	Scanned int          `json:"scanned"`
	Skipped int          `json:"skipped"`
	Limited bool         `json:"limited"`
}

// One operation owns one file channel. Bound both the directory queue and
// the work done for a single request, even on cyclic or very wide listings.
func searchTree(ctx context.Context, dir, query string, list func(string) ([]Entry, error)) (SearchResults, error) {
	r := SearchResults{Items: []FoundEntry{}}
	q := strings.ToLower(strings.TrimSpace(query))
	if q == "" || len(q) > 256 || !validText(q) {
		return r, errors.New("请输入文件名的一部分（不超过 256 字节）")
	}
	type job struct {
		root  string
		depth int
	}
	queue := []job{{dir, 0}}
	seen := map[string]bool{dir: true}
	for len(queue) > 0 {
		if err := ctx.Err(); err != nil {
			return r, err
		}
		cur := queue[0]
		queue = queue[1:]
		rows, err := list(cur.root)
		if err != nil {
			if cur.depth == 0 || ctx.Err() != nil {
				return r, err
			}
			r.Skipped++
			continue
		}
		for _, item := range rows {
			if r.Scanned >= 10000 || len(r.Items) >= 500 {
				r.Limited = true
				return r, nil
			}
			r.Scanned++
			if !validComponent(item.Name) || item.Link {
				continue
			}
			if strings.Contains(strings.ToLower(item.Name), q) {
				r.Items = append(r.Items, FoundEntry{item, cur.root})
			}
			if !item.Dir {
				continue
			}
			next := path.Join(cur.root, item.Name)
			if seen[next] {
				continue
			}
			if len(seen) >= 256 || cur.depth >= 10 || !validDir(next) {
				r.Limited = true
				continue
			}
			seen[next] = true
			queue = append(queue, job{next, cur.depth + 1})
		}
	}
	return r, nil
}

func (b *Broker) SearchRemote(id, dir, query string) (SearchResults, error) {
	var result SearchResults
	t, f, e := b.fileTab(id)
	if e != nil {
		return result, e
	}
	root, e := cleanRemote(dir)
	if e != nil {
		return result, e
	}
	ctx, cancel := context.WithTimeout(t.ctx, 25*time.Second)
	defer cancel()
	e = f.with(ctx, func(c fsClient) error {
		var err error
		result, err = searchTree(ctx, root, query, c.entries)
		return err
	})
	if errors.Is(ctx.Err(), context.DeadlineExceeded) {
		if result.Scanned == 0 {
			return result, errors.New("搜索超时，请在更小的目录下搜索")
		}
		result.Limited = true
		return result, nil
	}
	return result, e
}
