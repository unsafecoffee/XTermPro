package main

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

// UI bindings are intentionally narrow. The renderer cannot read a chosen
// key, retrieve a saved secret or provide the destination of a local write.
type dialogs interface {
	pick(kind string) ([]string, error)
	save(kind, suggestion string) (string, error)
	approveUpload(files []string, remote string) bool
}

type Desktop struct {
	engine           *core.Broker
	ui               dialogs
	photoMu          sync.Mutex
	pending          []byte
	importMu         sync.Mutex
	archive          *core.MacImport
	backup           backupDialog
	checkEnvironment func() (string, bool)
	checking         sync.Mutex
}

type request struct {
	ID            string          `json:"id"`
	Kind          string          `json:"kind"`
	Name          string          `json:"name"`
	Text          string          `json:"text"`
	Password      string          `json:"password"`
	WithPasswords bool            `json:"withPasswords"`
	WithSettings  bool            `json:"withSettings"`
	WithRules     bool            `json:"withRules"`
	Forget        bool            `json:"forget"`
	Cols          int             `json:"cols"`
	Rows          int             `json:"rows"`
	Host          core.Host       `json:"host"`
	Credential    core.Credential `json:"credential"`
	Settings      core.Settings   `json:"settings"`
	Session       core.Connect    `json:"session"`
	Answer        core.Reply      `json:"answer"`
	Dir           string          `json:"dir"`
	Paths         []string        `json:"paths"`
}

