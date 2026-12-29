package main

import (
	"crypto/rand"
	"errors"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

// Keep one immutable selection in the native process. Neither a local file
// path nor the restored secrets are accepted from (or returned to) WebView2.
type backupDialog struct {
	mu        sync.Mutex
	id        string
	encrypted []byte
	plan      *core.RestorePlan
	timer     *time.Timer
}

func (d *backupDialog) reset() {
	if d.timer != nil {
		d.timer.Stop()
		d.timer = nil
	}
	clear(d.encrypted)
	d.encrypted, d.plan, d.id = nil, nil, ""
}
func (d *backupDialog) selectFile(data []byte) string {
	d.reset()
	id := rand.Text()
	d.id, d.encrypted = id, data
	d.timer = time.AfterFunc(5*time.Minute, func() {
		d.mu.Lock()
		defer d.mu.Unlock()
		if id == d.id {
			d.reset()
		}
	})
	return id
}
func (a *Desktop) handleBackup(op string, r request) (any, error) {
	d := &a.backup
	d.mu.Lock()
	defer d.mu.Unlock()
	store := a.engine.Store
	switch op {
	case "createBackup":
		kind := "backup"
		if r.WithPasswords {
			kind = "backupWithPasswords"
		}
		filename, err := a.ui.save(kind, "XTerm-Pro-"+time.Now().Format("20060102-150405")+".xtpw")
		if err != nil || filename == "" {
			return false, err
		}
		write := core.AtomicWrite
		if filepath.Ext(filename) == "" {
			filename += ".xtpw"
			write = core.CreateBackupFile
		}
		if !strings.EqualFold(filepath.Ext(filename), ".xtpw") {
			return false, errors.New("请使用 .xtpw 文件扩展名")
		}
		data, err := store.Backup(r.Password, r.WithPasswords)
		if err != nil {
			return false, err
		}
		defer clear(data)
		if err = write(filename, data); err != nil {
			return false, err
		}
		return true, nil
	case "pickBackup":
		files, err := a.ui.pick("xtpw")
		if err != nil || len(files) == 0 {
			return "", err
		}
		raw, err := readLimited(files[0], core.MaxBackup)
		if err != nil {
			return "", err
		}
		return d.selectFile(raw), nil
	case "discardBackup":
		if r.ID == d.id {
			d.reset()
		}
		return nil, nil
	}
	if d.id == "" || r.ID != d.id {
		return nil, errors.New("预览已过期，请重新选择备份")
	}
	switch op {
	case "previewBackup":
		if d.plan != nil {
			return nil, errors.New("已预览此文件，请重新选择备份")
		}
		plan, e := store.PreviewBackup(d.encrypted, r.Password)
		if e != nil {
			return nil, e
		}
		clear(d.encrypted)
		d.encrypted = nil
		d.plan = plan
		return plan.Preview, nil
	case "restoreBackup":
		if d.plan == nil {
			return nil, errors.New("请先预览备份")
		}
		if r.WithSettings {
			a.photoMu.Lock()
			defer a.photoMu.Unlock()
		}
		if err := d.plan.Apply(r.WithSettings, r.WithRules); err != nil {
			return nil, err
		}
		if r.WithSettings {
			a.pending = nil
			a.engine.Logs.Configure()
		}
		d.reset()
		return nil, nil
	}
	return nil, errors.New("未知备份操作")
}
