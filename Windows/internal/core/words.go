package core

import (
	"errors"
	"regexp"
	"unicode/utf8"
)

// Use linear time Go regular expressions off the rendering thread. Indexes
// count Unicode code points; the renderer maps them to terminal cells.
func Word(pattern, line string, offset int) ([]int, error) {
	if len(pattern) > 256 || len(line) > 32<<10 {
		return nil, errors.New("选词规则或行太长")
	}
	if pattern == "" {
		return nil, nil
	}
	r, err := regexp.Compile(pattern)
	if err != nil {
		return nil, err
	}
	start, last := 0, 0
	for _, m := range r.FindAllStringIndex(line, -1) {
		start += utf8.RuneCountInString(line[last:m[0]])
		end := start + utf8.RuneCountInString(line[m[0]:m[1]])
		if offset >= start && offset < end {
			return []int{start, end}, nil
		}
		start = end
		last = m[1]
	}
	return nil, nil
}
