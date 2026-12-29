package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/unsafecoffee/XTermPro/windows/internal/core"
)

type fakeReleases func(*http.Request) (*http.Response, error)

func (f fakeReleases) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

var demoAsset = []byte("XTerm Pro updater fixture - inert data")

func sampleRelease(version, arch, kind string) release {
	filename := "XTerm-Pro-" + version + "-windows-" + arch + "-" + kind
	return release{Tag: "v" + version, Preview: strings.Contains(version, "-"), Assets: []releaseAsset{{Name: filename, URL: releaseFiles + "v" + version + "/" + filename, Size: int64(len(demoAsset)), Digest: fmt.Sprintf("sha256:%x", sha256.Sum256(demoAsset)), State: "uploaded"}}}
}
func fakeFeed(releases []release, body []byte, calls *atomic.Int64) fakeReleases {
	data, _ := json.Marshal(releases)
	return func(req *http.Request) (*http.Response, error) {
		if calls != nil {
			calls.Add(1)
		}
		payload := body
		if req.URL.String() == releasesAPI {
			payload = data
		} else if !strings.HasPrefix(req.URL.String(), releaseFiles) {
			return nil, fmt.Errorf("unexpected request")
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(bytes.NewReader(payload)), Header: http.Header{}}, nil
	}
}
func TestUpdateRules(t *testing.T) {
	store, _ := labStore(t, t.TempDir())
	u := newUpdater(store, false)
	u.arch = "x64"
	good := sampleRelease("2.0.0-preview.10", "x64", "setup.exe")
	wrong := sampleRelease("3.0.0", "arm64", "setup.exe")
	zip := sampleRelease("4.0.0", "x64", "portable.zip")
	draft := sampleRelease("5.0.0", "x64", "setup.exe")
	draft.Draft = true
	fake := sampleRelease("6.0.0", "x64", "setup.exe")
	fake.Assets[0].URL = "https://github.com/another/project/releases/download/v6/a"
	mac := release{Tag: "v1.0.17", Assets: []releaseAsset{{Name: "XTerm-Pro-universal.dmg"}}}
	current := sampleRelease(core.Version, "x64", "setup.exe")
	v, _ := u.selectVersion([]release{mac}, "preview")
	if v.Latest != "" || v.Available || !strings.Contains(v.Message, "尚无") {
		t.Fatal(v)
	}
	cases := []release{good, mac, current, wrong, zip, draft, fake}
	v, _ = u.selectVersion(cases, "preview")
	if v.Latest != "2.0.0-preview.10" || !v.Available {
		t.Fatal(v)
	}
	v, _ = u.selectVersion(cases, "stable")
	if v.Latest != "" || v.Available {
		t.Fatal(v)
	}
	v, _ = u.selectVersion(append(cases, sampleRelease("2.0.0", "x64", "setup.exe")), "preview")
	if v.Latest != "2.0.0" || !v.Available {
		t.Fatal(v)
	}
	u.arch = "arm64"
	v, _ = u.selectVersion(cases, "stable")
	if v.Latest != "3.0.0" {
		t.Fatal(v)
	}
	u.arch = "x64"
	u.portable = true
	v, _ = u.selectVersion(cases, "stable")
	if v.Latest != "4.0.0" {
		t.Fatal(v)
	}
	u.portable = false
	bad := sampleRelease("3.0.1", "x64", "setup.exe")
	bad.Assets[0].Digest = ""
	v, _ = u.selectVersion([]release{bad}, "stable")
	if v.Available || !v.Error {
		t.Fatal("accepted unverified asset")
	}
	v, _ = u.selectVersion([]release{current, sampleRelease("2.0.0-preview.2", "x64", "setup.exe")}, "preview")
	if v.Available || v.Error {
		t.Fatal("downgrade")
	}
	for _, dest := range []string{"http://release-assets.githubusercontent.com/file", "https://evil.invalid/file", "https://github.com@objects.githubusercontent.com/file", "https://objects.githubusercontent.com:444/file"} {
		u, _ := url.Parse(dest)
		if allowRedirect(&http.Request{URL: u}, []*http.Request{{URL: &url.URL{Host: "github.com"}}}) == nil {
			t.Fatal("redirect", dest)
		}
	}
}
func TestUpdateDownloadAndConsent(t *testing.T) {
	s, _ := labStore(t, t.TempDir())
	u := newUpdater(s, false)
	release1 := sampleRelease("2.0.1", u.arch, "setup.exe")
	var calls atomic.Int64
	set := func(payload []byte) { u.client.Transport = fakeFeed([]release{release1}, payload, &calls) }
	set(demoAsset)
	_, e := u.check("", true)
	if e != nil || calls.Load() != 0 {
		t.Fatal("daily check must be opt in")
	}
	opts := s.Options()
	opts.CheckDaily = true
	if e = s.Preferences(opts, nil); e != nil {
		t.Fatal(e)
	}
	v, e := u.check("", true)
	if e != nil || !v.Available || calls.Load() != 1 {
		t.Fatal(v, e)
	}
	u2 := newUpdater(s, true)
	u2.client.Transport = u.client.Transport
	_, e = u2.check("", true)
	if e != nil || calls.Load() != 1 {
		t.Fatal("daily check not throttled")
	}
	if _, e = u.download("other"); e == nil {
		t.Fatal("version changed")
	}
	for _, payload := range [][]byte{demoAsset[:3], append(bytes.Clone(demoAsset), 1), bytes.Repeat([]byte("x"), len(demoAsset))} {
		set(payload)
		if _, e = u.download(v.Latest); e == nil {
			t.Fatal("corrupt download accepted")
		}
	}
	if p, _ := s.Points(); len(p) != 0 {
		t.Fatal("created a recovery point before verification")
	}
	set(demoAsset)
	v, e = u.download(v.Latest)
	if e != nil || !v.Ready {
		t.Fatal(v, e)
	}
	if p, _ := s.Points(); len(p) != 1 {
		t.Fatal("no recovery point")
	}
	path, e := u.verifiedPath()
	if e != nil || filepath.Base(path) != release1.Assets[0].Name {
		t.Fatal(e)
	}
	quit := false
	u.quit = func() { quit = true }
	u.approve = func(string) bool { return false }
	if e = u.use(v.Latest, true); e != nil || u.pending.Load() || quit {
		t.Fatal("installed without explicit approval")
	}
	if e = os.WriteFile(path, bytes.Repeat([]byte{'x'}, len(demoAsset)), 0600); e != nil {
		t.Fatal(e)
	}
	u.approve = func(string) bool { return true }
	if e = u.use(v.Latest, true); e == nil || quit {
		t.Fatal("tampered installer accepted")
	}
	v, e = u.download(v.Latest)
	if e != nil || !v.Ready {
		t.Fatal(v, e)
	}
	if e = u.use(v.Latest, true); e != nil || !quit || !u.pending.Load() {
		t.Fatal("approved upgrade was not scheduled", e)
	}
}
func TestPublicReleaseLookup(t *testing.T) {
	if os.Getenv("XTP_CHECK_RELEASES") != "1" {
		t.Skip("opt-in public network smoke test")
	}
	s, _ := labStore(t, t.TempDir())
	u := newUpdater(s, false)
	v, e := u.check("preview", false)
	if e != nil || v.Error {
		t.Fatal(v, e)
	}
	t.Log(v.Message, v.Latest)
}
