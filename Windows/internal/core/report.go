package core

import (
	"archive/zip"
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"unicode/utf8"
)

// Text columns always use inlineStr, including output starting with = or +.
// No macro, formula, embedded link, or shell command is added to the report.
func ExecutionWorkbook(rows []Execution) ([]byte, error) {
	if len(rows) < 1 || len(rows) > 128 {
		return nil, errors.New("没有可导出的结果")
	}
	var buf bytes.Buffer
	z := zip.NewWriter(&buf)
	write := func(name, text string) error {
		w, e := z.Create(name)
		if e != nil {
			return e
		}
		_, e = w.Write([]byte(`<?xml version="1.0" encoding="UTF-8" standalone="yes"?>` + text))
		return e
	}
	files := [][2]string{
		{"[Content_Types].xml", `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>`},
		{"_rels/.rels", `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>`},
		{"xl/workbook.xml", `<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="执行结果" sheetId="1" r:id="rId1"/></sheets></workbook>`},
		{"xl/_rels/workbook.xml.rels", `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>`},
	}
	for _, f := range files {
		if e := write(f[0], f[1]); e != nil {
			return nil, e
		}
	}
	var b strings.Builder
	b.WriteString(`<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews><cols>`)
	for i, n := range []int{24, 36, 13, 15, 12, 75, 48, 40} {
		fmt.Fprintf(&b, `<col min="%d" max="%d" width="%d" customWidth="1"/>`, i+1, i+1, n)
	}
	b.WriteString("</cols><sheetData>")
	line := func(n int, fields ...string) {
		fmt.Fprintf(&b, `<row r="%d">`, n)
		for i, v := range fields {
			if n > 1 && (i == 3 || i == 4) && v != "" {
				fmt.Fprintf(&b, `<c r="%c%d"><v>%s</v></c>`, 'A'+i, n, v)
				continue
			}
			fmt.Fprintf(&b, `<c r="%c%d" t="inlineStr"><is><t xml:space="preserve">`, 'A'+i, n)
			if len(v) > 32760 {
				v = v[:32760]
				for len(v) > 0 && !utf8.ValidString(v) {
					v = v[:len(v)-1]
				}
				v += "…"
			}
			_ = xml.EscapeText(&b, []byte(v))
			b.WriteString("</t></is></c>")
		}
		b.WriteString("</row>")
	}
	line(1, "会话", "账号与地址", "状态", "耗时（毫秒）", "退出码", "标准输出", "错误输出", "说明")
	status := map[string]string{"ok": "成功", "failed": "失败", "cancelled": "已停止", "timeout": "超时"}
	for i, r := range rows {
		if status[r.Status] == "" {
			return nil, errors.New("请等待全部任务结束再导出")
		}
		code := ""
		if r.Code >= 0 {
			code = strconv.Itoa(r.Code)
		}
		if r.Truncated || len(r.Output) > 32760 || len(r.Stderr) > 32760 {
			r.Detail += "（内容截断）"
		}
		line(i+2, r.Label, r.Address, status[r.Status], strconv.FormatInt(r.Millis, 10), code, r.Output, r.Stderr, r.Detail)
	}
	fmt.Fprintf(&b, `</sheetData><autoFilter ref="A1:H%d"/></worksheet>`, len(rows)+1)
	if err := write("xl/worksheets/sheet1.xml", b.String()); err != nil {
		return nil, err
	}
	if err := z.Close(); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}
