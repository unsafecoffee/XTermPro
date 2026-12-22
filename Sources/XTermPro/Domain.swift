import Darwin
import Foundation

/// UI strings switch immediately. Descriptive data such as host names is never localized.
enum Language {
    static var english = false
}
@inline(__always) func L(_ zh: String, _ en: String) -> String { Language.english ? en : zh }

struct Failure: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
    init(_ text: String) { description = text }
}
extension String {
    var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nilIfEmpty: String? { isEmpty ? nil : self }
    var isLine: Bool { rangeOfCharacter(from: .controlCharacters) == nil }
    var shellQuoted: String { "'" + replacingOccurrences(of: "'", with: "'\\''") + "'" }
    var safeFilename: String {
        let s = components(separatedBy: .controlCharacters.union(CharacterSet(charactersIn: "/\\:"))).joined(
            separator: "_")
        return (s.isEmpty || s == "." || s == "..") ? "_" : String(s.prefix(120))
    }
    func matches(_ expression: String) -> Bool { range(of: expression, options: .regularExpression) != nil }
    func cut(_ n: Int) -> String { count > n ? String(prefix(n)) + "…" : self }
    func containsText(_ key: String) -> Bool { key.isEmpty || localizedCaseInsensitiveContains(key) }
    var parts: [String] {
        components(separatedBy: CharacterSet(charactersIn: ",，\n")).map(\.clean).filter { !$0.isEmpty }
    }
    func remoteAppending(_ component: String) -> String {
        (hasSuffix("/") ? self : self + "/") + component
    }
    var remoteParent: String { (self as NSString).deletingLastPathComponent.nilIfEmpty ?? "/" }
    var leaf: String { (self as NSString).lastPathComponent }
    var expandedPath: String { (self as NSString).expandingTildeInPath }
    var utf8Data: Data { Data(utf8) }
}
extension Data {
    var string: String { String(decoding: self, as: UTF8.self) }
}
extension Date {
    func stamp(_ pattern: String = "yyyy-MM-dd HH:mm:ss") -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = pattern
        return fmt.string(from: self)
    }
}
extension Array where Element: Identifiable, Element.ID == UUID {
    subscript(id id: UUID?) -> Element? { first { $0.id == id } }
    mutating func upsert(_ value: Element) {
        if let index = firstIndex(where: { $0.id == value.id }) { self[index] = value } else { append(value) }
    }
    mutating func delete(_ id: UUID) { removeAll { $0.id == id } }
}
extension Comparable {
    func clamped(_ limits: ClosedRange<Self>) -> Self { min(limits.upperBound, max(self, limits.lowerBound)) }
}
func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
func prettyDuration(_ seconds: Double) -> String {
    let n = max(0, Int(seconds))
    return n >= 3600
        ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%02d:%02d", n / 60, n % 60)
}

