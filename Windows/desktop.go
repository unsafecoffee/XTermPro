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
	filters          filterView
	editors          editSessions
	windows          windowPool
	local            localPanel
	notify           func(string) error
	engine           *core.Broker
	updates          *updater
	startupWarning   string
	ui               dialogs
	photoMu          sync.Mutex
	pending          []byte
	importMu         sync.Mutex
	archive          *core.MacImport
	xarchive         *core.XImport
	backup           backupDialog
	checkEnvironment func() (string, bool)
	checking         sync.Mutex
}

type request struct {
	Token         string            `json:"token"`
	Indexes       []int             `json:"indexes"`
	Filter        core.FilterSpec   `json:"filter"`
	Items         []selectedItem    `json:"items"`
	Results       []core.Execution  `json:"results"`
	Forward       core.Forward      `json:"forward"`
	Lines         []string          `json:"lines"`
	Changes       core.HostChanges  `json:"changes"`
	Targets       []string          `json:"targets"`
	Conflict      string            `json:"conflict"`
	Revision      string            `json:"revision"`
	Layout        core.WindowLayout `json:"layout"`
	ID            string            `json:"id"`
	Kind          string            `json:"kind"`
	Name          string            `json:"name"`
	Text          string            `json:"text"`
	Password      string            `json:"password"`
	WithPasswords bool              `json:"withPasswords"`
	WithSettings  bool              `json:"withSettings"`
	WithRules     bool              `json:"withRules"`
	Forget        bool              `json:"forget"`
	Cols          int               `json:"cols"`
	Rows          int               `json:"rows"`
	Host          core.Host         `json:"host"`
	Credential    core.Credential   `json:"credential"`
	Settings      core.Settings     `json:"settings"`
	Session       core.Connect      `json:"session"`
	Answer        core.Reply        `json:"answer"`
	Dir           string            `json:"dir"`
	Paths         []string          `json:"paths"`
}

