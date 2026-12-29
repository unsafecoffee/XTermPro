package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

const releasesAPI = "https://api.github.com/repos/unsafecoffee/XTermPro/releases?per_page=100"
const releaseFiles = "https://github.com/unsafecoffee/XTermPro/releases/download/"
const maxPackage = 300 << 20

var versionPattern = regexp.MustCompile(`^([0-9]{1,6})\.([0-9]{1,6})\.([0-9]{1,6})(?:-(preview|rc)\.([0-9]{1,6}))?$`)

type releaseVersion [5]int

func parseVersion(name string) (releaseVersion, bool) {
	var v releaseVersion
	m := versionPattern.FindStringSubmatch(name)
	if m == nil {
		return v, false
	}
	for i := range 3 {
		v[i], _ = strconv.Atoi(m[i+1])
	}
	v[3] = map[string]int{"preview": 0, "rc": 1, "": 2}[m[4]]
	v[4], _ = strconv.Atoi(m[5])
	return v, true
}
func (v releaseVersion) newer(w releaseVersion) bool {
	for i := range v {
		if v[i] != w[i] {
			return v[i] > w[i]
		}
	}
	return false
}

type releaseAsset struct {
	Name   string `json:"name"`
	URL    string `json:"browser_download_url"`
	Digest string `json:"digest"`
	Size   int64  `json:"size"`
	State  string `json:"state"`
}
type release struct {
	Tag     string         `json:"tag_name"`
	Draft   bool           `json:"draft"`
	Preview bool           `json:"prerelease"`
	Assets  []releaseAsset `json:"assets"`
}
type updateState struct {
	Checked   int64  `json:"checked"`
	Track     string `json:"track"`
	Arch      string `json:"arch"`
	Portable  bool   `json:"portable"`
	Latest    string `json:"latest"`
	Message   string `json:"message"`
	Available bool   `json:"available"`
	Size      int64  `json:"size"`
	Ready     bool   `json:"ready"`
	Error     bool   `json:"error"`
	Busy      bool   `json:"busy"`
	Received  int64  `json:"received"`
}
type updater struct {
	mu       sync.Mutex
	busy     atomic.Bool
	pending  atomic.Bool
	received atomic.Int64
	client   *http.Client
	store    *core.Store
	arch     string
	portable bool
	state    updateState
	asset    releaseAsset
	local    string
	approve  func(string) bool
	reveal   func(string) error
	quit     func()
}