enum Transport: String, Codable, CaseIterable, Identifiable {
    case ssh = "SSH"
    case sftp = "SFTP"
    case ftp = "FTP"
    case ftps = "FTPS"
    var id: Self { self }
    var usesSSH: Bool { self == .ssh || self == .sftp }
    var defaultPort: Int { usesSSH ? 22 : 21 }
}
enum LoginMethod: String, CaseIterable, Codable, Identifiable {
    case automatic, password, key, agent, challenge
    var id: Self { self }
    var label: String {
        switch self {
        case .automatic: return L("自动 · OpenSSH", "Automatic · OpenSSH")
        case .password: return L("密码", "Password")
        case .key: return L("私钥文件", "Identity file")
        case .agent: return "SSH Agent"
        case .challenge: return L("交互认证 / 动态码", "Keyboard-interactive / OTP")
        }
    }
}
struct Login: Codable, Equatable {
    var user = ""
    var method = LoginMethod.automatic
    var keyPath = ""
    var remember = false
    var validUser: Bool {
        user.isEmpty || (user.utf8.count <= 255 && user.isLine && user.matches(#"^[a-zA-Z0-9_][a-zA-Z0-9_.@\\-]*$"#))
    }
    var missingKey: Bool { method == .key && keyPath.isEmpty }
    func validate(allowMissingKey: Bool = false) throws {
        guard validUser else { throw Failure(L("请检查用户名", "Check the username")) }
        if missingKey && allowMissingKey { return }
        if method == .key && (keyPath.isEmpty || !keyPath.isLine || !keyPath.expandedPath.hasPrefix("/")) {
            throw Failure(L("请选择私钥文件", "Select a private key file"))
        }
    }
}
struct Credential: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var login = Login()
    // Missing on older libraries and backups.
    var networks: [CredentialNetwork]?
}
struct Folder: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var parent: UUID?
}
enum AssetField: String, CaseIterable, Identifiable {
    case vendor, model, serial, room, rack, management, cpu, memory, disk, purpose, owner
    var id: Self { self }
    var name: String {
        switch self {
        case .vendor: return L("厂商", "Vendor")
        case .model: return L("型号", "Model")
        case .serial: return L("序列号", "Serial number")
        case .room: return L("机房", "Data center")
        case .rack: return L("机柜 / U 位", "Rack / U")
        case .management: return L("管理口 IP", "Management IP")
        case .cpu: return "CPU"
        case .memory: return L("内存", "Memory")
        case .disk: return L("磁盘", "Disks")
        case .purpose: return L("用途", "Purpose")
        case .owner: return L("负责人", "Owner")
        }
    }
}
struct Host: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var host = ""
    var port = ""
    var transport = Transport.ssh
    var folder: UUID?
    var credential: UUID?
    var login = Login()
    var note = ""
    var tags = ""
    var color = ""
    var favorite = false
    var asset: [String: String] = [:]
    var extra: [String: String] = [:]
    var options = Preferences()
    var title: String { name.nilIfEmpty ?? host }
    var literal: String { host.contains(":") ? "[\(host)]" : host }
    var address: String { (login.user.isEmpty ? "" : login.user + "@") + literal + (port.isEmpty ? "" : ":" + port) }
    var searchIndex: String {
        [title, host, note, tags, login.user, asset.values.joined(separator: " "), extra.values.joined(separator: " ")]
            .joined(separator: " ")
    }

    static func validHost(_ s: String) -> Bool {
        guard s.isLine, !s.isEmpty, s.utf8.count < 256 else { return false }
        if s.contains(":") {
            var ip = in6_addr()
            return s.withCString { inet_pton(AF_INET6, $0, &ip) } == 1
        }
        return s.matches(#"^[a-zA-Z0-9_][a-zA-Z0-9._-]*$"#)
    }
    static func validPort(_ s: String) -> Bool {
        s.isLine && s.matches(#"^[0-9]{1,5}$"#) && (1...65535).contains(Int(s) ?? 0)
    }
    mutating func normalize() {
        name = name.clean
        host = host.clean
        port = port.clean
        tags = tags.clean
        login.user = login.user.clean
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    }
    func validate(allowMissingKey: Bool = false) throws {
        guard Self.validHost(host) else {
            throw Failure(L("请输入主机名、SSH 别名或 IP 地址", "Enter a hostname, SSH alias or IP address"))
        }
        guard port.isEmpty || Self.validPort(port) else {
            throw Failure(L("端口范围为 1–65535", "Port must be between 1 and 65535"))
        }
        guard name.isLine, name.count < 256 else { throw Failure(L("请检查会话名称", "Check the session name")) }
        if credential == nil { try login.validate(allowMissingKey: allowMissingKey) }
    }
    static func quick(_ text: String) throws -> Host {
        var v = Host()
        var s = text.clean
        let err = Failure(
            L("格式为 [用户@]主机[:端口]，IPv6 带端口时加方括号", "Use [user@]host[:port], with brackets for IPv6 plus a port"))
        if let at = s.lastIndex(of: "@") {
            v.login.user = String(s[..<at])
            if v.login.user.isEmpty { throw err }
            s = String(s[s.index(after: at)...])
        }
        if s.first == "[" {
            guard let close = s.firstIndex(of: "]") else { throw err }
            v.host = String(s[s.index(after: s.startIndex)..<close])
            let suffix = s[s.index(after: close)...]
            if !suffix.isEmpty {
                guard suffix.first == ":", suffix.count > 1 else { throw err }
                v.port = String(suffix.dropFirst())
            }
        } else if let colon = s.firstIndex(of: ":"), colon == s.lastIndex(of: ":") {
            v.host = String(s[..<colon])
            v.port = String(s[s.index(after: colon)...])
            if v.port.isEmpty { throw err }
        } else {
            v.host = s
        }
        try v.validate()
        return v
    }
}
enum CommandBehavior: String, Codable, CaseIterable, Identifiable {
    case compose, preview, run
    var id: Self { self }
    var label: String {
        switch self {
        case .compose: return L("填入撰写栏", "Insert in composer")
        case .preview: return L("预览后执行", "Preview first")
        case .run: return L("直接发送", "Send immediately")
        }
    }
}
struct ArgumentDef: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var fallback = ""
    var choices = ""
}
struct Snippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var command: String
    var category = ""
    var note = ""
    var icon = "chevron.right"
    var color = ""
    var favorite = true
    var hostID: UUID?
    var behavior = CommandBehavior.compose
    var parameters: [ArgumentDef] = []
    var shortcut = ""
    var delayMS = 0
    var byLine = false
    var stopOnError = false
    var builtin: String?
    var title: String {
        if let builtin, Language.english { return builtin }
        return name
    }
}
enum SplitStyle: String, Codable, CaseIterable, Identifiable {
    case single, horizontal, vertical, grid, tiled
    var id: Self { self }
    var label: String {
        switch self {
        case .single: return L("单个终端", "Single")
        case .horizontal: return L("左右分屏", "Side by side")
        case .vertical: return L("上下分屏", "Stacked")
        case .grid: return L("四宫格", "Grid")
        case .tiled: return L("平铺所有", "Tile all")
        }
    }
}
struct SavedTab: Codable, Equatable {
    var hostID: UUID?
    var customName: String
    var pinned: Bool
    var color: String
}
struct Layout: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var tabs: [SavedTab]
    var style: SplitStyle
    var panes: [Int]
    var ratios: [Double] = []
    var active = 0
    var screen: String?
    var frame: String?
    // Aligned with panes, back to front. Older installations can still
    // restore the ordinary split style when these optional fields are absent.
    var paneFrames: [CGRect]?
    var paneDocking: Bool?
    var dock: [SavedDock]?
}
enum TunnelKind: String, CaseIterable, Identifiable, Codable {
    case local = "L"
    case remote = "R"
    case dynamic = "D"
    var id: Self { self }
    var label: String {
        switch self {
        case .local: return L("本地转发", "Local forwarding")
        case .remote: return L("远程转发", "Remote forwarding")
        case .dynamic: return "SOCKS5"
        }
    }
}
struct Tunnel: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var hostID: UUID?
    var kind = TunnelKind.local
    var listen = "8080"
    var destination = "127.0.0.1"
    var port = "80"
    var spec: String {
        "127.0.0.1:" + listen
            + (kind == .dynamic
                ? "" : ":" + (destination.contains(":") ? "[\(destination)]" : destination) + ":" + port)
    }
    func validate() throws {
        guard Host.validPort(listen), kind == .dynamic || (Host.validHost(destination) && Host.validPort(port)) else {
            throw Failure(L("请检查地址和端口", "Invalid address or port"))
        }
    }
}
struct Preferences: Codable, Equatable {
    var values: [String: String] = [:]
    static let defaults: [String: String] = [
        "theme": "dark", "language": "zh", "font": "Menlo", "fontSize": "14", "spacing": "110", "scroll": "10000",
        "device.wallpaperOpacity": "24", "device.wallpaperMode": "fill",
        "cursor": "block", "blink": "1", "mouse": "paste", "tabTitle": "name", "startup": "home",
        "regexSelection": "1", "wordPattern": WordSelection.defaultPattern,
        "confirmClose": "1", "device.confirmCloseTab": "1", "confirmPaste": "1", "encoding": "UTF-8",
        "keywords": "ERROR,FAILED,WARNING",
        "quickVisible": "1", "composerVisible": "1", "composerHeight": "46", "quickRows": "1",
        "rememberPassword": "1", "keep": "1", "keepSeconds": "30", "reconnectTries": "3", "reconnectDelay": "5",
        "parallel": "3", "commandTimeout": "30", "historyCount": "2000", "historyDays": "180",
        "risks": "rm,shutdown,reboot,mkfs,dd,drop database,truncate,poweroff,halt,init 0,chmod -R,chown -R",
        "uploadTarget": "current", "fixedPath": "/tmp", "fileStyle": "dual", "verify": "1", "editBackup": "1",
        "editCompare": "1",
        "log": "1", "log.output": "1", "log.commands": "1", "log.time": "1", "log.identity": "1", "log.connection": "1",
        "log.files": "1", "log.batch": "1", "log.snippet": "1", "log.errors": "1", "log.format": "log",
        "log.directory": "{yyyy-MM}/{yyyy-MM-dd}", "log.name": "{host}_{ip}_{HHmmss}", "log.retain": "days",
        "log.days": "30", "log.mb": "1024", "redact": "password,passphrase,token,secret,authorization,密码,验证码",
        "backup.count": "7", "backup.frequency": "manual", "backup.time": "22:00", "backup.weekday": "1",
        "backup.day": "1",
        "backup.sections": "sessions,folders,snippets,preferences,shortcuts,recents", "storage": "local",
        "monitorInterval": "10", "cpuThreshold": "90", "memoryThreshold": "90", "diskThreshold": "90",
        "thresholdColor": "1", "idleMinutes": "10", "lockSleep": "1", "lockScreen": "1", "lockKeep": "1",
        "maxConnect": "4",
    ]
    subscript(_ key: String) -> String {
        get { values[key] ?? Self.defaults[key] ?? "" }
        set { values[key] = newValue }
    }
    func enabled(_ key: String) -> Bool { self[key] == "1" }
    func number(_ key: String, _ range: ClosedRange<Int> = 0...1_000_000) -> Int {
        (Int(self[key]) ?? Int(Self.defaults[key] ?? "") ?? 0).clamped(range)
    }
    func overriding(_ local: Self?) -> Self {
        guard let local else { return self }
        return Self(values: values.merging(local.values) { _, new in new })
    }
}
struct Library: Codable, Equatable {
    var schema = 1
    var hosts: [Host] = []
    var folders: [Folder] = []
    var credentials: [Credential] = []
    var defaultCredential: UUID?
    var recents: [UUID] = []
    var snippets: [Snippet] = []
    var workspaces: [Layout] = []
    var lastWindows: [Layout] = []
    var tunnels: [Tunnel] = []
    var bookmarks: [String: [String]] = [:]
    var preferences = Preferences()
    var revision = UUID()
    var updated = Date()
    func incomplete(_ item: Host) -> Bool {
        if let id = item.credential { return credentials[id: id]?.login.missingKey != false }
        return item.login.missingKey
    }
    func resolved(_ item: Host) throws -> Host {
        guard !incomplete(item) else {
            throw Failure(
                L("请在会话或公共凭据中补充账号或重新选择私钥。", "Complete the identity or relink the private key before connecting."))
        }
        var result = item
        try result.validate()
        if let id = item.credential {
            guard let ref = credentials[id: id] else {
                throw Failure(L("请先补充此会话的凭据", "Please supply this session’s missing credentials"))
            }
            try ref.login.validate()
            result.login = ref.login
        }
        return result
    }
    func descendants(_ id: UUID) -> Set<UUID> {
        var set: Set<UUID> = [id]
        var frontier = [id]
        let index = Dictionary(grouping: folders, by: \.parent)
        while let head = frontier.popLast() {
            for child in index[head] ?? [] where set.insert(child.id).inserted { frontier.append(child.id) }
        }
        return set
    }
    func folderPath(_ id: UUID?) -> String {
        var seen = Set<UUID>()
        var path = [String]()
        var current = id
        while let next = current, seen.insert(next).inserted, let f = folders[id: next] {
            path.insert(f.name, at: 0)
            current = f.parent
        }
        return path.joined(separator: " / ")
    }
    func validate() throws {
        let fail = Failure(L("数据包含重复编号、循环目录或未知版本", "Unsupported schema, duplicate IDs or cyclic folders"))
        guard schema == 1 else { throw fail }
        let ids =
            hosts.map(\.id) + folders.map(\.id) + credentials.map(\.id) + tunnels.map(\.id) + workspaces.map(\.id)
            + snippets.map(\.id)
        guard ids.count == Set(ids).count else { throw fail }
        let byID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        for folder in folders {
            var next = folder.parent
            var seen: Set<UUID> = [folder.id]
            while let id = next {
                guard seen.insert(id).inserted, seen.count <= 48 else { throw fail }
                next = byID[id]?.parent
            }
        }
        for item in hosts { try item.validate(allowMissingKey: true) }
        var networks = Set<CredentialNetwork>()
        for ref in credentials {
            try ref.login.validate(allowMissingKey: true)
            for range in ref.networks ?? [] where !networks.insert(range).inserted {
                throw Failure(L("网段重复，请只指定一套凭据", "Assign a network to just one credential") + " · " + range.description)
            }
        }
        for tunnel in tunnels { try tunnel.validate() }
        guard Set(recents).count == recents.count,
            bookmarks.values.allSatisfy({ paths in
                Set(paths).count == paths.count
                    && paths.allSatisfy({ $0.hasPrefix("/") && $0.isLine && !$0.split(separator: "/").contains("..") })
            }),
            Set(lastWindows.map(\.id)).count == lastWindows.count
        else { throw fail }
        for work in workspaces + lastWindows {
            guard work.tabs.count <= 2048, work.active >= 0,
                work.tabs.isEmpty ? work.active == 0 : work.tabs.indices.contains(work.active),
                work.panes.count == Set(work.panes).count, work.panes.allSatisfy(work.tabs.indices.contains),
                work.paneFrames.map({ $0.count == work.panes.count && $0.allSatisfy(PaneLayout.valid) }) ?? true,
                work.dock.map({ work.paneFrames == nil && SavedDock.valid($0, count: work.tabs.count) }) ?? true,
                work.ratios.isEmpty
                    || (work.ratios.count == 3 && work.ratios.allSatisfy({ $0.isFinite && (0...1).contains($0) }))
            else { throw fail }
        }
        for script in snippets {
            guard script.delayMS >= 0, script.delayMS <= 86_400_000, script.parameters.count <= 256,
                script.parameters.count == Set(script.parameters.map(\.id)).count,
                script.parameters.count == Set(script.parameters.map(\.name)).count,
                script.command.utf8.count <= 4 * 1024 * 1024, CommandCheck.validText(script.command)
            else { throw fail }
        }
    }
}