func (a *Desktop) Poll() []core.Frame { return a.engine.Poll() }
func (a *Desktop) Call(action, raw string) (any, error) {
	var r request
	if len(raw) > 8<<20 {
		return nil, errors.New("请求过长")
	}
	if e := json.Unmarshal([]byte(raw), &r); e != nil {
		return nil, errors.New("无效的请求参数")
	}
	b, s := a.engine, a.engine.Store
	switch action {
	case "checkEnvironment":
		if a.checkEnvironment == nil {
			return nil, errors.New("环境自检仅在 Windows 桌面版可用")
		}
		if !a.checking.TryLock() {
			return nil, errors.New("正在检查，请稍候")
		}
		defer a.checking.Unlock()
		msg, _ := a.checkEnvironment()
		return msg, nil
	case "word":
		return core.Word(r.Name, r.Text, r.Cols)
	case "init":
		return map[string]any{"version": core.Version, "data": s.Snapshot()}, nil
	case "snapshot":
		return s.Snapshot(), nil
	case "saveHost":
		return s.SaveHost(r.Host, r.Password, r.Forget)
	case "saveCredential":
		return nil, s.SaveCredential(r.Credential, r.Password, r.Forget)
	case "preferences":
		if _, err := core.Word(r.Settings.WordPattern, "", 0); err != nil {
			return nil, err
		}
		a.photoMu.Lock()
		defer a.photoMu.Unlock()
		if err := s.Preferences(r.Settings, a.pending); err != nil {
			return nil, err
		}
		a.pending = nil
		return nil, nil
	case "remove":
		return nil, s.Remove(r.Kind, r.ID)
	case "start":
		return nil, b.Start(r.Session)
	case "reply":
		return nil, b.Reply(r.Answer)
	case "close":
		b.Close(r.ID)
		return nil, nil
	case "input":
		return nil, b.Input(r.ID, r.Text)
	case "resize":
		return nil, b.Resize(r.ID, r.Cols, r.Rows)
	case "stats":
		return b.Stats(r.ID)
	case "cwd":
		return b.WorkingDirectory(r.ID, r.Dir)
	case "list":
		return b.List(r.ID, r.Dir)
	case "fileOp":
		return nil, b.ChangeFile(r.ID, r.Kind, r.Dir, r.Name, r.Text)
	case "cancel":
		b.Cancel(r.ID)
		return nil, nil
	case "upload":
		files := r.Paths
		if len(files) == 0 {
			var err error
			files, err = a.ui.pick("files")
			if err != nil || len(files) == 0 {
				return nil, err
			}
		} else {
			if len(files) > 32 {
				return nil, errors.New("一次最多上传 32 个文件")
			}
			target, err := b.UploadTarget(r.ID, r.Dir)
			if err != nil {
				return nil, err
			}
			if !a.ui.approveUpload(files, target) {
				return nil, nil
			}
		}
		if len(files) > 32 {
			return nil, errors.New("一次最多上传 32 个文件")
		}
		var ids []string
		for _, file := range files {
			id, err := b.Transfer(r.ID, "up", r.Dir, file)
			if err != nil {
				return nil, err
			}
			ids = append(ids, id)
		}
		return ids, nil
	case "download":
		if path.Base(r.Name) != r.Name || strings.ContainsAny(r.Name, "/\\\x00\r\n") {
			return nil, errors.New("文件名无效")
		}
		target, err := a.ui.save("download", suggestFile(r.Name))
		if err != nil || target == "" {
			return nil, err
		}
		return b.Transfer(r.ID, "down", path.Join(r.Dir, r.Name), target)
	case "key":
		names, err := a.ui.pick("key")
		if err != nil || len(names) == 0 {
			return "", err
		}
		return names[0], nil
	case "discardImage":
		a.photoMu.Lock()
		a.pending = nil
		a.photoMu.Unlock()
		return nil, nil
	case "image", "pickImage":
		filename := s.BackgroundPath()
		if action == "pickImage" {
			names, err := a.ui.pick("image")
			if err != nil || len(names) == 0 {
				return "", err
			}
			filename = names[0]
		}
		data, err := readLimited(filename, 16<<20)
		if err != nil {
			return nil, err
		}
		format, err := core.ValidPhoto(data)
		if err != nil {
			return nil, err
		}
		if action == "pickImage" {
			a.photoMu.Lock()
			a.pending = data
			a.photoMu.Unlock()
		}
		return "data:image/" + format + ";base64," + base64.StdEncoding.EncodeToString(data), nil
	case "createBackup", "pickBackup", "previewBackup", "restoreBackup", "discardBackup":
		return a.handleBackup(action, r)
	case "pickMacArchive", "previewMac", "importMac", "discardMac":
		return a.macImport(action, r)
	case "import":
		names, err := a.ui.pick("csv")
		if err != nil || len(names) == 0 {
			return -1, err
		}
		data, err := readLimited(names[0], 4<<20)
		if err != nil {
			return nil, err
		}
		return s.ImportCSV(data)
	case "export", "saveText":
		target, err := a.ui.save(action, "XTerm-Pro-"+time.Now().Format("20060102-150405")+map[string]string{"export": "-hosts.csv", "saveText": ".txt"}[action])
		if err != nil || target == "" {
			return false, err
		}
		data := []byte(r.Text)
		if action == "export" {
			data, err = s.CSV()
			if err != nil {
				return nil, err
			}
		}
		if err = core.AtomicWrite(target, data); err != nil {
			return false, err
		}
		return true, nil
	}
	return nil, errors.New("未知操作")
}
func (a *Desktop) macImport(action string, r request) (any, error) {
	a.importMu.Lock()
	defer a.importMu.Unlock()
	drop := func() {
		if a.archive != nil {
			a.archive.Discard()
			a.archive = nil
		}
	}
	if action == "pickMacArchive" {
		files, err := a.ui.pick("xtp")
		if err != nil || len(files) == 0 {
			return nil, err
		}
		file, err := os.Open(files[0])
		if err != nil {
			return nil, err
		}
		defer file.Close()
		info, err := file.Stat()
		if err != nil || !info.Mode().IsRegular() {
			return nil, errors.New("请选择 XTerm Pro 的 .xtp 备份文件")
		}
		drop()
		a.archive, err = core.ReadMacImport(file)
		if err != nil {
			return nil, err
		}
		p, err := a.archive.Preview("")
		if err != nil {
			drop()
		}
		return p, err
	}
	if a.archive == nil || a.archive.ID() != r.ID {
		if action == "discardMac" {
			return nil, nil
		}
		return nil, errors.New("预览已过期，请重新选择备份")
	}
	switch action {
	case "previewMac":
		if r.Password == "" {
			return nil, errors.New("请输入备份密码")
		}
		return a.archive.Preview(r.Password)
	case "importMac":
		n, e := a.archive.Import(a.engine.Store, r.Text)
		if e == nil {
			drop()
		}
		return n, e
	default:
		drop()
		return nil, nil
	}
}

func suggestFile(name string) string {
	name = strings.Map(func(r rune) rune {
		if strings.ContainsRune("<>:\"/\\|?*", r) || r < 32 {
			return '_'
		}
		return r
	}, name)
	name = strings.TrimRight(name, " .")
	if name == "" || !filepath.IsLocal(name) {
		return "download.bin"
	}
	return name
}
func readLimited(file string, limit int64) ([]byte, error) {
	f, e := os.Open(file)
	if e != nil {
		return nil, e
	}
	defer f.Close()
	info, e := f.Stat()
	if e != nil || !info.Mode().IsRegular() {
		return nil, errors.New("请选择普通文件")
	}
	data, e := io.ReadAll(io.LimitReader(f, limit+1))
	if e != nil {
		return nil, e
	}
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("文件不能超过 %d MB", limit>>20)
	}
	return data, nil
}
