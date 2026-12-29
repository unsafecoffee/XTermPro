// Package core owns the connection and persistence layer. It has no dependency
// on a browser, a particular desktop shell or an interactive Windows session.
package core

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"unicode"
)

const Version = "2.0.0-preview.9"

func newID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

type Command struct {
	Group string `json:"group,omitempty"`
	Name  string `json:"name"`
	Text  string `json:"text"`
}

type Settings struct {
	Hotkeys           map[string]string `json:"hotkeys,omitempty"`
	MonitorBar        bool              `json:"monitorBar,omitempty"`
	MonitorEvery      int               `json:"monitorEvery,omitempty"`
	MonitorBackground bool              `json:"monitorBackground,omitempty"`
	MonitorNotify     bool              `json:"monitorNotify,omitempty"`
	LimitCPU          int               `json:"limitCPU,omitempty"`
	LimitMem          int               `json:"limitMem,omitempty"`
	LimitDisk         int               `json:"limitDisk,omitempty"`
	Font              string            `json:"font,omitempty"`
	LineHeight        int               `json:"lineHeight,omitempty"`
	Cursor            string            `json:"cursor,omitempty"`
	Blink             bool              `json:"blink,omitempty"`
	Highlight         bool              `json:"highlight,omitempty"`
	Rules             []HighlightRule   `json:"rules,omitempty"`
	Theme             string            `json:"theme"`
	Density           string            `json:"density,omitempty"`
	Shell             string            `json:"shell"`
	Size              int               `json:"size"`
	History           int               `json:"history"`
	AutoCopy          bool              `json:"autoCopy"`
	RightPaste        bool              `json:"rightPaste"`
	ConfirmClose      bool              `json:"confirmClose"`
	Remember          bool              `json:"remember"`
	Wallpaper         string            `json:"wallpaper"`
	Opacity           int               `json:"opacity"`
	WordPattern       string            `json:"wordPattern"`
	Commands          []Command         `json:"commands"`
	Startup           string            `json:"startup"`
	Reconnect         bool              `json:"reconnect"`
	RetryCount        int               `json:"retryCount"`
	RetrySeconds      int               `json:"retrySeconds"`
	LogOutput         bool              `json:"logOutput"`
	LogDays           int               `json:"logDays"`
	LogMB             int               `json:"logMB"`
	CheckDaily        bool              `json:"checkDaily"`
	UpdateTrack       string            `json:"updateTrack"`
}

func defaults() Settings {
	return Settings{Theme: "dark", Density: "compact", Shell: "powershell", Size: 13, History: 5000, AutoCopy: true, RightPaste: true, ConfirmClose: true, Remember: true, Opacity: 18,
		Commands: []Command{{Name: "磁盘容量", Text: "df -h"}, {Name: "内存占用", Text: "free -h"}, {Name: "系统负载", Text: "uptime"}, {Name: "最近日志", Text: "journalctl -n 50 --no-pager"}}}
}