func allowRedirect(req *http.Request, via []*http.Request) error {
	u := req.URL
	if len(via) == 0 || len(via) > 4 || u.Scheme != "https" || u.User != nil || u.Port() != "" || via[0].URL.Host != "github.com" {
		return errors.New("已阻止非 GitHub 重定向")
	}
	switch u.Host {
	case "release-assets.githubusercontent.com", "objects.githubusercontent.com", "github-releases.githubusercontent.com":
		return nil
	}
	return errors.New("已阻止未知下载地址")
}
func newUpdater(s *core.Store, portable bool) *updater {
	arch := map[string]string{"amd64": "x64", "arm64": "arm64"}[runtime.GOARCH]
	u := &updater{store: s, arch: arch, portable: portable, client: &http.Client{CheckRedirect: allowRedirect}}
	u.state = updateState{Arch: arch, Portable: portable}
	return u
}
func (u *updater) snapshot() updateState {
	u.mu.Lock()
	defer u.mu.Unlock()
	v := u.state
	v.Busy = u.busy.Load()
	v.Received = u.received.Load()
	return v
}
func (u *updater) selectVersion(releases []release, track string) (updateState, releaseAsset) {
	v := updateState{Track: track, Arch: u.arch, Portable: u.portable, Checked: time.Now().UnixMilli()}
	var best releaseVersion
	var asset releaseAsset
	suffix := "-setup.exe"
	if u.portable {
		suffix = "-portable.zip"
	}
	for _, r := range releases {
		if r.Draft {
			continue
		}
		name := strings.TrimPrefix(strings.TrimPrefix(r.Tag, "windows-"), "v")
		parsed, ok := parseVersion(name)
		if !ok || track == "stable" && (r.Preview || parsed[3] != 2) || !parsed.newer(best) {
			continue
		}
		expected := "XTerm-Pro-" + name + "-windows-" + u.arch + suffix
		for _, a := range r.Assets {
			if a.Name != expected || a.State != "uploaded" || a.Size < 1 || a.Size > maxPackage || a.URL != releaseFiles+r.Tag+"/"+expected {
				continue
			}
			v.Latest = name
			v.Size = a.Size
			best = parsed
			asset = a
			break
		}
	}
	local, _ := parseVersion(core.Version)
	switch {
	case v.Latest == "":
		v.Message = "此渠道尚无适用的 Windows " + u.arch + " 版本"
	case !best.newer(local):
		v.Message = "当前渠道没有更高的 Windows 版本"
	default:
		hash, e := hex.DecodeString(strings.TrimPrefix(asset.Digest, "sha256:"))
		if !strings.HasPrefix(asset.Digest, "sha256:") || e != nil || len(hash) != sha256.Size {
			v.Message = "发现 " + v.Latest + "，未提供有效的 SHA-256，已暂停下载"
			v.Error = true
		} else {
			v.Available = true
			v.Message = "可更新至 " + v.Latest
		}
	}
	return v, asset
}
func (u *updater) fetch(ctx context.Context, src string) (*http.Response, error) {
	req, e := http.NewRequestWithContext(ctx, http.MethodGet, src, nil)
	if e != nil {
		return nil, e
	}
	req.Header.Set("User-Agent", "XTerm-Pro-Windows/"+core.Version)
	if src == releasesAPI {
		req.Header.Set("Accept", "application/vnd.github+json")
	}
	res, e := u.client.Do(req)
	if e != nil {
		if errors.Is(e, context.DeadlineExceeded) {
			return nil, errors.New("GitHub 请求超时，请检查网络后重试")
		}
		return nil, errors.New("无法连接 GitHub，请检查网络或代理设置")
	}
	if res.StatusCode != http.StatusOK {
		res.Body.Close()
		if res.StatusCode == 403 || res.StatusCode == 429 {
			return nil, errors.New("GitHub 暂时限制请求，请稍后再试")
		}
		return nil, fmt.Errorf("GitHub 请求失败 · HTTP %d", res.StatusCode)
	}
	return res, nil
}
func (u *updater) fetchReleases() ([]release, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 18*time.Second)
	defer cancel()
	resp, e := u.fetch(ctx, releasesAPI)
	if e != nil {
		return nil, e
	}
	defer resp.Body.Close()
	contents, e := io.ReadAll(io.LimitReader(resp.Body, (12<<20)+1))
	var list []release
	if e != nil || len(contents) > 12<<20 || json.Unmarshal(contents, &list) != nil || list == nil {
		return nil, errors.New("未收到完整的 GitHub 发布列表")
	}
	return list, nil
}
func (u *updater) check(track string, daily bool) (updateState, error) {
	if daily {
		opts := u.store.Options()
		if !opts.CheckDaily {
			return u.snapshot(), nil
		}
		track = opts.UpdateTrack
	}
	if track == "" {
		track = "preview"
	}
	if track != "stable" && track != "preview" {
		return updateState{}, errors.New("更新渠道无效")
	}
	if !u.busy.CompareAndSwap(false, true) {
		return u.snapshot(), nil
	}
	defer u.busy.Store(false)
	if u.pending.Load() {
		return u.snapshot(), nil
	}
	stamp := filepath.Join(u.store.UpdateDir(), "last-"+track+".txt")
	if daily {
		if raw, e := os.ReadFile(stamp); e == nil {
			if ms, e := strconv.ParseInt(string(raw), 10, 64); e == nil {
				since := time.Since(time.UnixMilli(ms))
				if since >= 0 && since < 24*time.Hour {
					v := u.snapshot()
					v.Busy = false
					return v, nil
				}
			}
		}
	}
	u.received.Store(0)
	list, e := u.fetchReleases()
	v, asset := u.selectVersion(list, track)
	if e != nil {
		v.Message = "检查失败 · " + e.Error()
		v.Error = true
	}
	if os.MkdirAll(u.store.UpdateDir(), 0700) == nil {
		_ = core.AtomicWrite(stamp, []byte(strconv.FormatInt(v.Checked, 10)))
	}
	u.mu.Lock()
	if asset == u.asset && u.state.Ready && u.state.Track == track {
		v.Ready = true
		v.Message = u.state.Message
	} else {
		u.local = ""
	}
	u.state, u.asset = v, asset
	u.mu.Unlock()
	return v, nil
}