func (a *Desktop) Poll() []core.Frame {
	frames := a.engine.Poll()
	a.windows.mirror(frames)
	return frames
}
func (a *Desktop) Call(action, raw string) (any, error) {
	var r request
	limit := 8 << 20
	// 128 hosts x two 32 KiB streams. Allow for JSON escape sequences
	// (e.g. ANSI controls) plus labels, without raising other RPC limits.
	if action == "saveRun" {
		limit = 52 << 20
	}
	if len(raw) > limit {
		return nil, errors.New("请求过长")
	}
	if e := json.Unmarshal([]byte(raw), &r); e != nil {
		return nil, errors.New("无效的请求参数")
	}
	b, s := a.engine, a.engine.Store
	switch action {
	case "windowOpen":
		return nil, a.windows.start(b, r.ID, r.Revision)
	case "windowInit", "windowClose":
		if action == "windowInit" && r.Kind == "custom" {
			if picture, err := a.Call("image", "{}"); err == nil {
				var initial map[string]json.RawMessage
				if json.Unmarshal([]byte(r.Text), &initial) == nil && initial != nil {
					initial["custom"], _ = json.Marshal(picture)
					payload, _ := json.Marshal(initial)
					r.Text = string(payload)
				}
			}
		}
		return nil, a.windows.update(r.ID, r.Revision, action, r.Text)
	case "pickX", "importX", "discardX":
		a.importMu.Lock()
		defer a.importMu.Unlock()
		if action == "pickX" {
			a.xarchive = nil
			dirs, e := a.ui.pick("xshell")
			if e != nil || len(dirs) == 0 || dirs[0] == "" {
				return nil, e
			}
			a.xarchive, e = s.PreviewX(dirs[0])
			return a.xarchive, e
		}
		if action == "discardX" {
			if a.xarchive != nil && a.xarchive.ID == r.ID {
				a.xarchive = nil
			}
			return nil, nil
		}
		added, e := a.xarchive.Apply(s, r.ID, r.Targets, r.Name)
		if e == nil {
			a.xarchive = nil
		}
		return added, e
	case "runSelected":
		return nil, b.RunSelected(r.ID, r.Targets, r.Text, r.Rows)
	case "stopRun":
		b.StopRun(r.ID)
		return nil, nil
	case "saveRun":
		report, err := core.ExecutionWorkbook(r.Results)
		if err != nil {
			return false, err
		}
		file, err := a.ui.save("xlsx", "XTerm-Pro-"+time.Now().Format("20060102-150405")+"-results.xlsx")
		if err != nil || file == "" {
			return false, err
		}
		return true, core.AtomicWrite(file, report)
	case "updateState", "checkUpdate", "dailyUpdate", "downloadUpdate", "showUpdate", "installUpdate":
		u := a.updates
		if u == nil {
			return nil, errors.New("当前环境不支持应用更新")
		}
		switch action {
		case "updateState":
			return u.snapshot(), nil
		case "checkUpdate", "dailyUpdate":
			return u.check(r.Kind, action == "dailyUpdate")
		case "downloadUpdate":
			return u.download(r.ID)
		default:
			return nil, u.use(r.ID, action == "installUpdate")
		}
	case "points":
		return s.Points()
	case "createPoint":
		return s.CreatePoint("手动创建 · " + core.Version)
	case "deletePoint":
		return nil, s.DeletePoint(r.ID)
	case "restorePoint":
		if b.Count() != 0 {
			return nil, errors.New("请先关闭活动会话再恢复本机资料")
		}
		v, e := s.RestorePoint(r.ID)
		if e == nil {
			b.Logs.Configure()
		}
		return v, e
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
	case "highlights":
		return s.Highlights(r.Lines)
	case "word":
		return core.Word(r.Name, r.Text, r.Cols)
	case "init":
		return map[string]any{"version": core.Version, "bundledVersion": bundledVersion, "data": s.Snapshot(), "warning": a.startupWarning, "pending": b.PendingTransfers()}, nil
	case "snapshot":
		return s.Snapshot(), nil
	case "recordings":
		return b.Logs.Search(r.Name, r.Dir, r.Text, r.Rows)
	case "replay":
		return b.Logs.Replay(r.ID)
	case "removeRecording":
		return nil, b.Logs.Delete(r.ID)
	case "spaces":
		return s.Spaces(), nil
	case "saveSpace":
		return nil, s.SaveSpace(r.Name, r.Layout, r.Kind == "replace")
	case "removeSpace":
		return nil, s.RemoveSpace(r.Name)
	case "loadLayout":
		return s.LoadLayout()
	case "saveLayout":
		return nil, s.SaveLayout(r.Layout)
	case "saveHost":
		return s.SaveHost(r.Host, r.Password, r.Forget)
	case "batchHosts":
		return nil, s.EditHosts(r.Targets, r.Changes)
	case "group":
		return nil, s.Group(r.Name, r.Text)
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
		b.Logs.Configure()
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
	case "alert":
		if a.notify == nil || !s.Options().MonitorNotify {
			return nil, nil
		}
		if len(r.Text) > 800 || strings.ContainsAny(r.Text, "\x00\n\r") {
			return nil, errors.New("无效监控通知")
		}
		return nil, a.notify(r.Text)
	case "forwards":
		return b.Forwards(), nil
	case "saveForward":
		return b.SaveForward(r.ID, r.Forward)
	case "deleteForward":
		return nil, b.DeleteForward(r.Name)
	case "startForward":
		return nil, b.StartForward(r.ID, r.Name)
	case "stopForward":
		return nil, b.StopForward(r.Name)
	case "stats":
		return b.Stats(r.ID)
	case "resources":
		return b.Resources(r.ID)
	case "cwd":
		return b.WorkingDirectory(r.ID, r.Dir)
	case "list":
		return a.remoteList(r)
	case "filterFiles":
		return a.filterFiles(r)
	case "cancelFilter":
		if r.Kind == "directory" {
			a.filters.release(r.Token)
		} else if r.Token != "" {
			a.filters.reset(r.Token)
		}
		return nil, nil
	case "transferFiltered":
		return a.transferFiltered(r)
	case "searchFiles":
		return b.SearchRemote(r.ID, r.Dir, r.Name)
	case "panelUp", "panelDown":
		return a.panelBatch(r, action == "panelUp")
	case "bookmarks":
		return b.Bookmarks(r.ID, r.Dir, r.Kind)
	case "localPanel":
		return a.localPanel(r)
	case "localUpload":
		local, e := a.local.selected(r.Revision, r.Name, true)
		if e != nil {
			return nil, e
		}
		r.Paths = []string{local}
		r.Targets = nil
		return a.upload(r)
	case "fileOp":
		return nil, b.ChangeFile(r.ID, r.Kind, r.Dir, r.Name, r.Text)
	case "cancel":
		b.Cancel(r.ID)
		return nil, nil
	case "pause":
		b.Pause(r.ID)
		return nil, nil
	case "retry", "discardJob":
		return nil, b.Retry(r.ID, r.Name, action == "discardJob")
	case "readText", "saveRemoteText":
		return b.EditText(r.ID, r.Dir, r.Name, r.Revision, r.Text, action == "saveRemoteText")
	case "editOutside":
		return a.editors.open(r.Name, r.Text)
	case "readOutside":
		return a.editors.read(r.ID)
	case "dropOutside":
		a.editors.forget(r.ID)
		return nil, nil
	case "upload":
		return a.upload(r)
	case "download":
		if r.Name == "" || r.Name == "." || r.Name == ".." || path.Base(r.Name) != r.Name || strings.ContainsAny(r.Name, "/\\\x00\r\n") {
			return nil, errors.New("文件名无效")
		}
		var target string
		folder := r.Kind == "folder"
		if r.Revision != "" {
			var e error
			target, e = a.local.selected(r.Revision, r.Name, false)
			if e != nil {
				return nil, e
			}
		} else if folder {
			d, err := a.ui.pick("destination")
			if err != nil || len(d) == 0 || d[0] == "" {
				return nil, err
			}
			if !filepath.IsLocal(r.Name) {
				return nil, errors.New("目录名无效，请先改名")
			}
			target = filepath.Join(d[0], r.Name)
		} else {
			var err error
			target, err = a.ui.save("download", suggestFile(r.Name))
			if err != nil || target == "" {
				return nil, err
			}
		}
		return b.Queue([]core.CopyRequest{{Session: r.ID, Direction: "down", Remote: path.Join(r.Dir, r.Name), Local: target, Directory: folder, Conflict: r.Conflict}})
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
		if strings.EqualFold(filepath.Ext(names[0]), ".xlsx") {
			return s.ImportExcel(data)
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
func (a *Desktop) upload(r request) (any, error) {
	targets := r.Targets
	if len(targets) == 0 {
		targets = []string{r.ID}
	}
	if len(targets) > 128 {
		return nil, errors.New("一次最多选择 128 台服务器")
	}
	var labels []string
	for _, id := range targets {
		label, e := a.engine.UploadTarget(id, r.Dir)
		if e != nil {
			return nil, e
		}
		labels = append(labels, label)
	}
	files := r.Paths
	drop := len(files) > 0
	if !drop {
		var e error
		kind := "files"
		if r.Kind == "folder" {
			kind = "folder"
		}
		files, e = a.ui.pick(kind)
		if e != nil || len(files) == 0 || files[0] == "" {
			return nil, e
		}
	}
	if len(files)*len(targets) > 256 {
		return nil, errors.New("文件数量与目标数量的乘积不能超过 256")
	}
	if drop || len(targets) > 1 || r.Conflict == "replace" {
		label := strings.Join(labels[:min(len(labels), 8)], "\n")
		if len(labels) > 8 {
			label += fmt.Sprintf("\n…共 %d 个目标", len(labels))
		}
		if r.Conflict == "replace" {
			label += "\n同名文件将被覆盖"
		}
		if !a.ui.approveUpload(files, label) {
			return nil, nil
		}
	}
	var requests []core.CopyRequest
	for _, file := range files {
		for _, id := range targets {
			requests = append(requests, core.CopyRequest{Session: id, Direction: "up", Remote: r.Dir, Local: file, Conflict: r.Conflict})
		}
	}
	return a.engine.Queue(requests)
}