func (s Settings) validate() error {
	// Older profiles have no density. Keep their terminal size unchanged.
	if s.Density != "" && s.Density != "compact" && s.Density != "standard" {
		return errors.New("请选择有效的界面大小")
	}
	if err := checkKeys(s.Hotkeys); err != nil {
		return err
	}
	switch s.MonitorEvery {
	case 0, 5, 10, 15, 30, 60:
	default:
		return errors.New("请选择有效的监控间隔")
	}
	for _, n := range []int{s.LimitCPU, s.LimitMem, s.LimitDisk} {
		if n < 0 || n > 100 {
			return errors.New("监控阈值应为 1 到 100 的百分比")
		}
	}
	if (s.Font != "" && s.Font != "cascadia" && s.Font != "consolas" && s.Font != "jetbrains" && s.Font != "courier" && s.Font != "sarasa") || (s.LineHeight != 0 && (s.LineHeight < 100 || s.LineHeight > 180)) || (s.Cursor != "" && s.Cursor != "block" && s.Cursor != "bar" && s.Cursor != "underline") {
		return errors.New("请检查终端字体、行高和光标设置")
	}
	if _, err := newMatcher(s.Rules); err != nil {
		return err
	}
	// Zero values preserve Preview 2 preferences and portable archives.
	if (s.Startup != "" && s.Startup != "home" && s.Startup != "layout" && s.Startup != "connect") ||
		(s.UpdateTrack != "" && s.UpdateTrack != "stable" && s.UpdateTrack != "preview") ||
		s.RetryCount < 0 || s.RetryCount > 10 || s.RetrySeconds < 0 || s.RetrySeconds > 300 ||
		s.LogDays < 0 || s.LogDays > 365 || s.LogMB < 0 || s.LogMB > 4096 {
		return errors.New("请检查启动方式、重连、日志和更新设置")
	}
	if (s.Theme != "dark" && s.Theme != "light") || (s.Shell != "powershell" && s.Shell != "cmd" && s.Shell != "pwsh") || s.Size < 9 || s.Size > 40 || s.History < 500 || s.History > 50000 || s.Opacity < 0 || s.Opacity > 100 || len(s.WordPattern) > 256 || len(s.Commands) > 50 || len(s.Wallpaper) > 32 || strings.Trim(s.Wallpaper, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ") != "" {
		return errors.New("设置值超出可用范围")
	}
	for _, cmd := range s.Commands {
		if !validText(cmd.Group) || len(cmd.Group) > 128 {
			return errors.New("快捷命令分组无效")
		}
		if strings.TrimSpace(cmd.Name) == "" || len(cmd.Name) > 90 || strings.TrimSpace(cmd.Text) == "" || len(cmd.Text) > 16384 {
			return errors.New("请填写有效的快捷命令和名称")
		}
	}
	return nil
}

type Host struct {
	Palette    string `json:"palette,omitempty"`
	Wallpaper  string `json:"wallpaper,omitempty"`
	LabelColor string `json:"labelColor,omitempty"`
	Note       string `json:"note,omitempty"`
	Room       string `json:"room,omitempty"`
	Model      string `json:"model,omitempty"`
	Rack       string `json:"rack,omitempty"`
	Encoding   string `json:"encoding,omitempty"`
	ID         string `json:"id"`
	Name       string `json:"name"`
	Host       string `json:"host"`
	Port       int    `json:"port"`
	Protocol   string `json:"protocol"`
	User       string `json:"user"`
	Group      string `json:"group"`
	Tags       string `json:"tags"`
	Key        string `json:"key"`
	Credential string `json:"credential"`
	Starred    bool   `json:"starred"`
	Last       int64  `json:"last"`
	Saved      bool   `json:"saved"`
}

type Credential struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	User    string `json:"user"`
	Key     string `json:"key"`
	Default bool   `json:"default"`
	Ranges  string `json:"ranges"`
	Saved   bool   `json:"saved"`
}

