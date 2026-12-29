package core

import (
	"errors"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"time"
	_ "time/tzdata" // Windows machines need not have a zoneinfo installation.
)

// FilterSpec carries wall-clock input, never a client-side interpretation of
// a server timestamp. Explicit offsets in records take precedence over Zone.
type FilterSpec struct {
	Name      string `json:"name"`
	Regex     bool   `json:"regex"`
	Recursive bool   `json:"recursive"`
	Mode      string `json:"mode"` // none, auto, name, modified, content
	Probe     bool   `json:"probe"`
	Ordered   bool   `json:"ordered"`
	Zone      string `json:"zone"`
	Format    string `json:"format"`
	Center    string `json:"center"`
	Before    int    `json:"before"`
	After     int    `json:"after"`
	Start     string `json:"start"`
	End       string `json:"end"`
}

type timeSpan struct{ start, end int64 }      // inclusive Unix milliseconds
func (s timeSpan) intersects(v timeSpan) bool { return s.start <= v.end && s.end >= v.start }

type timeFilter struct {
	spec    FilterSpec
	maxRows int
	name    *regexp.Regexp
	zone    *time.Location
	window  timeSpan
	custom  *regexp.Regexp
	tokens  []string
}

var zoneOffset = regexp.MustCompile(`^(?:UTC)?([+-])(\d{2}):?(\d{2})$`)

func filterZone(text string) (*time.Location, error) {
	text = strings.TrimSpace(text)
	switch text {
	case "", "local", "Local":
		return time.Local, nil
	case "UTC", "Z":
		return time.UTC, nil
	}
	if m := zoneOffset.FindStringSubmatch(text); m != nil {
		h, _ := strconv.Atoi(m[2])
		min, _ := strconv.Atoi(m[3])
		if h <= 14 && min < 60 && (h < 14 || min == 0) {
			offset := (h*60 + min) * 60
			if m[1] == "-" {
				offset = -offset
			}
			return time.FixedZone(text, offset), nil
		}
	} else if len(text) <= 80 && !strings.Contains(text, "..") && !strings.HasPrefix(text, "/") {
		if loc, e := time.LoadLocation(text); e == nil {
			return loc, nil
		}
	}
	return nil, errors.New("时区无效，可填写 UTC、+08:00 或 Asia/Shanghai")
}

func compileTimeFilter(spec FilterSpec) (*timeFilter, error) {
	f := &timeFilter{spec: spec, maxRows: maxFilterRows}
	if len(spec.Name) > 512 {
		return nil, errors.New("文件名条件过长")
	}
	if spec.Name != "" {
		pat := spec.Name
		if !spec.Regex {
			pat = regexp.QuoteMeta(pat)
		}
		re, e := regexp.Compile("(?i)" + pat)
		if e != nil {
			return nil, fmt.Errorf("文件名正则无效 · %w", e)
		}
		f.name = re
	}
	switch spec.Mode {
	case "", "none":
		return f, nil
	case "name", "modified", "auto", "content":
	default:
		return nil, errors.New("未知的时间来源")
	}
	loc, e := filterZone(spec.Zone)
	if e != nil {
		return nil, e
	}
	f.zone = loc
	if spec.Format != "" && spec.Mode != "modified" {
		if e = f.compileFormat(spec.Format); e != nil {
			return nil, e
		}
	}
	wall := func(v string) (int64, error) {
		v = strings.Replace(v, " ", "T", 1)
		if len(v) == 16 {
			v += ":00"
		}
		const layout = "2006-01-02T15:04:05"
		t, err := time.ParseInLocation(layout, v, loc)
		if err != nil || t.Year() < 1 || t.Format(layout) != v {
			return 0, errors.New("请输入有效的日期和时间")
		}
		return t.UnixMilli(), nil
	}
	if spec.Center != "" {
		center, e := wall(spec.Center)
		if e != nil {
			return nil, e
		}
		if spec.Before < 0 || spec.After < 0 || spec.Before > 525600 || spec.After > 525600 {
			return nil, errors.New("前后分钟数须为 0 至 525600")
		}
		f.window = timeSpan{center - int64(spec.Before)*60000, center + int64(spec.After)*60000 + 999}
	} else {
		from, e := wall(spec.Start)
		if e != nil {
			return nil, e
		}
		end, e := wall(spec.End)
		if e != nil {
			return nil, e
		}
		if from > end {
			return nil, errors.New("结束时间不能早于开始时间")
		}
		f.window = timeSpan{from, end + 999}
	}
	return f, nil
}

