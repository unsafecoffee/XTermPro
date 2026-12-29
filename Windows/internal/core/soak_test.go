package core

import (
	"bytes"
	"context"
	"encoding/base64"
	"fmt"
	"os"
	"runtime"
	"strconv"
	"strings"
	"testing"
	"time"
)

func prepareHosts(t *testing.T, s *Store, count int) {
	t.Helper()
	var csv strings.Builder
	csv.WriteString("host,user,group\n")
	for i := range count {
		fmt.Fprintf(&csv, "host-%d.example.org,tester,group-%d\n", i, i/25)
	}
	n, e := s.ImportCSV([]byte(csv.String()))
	must(t, e)
	if n != count {
		t.Fatal("inventory incomplete")
	}
}
func TestThousandProfiles(t *testing.T) {
	s := tempStore(t)
	prepareHosts(t, s, 1000)
	b := NewBroker(s)
	defer b.Shutdown()
	ep := endpoint{broker: b, ctx: b.ctx}
	h := s.Snapshot().Hosts[999]
	got, e := ep.resolve(Connect{Host: Host{Host: h.Host, Protocol: "ssh", Port: 22}})
	must(t, e)
	if got.ID != h.ID {
		t.Fatal("profile mismatch")
	}
	a := testing.AllocsPerRun(200, func() {
		v, err := ep.resolve(Connect{Profile: h.ID})
		if err != nil || v.ID != h.ID {
			t.Fatal("wrong last profile")
		}
	})
	t.Logf("1000 profiles, final profile lookup %.1f allocations", a)
	if a > 3 {
		t.Fatal("inventory copied on each connection")
	}
	data := s.Snapshot()
	if len(data.Hosts) != 1000 || data.Hosts[0].Host != "host-0.example.org" {
		t.Fatal("lookup changed inventory")
	}
}

// Opt-in paced traffic to exercise repeated archive rotation and native
// backpressure. No external services, hostnames or real user data are read.
func TestOutputSoak(t *testing.T) {
	seconds, _ := strconv.Atoi(os.Getenv("XTP_SOAK_SECONDS"))
	if seconds < 10 {
		t.Skip("set XTP_SOAK_SECONDS=180 for the sustained-output test")
	}
	s := tempStore(t)
	prepareHosts(t, s, 1000)
	opts := s.Options()
	opts.LogOutput = true
	opts.LogMB = 16
	must(t, s.Preferences(opts, nil))
	b := NewBroker(s)
	defer b.Shutdown()
	const active = 30
	streams := make([]*endpoint, active)
	fixtures := s.Snapshot().Hosts
	for i := range streams {
		streams[i] = &endpoint{ctx: b.ctx, broker: b, id: strconv.Itoa(i), host: fixtures[i], cols: 134, rows: 36}
	}
	packet := bytes.Repeat([]byte("2026-01-01 sample|ok 0123456789 日志输出\r\n"), 96)
	encoded := base64.StdEncoding.EncodeToString(packet)
	done := make(chan int64, 1)
	ctx, cancel := context.WithTimeout(b.ctx, time.Duration(seconds)*time.Second)
	defer cancel()
	go func() {
		ticker := time.NewTicker(40 * time.Millisecond)
		defer ticker.Stop()
		var n int64
		for {
			select {
			case <-ctx.Done():
				for _, ep := range streams {
					b.Logs.finish(ep.id)
				}
				b.frames <- Frame{Kind: "end"}
				done <- n
				return
			case <-ticker.C:
				for _, ep := range streams {
					ep.pump(bytes.NewReader(packet))
					n++
				}
			}
		}
	}()
	var frames, base int64
	start := time.Now()
	next := time.Now().Add(10 * time.Second)
	for {
		batch := b.Poll()
		for _, f := range batch {
			if f.Kind == "end" {
				if n := <-done; n != frames {
					t.Fatal("output dropped", n, frames)
				}
				v, e := b.Logs.Search("", "", "", 0)
				must(t, e)
				if v.Size > 16<<20 || v.Total == 0 || v.Warning != "" || !v.Enabled {
					t.Fatal("archive rotation failed", v)
				}
				t.Logf("%d frames / %.1f MiB, archive %.1f MiB, %d segments", frames, float64(frames)*float64(len(packet))/(1<<20), float64(v.Size)/(1<<20), v.Total)
				return
			}
			if f.Kind != "output" || f.Data != encoded {
				t.Fatal("changed data")
			}
			frames++
		}
		if time.Now().After(next) {
			runtime.GC()
			var m runtime.MemStats
			runtime.ReadMemStats(&m)
			if base == 0 {
				base = int64(m.HeapAlloc)
			}
			if int64(m.HeapAlloc) > base+12<<20 {
				t.Fatal("retained native heap increased by more than 12 MiB")
			}
			t.Logf("%.0fs / %d frames / %.2f MiB Go heap / %d goroutines", time.Since(start).Seconds(), frames, float64(m.HeapAlloc)/(1<<20), runtime.NumGoroutine())
			next = next.Add(15 * time.Second)
		}
	}
}
