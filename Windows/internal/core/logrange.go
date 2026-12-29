package core

import (
	"bytes"
	"context"
	"io"
)

const orderedLogMin = 8 << 20

// orderedRange brackets the requested records, never individual raw lines.
// A left cut starts at the beginning of a strictly earlier record and the
// right cut excludes a strictly later record. This keeps equal timestamps
// and continuation lines intact. Only enabled for explicitly ordered logs.
func (f *timeFilter) orderedRange(ctx context.Context, r io.ReaderAt, size int64) (int64, int64, int, error) {
	if size < orderedLogMin || !f.spec.Ordered {
		return 0, size, 0, nil
	}
	type anchor struct {
		offset int64
		stamp  timeSpan
	}
	var samples []anchor
	buf := make([]byte, sampleBytes)
	read := 0
	probe := func(at int64) (anchor, bool, error) {
		if err := ctx.Err(); err != nil {
			return anchor{}, false, err
		}
		n, err := r.ReadAt(buf, at)
		read += n
		if err != nil {
			return anchor{}, false, err
		}
		if n != len(buf) {
			return anchor{}, false, io.ErrUnexpectedEOF
		}
		if (at == 0 && binaryText(buf)) || bytes.IndexByte(buf, 0) >= 0 {
			return anchor{}, false, errBinaryInput
		}
		start := 0
		if at != 0 {
			// The first line may start inside a message or timestamp.
			start = bytes.IndexByte(buf, '\n') + 1
			if start == 0 {
				return anchor{}, false, nil
			}
		}
		var first, last anchor
		found := false
		for start < n {
			length := bytes.IndexByte(buf[start:], '\n')
			if length < 0 {
				break
			}
			next := start + length + 1
			if stamp, ok := f.record(buf[start:next]); ok {
				// Day-only timestamps and mixed ordering are ambiguous.
				if stamp.end-stamp.start >= 1000 || found && (stamp.start < last.stamp.start || stamp.end < last.stamp.end) {
					return anchor{}, false, nil
				}
				last = anchor{at + int64(start), stamp}
				if !found {
					first = last
					found = true
				}
			}
			start = next
		}
		if !found {
			return anchor{}, false, nil
		}
		for _, prev := range samples {
			if prev.offset < first.offset && (prev.stamp.start > first.stamp.start || prev.stamp.end > first.stamp.end) ||
				prev.offset > last.offset && (prev.stamp.start < last.stamp.start || prev.stamp.end < last.stamp.end) {
				return anchor{}, false, nil
			}
		}
		samples = append(samples, first, last)
		return first, true, nil
	}
	for _, at := range []int64{0, size - sampleBytes} {
		if _, ok, err := probe(at); !ok {
			return 0, size, read, err
		}
	}
	lo, hi := int64(0), size
	first, last := size, int64(0)
	for i := 0; i < 40; i++ {
		left, right := min(first, hi)-lo, hi-max(last, lo)
		if max(left, right) <= 512<<10 {
			break
		}
		at := lo + left/2
		if right > left {
			at = hi - right/2
		}
		p, ok, err := probe(at)
		if !ok {
			return 0, size, read, err
		}
		switch {
		case p.stamp.end < f.window.start:
			lo = p.offset
		case p.stamp.start > f.window.end:
			hi = p.offset
		default:
			first = min(first, p.offset)
			last = max(last, p.offset)
		}
	}
	return lo, hi, read, nil
}
