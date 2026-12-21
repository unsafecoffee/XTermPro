import CryptoKit
import Foundation

/// Each file has a manifest and zero or more bounded log frames. Attachments are
/// never interpreted as paths. Log frames use independent authenticated contexts.
enum ArchiveProtection {
    case plain
    case password(String)
    case device(Data)
    var kind: UInt8 {
        switch self {
        case .plain: return 0
        case .password: return 1
        case .device: return 2
        }
    }
    func key(_ salt: Data) throws -> Data? {
        switch self {
        case .plain: return nil
        case .password(let pass): return try Cipher.derive(pass, salt: salt)
        case .device(let key):
            guard key.count == 32 else { throw Failure("Invalid device key") }
            return key
        }
    }
}
enum ArchiveFile {
    static let magic = "XTPro1\r\n".utf8Data
    static let damaged = Failure(L("备份不完整或格式无效", "Invalid or incomplete archive"))
    static let maxFrame = 128 * 1024 * 1024
    static func kind(_ url: URL) throws -> UInt8 {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try readExactly(file, magic.count) == magic, let kind = try readExactly(file, 1).first, kind <= 2 else {
            throw damaged
        }
        return kind
    }
    static func readExactly(_ h: FileHandle, _ count: Int) throws -> Data {
        guard count > 0, count <= maxFrame else { throw damaged }
        var d = Data()
        while d.count < count {
            guard let next = try h.read(upToCount: count - d.count), !next.isEmpty else { throw damaged }
            d.append(next)
        }
        return d
    }
    private static func frame(_ raw: Data, key: Data?, purpose: String, h: FileHandle) throws {
        var data = raw
        if let key { data = try Cipher.seal(raw, key: key, context: purpose) }
        guard data.count <= maxFrame else {
            throw Failure(L("单个备份项目过大，请减少所选内容", "Backup segment too large. Select fewer sections."))
        }
        var size = UInt32(data.count).bigEndian
        try withUnsafeBytes(of: &size) { try h.write(contentsOf: Data($0)) }
        try h.write(contentsOf: data)
    }
    static func readFrame(_ h: FileHandle, key: Data?, purpose: String) throws -> Data {
        let size = try readExactly(h, 4).withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).bigEndian) }
        let data = try readExactly(h, size)
        if let key { return try Cipher.open(data, key: key, context: purpose) }
        return data
    }
    static func write(_ snapshot: Snapshot, logs: [LogFile] = [], logKey: Data, protection: ArchiveProtection, url: URL)
        throws
    {
        try snapshot.validate(encrypted: protection.kind != 0)
        guard logs.count == snapshot.logCount else { throw damaged }
        let folder = url.deletingLastPathComponent()
        try Files.ensure(folder)
        let tmp = folder.appendingPathComponent(".xtp-" + UUID().uuidString)
        guard Files.fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        defer { try? Files.fm.removeItem(at: tmp) }
        let h = try FileHandle(forWritingTo: tmp)
        defer { try? h.close() }
        let salt = Cipher.randomKey()
        let key = try protection.key(salt)
        try h.write(contentsOf: magic + Data([protection.kind]) + salt)
        try frame(Files.encoded(snapshot), key: key, purpose: "xtp.manifest.1", h: h)
        for (i, log) in logs.enumerated() {
            try autoreleasepool {
                let block = ArchivedLog(
                    header: log.meta, entries: try LogCodec.events(log, key: logKey, limit: Int.max))
                try frame(Files.encoded(block), key: key, purpose: "xtp.segment.\(snapshot.id.uuidString).\(i)", h: h)
            }
        }
        try h.synchronize()
        try h.close()
        let check = try ArchiveReader(url: tmp, protection: protection)
        guard check.snapshot.id == snapshot.id else { throw damaged }
        try check.readLogs { _ in }
        guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
final class ArchiveReader {
    private let handle: FileHandle
    private let key: Data?
    private let offset: UInt64
    let snapshot: Snapshot
    let url: URL
    init(url: URL, protection: ArchiveProtection) throws {
        self.url = url
        guard try FileEntry.local(url).kind == .file else { throw ArchiveFile.damaged }
        let h = try FileHandle(forReadingFrom: url)
        guard try ArchiveFile.readExactly(h, ArchiveFile.magic.count) == ArchiveFile.magic,
            try ArchiveFile.readExactly(h, 1).first == protection.kind
        else { throw ArchiveFile.damaged }
        let salt = try ArchiveFile.readExactly(h, 32)
        let key = try protection.key(salt)
        let data = try ArchiveFile.readFrame(h, key: key, purpose: "xtp.manifest.1")
        snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        try snapshot.validate(encrypted: key != nil)
        self.handle = h
        self.key = key
        offset = try h.offset()
    }
    func readLogs(_ onRead: (ArchivedLog) throws -> Void) throws {
        try handle.seek(toOffset: offset)
        for i in 0..<snapshot.logCount {
            try autoreleasepool {
                let block = try ArchiveFile.readFrame(
                    handle, key: key, purpose: "xtp.segment.\(snapshot.id.uuidString).\(i)")
                let log = try JSONDecoder().decode(ArchivedLog.self, from: block)
                guard Set(log.entries.map(\.id)).count == log.entries.count else { throw ArchiveFile.damaged }
                try onRead(log)
            }
        }
        guard try handle.read(upToCount: 1)?.isEmpty != false else { throw ArchiveFile.damaged }
    }
    deinit { try? handle.close() }
}
struct ArchiveTransaction {
    struct ResultInfo {
        var entries: Int
        var files: Int
        var recovery: URL
    }
    let catalog: Catalog
    let journal: Journal
    let archive: ArchiveReader
    let sections: Set<ArchivePart>
    let policy: RestorePolicy
    let baseline: UUID
    /// Caller is the serial archive queue. UI writes are blocked only for the final commit.
    func perform() throws -> ResultInfo {
        let state = try mainSync { () -> (Library, Secrets, [HistoryItem]) in
            guard catalog.canSave, catalog.data.revision == baseline else {
                throw Failure(L("本机数据已变化，请重新预览。", "Local changes detected. Review the archive again."))
            }
            return (catalog.data, catalog.secrets, journal.history)
        }
        let original = state.0
        let prior = state.1
        let history = state.2
        let plan = try RestorePlan.prepare(
            archive.snapshot, parts: sections, policy: policy, current: original, secrets: prior, history: history,
            root: catalog.root)
        let base = journal.root
        let root = catalog.root
        let staging = base.appendingPathComponent(".xtp-restore-" + UUID().uuidString)
        let target = base.appendingPathComponent(
            "Restored-" + Date().stamp("yyyyMMdd-HHmmss") + "-" + String(UUID().uuidString.prefix(6)))
        var logCount = 0
        let existing = journal.queue.sync { journal.index() }
        let known = Set(existing.compactMap { $0.meta.recordingID })
        defer { try? Files.fm.removeItem(at: staging) }
        try archive.readLogs { log in
            guard sections.contains(.logs) else { return }
            if policy != .replace, let id = log.header.recordingID, known.contains(id) { return }
            let id = log.header.recordingID ?? UUID()
            var meta = log.header
            meta.recordingID = id
            meta.mirrorExtension = nil
            let fileName = "Imported-\(logCount)_" + String(id.uuidString.prefix(10)) + ".xtlog"
            var data = try LogCodec.pack(meta, key: prior.logKey)
            for event in log.entries { data += try LogCodec.pack(event, key: prior.logKey) }
            try Files.write(data, to: staging.appendingPathComponent(fileName))
            logCount += 1
        }
        let recovery = root.appendingPathComponent("Recovery").appendingPathComponent(
            "Before-\(Date().stamp("yyyyMMdd-HHmmss"))-\(UUID().uuidString).xtp")
        var rollParts = ArchivePart.portable.union([.credentials, .history])
        let logList = sections.contains(.logs) && policy == .replace ? existing : []
        if !logList.isEmpty { rollParts.insert(.logs) }
        let backup = try Snapshot.capture(
            original, secrets: prior, parts: rollParts, history: history, logCount: logList.count, source: "recovery")
        try ArchiveFile.write(
            backup, logs: logList, logKey: prior.logKey, protection: .device(prior.logKey), url: recovery)
        var made = [URL]()
        do {
            for (url, data) in plan.keyWrites {
                try Files.write(data, to: url)
                made.append(url)
            }
            if logCount > 0 {
                try Files.fm.moveItem(at: staging, to: target)
                made.append(target)
            }
            try mainSync {
                guard catalog.canSave, catalog.data.revision == baseline, journal.history.map(\.id) == history.map(\.id)
                else {
                    throw Failure(L("恢复期间数据发生变化，未应用修改。", "Local data changed during restore. Nothing was applied."))
                }
                if sections.contains(.history) {
                    try journal.replaceHistory(plan.history)
                }
                do {
                    try catalog.save(library: plan.library, values: plan.secrets)
                } catch {
                    if sections.contains(.history) { try journal.replaceHistory(history) }
                    throw error
                }
            }
        } catch {
            for url in made { try? Files.fm.removeItem(at: url) }
            throw error
        }
        if !logList.isEmpty {
            do { try journal.queue.sync { try journal.cleanup(logList) } } catch {
                journal.report(error.localizedDescription)
            }
        }
        return ResultInfo(entries: plan.library.hosts.count, files: logCount, recovery: recovery)
    }
}
