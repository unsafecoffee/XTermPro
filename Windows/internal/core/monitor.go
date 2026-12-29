package core

import (
	"context"
	"errors"
	"strconv"
	"strings"
	"time"
)

// The user requests samples by opening monitoring or opting into background
// sampling. No extra connections or external monitoring services are used.
const linuxSnapshot = `# xtp-stats
export LC_ALL=C
awk '/^cpu /{t=0;for(i=2;i<=9;i++)t+=$i;printf "XT|CPU|%.0f|%.0f\n",t,$5+$6}' /proc/stat
awk '/MemTotal:/{t=$2}/MemAvailable:/{a=$2}END{printf "XT|MEM|%.0f|%.0f\n",t,t-a}' /proc/meminfo
df -Pk / | awk 'NR==2{print "XT|DISK|"$2"|"$3}'
awk '{print "XT|LOAD|"$1" "$2" "$3}' /proc/loadavg
awk 'NR>2{gsub(":", " ");if($1!="lo"){rx+=$2;tx+=$10}}END{if(NR>2)printf "XT|NET|%.0f|%.0f\n",rx,tx}' /proc/net/dev
awk '{print "XT|UP|"$1}' /proc/uptime`

func (b *Broker) Stats(id string) (map[string][]float64, error) {
	t, err := b.lookup(id)
	if err != nil {
		return nil, err
	}
	t.mu.Lock()
	r := t.remote
	t.mu.Unlock()
	if r == nil {
		return nil, errors.New("请选择已连接的 Linux SSH 终端")
	}
	ctx, cancel := context.WithTimeout(t.ctx, 5*time.Second)
	defer cancel()
	data, err := r.query(ctx, linuxSnapshot)
	if err != nil {
		return nil, errors.New("无法获取指标，请确认服务器使用 Linux 且允许执行监控命令")
	}
	result := map[string][]float64{}
	for _, row := range strings.Split(string(data), "\n") {
		p := strings.Split(row, "|")
		if len(p) < 3 || p[0] != "XT" {
			continue
		}
		switch p[1] {
		case "CPU", "MEM", "DISK", "NET", "UP", "LOAD":
		default:
			continue
		}
		for _, val := range strings.Fields(strings.Join(p[2:], " ")) {
			n, err := strconv.ParseFloat(val, 64)
			if err == nil && n >= 0 && n < 1e20 && len(result[p[1]]) < 3 {
				result[p[1]] = append(result[p[1]], n)
			}
		}
	}
	if len(result["MEM"]) != 2 {
		return nil, errors.New("此主机没有返回完整的 Linux 指标")
	}
	return result, nil
}

// Requested explicitly, never polled by the status bar. Do not expose
// process arguments, which frequently contain secrets.
const linuxDetail = `# xtp-stats-details
export LC_ALL=C
awk '{print "XT|UP|"$1}' /proc/uptime
ps -eo pid=,pcpu=,pmem=,comm= --sort=-pcpu 2>/dev/null | awk 'NR<=15{p=$1;c=$2;m=$3;$1=$2=$3="";sub(/^ +/,"");printf "XT|PS|%s|%s|%s|%s\n",p,c,m,substr($0,1,80)}'
df -Plk 2>/dev/null | awk 'NR>1 && NR<=41{print "XT|FS|"$2"|"$3"|"$4"|"$5"|"$6}'
awk 'NR>2 && NR<=34{gsub(":", " ");print "XT|IF|"$1"|"$2"|"$10}' /proc/net/dev`

type Resources struct {
	Uptime     int64      `json:"uptime"`
	Processes  [][]string `json:"processes"`
	Volumes    [][]string `json:"volumes"`
	Interfaces [][]string `json:"interfaces"`
}

func parseResources(data string) (Resources, error) {
	r := Resources{Processes: [][]string{}, Volumes: [][]string{}, Interfaces: [][]string{}}
	for _, line := range strings.Split(data, "\n") {
		if !strings.HasPrefix(line, "XT|") || !validText(line) {
			continue
		}
		a := strings.Split(line, "|")[1:]
		switch a[0] {
		case "UP":
			if len(a) == 2 {
				if n, e := strconv.ParseFloat(a[1], 64); e == nil && n > 0 && n < 1e12 {
					r.Uptime = int64(n)
				}
			}
		case "PS":
			if len(a) == 5 && len(r.Processes) < 15 {
				r.Processes = append(r.Processes, a[1:])
			}
		case "FS":
			if len(a) == 6 && len(r.Volumes) < 40 {
				r.Volumes = append(r.Volumes, a[1:])
			}
		case "IF":
			if len(a) == 4 && len(r.Interfaces) < 32 {
				r.Interfaces = append(r.Interfaces, a[1:])
			}
		}
	}
	if len(r.Volumes)+len(r.Interfaces)+len(r.Processes) == 0 && r.Uptime == 0 {
		return r, errors.New("未读取到 Linux 系统详情")
	}
	return r, nil
}
func (b *Broker) Resources(id string) (Resources, error) {
	t, e := b.lookup(id)
	if e != nil {
		return Resources{}, e
	}
	t.mu.Lock()
	r, ok := t.remote, t.ready && t.host.Protocol == "ssh"
	t.mu.Unlock()
	if !ok || r == nil {
		return Resources{}, errors.New("请选择已连接的 Linux SSH 终端")
	}
	ctx, cancel := context.WithTimeout(t.ctx, 7*time.Second)
	defer cancel()
	data, e := r.query(ctx, linuxDetail)
	if e != nil {
		return Resources{}, errors.New("未能读取系统详情，请检查服务器权限")
	}
	return parseResources(string(data))
}
