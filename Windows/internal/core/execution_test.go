package core

import (
	"archive/zip"
	"bytes"
	"encoding/xml"
	"io"
	"os"
	"strings"
	"testing"
)

func TestSeparateExec(t *testing.T) {
	l := lab{T: t, Broker: NewBroker(tempStore(t)), dir: serveFixture(t)}
	defer l.Shutdown()
	l.pw = l.read("password")
	l.login(Connect{ID: "one", Host: l.address("ssh")}, "trust", "password")
	l.login(Connect{ID: "two", From: "one"})
	if l.RunSelected(newID(), []string{"one", "two"}, "echo twice", 2) == nil || l.RunSelected(newID(), []string{"one", "gone"}, "echo unknown", 2) == nil {
		t.Fatal("duplicate or invalid session accepted")
	}
	for _, v := range []struct{ cmd, status string }{{"echo 独立", "ok"}, {"fixture unavailable", "failed"}, {"fixture slow", "timeout"}, {"fixture slow", "cancelled"}} {
		token := newID()
		must(t, l.RunSelected(token, []string{"one"}, v.cmd, 1))
		var item Execution
		l.until(token, func(f Frame) bool {
			if f.Kind == "result" {
				item = f.Meta.(Execution)
				if v.status == "cancelled" && item.Status == "running" {
					l.StopRun(token)
				}
			}
			return f.Kind == "runDone"
		})
		if item.Status != v.status || v.status == "ok" && (!strings.Contains(item.Output, "独立") || item.Code != 0) || v.status == "failed" && (item.Code == 0 || item.Stderr == "") {
			t.Fatalf("%s: %+v", v.status, item)
		}
	}
	must(t, l.Input("one", "echo still-here\r"))
	l.output("one", "reply: echo still-here")
	var out cappedText
	_, _ = out.Write(make([]byte, 128<<10))
	if out.buf.Len() != 32<<10 || !out.truncated {
		t.Fatal("uncapped data")
	}
}
func TestWorkbook(t *testing.T) {
	b, e := ExecutionWorkbook([]Execution{{Label: "应用 A", Status: "ok", Code: 0, Output: "=1+2 & <tag>"}, {Status: "failed", Code: 23, Output: strings.Repeat("中文", 9000)}})
	must(t, e)
	z, e := zip.NewReader(bytes.NewReader(b), int64(len(b)))
	must(t, e)
	for _, f := range z.File {
		r, e := f.Open()
		must(t, e)
		d, e := io.ReadAll(r)
		must(t, e)
		r.Close()
		if strings.HasSuffix(f.Name, "sheet1.xml") && (!bytes.Contains(d, []byte("=1+2 &amp; &lt;tag&gt;")) || bytes.Contains(d, []byte("<f>"))) {
			t.Fatal("report encoding")
		}
		x := xml.NewDecoder(bytes.NewReader(d))
		for {
			_, e := x.Token()
			if e == io.EOF {
				break
			}
			must(t, e)
		}
	}
	if p := os.Getenv("XTP_TEST_XLSX"); p != "" {
		must(t, os.WriteFile(p, b, 0600))
	}
}
