package core

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"path"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// These checks match the macOS tab-duplication protocol. A directory
// supplied by OSC 7 is data, never a string to paste into an existing PTY.
func validDir(d string) bool {
	return strings.HasPrefix(d, "/") && len(d) <= 4096 && utf8.ValidString(d) && path.Clean(d) == d && strings.IndexFunc(d, unicode.IsControl) < 0
}
func quoted(script string) string {
	return "exec /bin/sh -c '" + strings.ReplaceAll(script, "'", "'\"'\"'") + "'"
}
func launch(dir string) (string, string) {
	if !validDir(dir) {
		return "", ""
	}
	var b strings.Builder
	for _, c := range []byte(dir) {
		fmt.Fprintf(&b, `\0%03o`, c)
	}
	id := strings.ToUpper(newID())
	token := id[:8] + "-" + id[8:12] + "-" + id[12:16] + "-" + id[16:20] + "-" + id[20:]
	return quoted(`d=$(printf "%b" "` + b.String() + `") || exit 72
CDPATH= cd "$d" || exit 72
printf "\033]6315;` + token + `;%s\007" "$$"
exec "${SHELL:-/bin/sh}" -l`), token
}
func (o *shellOutput) readPID(buf []byte) {
	s := o.tail + string(buf)
	prefix := "\x1b]6315;" + o.token + ";"
	if _, rest, ok := strings.Cut(s, prefix); ok {
		if raw, _, ok := strings.Cut(rest, "\a"); ok {
			if n, e := strconv.Atoi(raw); e == nil && n > 1 {
				o.remote.mu.Lock()
				o.remote.pids[o.t.id] = n
				o.remote.mu.Unlock()
			}
			o.token = ""
			o.tail = ""
			return
		}
	}
	o.tail = s[max(0, len(s)-96):]
}

type boundedOutput struct{ bytes.Buffer }

func (w *boundedOutput) Write(p []byte) (int, error) {
	if w.Len()+len(p) > 64<<10 {
		return 0, errors.New("服务器返回的数据过长")
	}
	return w.Buffer.Write(p)
}
func (r *sharedSSH) query(ctx context.Context, request string) ([]byte, error) {
	ch := make(chan struct {
		data []byte
		err  error
	}, 1)
	go func() {
		sess, err := r.NewSession()
		var buf boundedOutput
		if err == nil {
			stop := context.AfterFunc(ctx, func() { _ = sess.Close() })
			sess.Stdout = &buf
			err = sess.Run(request)
			stop()
			_ = sess.Close()
		}
		ch <- struct {
			data []byte
			err  error
		}{buf.Bytes(), err}
	}()
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case answer := <-ch:
		return answer.data, answer.err
	}
}

func (r *sharedSSH) directory(parent context.Context, source, fallback string) string {
	r.mu.Lock()
	wanted := r.pids[source]
	var others []string
	for id, n := range r.pids {
		if id != source && n > 1 {
			others = append(others, strconv.Itoa(n))
		}
	}
	r.mu.Unlock()
	ctx, cancel := context.WithTimeout(parent, 2500*time.Millisecond)
	defer cancel()
	// Query only the PTYs belonging to this authenticated SSH connection.
	// Ambiguous replies are discarded, leaving the validated OSC 7 fallback.
	script := `# xtp-tab-directory
case "$PPID" in ""|1|*[!0-9]*) exit 1;; esac
case "$(cat /proc/$PPID/comm 2>/dev/null)" in sshd|sshd-session) ;; *) exit 1;; esac
wanted=` + strconv.Itoa(wanted) + `
ignored=" ` + strings.Join(others, " ") + ` "
found=
set -f
set -- $(LC_ALL=C ps -o pid=,tty= --ppid "$PPID" 2>/dev/null)
while [ "$#" -ge 2 ]; do
 p=$1; t=$2; shift 2
 case "$p" in ""|*[!0-9]*) exit 1;; esac
 [ "$p" != "$$" ] || continue
 case "$t" in pts/*|tty*) ;; *) continue;; esac
 if [ "$wanted" -gt 1 ]; then
    [ "$p" = "$wanted" ] || continue
 else
    case "$ignored" in *" $p "*) continue;; esac
 fi
 [ -z "$found" ] || exit 1
 found=$p
done
[ -n "$found" ] || exit 1
cd -P "/proc/$found/cwd" 2>/dev/null || exit 1
printf "\000XTP-PWD\000%s\000%s\000" "$found" "$PWD"`
	out, err := r.query(ctx, quoted(script))
	parts := strings.Split(string(out), "\x00")
	if err == nil && len(parts) == 5 && parts[0] == "" && parts[1] == "XTP-PWD" && parts[4] == "" && validDir(parts[3]) {
		pid, e := strconv.Atoi(parts[2])
		if e == nil && pid > 1 && (wanted == 0 || wanted == pid) {
			r.mu.Lock()
			defer r.mu.Unlock()
			for id, n := range r.pids {
				if id != source && n == pid {
					return ""
				}
			}
			r.pids[source] = pid
			return parts[3]
		}
	}
	if validDir(fallback) {
		return fallback
	}
	return ""
}
