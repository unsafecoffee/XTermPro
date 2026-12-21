import CryptoKit
import Foundation

enum ArchivePart: String, CaseIterable, Identifiable, Codable, Hashable {
    case sessions, folders, credentials, keys, snippets, preferences, shortcuts, history, logs, recents
    var id: Self { self }
    var name: String {
        switch self {
        case .sessions: return L("会话、资产与工作区", "Sessions, assets & layouts")
        case .folders: return L("分组", "Groups")
        case .credentials: return L("公共账号与记住的密码", "Accounts & saved passwords")
        case .keys: return L("引用的 SSH 私钥", "Referenced SSH private keys")
        case .snippets: return L("快捷命令与脚本", "Snippets & scripts")
        case .preferences: return L("应用偏好", "Preferences")
        case .shortcuts: return L("快捷键", "Shortcuts")
        case .history: return L("命令历史", "History")
        case .logs: return L("会话日志与回放", "Logs & recordings")
        case .recents: return L("收藏与最近连接", "Favorites & recents")
        }
    }
    var secret: Bool { [Self.credentials, .keys, .history, .logs].contains(self) }
    static var portable: Set<Self> { [.sessions, .folders, .recents, .snippets, .preferences, .shortcuts] }
}
extension Preferences {
    var archiveParts: Set<ArchivePart> { Set(self["backup.sections"].parts.compactMap(ArchivePart.init(rawValue:))) }
    var portable: [String: String] {
        // Machine-specific filesystem and lifecycle choices are never accepted from a snapshot.
        let blocked = [
            "storage", "sync.", "backup.", "key.", "hotKeys", "log.path", "touchID", "lock", "idleMinutes", "launch",
            "background", "menuBar", "awake", "zmodem.", "editorPath", "device.", "startAtLogin", "syncPath",
        ]
        return values.filter { key, _ in !blocked.contains(where: { key.hasPrefix($0) }) }
    }
}
struct ArchivedKey: Codable {
    let id: UUID
    let bytes: Data
}
struct ArchivedLog: Codable {
    var header: LogMeta
    var entries: [LogEvent]
}
struct Snapshot: Codable {
    static let version = 1
    var schema = Self.version
    var id = UUID()
    var date = Date()
    var source: String
    var sections: Set<ArchivePart>
    var library: Library
    var passwords: [String: String]?
    var keys: [ArchivedKey]?
    var history: [HistoryItem]?
    var logCount: Int
    var requiresProtection: Bool { sections.contains(where: \.secret) }
    private static func permittedKey(_ data: Data) -> Bool {
        let prefix = String(decoding: data.prefix(96), as: UTF8.self)
        return data.count <= 1024 * 1024
            && [
                "OPENSSH PRIVATE KEY", "RSA PRIVATE KEY", "ENCRYPTED PRIVATE KEY", "PRIVATE KEY", "EC PRIVATE KEY",
                "DSA PRIVATE KEY",
            ].contains { prefix.hasPrefix("-----BEGIN " + $0 + "-----") }
    }
    static func capture(
        _ data: Library, secrets: Secrets, parts: Set<ArchivePart>, history: [HistoryItem], logCount: Int = 0,
        source: String
    ) throws -> Self {
        guard !parts.isEmpty else { throw Failure(L("请至少选择一项备份内容", "Select what to back up")) }
        var lib = Library()
        lib.revision = data.revision
        lib.updated = data.updated
        if parts.contains(.sessions) {
            lib.hosts = data.hosts
            lib.tunnels = data.tunnels
            lib.workspaces = data.workspaces
            lib.bookmarks = data.bookmarks
            if !parts.contains(.recents) { for i in lib.hosts.indices { lib.hosts[i].favorite = false } }
        }
        if parts.contains(.folders) { lib.folders = data.folders }
        if parts.contains(.recents) { lib.recents = data.recents }
        if parts.contains(.snippets) {
            lib.snippets = data.snippets
            if !parts.contains(.shortcuts) { for i in lib.snippets.indices { lib.snippets[i].shortcut = "" } }
        }
        if parts.contains(.preferences) { lib.preferences.values = data.preferences.portable }
        if parts.contains(.shortcuts) { lib.preferences.values.merge(data.preferences.shortcutMap) { _, v in v } }
        var passwords: [String: String]?
        if parts.contains(.credentials) {
            lib.credentials = data.credentials
            lib.defaultCredential = data.defaultCredential
            let ids = Set((data.credentials.map(\.id) + data.hosts.map(\.id)).map(\.uuidString))
            passwords = secrets.entries.filter { ids.contains($0.key) }
        } else {
            for i in lib.hosts.indices { lib.hosts[i].login.remember = false }
        }
        var keys: [ArchivedKey]?
        if parts.contains(.keys) {
            var attachments = [ArchivedKey]()
            let logins = data.credentials.map { ($0.id, $0.login) } + data.hosts.map { ($0.id, $0.login) }
            for (id, login) in logins where login.method == .key && !login.missingKey {
                let path = URL(fileURLWithPath: login.keyPath.expandedPath)
                let entry = try FileEntry.local(path)
                guard entry.kind == .file, entry.size <= 1024 * 1024 else {
                    throw Failure(L("私钥文件无效", "Invalid private key file") + " · " + path.lastPathComponent)
                }
                let bytes = try Data(contentsOf: path)
                guard permittedKey(bytes) else {
                    throw Failure(
                        L("跳过非私钥文件，备份已停止", "Not a recognized private key. Backup stopped.") + " · "
                            + path.lastPathComponent)
                }
                attachments.append(ArchivedKey(id: id, bytes: bytes))
            }
            keys = attachments
        }
        // An absolute path is not a portable identity. Only encrypted key
        // attachments may provide key material on another Mac.
        for i in lib.hosts.indices { lib.hosts[i].login.keyPath = "" }
        for i in lib.credentials.indices { lib.credentials[i].login.keyPath = "" }
        let favorites = parts.contains(.recents) ? data.hosts.filter(\.favorite).map(\.id) : []
        let shortcuts =
            parts.contains(.shortcuts)
            ? Dictionary(
                uniqueKeysWithValues: data.snippets.filter { !$0.shortcut.isEmpty }.map {
                    ($0.id.uuidString, $0.shortcut)
                }) : [:]
        let remember =
            parts.contains(.credentials)
            ? data.hosts.filter { $0.login.remember && $0.credential == nil }.map(\.id) : []
        return Snapshot(
            source: source, sections: parts, library: lib, passwords: passwords, keys: keys,
            history: parts.contains(.history) ? history : nil, logCount: parts.contains(.logs) ? logCount : 0,
            favorites: favorites, commandKeys: shortcuts, remembered: remember)
    }
    var favorites: [UUID]
    var commandKeys: [String: String]
    var remembered: [UUID]
    func validate(encrypted: Bool) throws {
        guard schema == Self.version, !sections.isEmpty, logCount >= 0, logCount <= 100000,
            sections.contains(.logs) || logCount == 0, sections.contains(.history) || history == nil,
            sections.contains(.keys) || keys == nil,
            sections.contains(.credentials) || (passwords == nil && library.credentials.isEmpty),
            encrypted || !requiresProtection
        else { throw Failure(L("备份版本或加密方式不正确", "Unsupported backup version or missing encryption")) }
        try library.validate()
        if let keys {
            guard keys.count == Set(keys.map(\.id)).count, keys.allSatisfy({ Self.permittedKey($0.bytes) }) else {
                throw Failure(L("备份中的私钥文件异常", "Invalid key attachment"))
            }
        }
        if let history, Set(history.map(\.id)).count != history.count {
            throw Failure(L("命令历史编号重复", "Duplicate history entries"))
        }
    }
    func summary(_ data: Library, _ selected: Set<ArchivePart>) -> [String] {
        var out = [String]()
        func count<T: Identifiable & Equatable>(_ name: String, _ incoming: [T], _ old: [T]) where T.ID == UUID {
            let existing = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
            let different = incoming.filter { t in existing[t.id] != nil && existing[t.id] != t }.count
            let added = incoming.filter { existing[$0.id] == nil }.count
            let absent = old.count - incoming.count + added
            out.append(
                name + "    "
                    + L(
                        "新增 \(added)    差异 \(different)    仅本机 \(absent)",
                        "New \(added)    Changed \(different)    Local only \(absent)"))
        }
        if selected.contains(.sessions) {
            count(L("会话", "Hosts"), library.hosts, data.hosts)
            count(L("工作区", "Workspaces"), library.workspaces, data.workspaces)
            count(L("隧道", "Tunnels"), library.tunnels, data.tunnels)
        }
        if selected.contains(.folders) { count(L("分组", "Groups"), library.folders, data.folders) }
        if selected.contains(.credentials) {
            count(L("公共凭据", "Identities"), library.credentials, data.credentials)
            out.append(L("已保存的密码", "Saved passwords") + "   \(passwords?.count ?? 0)")
        }
        if selected.contains(.snippets) { count(L("快捷命令", "Snippets"), library.snippets, data.snippets) }
        if selected.contains(.keys) { out.append(L("私钥", "Private keys") + "   \(keys?.count ?? 0)") }
        if selected.contains(.history) { out.append(L("命令历史", "History") + "   \(history?.count ?? 0)") }
        if selected.contains(.logs) { out.append(L("日志", "Logs") + "   \(logCount)") }
        if selected.contains(.preferences) {
            out.append(L("个性化偏好", "Preference overrides") + "   \(library.preferences.portable.count)")
        }
        if selected.contains(.shortcuts) {
            out.append(L("快捷键", "Shortcuts") + "   \(library.preferences.shortcutMap.count+commandKeys.count)")
        }
        if selected.contains(.recents) {
            out.append(L("收藏 / 最近", "Favorites / recent") + "   \(favorites.count) / \(library.recents.count)")
        }
        return out
    }
}
enum RestorePolicy: String, CaseIterable, Identifiable {
    case keep, update, replace
    var id: Self { self }
    var name: String {
        switch self {
        case .keep: return L("合并 · 保留本机冲突项", "Merge · keep local")
        case .update: return L("合并 · 使用备份冲突项", "Merge · prefer backup")
        case .replace: return L("覆盖所选类别", "Replace selected categories")
        }
    }
}
struct RestorePlan {
    var library: Library
    var secrets: Secrets
    var history: [HistoryItem]
    var keyWrites = [(URL, Data)]()
    var changes: [String] = []
    static func merge<T: Identifiable>(_ old: [T], _ new: [T], _ policy: RestorePolicy) -> [T] where T.ID == UUID {
        if policy == .replace { return new }
        var result = old
        var locations = Dictionary(uniqueKeysWithValues: old.indices.map { (old[$0].id, $0) })
        for item in new {
            if let i = locations[item.id] {
                if policy == .update { result[i] = item }
            } else {
                locations[item.id] = result.count
                result.append(item)
            }
        }
        return result
    }
    static func prepare(
        _ snapshot: Snapshot, parts: Set<ArchivePart>, policy: RestorePolicy, current: Library, secrets: Secrets,
        history: [HistoryItem], root: URL
    ) throws -> Self {
        guard !parts.isEmpty, parts.isSubset(of: snapshot.sections) else {
            throw Failure(L("选择的内容不在备份内", "Sections missing from archive"))
        }
        var result = Self(library: current, secrets: secrets, history: history)
        var out = current
        let lib = snapshot.library
        let replacing = policy == .replace
        let keeping = policy == .keep
        let restoreAccounts = parts.contains(.credentials)
        let restoreKeys = parts.contains(.keys)
        let incomingHosts = Set(lib.hosts.map(\.id))
        if parts.contains(.folders) { out.folders = merge(out.folders, lib.folders, policy) }
        if restoreAccounts {
            out.credentials = merge(out.credentials, lib.credentials, policy)
            if !keeping || out.defaultCredential == nil { out.defaultCredential = lib.defaultCredential }
            if replacing {
                let valid = Set(out.credentials.map(\.id))
                for ref in current.credentials where !valid.contains(ref.id) { result.secrets[ref.id] = nil }
            }
            for value in lib.credentials where !keeping || current.credentials[id: value.id] == nil {
                result.secrets[value.id] = value.login.remember ? snapshot.passwords?[value.id.uuidString] : nil
            }
        }
        if parts.contains(.sessions) {
            out.hosts = merge(out.hosts, lib.hosts, policy)
            out.tunnels = merge(out.tunnels, lib.tunnels, policy)
            out.workspaces = merge(out.workspaces, lib.workspaces, policy)
            if replacing {
                out.bookmarks = lib.bookmarks
            } else {
                out.bookmarks.merge(lib.bookmarks) { a, b in keeping ? a : b }
            }
            if replacing { for v in current.hosts where !incomingHosts.contains(v.id) { result.secrets[v.id] = nil } }
            for i in out.hosts.indices where incomingHosts.contains(out.hosts[i].id) {
                let old = current.hosts[id: out.hosts[i].id]
                if keeping && old != nil { continue }
                let id = out.hosts[i].id
                if !parts.contains(.recents) { out.hosts[i].favorite = old?.favorite ?? false }
                if !restoreAccounts {
                    let same =
                        old?.host == out.hosts[i].host && old?.port == out.hosts[i].port
                        && old?.transport == out.hosts[i].transport && old?.login.user == out.hosts[i].login.user
                        && old?.login.method == out.hosts[i].login.method && old?.credential == out.hosts[i].credential
                    if same, let old {
                        out.hosts[i].login.remember = old.login.remember
                    } else {
                        result.secrets[id] = nil
                        out.hosts[i].login.remember = false
                        if let ref = out.hosts[i].credential, current.credentials[id: ref] != nil {
                            out.hosts[i].credential = UUID()
                        }
                    }
                }
            }
        }
        if restoreAccounts {
            let remembered = Set(snapshot.remembered)
            for i in out.hosts.indices where out.hosts[i].credential == nil {
                let id = out.hosts[i].id
                if keeping && current.hosts[id: id] != nil { continue }
                if !replacing && !remembered.contains(id) && !incomingHosts.contains(id) { continue }
                out.hosts[i].login.remember = remembered.contains(id)
                result.secrets[id] = remembered.contains(id) ? snapshot.passwords?[id.uuidString] : nil
            }
        }
        if parts.contains(.sessions) {
            for i in out.hosts.indices where incomingHosts.contains(out.hosts[i].id) {
                let item = out.hosts[i]
                let old = current.hosts[id: item.id]
                if keeping, old != nil { continue }
                let same =
                    item.host == old?.host && item.port == old?.port && item.transport == old?.transport
                    && item.login.user == old?.login.user && item.login.method == old?.login.method
                    && item.credential == old?.credential
                out.hosts[i].login.keyPath = same && item.login.method == .key ? old?.login.keyPath ?? "" : ""
            }
        }
        if restoreAccounts {
            for i in out.credentials.indices where lib.credentials[id: out.credentials[i].id] != nil {
                let item = out.credentials[i]
                let old = current.credentials[id: out.credentials[i].id]
                if keeping, old != nil { continue }
                let same = item.login.user == old?.login.user && item.login.method == old?.login.method
                out.credentials[i].login.keyPath = same && item.login.method == .key ? old?.login.keyPath ?? "" : ""
            }
        }
        if restoreKeys {
            let folder = root.appendingPathComponent("Identities").appendingPathComponent(UUID().uuidString)
            for item in snapshot.keys ?? [] {
                let url = folder.appendingPathComponent(item.id.uuidString)
                if let i = out.hosts.firstIndex(where: { $0.id == item.id && $0.login.method == .key }) {
                    if keeping && current.hosts[id: item.id] != nil { continue }
                    out.hosts[i].login.keyPath = url.path
                } else if let i = out.credentials.firstIndex(where: { $0.id == item.id && $0.login.method == .key }) {
                    if keeping && current.credentials[id: item.id] != nil { continue }
                    out.credentials[i].login.keyPath = url.path
                } else {
                    continue
                }
                result.keyWrites.append((url, item.bytes))
            }
        }
        for i in out.hosts.indices where out.hosts[i].folder != nil && out.folders[id: out.hosts[i].folder] == nil {
            out.hosts[i].folder = nil
        }
        for i in out.folders.indices where out.folders[i].parent != nil && out.folders[id: out.folders[i].parent] == nil
        { out.folders[i].parent = nil }
        if parts.contains(.snippets) {
            var incoming = lib.snippets
            for i in incoming.indices where incoming[i].behavior == .run {
                if current.snippets[id: incoming[i].id] != incoming[i] { incoming[i].behavior = .preview }
            }
            if !parts.contains(.shortcuts) {
                for i in incoming.indices {
                    incoming[i].shortcut = current.snippets[id: incoming[i].id]?.shortcut ?? ""
                }
            }
            out.snippets = merge(out.snippets, incoming, policy)
        }
        if parts.contains(.preferences) {
            if replacing { for k in current.preferences.portable.keys { out.preferences.values[k] = nil } }
            for (k, v) in lib.preferences.portable where !keeping || current.preferences.values[k] == nil {
                if k == "startup" && v == "connect" { out.preferences[k] = "restore" } else { out.preferences[k] = v }
            }
        }
        if parts.contains(.shortcuts) {
            if replacing {
                for k in current.preferences.shortcutMap.keys where k != "hotKeys" { out.preferences.values[k] = nil }
            }
            for (k, v) in lib.preferences.shortcutMap
            where k.hasPrefix("key.") && (!keeping || current.preferences.values[k] == nil) { out.preferences[k] = v }
            for i in out.snippets.indices where !keeping || out.snippets[i].shortcut.isEmpty {
                if let value = snapshot.commandKeys[out.snippets[i].id.uuidString] {
                    out.snippets[i].shortcut = value
                } else if replacing {
                    out.snippets[i].shortcut = ""
                }
            }
        }
        if parts.contains(.recents) {
            let favorites = Set(snapshot.favorites)
            for i in out.hosts.indices {
                let favorite = favorites.contains(out.hosts[i].id)
                out.hosts[i].favorite = replacing ? favorite : favorite || out.hosts[i].favorite
            }
            var seen = Set<UUID>()
            let combined = replacing ? lib.recents : lib.recents + out.recents
            out.recents = Array(combined.filter { seen.insert($0).inserted }.prefix(50))
        }
        let valid = Set(out.hosts.map(\.id))
        out.recents.removeAll { !valid.contains($0) }
        if parts.contains(.history) {
            result.history = merge(history, snapshot.history ?? [], policy).filter {
                !CommandCheck.sensitive($0.command, out.preferences) && !CommandCheck.prompt($0.command)
            }.sorted { $0.date > $1.date }
        }
        try out.validate()
        result.library = out
        result.changes = snapshot.summary(current, parts)
        let incomplete = out.hosts.filter(out.incomplete).count
        if incomplete > 0 {
            result.changes.append(L("\(incomplete) 个会话需要补充凭据或私钥。", "\(incomplete) sessions need a credential or key."))
        }
        return result
    }
}
