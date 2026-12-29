package core

import (
	"archive/zip"
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestImportTemplate(t *testing.T) {
	s := tempStore(t)
	data, err := os.ReadFile("../../installer/sessions.csv")
	must(t, err)
	for _, want := range []int{3, 0} {
		n, err := s.ImportCSV(data)
		must(t, err)
		if n != want {
			t.Fatalf("imported %d instead of %d", n, want)
		}
	}
	got := s.Snapshot().Hosts
	if got[1].Encoding != "gbk" || got[0].Group != "演示 / 华东" || got[2].Room == "" || got[1].Saved || got[1].Credential != "" {
		t.Fatal("unexpected session metadata")
	}
}

func TestInventoryBatchAndGroups(t *testing.T) {
	s := tempStore(t)
	a, e := s.SaveHost(Host{Host: "app.example.org", User: "demo", Group: "北京/研发/日志"}, "test only", false)
	must(t, e)
	b, e := s.SaveHost(Host{Host: "ftp.example.org", Protocol: "ftp", User: "demo"}, "test only", false)
	must(t, e)
	must(t, s.Group("", "北京/研发/存储"))
	must(t, s.Group("北京/研发", "上海/测试"))
	if s.Snapshot().Hosts[0].Group != "上海 / 测试 / 日志" || s.Snapshot().Groups[0] != "上海 / 测试 / 存储" {
		t.Fatal("nested move")
	}
	must(t, s.SaveCredential(Credential{Name: "test", User: "qa"}, "test only", false))
	cred := s.Snapshot().Credentials[0].ID
	ids := []string{a.ID, b.ID}
	port := 2222
	if s.EditHosts(ids, HostChanges{Port: &port, Credential: &cred}) == nil {
		t.Fatal("ssh credential applied to ftp")
	}
	if s.EditHosts([]string{a.ID, "gone"}, HostChanges{Port: &port}) == nil {
		t.Fatal("stale selection")
	}
	group := "华东/新组"
	tags := "验证"
	must(t, s.EditHosts(ids, HostChanges{Group: &group, Tags: &tags}))
	s, e = OpenStore(filepath.Dir(s.file), s.p)
	must(t, e)
	for _, h := range s.Snapshot().Hosts {
		if h.Group != "华东 / 新组" || h.Tags != tags || h.Port == port || !h.Saved || h.Credential != "" {
			t.Fatalf("partial commit: %#v", h)
		}
	}
	must(t, s.EditHosts(ids[:1], HostChanges{Port: &port, Credential: &cred}))
	h := s.Snapshot().Hosts[0]
	if h.Credential != cred || h.User != "qa" || s.data.Secrets[a.ID] != "" || s.data.Secrets[b.ID] == "" {
		t.Fatal("auth identity")
	}
}
func TestExcelInventory(t *testing.T) {
	s := tempStore(t)
	excel := func(formula, mode string) []byte {
		var b bytes.Buffer
		w := zip.NewWriter(&b)
		files := map[string]string{
			"xl/workbook.xml":            `<workbook xmlns:r="test"><sheets><sheet name="sheet" r:id="rId7"/></sheets></workbook>`,
			"xl/_rels/workbook.xml.rels": `<Relationships><Relationship Id="rId7" Target="/xl/worksheets/sheet7.xml" TargetMode="` + mode + `"/></Relationships>`,
			"xl/sharedStrings.xml":       `<sst><si><t>主机</t></si><si><r><t>管理</t></r><r><t>节点</t></r></si></sst>`,
			"xl/worksheets/sheet7.xml":   `<worksheet><sheetData><row/><row><c t="s"><v>0</v></c><c t="inlineStr"><is><t>用户名</t></is></c><c><v>名称</v></c><c><v>端口</v></c><c><v>标签</v></c><c><v>机房</v></c><c><v>编码</v></c></row><row><c r="A3"><v>db.example.org</v></c><c r="B3"><v>tester</v></c><c t="s"><v>1</v></c><c r="D3">` + formula + `<v>2211</v></c><c r="F3"><v>一区</v></c><c><v>GBK</v></c></row></sheetData></worksheet>`}
		for k, v := range files {
			f, e := w.Create(k)
			must(t, e)
			_, e = f.Write([]byte(v))
			must(t, e)
		}
		must(t, w.Close())
		return b.Bytes()
	}
	if _, e := s.ImportExcel(excel("<f>1+2</f>", "")); e == nil {
		t.Fatal("formula")
	}
	if _, e := s.ImportExcel(excel("", "External")); e == nil {
		t.Fatal("external")
	}
	for i := 1; i >= 0; i-- {
		n, e := s.ImportExcel(excel("", ""))
		must(t, e)
		if n != i {
			t.Fatal("dedup", n)
		}
	}
	h := s.Snapshot().Hosts[0]
	if h.Room != "一区" || h.Name != "管理节点" || h.Port != 2211 || h.Encoding != "gbk" || h.Tags != "" {
		t.Fatal(h)
	}
	data, e := s.CSV()
	must(t, e)
	if !strings.Contains(string(data), "一区") {
		t.Fatal("assets lost on export")
	}
	n, e := s.ImportCSV(data)
	must(t, e)
	if n != 0 {
		t.Fatal("duplicate")
	}
}
