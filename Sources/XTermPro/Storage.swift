import Combine
import CommonCrypto
import CoreGraphics
import CryptoKit
import Foundation

enum Files {
    static let fm = FileManager.default
    static var home: URL = {
        #if DEBUG
            if let lab = ProcessInfo.processInfo.environment["XTP_LAB"], lab.hasPrefix("/") {
                return URL(fileURLWithPath: lab)
            }
            if Bundle.main.bundleIdentifier == "local.xtermpro.desktop.lab" {
                return URL.applicationSupportDirectory.appendingPathComponent("XTerm Pro Lab", isDirectory: true)
            }
        #endif
        return URL.applicationSupportDirectory.appendingPathComponent("XTerm Pro", isDirectory: true)
    }()
    static var logURL: URL { home.appendingPathComponent("Logs") }
    static var cache: URL { home.appendingPathComponent("Cache") }
    static var localBackup: URL { home.appendingPathComponent("Backups") }
    static func ensure(_ directory: URL) throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    static func write(_ data: Data, to url: URL) throws {
        try ensure(url.deletingLastPathComponent())
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".write-\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        defer { try? fm.removeItem(at: tmp) }
        let handle = try FileHandle(forWritingTo: tmp)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
    static func encoded<T: Encodable>(_ data: T) throws -> Data {
        try makeEncoder().encode(data)
    }
    static func directorySize(_ url: URL) -> Int64 {
        guard
            let cursor = fm.enumerator(
                at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles])
        else { return 0 }
        var n: Int64 = 0
        for case let file as URL in cursor {
            if let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                values.isRegularFile == true
            {
                n += Int64(values.fileSize ?? 0)
            }
        }
        return n
    }
    static func inside(_ base: URL, _ relative: String) throws -> URL {
        guard !relative.hasPrefix("/"), relative.isLine, !relative.split(separator: "/").contains("..") else {
            throw Failure(L("路径超出指定目录", "Path outside selected directory"))
        }
        let result = base.appendingPathComponent(relative).standardizedFileURL
        let parent = base.resolvingSymlinksInPath().standardizedFileURL.path
        let resolved = result.resolvingSymlinksInPath().path
        guard resolved.hasPrefix(parent + "/") else {
            throw Failure(L("拒绝越界路径", "Path escapes the selected directory"))
        }
        return result
    }
    static func available(_ target: URL) -> URL {
        var url = target
        var n = 1
        while fm.fileExists(atPath: url.path) {
            let ext = target.pathExtension
            url = target.deletingLastPathComponent().appendingPathComponent(
                target.deletingPathExtension().lastPathComponent + " (\(n))" + (ext.isEmpty ? "" : "." + ext))
            n += 1
        }
        return url
    }
}