func validText(v string) bool {
	return len(v) <= 512 && strings.IndexFunc(v, unicode.IsControl) < 0
}
func validUser(s string) bool {
	return validText(s) && !strings.ContainsAny(s, " \t") && len(s) <= 128
}
func (h Host) Address() string {
	return net.JoinHostPort(strings.ToLower(h.Host), strconv.Itoa(h.Port))
}
func (h *Host) normalize() error {
	if (h.LabelColor != "" && !colorHex.MatchString(h.LabelColor)) ||
		(h.Palette != "" && h.Palette != "dark" && h.Palette != "light") ||
		len(h.Wallpaper) > 32 || strings.Trim(h.Wallpaper, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ") != "" {
		return errors.New("请检查会话背景和标签颜色")
	}
	h.Host = strings.TrimSpace(h.Host)
	if strings.HasPrefix(h.Host, "[") && strings.HasSuffix(h.Host, "]") {
		h.Host = h.Host[1 : len(h.Host)-1]
	}
	if ip, err := netip.ParseAddr(h.Host); err == nil {
		h.Host = ip.String()
	} else if strings.Contains(h.Host, ":") {
		return errors.New("请检查主机地址，端口应单独填写")
	}
	h.User = strings.TrimSpace(h.User)
	h.Name = strings.TrimSpace(h.Name)
	if h.Name == "" {
		h.Name = h.Host
	}
	h.Group = strings.TrimSpace(h.Group)
	if !validText(h.Note) || !validText(h.Room) || !validText(h.Model) || !validText(h.Rack) || (h.Encoding != "" && h.Encoding != "gbk" && h.Encoding != "utf8") {
		return errors.New("请检查资产信息和终端编码")
	}
	h.Tags = strings.TrimSpace(h.Tags)
	if h.Protocol == "" {
		h.Protocol = "ssh"
	}
	switch h.Protocol {
	case "ssh", "sftp":
		if h.Port == 0 {
			h.Port = 22
		}
	case "ftp", "ftps":
		if h.Port == 0 {
			h.Port = 21
		}
		if h.Credential != "" || h.Key != "" {
			return errors.New("FTP 请使用独立的账号和密码")
		}
	default:
		return errors.New("不支持该协议")
	}
	if h.Port < 1 || h.Port > 65535 || h.Host == "" || strings.ContainsAny(h.Host, " /\\@?#[]\"") || !validText(h.Host) || !validUser(h.User) || !validText(h.Name) || !validText(h.Tags) || !validText(h.Group) || !validText(h.Key) || len(h.Host) > 255 {
		return errors.New("请检查服务器、端口和账号")
	}
	return nil
}

// IP rules never resolve names. Credentials must not follow DNS changes.
func prefixes(s string) ([]netip.Prefix, error) {
	var rules []netip.Prefix
	for _, p := range strings.FieldsFunc(s, func(c rune) bool { return c == ',' || c == '，' || c == ';' || unicode.IsSpace(c) }) {
		if ip, err := netip.ParseAddr(p); err == nil && ip.Zone() == "" {
			rules = append(rules, netip.PrefixFrom(ip, ip.BitLen()))
		} else if prefix, err := netip.ParsePrefix(p); err == nil {
			rules = append(rules, prefix.Masked())
		} else {
			return nil, fmt.Errorf("无效的 IP 或网段 %q", p)
		}
	}
	if len(rules) > 128 {
		return nil, errors.New("最多填写 128 个 IP 或网段")
	}
	return rules, nil
}

func matchCredential(all []Credential, h Host) (Credential, bool) {
	if h.Protocol != "ssh" && h.Protocol != "sftp" {
		return Credential{}, false
	}
	ip, _ := netip.ParseAddr(h.Host)
	best := -2
	var match Credential
	tied := false
	for _, c := range all {
		if h.User != "" && h.User != c.User {
			continue
		}
		rules, err := prefixes(c.Ranges)
		if err != nil {
			continue
		}
		score := -2
		if len(rules) == 0 && c.Default {
			score = -1
		}
		for _, r := range rules {
			if r.Contains(ip) && r.Bits() > score {
				score = r.Bits()
			}
		}
		if score > best {
			match = c
			best = score
			tied = false
		} else if score == best && score >= 0 && match.ID != c.ID {
			tied = true
		}
	}
	if tied {
		return Credential{}, false
	}
	return match, best == -1
}

type Protector interface {
	Seal([]byte) ([]byte, error)
	Open([]byte) ([]byte, error)
}

func protect(p Protector, s string) (string, error) {
	if s == "" {
		return "", nil
	}
	if len(s) > 8192 {
		return "", errors.New("密码过长")
	}
	b, err := p.Seal([]byte(s))
	if err != nil {
		return "", err
	}
	return base64.StdEncoding.EncodeToString(b), nil
}
func reveal(p Protector, s string) (string, error) {
	if s == "" {
		return "", nil
	}
	b, err := base64.StdEncoding.DecodeString(s)
	if err == nil {
		b, err = p.Open(b)
	}
	if err != nil {
		return "", errors.New("无法用当前 Windows 账号读取保存的密码，请重新输入或清除密码")
	}
	defer clear(b)
	return string(b), nil
}