type progressWriter struct{ n *atomic.Int64 }

func (w progressWriter) Write(b []byte) (int, error) { w.n.Add(int64(len(b))); return len(b), nil }
func (u *updater) download(version string) (updateState, error) {
	if !u.busy.CompareAndSwap(false, true) {
		return updateState{}, errors.New("正在检查或下载更新")
	}
	defer u.busy.Store(false)
	u.mu.Lock()
	v, a := u.state, u.asset
	u.mu.Unlock()
	if !v.Available || version != v.Latest || v.Ready || u.pending.Load() {
		return v, errors.New("请重新检查更新")
	}
	u.received.Store(0)
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Minute)
	defer cancel()
	res, e := u.fetch(ctx, a.URL)
	if e != nil {
		return v, e
	}
	defer res.Body.Close()
	if e = os.MkdirAll(u.store.UpdateDir(), 0700); e != nil {
		return v, e
	}
	folder, e := os.MkdirTemp(u.store.UpdateDir(), "release-")
	if e != nil {
		return v, e
	}
	success := false
	defer func() {
		if !success {
			_ = os.RemoveAll(folder)
		}
	}()
	tmp := filepath.Join(folder, "package.part")
	file, e := os.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if e != nil {
		return v, e
	}
	hash := sha256.New()
	n, e := io.Copy(io.MultiWriter(file, hash, progressWriter{&u.received}), io.LimitReader(res.Body, a.Size+1))
	if e == nil {
		e = file.Sync()
	}
	if closer := file.Close(); e == nil {
		e = closer
	}
	if e != nil || n != a.Size {
		return v, errors.New("下载不完整，已丢弃临时文件")
	}
	if "sha256:"+hex.EncodeToString(hash.Sum(nil)) != strings.ToLower(a.Digest) {
		return v, errors.New("更新包 SHA-256 不一致，已丢弃临时文件")
	}
	if _, e = u.store.CreatePoint("更新至 " + v.Latest + " 前"); e != nil {
		return v, fmt.Errorf("创建恢复点失败，已停止更新 · %w", e)
	}
	dst := filepath.Join(folder, a.Name)
	if e = os.Rename(tmp, dst); e != nil {
		return v, e
	}
	v.Ready = true
	v.Message = v.Latest + " 已校验，已创建本机恢复点"
	u.mu.Lock()
	u.local, u.state = dst, v
	u.mu.Unlock()
	success = true
	return v, nil
}
func (u *updater) verifiedPath() (string, error) {
	u.mu.Lock()
	v, a, file := u.state, u.asset, u.local
	u.mu.Unlock()
	if !v.Ready || file == "" || filepath.Base(file) != a.Name {
		return "", errors.New("请先检查并下载更新")
	}
	st, e := os.Lstat(file)
	if e != nil || !st.Mode().IsRegular() || st.Size() != a.Size {
		return "", errors.New("更新包已变化，请重新下载")
	}
	f, e := os.Open(file)
	if e != nil {
		return "", e
	}
	defer f.Close()
	h := sha256.New()
	n, e := io.Copy(h, io.LimitReader(f, a.Size+1))
	if e != nil || n != a.Size || "sha256:"+hex.EncodeToString(h.Sum(nil)) != strings.ToLower(a.Digest) {
		return "", errors.New("更新包已变化，请重新下载")
	}
	return file, nil
}
func (u *updater) use(version string, install bool) error {
	if !u.busy.CompareAndSwap(false, true) {
		return errors.New("更新正在进行中")
	}
	defer u.busy.Store(false)
	v := u.snapshot()
	if version != v.Latest || u.pending.Load() {
		return errors.New("请重新检查更新")
	}
	name, e := u.verifiedPath()
	if e != nil {
		u.mu.Lock()
		u.state.Ready = false
		u.local = ""
		u.state.Message = "请重新下载更新"
		u.mu.Unlock()
		return e
	}
	if !install {
		if u.reveal == nil {
			return errors.New("无法打开文件夹")
		}
		return u.reveal(name)
	}
	if u.portable || u.approve == nil || u.quit == nil {
		return errors.New("请在文件夹中查看便携包")
	}
	if u.approve(v.Latest) {
		u.pending.Store(true)
		u.quit()
	}
	return nil
}
