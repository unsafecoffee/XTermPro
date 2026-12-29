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
