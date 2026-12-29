package main

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"strings"
	"sync"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

// Keep only the open directory and the last explicitly applied filter.
// JS receives row numbers. Neither a download nor a drag can invent a
// relative path, reuse a result from another host, or choose a local root.
type filterView struct {
	mu                 sync.Mutex
	generation         uint64
	cancel             context.CancelFunc
	id, token, listing string
	dir                core.Directory
	spec               core.FilterSpec
	hits               []core.FilterRow
}

var staleFilter = errors.New("目录或筛选条件已变化，请重新筛选")

func (v *filterView) reset(token string) {
	v.mu.Lock()
	defer v.mu.Unlock()
	if token != "" && token != v.token {
		return
	}
	v.resetLocked()
}
func (v *filterView) release(token string) {
	v.mu.Lock()
	defer v.mu.Unlock()
	if token == "" || token != v.listing {
		return
	}
	v.resetLocked()
	v.dir = core.Directory{}
	v.id, v.listing = "", ""
}

func (v *filterView) resetLocked() {
	if v.cancel != nil {
		v.cancel()
		v.cancel = nil
	}
	v.generation++
	v.hits = nil
	v.token = ""
	v.spec = core.FilterSpec{}
}

func (a *Desktop) remoteList(r request) (core.Directory, error) {
	if r.Token == "" || len(r.Token) > 100 {
		return a.engine.List(r.ID, r.Dir)
	}
	v := &a.filters
	v.mu.Lock()
	v.resetLocked()
	v.dir = core.Directory{}
	v.id = ""
	v.listing = r.Token
	gen := v.generation
	v.mu.Unlock()
	result, e := a.engine.List(r.ID, r.Dir)
	if e == nil {
		v.mu.Lock()
		if gen == v.generation {
			v.dir = result
			v.id = r.ID
		}
		v.mu.Unlock()
	}
	return result, e
}

func (a *Desktop) filterFiles(r request) (core.FilterResults, error) {
	var all core.FilterResults
	v := &a.filters
	v.mu.Lock()
	if r.Token == "" || len(r.Token) > 100 || v.id != r.ID || v.dir.Path != r.Dir || r.Dir == "" || len(r.Targets) > 15 {
		v.mu.Unlock()
		return all, staleFilter
	}
	v.resetLocked()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	v.cancel = cancel
	v.token = r.Token
	gen := v.generation
	v.mu.Unlock()

	ids := append([]string{r.ID}, r.Targets...)
	seen := map[string]bool{}
	labels := map[string]bool{}
	all.Rows = []core.FilterRow{}
	for i, id := range ids {
		if id == "" || seen[id] {
			continue
		}
		seen[id] = true
		if ctx.Err() != nil {
			return all, ctx.Err()
		}
		if all.Scanned >= 50000 {
			all.Limited = true
			break
		}
		result, e := a.engine.FilterRemote(ctx, id, r.Dir, r.Filter, 50000-all.Scanned)
		if e != nil {
			if i == 0 || ctx.Err() != nil {
				return all, e
			}
			all.Skipped++
			continue
		}
		label := ""
		if len(ids) > 1 {
			label = a.engine.FilterLabel(id)
			if label == "" {
				label = "Host"
			}
			stem := label
			for j := 2; labels[strings.ToLower(label)]; j++ {
				label = fmt.Sprintf("%s (%d)", stem, j)
			}
			labels[strings.ToLower(label)] = true
		}
		all.Scanned += result.Scanned
		all.Skipped += result.Skipped
		all.Sampled += result.Sampled
		all.Limited = all.Limited || result.Limited
		// Each scan receives only the remaining entry budget. Reuse its
		// backing array for the first peer instead of copying up to 50k rows.
		for j := range result.Rows {
			result.Rows[j].Group = label
			result.Rows[j].Session = id
		}
		if len(all.Rows) == 0 {
			all.Rows = result.Rows
		} else {
			all.Rows = append(all.Rows, result.Rows...)
		}
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	if ctx.Err() != nil || v.generation != gen {
		return core.FilterResults{}, staleFilter
	}
	v.spec = r.Filter
	v.cancel = nil
	v.hits = all.Rows
	return all, nil
}

func (v *filterView) selection(r request) ([]core.FilterRow, core.FilterSpec, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	if r.ID == "" || r.ID != v.id || v.dir.Path != r.Dir || r.Dir == "" {
		return nil, core.FilterSpec{}, staleFilter
	}
	if r.Token == "" && r.Kind == "drag" {
		if len(r.Items) == 0 || len(r.Items) > 4096 {
			return nil, v.spec, errors.New("请选择 1 至 4096 个文件")
		}
		byName := map[string]core.Entry{}
		for _, entry := range v.dir.Entries {
			if !entry.Dir && !entry.Link {
				byName[entry.Name] = entry
			}
		}
		rows := make([]core.FilterRow, 0, len(r.Items))
		for _, item := range r.Items {
			entry, ok := byName[item.Name]
			if !ok {
				return nil, v.spec, staleFilter
			}
			delete(byName, item.Name)
			rows = append(rows, core.FilterRow{Entry: entry, Relative: entry.Name, Session: v.id})
		}
		return rows, v.spec, nil
	}
	if r.Token == "" || r.Token != v.token || len(r.Indexes) == 0 || len(r.Indexes) > len(v.hits) {
		return nil, v.spec, staleFilter
	}
	rows := make([]core.FilterRow, 0, len(r.Indexes))
	seen := map[int]bool{}
	for _, idx := range r.Indexes {
		if idx < 0 || idx >= len(v.hits) || seen[idx] {
			return nil, v.spec, staleFilter
		}
		seen[idx] = true
		rows = append(rows, v.hits[idx])
	}
	return rows, v.spec, nil
}

func (a *Desktop) transferFiltered(r request) (any, error) {
	rows, spec, err := a.filters.selection(r)
	if err != nil {
		return nil, err
	}
	if r.Kind == "drag" {
		return nil, a.dragOut(r.Dir, rows)
	}
	if r.Kind != "export" && r.Kind != "original" {
		return nil, staleFilter
	}
	if r.Kind == "export" {
		text := false
		for _, item := range rows {
			if !item.Archive {
				text = true
				break
			}
		}
		if !text {
			return nil, errors.New("压缩包请下载原文件，按时间导出适用于文本文件")
		}
	}
	var dest string
	if r.Revision != "" {
		p := &a.local
		p.mu.Lock()
		if p.revision == r.Revision && verifyFolder(p.root, p.dir, p.rootInfo) == nil {
			dest = filepath.Join(p.root, p.dir)
		}
		p.mu.Unlock()
		if dest == "" {
			return nil, staleView
		}
	} else {
		dirs, e := a.ui.pick("destination")
		if e != nil || len(dirs) == 0 || dirs[0] == "" {
			return nil, e
		}
		dest = dirs[0]
	}
	// Native picker may have been open long enough for the view to change.
	rows, spec, err = a.filters.selection(r)
	if err != nil {
		return nil, err
	}
	groups := map[string][]core.FilterRow{}
	for _, row := range rows {
		groups[row.Session] = append(groups[row.Session], row)
	}
	var jobs []string
	for session, items := range groups {
		ids, e := a.engine.QueueFiltered(session, r.Dir, dest, items, spec, r.Kind == "export")
		if e != nil {
			if len(jobs) > 0 {
				return nil, fmt.Errorf("已排队 %d 个会话，其他会话未开始 · %w", len(jobs), e)
			}
			return nil, e
		}
		jobs = append(jobs, ids...)
	}
	return jobs, nil
}
