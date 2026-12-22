import Foundation

enum Presets {
    /// Read-only commands. No startup execution and no calls until explicitly sent by the user.
    static func all() -> [Snippet] {
        let definitions: [(String, String, String, String, String, String)] = [
            ("磁盘", "Disk", "磁盘容量", "Disk usage", "df -h", "internaldrive"),
            ("内存", "Memory", "内存占用", "Memory usage", "free -h", "memorychip"),
            ("系统", "System", "系统负载", "Uptime", "uptime", "gauge.with.dots.needle.33percent"),
            ("日志", "Logs", "最近日志", "Recent logs", "journalctl -n 30 --no-pager", "doc.text"),
            ("CPU", "CPU", "处理器信息", "CPU details", "lscpu", "cpu"),
            ("系统", "System", "系统版本", "OS release", "cat /etc/os-release", "desktopcomputer"),
            ("系统", "System", "内核版本", "Kernel", "uname -sr", "terminal"),
            ("CPU", "CPU", "CPU 使用率", "CPU summary", "top -bn1 | head -n 5", "cpu"),
            ("内存", "Memory", "交换空间", "Swap", "swapon --show", "memorychip"),
            ("磁盘", "Disk", "分区与挂载", "Partitions", "lsblk -f", "externaldrive"),
            ("网络", "Network", "网卡地址", "Interfaces", "ip -brief address", "network"),
            ("网络", "Network", "路由表", "Routes", "ip route show", "point.3.connected.trianglepath.dotted"),
            ("网络", "Network", "流量统计", "Traffic counters", "ip -s link", "arrow.up.arrow.down"),
            ("存储", "Storage", "软件 RAID", "Software RAID", "cat /proc/mdstat", "externaldrive"),
            ("存储", "Storage", "逻辑卷", "Logical volumes", "lvs", "externaldrive"),
            ("存储", "Storage", "磁盘 I/O", "Disk I/O", "iostat -dx 1 2", "chart.bar"),
            (
                "进程", "Processes", "CPU 排行", "Top CPU", "ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -n 11",
                "list.number"
            ),
            (
                "进程", "Processes", "内存排行", "Top memory", "ps -eo pid,comm,%cpu,%mem --sort=-%mem | head -n 11",
                "list.number"
            ),
            (
                "日志", "Logs", "本次启动错误", "Boot errors", "journalctl -b -p err -n 50 --no-pager",
                "exclamationmark.triangle"
            ),
            ("Docker", "Docker", "运行中的容器", "Containers", "docker ps", "shippingbox"),
            ("Docker", "Docker", "镜像列表", "Images", "docker images", "shippingbox"),
            (
                "硬件", "Hardware", "厂商和型号", "Vendor & model",
                "cat /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name", "server.rack"
            ),
            ("硬件", "Hardware", "磁盘型号", "Drive models", "lsblk -do NAME,MODEL,SIZE", "externaldrive"),
        ]
        return definitions.enumerated().map { index, d in
            Snippet(name: d.2, command: d.4, category: d.0 + " / " + d.1, icon: d.5, favorite: index < 4, builtin: d.3)
        }
    }
}
extension Snippet {
    var tokens: [String] {
        var names: [String] = []
        let pattern = try! NSRegularExpression(pattern: #"\$\{([^{}$\r\n]+)\}"#)
        for match in pattern.matches(in: command, range: NSRange(command.startIndex..., in: command)) {
            guard let range = Range(match.range(at: 1), in: command) else { continue }
            let key = String(command[range])
            if !names.contains(key) { names.append(key) }
        }
        return names
    }
    func expand(_ terms: [String: String], host: Host?) -> String {
        var args = terms
        args["IP"] = host?.host ?? "127.0.0.1"
        args["HOST"] = host?.host ?? "localhost"
        args["USER"] = host?.login.user.nilIfEmpty ?? NSUserName()
        args["NAME"] = host?.title ?? "localhost"
        var out = command
        let pattern = try! NSRegularExpression(pattern: #"\$\{([^{}$\r\n]+)\}"#)
        for match in pattern.matches(in: command, range: NSRange(command.startIndex..., in: command)).reversed() {
            guard let range = Range(match.range(at: 1), in: command), let full = Range(match.range, in: command),
                let value = args[String(command[range])]
            else { continue }
            out.replaceSubrange(full, with: value.shellQuoted)
        }
        return out
    }
}
enum CommandCheck {
    private static let sensitiveNames = ["passwd", "apikey", "api_key", "private.key", "access.key", "bearer", "otp"]
    private static let prompts = [
        "password", "passphrase", "passcode", "verification code", "one[- ]time", "authenticator", "pin code",
        "验证码", "口令", "密码", "动态码", "are you sure you want to continue connecting", "sudo.*:", "otp:",
    ]
    private static let sensitivePattern = try! NSRegularExpression(
        pattern:
            #"(?i)(^|[\s_-])(\#(sensitiveNames.joined(separator: "|")))([^a-z]|$)|(^|[\s_-])pwd\s*[:=]|--pwd\b|://[^ /]+:[^ /]+@"#
    )
    private static let promptPattern = try! NSRegularExpression(pattern: prompts.joined(separator: "|"))

    /// High-volume output only. Every built-in alternative starts with three
    /// literal UTF-8 bytes or contains "pwd" or "://". A hit merely asks the
    /// original matcher to decide. Unusual Unicode and short user terms always
    /// take that full path, preserving canonical equivalence and case folding.
    private struct LogPrefixes {
        let keys: Set<UInt32>

        private static func simple(_ text: String) -> Bool {
            text.unicodeScalars.allSatisfy { $0.isASCII || (0x4E00...0x9FFF).contains($0.value) }
        }
        private static func append(_ code: UInt32, _ byte: UInt8) -> UInt32 {
            let folded = (65...90).contains(byte) ? byte + 32 : byte
            return ((code << 8) | UInt32(folded)) & 0x00ff_ffff
        }
        init?(_ words: [String]) {
            // If a future regex starts with metacharacters, disable the
            // shortcut instead of assuming the first three bytes are literal.
            guard
                (sensitiveNames + prompts).allSatisfy({
                    $0.utf8.prefix(3).allSatisfy { (97...122).contains($0) || $0 >= 128 }
                })
            else { return nil }
            let required = sensitiveNames + prompts + ["pwd", "://"] + words
            guard required.allSatisfy({ $0.utf8.count >= 3 && Self.simple($0) }) else { return nil }
            keys = Set(required.map { $0.utf8.prefix(3).reduce(UInt32(0), Self.append) })
        }
        func possible(_ text: String) -> Bool {
            guard Self.simple(text) else { return true }
            var code: UInt32 = 0
            for byte in text.utf8 {
                code = Self.append(code, byte)
                if keys.contains(code) { return true }
            }
            return false
        }
    }

    struct Redaction {
        private let words: [String]
        private let prefixes: LogPrefixes?
        init(_ prefs: Preferences, streaming: Bool = false) {
            words = prefs["redact"].parts.map { $0.lowercased() }
            prefixes = streaming ? LogPrefixes(words) : nil
        }
        func matches(_ value: String, includingPrompts: Bool = true) -> Bool {
            if let prefixes, !prefixes.possible(value) { return false }
            let text = value.lowercased()
            if words.contains(where: { text.contains($0) }) { return true }
            let range = NSRange(location: 0, length: text.utf16.count)
            return sensitivePattern.firstMatch(in: text, range: range) != nil
                || (includingPrompts && promptPattern.firstMatch(in: text, range: range) != nil)
        }
    }

    static func hit(_ input: String, prefs: Preferences) -> String? {
        let cleaned = input.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return prefs["risks"].parts.first { word in
            let w = NSRegularExpression.escapedPattern(for: word.lowercased())
            return cleaned.matches("(^|[^a-z0-9_])" + w + "($|[^a-z0-9_])")
        }
    }
    static func sensitive(_ value: String, _ prefs: Preferences) -> Bool {
        Redaction(prefs).matches(value, includingPrompts: false)
    }
    static func prompt(_ value: String) -> Bool {
        let text = value.lowercased()
        return promptPattern.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }
    static func validText(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\t" || $0 == "\r"
        }
    }
    static func isNestedLogin(_ text: String) -> Bool {
        text.matches(
            #"(^|[\n;&|])\s*(?:(?:command|exec|env)\s+)?(/[\w./-]*/)?(ssh|slogin|su|telnet|mosh|tmux|screen|nsenter|chroot|(?:docker|podman|kubectl)\s+(?:exec|attach)|sudo\s+(?:-[is]|su|ssh|bash|zsh|sh))(\s|$)"#
        )
    }
}
enum BatchScope: String, CaseIterable, Identifiable {
    case current, selected, split, window, folder, all
    var id: Self { self }
    var label: String {
        switch self {
        case .current: return L("当前会话", "Current")
        case .selected: return L("已选会话", "Selected")
        case .split: return L("当前分屏", "Visible panes")
        case .window: return L("本窗口", "This window")
        case .folder: return L("会话分组", "Folder")
        case .all: return L("全部已连接", "All connected")
        }
    }
}
struct EndpointToken: Hashable, Identifiable {
    var id: UUID
    let generation: UUID
}
struct TargetSnapshot {
    let items: [EndpointToken]
    init(_ items: [EndpointToken]) { self.items = items }
    func valid(against available: [EndpointToken]) -> Bool {
        !items.isEmpty && Set(items.map(\.id)).count == items.count && Set(items).isSubset(of: Set(available))
    }
}
