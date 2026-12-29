package core

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestMacWriterCompatibility(t *testing.T) {
	dir := os.Getenv("XTP_MAC_FIXTURES")
	if dir == "" {
		t.Skip("generate macOS archives with scripts/mac-fixture.sh")
	}
	for _, file := range []string{"portable", "encrypted"} {
		t.Run(file, func(t *testing.T) {
			raw, e := os.ReadFile(filepath.Join(dir, file+".xtp"))
			must(t, e)
			m, e := ReadMacImport(bytes.NewReader(raw))
			must(t, e)
			defer m.Discard()
			p, e := m.Preview("")
			must(t, e)
			if file == "encrypted" {
				if !p.Protected || p.Count != 0 {
					t.Fatal(p)
				}
				if _, e = m.Preview("incorrect"); e == nil {
					t.Fatal("accepted wrong password")
				}
				p, e = m.Preview("fixture-测试")
				must(t, e)
				if p.Missing != 0 {
					t.Fatal(p)
				}
			} else if p.Missing != 1 {
				t.Fatal(p)
			}
			if p.Count != 2 || p.Protected {
				t.Fatal(p)
			}
			s := tempStore(t)
			if n, e := m.Import(s, "ops"); n != 2 || e != nil {
				t.Fatal(n, e)
			}
			if n, e := m.Import(s, "ops"); n != 0 || e != nil {
				t.Fatal("duplicate", n, e)
			}
			d := s.Snapshot()
			a, b := d.Hosts[0], d.Hosts[1]
			if a.User != "ops" || a.Name != "研发服务" || a.Group != "数据中心 / 研发" || a.Port != 2222 || a.Tags != "Web" || !a.Starred || b.Protocol != "sftp" || b.Address() != "[2001:db8::5]:22" || b.User != "files" {
				t.Fatal(d.Hosts)
			}
			data, _ := json.Marshal(d)
			if bytes.Contains(data, []byte("TEST-SECRET")) || len(s.data.Secrets) != 0 || len(d.Credentials) != 0 || a.Credential != "" || a.Saved || a.Key != "" {
				t.Fatal("imported non-inventory fields")
			}
		})
	}
}

func TestMacImportRestrictions(t *testing.T) {
	raw := []byte(`{"schema":1,"sections":["sessions","folders"],"library":{"schema":1,"folders":[{"id":"f","name":"Team"}],"hosts":[{"host":"db.example.invalid","folder":"f","transport":"SSH","login":{"user":"ops","keyPath":"/ignored"}},{"host":"ftp.example.invalid","transport":"FTP","credential":"ref","login":{"user":"stale"}}],"credentials":[{"id":"ref","login":{"user":"ignored"}}]},"passwords":{"ref":"ignored"}}`)
	hosts, e := readInventory(raw, false)
	must(t, e)
	if len(hosts) != 2 || hosts[1].User != "" || hosts[1].Port != 21 || hosts[0].Key != "" || hosts[0].Group != "Team" {
		t.Fatal(hosts)
	}
	s := tempStore(t)
	m := &MacImport{hosts: hosts}
	if n, e := m.Import(s, ""); n != 1 || e != nil {
		t.Fatal(n, e)
	}
	if n, e := m.Import(s, "bad user"); n != 0 || e == nil {
		t.Fatal(n, e)
	}
	if n, e := m.Import(s, "bob"); n != 1 || e != nil {
		t.Fatal(n, e)
	}
	corrupt := bytes.Replace(raw, []byte(`"name":"Team"`), []byte(`"name":"Team","parent":"f"`), 1)
	if _, e := readInventory(corrupt, false); e == nil {
		t.Fatal("folder cycle")
	}
	for _, kind := range []byte{0, 1, 2, 3} {
		h := make([]byte, 45)
		copy(h, "XTPro1\r\n")
		h[8] = kind
		binary.BigEndian.PutUint32(h[41:], uint32(len(raw)))
		if _, e := ReadMacImport(bytes.NewReader(h)); e == nil {
			t.Fatal("truncated archive")
		}
		if kind >= 2 {
			if _, e := ReadMacImport(bytes.NewReader(append(h, raw...))); e == nil {
				t.Fatal("accepted restore point")
			}
		}
	}
}
