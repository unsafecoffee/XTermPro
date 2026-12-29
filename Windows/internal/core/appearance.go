package core

import (
	"errors"
	"fmt"
	"io"
	"regexp"
	"slices"
	"strings"
	"sync"
	"unicode/utf8"

	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/transform"
)

type HighlightRule struct {
	Pattern string `json:"pattern"`
	Color   string `json:"color"`
	Regex   bool   `json:"regex"`
}

type colorMatcher struct {
	rules    []HighlightRule
	compiled []*regexp.Regexp
}

var colorHex = regexp.MustCompile(`^#[0-9a-fA-F]{6}$`)

func newMatcher(rules []HighlightRule) (*colorMatcher, error) {
	if len(rules) > 12 {
		return nil, errors.New("最多可设 12 条高亮规则")
	}
	m := &colorMatcher{rules: slices.Clone(rules)}
	for i, r := range rules {
		p := r.Pattern
		if !validText(p) || len(p) > 256 || strings.TrimSpace(p) == "" || !colorHex.MatchString(r.Color) {
			return nil, fmt.Errorf("请检查高亮规则 %d 的内容和颜色", i+1)
		}
		if !r.Regex {
			p = regexp.QuoteMeta(p)
		}
		re, e := regexp.Compile(p)
		if e != nil || re.MatchString("") {
			return nil, fmt.Errorf("高亮规则 %d 无效或匹配空文本", i+1)
		}
		m.compiled = append(m.compiled, re)
	}
	return m, nil
}

type ColorCache struct {
	sync.Mutex
	last *colorMatcher
}

func (s *Store) Highlights(lines []string) ([][4]int, error) {
	s.mu.RLock()
	enabled, rules := s.data.Settings.Highlight, s.data.Settings.Rules
	s.mu.RUnlock()
	if !enabled || len(rules) == 0 {
		return nil, nil
	}
	return s.colors.Spans(rules, lines)
}

func (c *ColorCache) Spans(rules []HighlightRule, lines []string) ([][4]int, error) {
	n := 0
	for _, v := range lines {
		n += len(v)
	}
	if n > 512<<10 || len(lines) > 512 {
		return nil, errors.New("高亮内容过大")
	}
	c.Lock()
	match := c.last
	if match == nil || !slices.Equal(match.rules, rules) {
		var err error
		match, err = newMatcher(rules)
		if err != nil {
			c.Unlock()
			return nil, err
		}
		c.last = match
	}
	c.Unlock()
	return match.spans(lines), nil
}

// Bounded, linear-time matching over visible rows. Offsets count Unicode
// code points, which the renderer maps to real display cells.
func (m *colorMatcher) spans(lines []string) [][4]int {
	var out [][4]int
	for y, line := range lines {
		if line == "" {
			continue
		}
		for k, re := range m.compiled {
			last, offset := 0, 0
			for _, v := range re.FindAllStringIndex(line, 64) {
				if v[1] == v[0] {
					continue
				}
				from := offset + utf8.RuneCountInString(line[last:v[0]])
				offset = from + utf8.RuneCountInString(line[v[0]:v[1]])
				last = v[1]
				out = append(out, [4]int{y, from, offset, k})
				if len(out) >= 360 {
					return out
				}
			}
		}
	}
	return out
}

func encodeKeys(encoding, data string) ([]byte, error) {
	if encoding != "gbk" {
		return []byte(data), nil
	}
	p, e := simplifiedchinese.GBK.NewEncoder().Bytes([]byte(data))
	if e != nil {
		return nil, errors.New("输入含有 GBK 无法表示的字符，未发送")
	}
	return p, nil
}
func decodeStream(out io.Writer, encoding string) (io.Writer, func()) {
	if encoding != "gbk" {
		return out, func() {}
	}
	w := transform.NewWriter(out, simplifiedchinese.GBK.NewDecoder())
	return w, func() { _ = w.Close() }
}