enum Cipher {
    static func randomKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
    static func derive(_ pass: String, salt: Data) throws -> Data {
        guard !pass.isEmpty, salt.count == 32 else { throw Failure(L("密码不能为空或数据损坏", "Empty password or invalid data")) }
        var out = Data(count: 32)
        let state = out.withUnsafeMutableBytes { dst in
            salt.withUnsafeBytes { bytes in
                pass.withCString { pwd in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), pwd, pass.utf8.count,
                        bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        600_000, dst.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        guard state == kCCSuccess else { throw Failure(L("无法解锁数据", "Key derivation failed")) }
        return out
    }
    static func seal(_ data: Data, key: Data, context: String) throws -> Data {
        guard key.count == 32,
            let result = try AES.GCM.seal(data, using: SymmetricKey(data: key), authenticating: context.utf8Data)
                .combined
        else {
            throw Failure(L("加密失败", "Encryption failed"))
        }
        return result
    }
    static func open(_ data: Data, key: Data, context: String) throws -> Data {
        guard key.count == 32,
            let result = try? AES.GCM.open(
                AES.GCM.SealedBox(combined: data), using: SymmetricKey(data: key), authenticating: context.utf8Data)
        else { throw Failure(L("密码不正确或数据有损坏", "Incorrect password or corrupted data")) }
        return result
    }
}
struct PasswordSeal: Codable {
    var salt: Data
    var data: Data
    init(_ content: Data, password: String, purpose: String) throws {
        salt = Cipher.randomKey()
        data = try Cipher.seal(content, key: Cipher.derive(password, salt: salt), context: purpose)
    }
    func read(_ password: String, purpose: String) throws -> Data {
        try Cipher.open(data, key: Cipher.derive(password, salt: salt), context: purpose)
    }
}

struct Secrets: Codable {
    var entries: [String: String] = [:]
    var logKey = Cipher.randomKey()
    var backupPassword: String?
    subscript(_ id: UUID) -> String? {
        get { entries[id.uuidString] }
        set { entries[id.uuidString] = newValue?.nilIfEmpty }
    }
}
struct DiskImage: Codable {
    var library: Library
    var salt: Data?
    var encrypted: Data
    var appLock: PasswordSeal?
}
struct Identity {
    let host: Host
    let password: String?
    var authID: UUID { host.credential ?? host.id }
}

/// The resolved login at the start of this connection, without any secret.
struct LoginPasswordTarget {
    let host: Host
    let savedSession: Bool

    init?(_ identity: Identity, in library: Library) {
        guard identity.password == nil, identity.host.transport.usesSSH,
            [.automatic, .password].contains(identity.host.login.method)
        else { return nil }
        host = identity.host
        savedSession = library.hosts[id: host.id] != nil
    }

    func checkedByDefault(_ prefs: Preferences) -> Bool {
        // Adding a session or changing credentials for other hosts needs an explicit choice.
        savedSession && host.credential == nil && prefs.enabled("rememberPassword")
    }
}

final class Catalog: ObservableObject {
    @Published private(set) var data = Library()
    private(set) lazy var hostIndex = HostIndex(data)
    @Published private(set) var isLocked = false
    @Published var issue: String?
    private(set) var needsUnlock = false
    private(set) var damaged = false
    private(set) var secrets = Secrets()
    private(set) var wallpaper: CGImage?
    private var currentKey: Data?
    private var image: DiskImage?
    let root: URL
    private var archiveURL: URL { root.appendingPathComponent("Library.xtdata") }
    private var localKeyURL: URL { root.appendingPathComponent(".device") }
    var prefs: Preferences { data.preferences }
    var hasMaster: Bool { image?.salt != nil }
    var lockConfigured: Bool { image?.appLock != nil || hasMaster }
    var appPasswordSet: Bool { image?.appLock != nil }
    var canSave: Bool { !damaged && currentKey != nil && !isLocked }
    var onLibraryUpdate: ((Library, Library) -> Void)?

    init(root: URL = Files.home) {
        self.root = root
        do {
            try Files.ensure(root)
            if Files.fm.fileExists(atPath: archiveURL.path) {
                let stored = try JSONDecoder().decode(DiskImage.self, from: Data(contentsOf: archiveURL))
                try stored.library.validate()
                image = stored
                data = stored.library
                if stored.salt == nil { try unlockSecrets(key: deviceKey(create: false)) } else { needsUnlock = true }
                isLocked = needsUnlock || stored.appLock != nil
            } else {
                currentKey = try deviceKey(create: true)
                var initial = Library()
                initial.snippets = Presets.all()
                try write(initial, secrets, nil, nil, currentKey!)
                data = initial
            }
            Language.english = prefs["language"] == "en"
            if let url = prefs.wallpaperSource.file(in: root) {
                wallpaper = TerminalWallpaper.read(url)
            }
        } catch {
            issue = error.localizedDescription
            damaged = true
            isLocked = true
        }
    }
    private func deviceKey(create: Bool) throws -> Data {
        if Files.fm.fileExists(atPath: localKeyURL.path) {
            let d = try Data(contentsOf: localKeyURL)
            guard d.count == 32 else { throw Failure(L("本机解密材料损坏", "Invalid local key")) }
            return d
        }
        guard create else {
            throw Failure(L("本机解密文件丢失，请从加密备份恢复", "Device file missing. Restore from encrypted backup."))
        }
        let key = Cipher.randomKey()
        try Files.write(key, to: localKeyURL)
        return key
    }
    private func unlockSecrets(key: Data) throws {
        guard let image else { throw CocoaError(.fileReadCorruptFile) }
        let bytes = try Cipher.open(image.encrypted, key: key, context: "xtp.vault.1")
        let decoded = try JSONDecoder().decode(Secrets.self, from: bytes)
        guard decoded.logKey.count == 32 else { throw CocoaError(.fileReadCorruptFile) }
        secrets = decoded
        currentKey = key
        needsUnlock = false
    }
    private func write(_ next: Library, _ value: Secrets, _ salt: Data?, _ lock: PasswordSeal?, _ key: Data) throws {
        let box = try Cipher.seal(Files.encoded(value), key: key, context: "xtp.vault.1")
        let state = DiskImage(library: next, salt: salt, encrypted: box, appLock: lock)
        try Files.write(Files.encoded(state), to: archiveURL)
        image = state
    }
    func lock() { if lockConfigured { isLocked = true } }
    func unlock(_ password: String, biometric: Bool = false) throws {
        guard !damaged else { throw Failure(issue ?? "Unavailable") }
        if needsUnlock {
            guard let salt = image?.salt else { throw CocoaError(.fileReadCorruptFile) }
            try unlockSecrets(key: Cipher.derive(password, salt: salt))
            if image?.appLock != nil {
                objectWillChange.send()
                return
            }
        } else if !biometric {
            if let lock = image?.appLock {
                _ = try lock.read(password, purpose: "xtp.lock.1")
            } else if let salt = image?.salt {
                try unlockSecrets(key: Cipher.derive(password, salt: salt))
            }
        }
        isLocked = false
    }
    // A settings window keeps only the prepared key or seal, never the entered passwords.
    struct MasterEdit {
        fileprivate let originalSalt: Data?
        fileprivate let replacement: (salt: Data, key: Data)?
        var enabled: Bool { replacement != nil }
    }
    struct LockEdit {
        fileprivate let originalSalt: Data?
        fileprivate let replacement: PasswordSeal?
        var enabled: Bool { replacement != nil }
    }
    func prepareMaster(old: String, new: String) throws -> MasterEdit {
        guard canSave, let image else { throw Failure(L("请先解锁", "Unlock first")) }
        if let salt = image.salt {
            _ = try Cipher.open(image.encrypted, key: Cipher.derive(old, salt: salt), context: "xtp.vault.1")
        }
        let replacement: (Data, Data)?
        if new.isEmpty {
            replacement = nil
        } else {
            let salt = Cipher.randomKey()
            replacement = (salt, try Cipher.derive(new, salt: salt))
        }
        return MasterEdit(originalSalt: image.salt, replacement: replacement)
    }
    func prepareLock(old: String, new: String) throws -> LockEdit {
        guard canSave else { throw Failure(L("请先解锁", "Unlock first")) }
        if let seal = image?.appLock { _ = try seal.read(old, purpose: "xtp.lock.1") }
        let lock = new.isEmpty ? nil : try PasswordSeal(Cipher.randomKey(), password: new, purpose: "xtp.lock.1")
        return LockEdit(originalSalt: image?.appLock?.salt, replacement: lock)
    }
    func changeMaster(old: String, new: String) throws {
        try save(library: data, values: secrets, preserveRevision: true, master: prepareMaster(old: old, new: new))
    }
    func changeLock(old: String, new: String) throws {
        try save(library: data, values: secrets, preserveRevision: true, lock: prepareLock(old: old, new: new))
    }
    func save(
        library: Library, values: Secrets, preserveRevision: Bool = false, wallpaperImage: CGImage? = nil,
        master: MasterEdit? = nil, lock: LockEdit? = nil
    ) throws {
        guard canSave, var key = currentKey else {
            throw Failure(L("数据已锁定，变更未保存", "Data is locked. Changes not saved."))
        }
        guard master.map({ $0.originalSalt == image?.salt }) ?? true,
            lock.map({ $0.originalSalt == image?.appLock?.salt }) ?? true
        else { throw Failure(L("密码已在其他窗口更改，请重新设置。", "Password changed in another window. Try again.")) }
        var next = library
        try next.validate()
        if !preserveRevision {
            next.revision = UUID()
            next.updated = Date()
        }
        var salt = image?.salt
        var appLock = image?.appLock
        if let lock { appLock = lock.replacement }
        var createdDeviceKey = false
        if let master {
            salt = master.replacement?.salt
            if let replacement = master.replacement {
                key = replacement.key
            } else {
                createdDeviceKey = !Files.fm.fileExists(atPath: localKeyURL.path)
                key = try deviceKey(create: true)
            }
        }
        if master != nil || lock != nil, salt == nil, appLock == nil { next.preferences["touchID"] = "0" }
        do {
            try write(next, values, salt, appLock, key)
        } catch {
            if createdDeviceKey { try? Files.fm.removeItem(at: localKeyURL) }
            throw error
        }
        currentKey = key
        if master?.enabled == true, Files.fm.fileExists(atPath: localKeyURL.path) {
            do { try Files.fm.removeItem(at: localKeyURL) } catch { issue = error.localizedDescription }
        }
        let previous = data
        if previous.preferences.wallpaperSource != next.preferences.wallpaperSource || wallpaperImage != nil {
            wallpaper = wallpaperImage
        }
        if let id = previous.preferences.wallpaperID, id != next.preferences.wallpaperID {
            try? Files.fm.removeItem(at: TerminalWallpaper.file(id, in: root))
        }
        secrets = values
        Language.english = next.preferences["language"] == "en"
        if previous.hosts != next.hosts || previous.folders != next.folders || previous.credentials != next.credentials
        {
            hostIndex = HostIndex(next)
        }
        data = next
        onLibraryUpdate?(previous, next)
    }
    @discardableResult
    func change(_ edit: (inout Library, inout Secrets) throws -> Void) -> Bool {
        do {
            var next = data
            var values = secrets
            try edit(&next, &values)
            try save(library: next, values: values)
            return true
        } catch {
            issue = error.localizedDescription
            return false
        }
    }
    @discardableResult func update(_ edit: (inout Library) throws -> Void) -> Bool {
        change { next, _ in try edit(&next) }
    }
    func set(_ key: String, _ value: String) { if prefs[key] != value { update { $0.preferences[key] = value } } }
    func toggle(_ key: String) { set(key, prefs.enabled(key) ? "0" : "1") }
    func resolve(_ host: Host) throws -> Identity {
        guard !isLocked else { throw Failure(L("请解锁", "Unlock first")) }
        let h = try data.resolved(host)
        return Identity(host: h, password: h.login.remember ? secrets[h.credential ?? h.id] : nil)
    }
    func saveLoginPassword(_ password: String, for target: LoginPasswordTarget) -> Bool {
        change { library, values in
            let original = target.host
            let saved = library.hosts[id: original.id]
            // Do not resurrect a deleted session or overwrite a concurrent edit.
            guard !password.isEmpty, password.isLine, target.savedSession == (saved != nil),
                let current = try? library.resolved(saved ?? original),
                current.host == original.host, current.port == original.port, current.transport == original.transport,
                current.credential == original.credential, current.login == original.login,
                values[original.credential ?? original.id] == nil
            else {
                throw Failure(
                    L("登录信息已变化，未保存密码。请检查会话设置。", "Login details changed. Password not saved. Check session settings."))
            }
            if let id = current.credential, var account = library.credentials[id: id] {
                account.login.remember = true
                library.credentials.upsert(account)
                values[id] = password
            } else {
                var session = current
                session.login.remember = true
                library.hosts.upsert(session)
                values[session.id] = password
            }
        }
    }
    func rememberRecent(_ id: UUID) {
        guard data.hosts[id: id] != nil, data.recents.first != id else { return }
        update { $0.recents = Array(([id] + $0.recents.filter { $0 != id }).prefix(50)) }
    }
    func saveHost(_ item: Host, password: String?) -> Bool {
        change { d, s in
            var v = item
            v.normalize()
            try v.validate()
            if v.credential != nil {
                v.login = Login()
                s[v.id] = nil
            } else if !v.login.remember {
                s[v.id] = nil
            } else if let password {
                s[v.id] = password
            }
            d.hosts.upsert(v)
        }
    }
    func saveCredential(_ item: Credential, password: String?, makeDefault: Bool) -> Bool {
        change { d, s in
            try item.login.validate()
            guard !item.name.clean.isEmpty else { throw Failure(L("请填写凭据名称", "Enter a name")) }
            d.credentials.upsert(item)
            if makeDefault {
                d.defaultCredential = item.id
            } else if d.defaultCredential == item.id {
                d.defaultCredential = nil
            }
            if !item.login.remember { s[item.id] = nil } else if let password { s[item.id] = password }
        }
    }
}
