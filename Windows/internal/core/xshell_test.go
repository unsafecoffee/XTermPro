package core

import (
	"bytes"
	"encoding/json"
	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/encoding/unicode"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestXshellDirectories(t *testing.T) {
	dir := t.TempDir()
	folder := filepath.Join(dir, "运维", "成都")
	must(t, os.MkdirAll(folder, 0700))
	file := func(name string, b []byte) { must(t, os.WriteFile(filepath.Join(folder, name), b, 0600)) }
	data := "[CONNECTION]\r\nProtocol=SSH\r\nHost=mail.example.org\r\nPort=2222\r\n[CONNECTION:AUTHENTICATION]\r\nUserName=ops\r\nPassword=neverKeepMe\r\n[LOGIN]\r\nCommand=neverKeepMe"
	for i, order := range []unicode.Endianness{unicode.LittleEndian, unicode.BigEndian} {
		b, e := unicode.UTF16(order, unicode.UseBOM).NewEncoder().String(data)
		must(t, e)
		file([]string{"01 邮件.xsh", "02 copy.XSH"}[i], []byte(b))
	}
	b, e := simplifiedchinese.GBK.NewEncoder().String("[Connection]\nHost=lab.example.org\nProtocol=SSH\n[Connection:Authentication]\nUserName=演示")
	must(t, e)
	file("03 测试.xsh", []byte(b))
	file("04 sftp.xsh", []byte("[CONNECTION]\nProtocol=SFTP\nHost=files.example.org"))
	file("05 skip.xsh", []byte("[connection]\nHost=x\nProtocol=TELNET"))
	file("06 ignore.ini", []byte(data))
	file("07 invalid.xsh", []byte("[Connection]\nProtocol=SSH\nHost=x\nPort=0"))
	s := tempStore(t)
	p, e := s.PreviewX(dir)
	must(t, e)
	if len(p.Items) != 6 || p.Items[1].Problem == "" || p.Items[0].Host.Port != 2222 || p.Items[0].Host.Group != "运维 / 成都" || p.Items[2].Host.User != "演示" || p.Items[4].Problem == "" || p.Items[5].Problem == "" || len(s.Snapshot().Hosts) != 0 {
		t.Fatalf("%+v", p.Items)
	}
	blob, _ := json.Marshal(p)
	if bytes.Contains(blob, []byte("neverKeepMe")) {
		t.Fatal("unexpected field")
	}
	var ids []string
	for _, v := range p.Items {
		if v.Problem == "" {
			ids = append(ids, v.Host.ID)
		}
	}
	n, e := p.Apply(s, p.ID, ids, "keeper")
	must(t, e)
	if n != 3 || s.Snapshot().Hosts[2].User != "keeper" {
		t.Fatal("import mismatch")
	}
	n, e = p.Apply(s, p.ID, ids, "keeper")
	must(t, e)
	if n != 0 {
		t.Fatal("duplicate")
	}
	p.until = time.Now().Add(-time.Minute)
	if _, e = p.Apply(s, p.ID, ids, "later"); e == nil {
		t.Fatal("expired preview")
	}
}