// User formats are data, not executable patterns. Require an unambiguous
// calendar date. Literal punctuation is quoted before compiling the matcher.
var dateTokens = []string{"yyyy", "SSS", "MM", "dd", "HH", "mm", "ss"}

func (f *timeFilter) compileFormat(format string) error {
	invalid := errors.New("时间格式需包含 yyyy、MM、dd，可选 HH、mm、ss、SSS，每项只写一次")
	if len(format) > 96 {
		return invalid
	}
	seen := map[string]bool{}
	var pattern strings.Builder
	for len(format) > 0 {
		tok := ""
		for _, t := range dateTokens {
			if strings.HasPrefix(format, t) {
				tok = t
				break
			}
		}
		if tok == "" {
			c := format[0]
			if c < 32 || c >= 127 || ((c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') && c != 'T') {
				return invalid
			}
			pattern.WriteString(regexp.QuoteMeta(format[:1]))
			format = format[1:]
			continue
		}
		if seen[tok] {
			return invalid
		}
		seen[tok] = true
		f.tokens = append(f.tokens, tok)
		fmt.Fprintf(&pattern, `(\d{%d})`, len(tok))
		format = format[len(tok):]
	}
	if !seen["yyyy"] || !seen["MM"] || !seen["dd"] || seen["HH"] != seen["mm"] || (seen["ss"] && !seen["mm"]) || (seen["SSS"] && !seen["ss"]) {
		return invalid
	}
	var e error
	f.custom, e = regexp.Compile(pattern.String())
	return e
}

// One date, optional clock, fraction and offset. Keep numeric boundaries
// outside the regexp so two adjacent range endpoints stay independently visible.
var autoStamp = regexp.MustCompile(`(?:[12]\d{3}(?:[-./]\d\d[-./]\d\d|\d{4})(?:[T _.-]?\d\d[-:.]?\d\d[-:.]?\d\d(?:[.,]\d{1,9})?)?|\d{13}|\d{10})`)
var stampZone = regexp.MustCompile(`^(?:Z|[+-](?:0\d|1[0-4]):?[0-5]\d)`)

func digit(b byte) bool { return '0' <= b && b <= '9' }
func numbers(b []byte) int {
	n := 0
	for _, c := range b {
		n = n*10 + int(c-'0')
	}
	return n
}
func calendarSpan(z *time.Location, year, month, day, h, m, s, ms int, dayOnly bool) (timeSpan, bool) {
	if year < 1 || month < 1 || month > 12 || day <= 0 || day > 31 || h > 23 || m > 59 || s > 59 {
		return timeSpan{}, false
	}
	t := time.Date(year, time.Month(month), day, h, m, s, ms*1000000, z)
	yy, mm, dd := t.Date()
	hh, minute, _ := t.Clock()
	if yy != year || int(mm) != month || dd != day || hh != h || minute != m {
		return timeSpan{}, false
	}
	at := t.UnixMilli()
	if dayOnly {
		return timeSpan{at, t.AddDate(0, 0, 1).UnixMilli() - 1}, true
	}
	return timeSpan{at, at}, true
}
func (f *timeFilter) decode(raw []byte, loc []int) (timeSpan, bool) {
	if f.custom != nil {
		y, mo, d, h, m, s, ms, only := 0, 0, 0, 0, 0, 0, 0, true
		for i, k := range f.tokens {
			v := numbers(raw[loc[2*i+2]:loc[2*i+3]])
			switch k {
			case "yyyy":
				y = v
			case "MM":
				mo = v
			case "dd":
				d = v
			case "HH":
				h = v
				only = false
			case "mm":
				m = v
			case "ss":
				s = v
			case "SSS":
				ms = v
			}
		}
		return calendarSpan(f.zone, y, mo, d, h, m, s, ms, only)
	}
	b := raw[loc[0]:loc[1]]
	if len(b) == 10 || len(b) == 13 {
		numeric := true
		for _, c := range b {
			if !digit(c) {
				numeric = false
				break
			}
		}
		if numeric {
			n := int64(numbers(b))
			if len(b) == 10 {
				n *= 1000
			}
			return timeSpan{n, n}, true
		}
	}
	var a [14]byte
	count, i := 0, 0
	for i < len(b) && count < len(a) {
		if digit(b[i]) {
			a[count] = b[i]
			count++
		}
		i++
	}
	if count != 8 && count != 14 {
		return timeSpan{}, false
	}
	y, mo, d := numbers(a[:4]), numbers(a[4:6]), numbers(a[6:8])
	if count == 8 {
		return calendarSpan(f.zone, y, mo, d, 0, 0, 0, 0, true)
	}
	h, m, s := numbers(a[8:10]), numbers(a[10:12]), numbers(a[12:14])
	ms := 0
	if i < len(b) && (b[i] == '.' || b[i] == ',') {
		i++
		for mul := 100; i < len(b) && digit(b[i]); mul /= 10 {
			ms += int(b[i]-'0') * mul
			i++
		}
	}
	z := f.zone
	if i < len(b) {
		if b[i] == 'Z' {
			z = time.UTC
		} else {
			var e error
			z, e = filterZone(string(b[i:]))
			if e != nil {
				return timeSpan{}, false
			}
		}
	}
	return calendarSpan(z, y, mo, d, h, m, s, ms, false)
}

func (f *timeFilter) first(b []byte) (timeSpan, int, bool) {
	for pos := 0; pos < len(b); {
		var match []int
		if f.custom != nil {
			match = f.custom.FindSubmatchIndex(b[pos:])
		} else {
			match = autoStamp.FindIndex(b[pos:])
		}
		if match == nil {
			break
		}
		start, end := pos+match[0], pos+match[1]
		if f.custom == nil {
			if end < len(b) && digit(b[end]) {
				// Disambiguate epochs and compact ranges from an eight-digit date.
				n := start
				for n < len(b) && digit(b[n]) {
					n++
				}
				if n-start == 10 || n-start == 13 || n-start == 8 && n < len(b) && b[n] == '-' {
					end = n
				}
			}
			if end-start >= 14 && end < len(b) && (b[end] == 'Z' || b[end] == '+' || b[end] == '-') {
				if z := stampZone.FindIndex(b[end:]); z != nil && (end+z[1] == len(b) || !digit(b[end+z[1]])) {
					end += z[1]
				}
			}
			match[1] = end - pos
		}
		if (start == 0 || !digit(b[start-1])) && (end == len(b) || !digit(b[end])) {
			if v, ok := f.decode(b[pos:], match); ok {
				return v, end, true
			}
		}
		pos = end
		for pos < len(b) && digit(b[pos]) {
			pos++
		}
	}
	return timeSpan{}, 0, false
}

func (f *timeFilter) fileSpan(name string) (timeSpan, bool) {
	b := []byte(name)
	a, n, ok := f.first(b)
	if !ok {
		return timeSpan{}, false
	}
	if z, _, two := f.first(b[n:]); two {
		if z.end < a.start {
			return timeSpan{}, false
		}
		a.end = z.end
	}
	return a, true
}
