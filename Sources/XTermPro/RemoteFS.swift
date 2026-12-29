import CryptoKit
import Darwin
import Foundation

enum EntryKind: String, Codable { case file, directory, link, other }
struct FileEntry: Identifiable, Codable, Hashable {
    let path: String
    var name: String { path.leaf }
    var id: String { path }
    var kind: EntryKind
    var size: Int64
    var date: Date?
    var mode: UInt32?
    var owner: String?
    var group: String?
    var directory: Bool { kind == .directory }
    var icon: String {
        if directory { return "folder.fill" }
        if kind == .link { return "link" }
        switch (name as NSString).pathExtension.lowercased() {
        case "zip", "gz", "tar", "xz", "bz2": return "archivebox.fill"
        case "png", "jpg", "jpeg", "gif", "svg": return "photo"
        case "sh", "py", "swift", "js", "conf", "json", "yaml", "yml": return "doc.text"
        default: return "doc"
        }
    }
    var perm: String { mode.map { String($0 & 0o7777, radix: 8) } ?? "—" }
    var sizeLabel: String { directory ? "—" : bytes(size) }
    var hidden: Bool { name.hasPrefix(".") }
    static func local(_ url: URL) throws -> FileEntry {
        let attr = try Files.fm.attributesOfItem(atPath: url.path)
        let type = attr[.type] as? FileAttributeType
        let k: EntryKind =
            type == .typeDirectory
            ? .directory : type == .typeSymbolicLink ? .link : type == .typeRegular ? .file : .other
        return FileEntry(
            path: url.path, kind: k, size: (attr[.size] as? NSNumber)?.int64Value ?? 0,
            date: attr[.modificationDate] as? Date, mode: (attr[.posixPermissions] as? NSNumber)?.uint32Value,
            owner: attr[.ownerAccountName] as? String, group: attr[.groupOwnerAccountName] as? String)
    }
    static func legalLeaf(_ leaf: String) -> Bool {
        !leaf.isEmpty && leaf != "." && leaf != ".." && leaf.isLine && !leaf.contains("/") && !leaf.contains("\\")
            && leaf.utf8.count <= 255
    }
    static func sorted(_ list: [Self]) -> [Self] {
        list.sorted {
            $0.directory != $1.directory ? $0.directory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
protocol RemoteFS: AnyObject {
    func home() throws -> String
    func list(_ path: String) throws -> [FileEntry]
    func stat(_ path: String) throws -> FileEntry?
    func mkdir(_ path: String) throws
    func remove(_ item: FileEntry) throws
    func rename(_ path: String, to: String, replace: Bool) throws
    func permissions(_ path: String, mode: UInt32?, uid: UInt32?, gid: UInt32?) throws
    func send(_ local: URL, to remote: String, offset: Int64, control: TransferControl) throws
    func receive(_ remote: String, to local: URL, size: Int64, offset: Int64, control: TransferControl) throws
    func read(
        _ remote: String, from offset: Int64, until end: Int64, control: TransferControl,
        sink: @escaping (Data) throws -> Void) throws
    func filterList(_ path: String, control: TransferControl) throws -> [FileEntry]
    func close()
}
extension RemoteFS {
    func filterList(_ path: String, control: TransferControl) throws -> [FileEntry] {
        try control.wait()
        return try list(path)
    }
    func read(
        _ remote: String, from offset: Int64, until end: Int64, control: TransferControl,
        sink: @escaping (Data) throws -> Void
    ) throws {
        throw Failure(L("当前协议无法读取文件片段", "Range reads are unavailable"))
    }
    func walk(_ top: FileEntry, recursive: Bool = true, limit: Int = 20000, cancel: () -> Bool = { false }) throws
        -> [FileEntry]
    {
        var output = [FileEntry]()
        var queue = [top]
        while let item = queue.popLast() {
            if cancel() { throw CancellationError() }
            guard output.count < limit else {
                throw Failure(L("条目过多，请选择更小的目录", "Too many entries, choose a smaller folder"))
            }
            output.append(item)
            if item.directory && recursive {
                for file in try list(item.path) where FileEntry.legalLeaf(file.name) { queue.append(file) }
            }
        }
        return output
    }
    func mkdirs(_ path: String) throws {
        guard path.first == "/", !path.split(separator: "/").contains("..") else {
            throw Failure(L("请输入绝对路径", "Use an absolute path"))
        }
        var p = "/"
        for token in path.split(separator: "/") {
            guard FileEntry.legalLeaf(String(token)) else { throw Failure(L("路径无效", "Invalid path")) }
            p = p.remoteAppending(String(token))
            if let ex = try stat(p) {
                guard ex.directory else { throw Failure(L("路径不是目录", "Expected a directory") + " · " + p) }
            } else {
                do { try mkdir(p) } catch { if (try? stat(p))?.directory != true { throw error } }
            }
        }
    }
}
struct RemoteSite {
    let host: Host
    let ssh: SSHMaster?
    var ftpPassword: String? = nil
    func open() throws -> RemoteFS {
        if let ssh { return try SFTP(ssh) }
        guard !host.transport.usesSSH, let pass = ftpPassword else {
            throw Failure(L("文件连接已结束", "File connection closed"))
        }
        return try FTP(host: host, password: pass)
    }
}
final class TransferControl {
    let speed: Int64
    let state = Guarded((cancelled: false, paused: false))
    var cancelled: Bool { state.with { $0.cancelled } }
    var paused: Bool { state.with { $0.paused } }
    var update: ((Int64, Double) -> Void)?
    var progressBase: Int64 = 0
    private var start = ProcessInfo.processInfo.systemUptime
    private var last: Double = 0
    private var origin: Int64 = 0
    private var prior: Int64 = 0
    private var lastDate: Double = 0
    private(set) var latestSpeed = 0.0
    init(kilobytes: Int = 0) { speed = Int64(kilobytes.clamped(0...1_000_000)) * 1024 }
    func cancel() {
        state.with {
            $0.cancelled = true
            $0.paused = false
        }
    }
    func pause(_ on: Bool) { state.with { $0.paused = on } }
    func reset(_ offset: Int64 = 0) {
        start = ProcessInfo.processInfo.systemUptime
        origin = offset
        prior = offset
        last = 0
        lastDate = start
        latestSpeed = 0
    }
    func wait() throws {
        let before = ProcessInfo.processInfo.systemUptime
        while paused && !cancelled { usleep(60_000) }
        if cancelled { throw CancellationError() }
        let delta = ProcessInfo.processInfo.systemUptime - before
        if delta > 0.05 {
            start += delta
            lastDate += delta
        }
    }
    func report(_ value: Int64, force: Bool = false) throws {
        try wait()
        if speed > 0 {
            while start + Double(value - origin) / Double(speed) > ProcessInfo.processInfo.systemUptime + 0.005 {
                usleep(10_000)
                try wait()
            }
        }
        let t = ProcessInfo.processInfo.systemUptime
        if t - lastDate > 0.24 {
            latestSpeed = Double(value - prior) / (t - lastDate)
            prior = value
            lastDate = t
        }
        if force || t - last > 0.12 {
            last = t
            update?(progressBase + value, latestSpeed)
        }
    }
}
extension FileHandle {
    /// A transfer can run as one long operation. Drain Foundation's temporary
    /// read buffers per chunk while the returned Data lives as long as needed.
    func readTransferChunk(upToCount count: Int) throws -> Data? {
        try autoreleasepool { try read(upToCount: count) }
    }
}

func hashFile(_ url: URL, control: TransferControl? = nil) throws -> String {
    let handle = try TransferFile.source(url)
    defer { try? handle.close() }
    var hash = SHA256()
    while let data = try handle.readTransferChunk(upToCount: 512 * 1024), !data.isEmpty {
        try control?.wait()
        hash.update(data: data)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

/// Validate the opened descriptor, so a replaced path cannot redirect a
/// resumed write to another file. Never reopen the path after the checks.
enum TransferFile {
    static func source(_ url: URL) throws -> FileHandle {
        try openRegular(url, flags: O_RDONLY, resume: nil)
    }

    static func destination(_ url: URL, offset: Int64) throws -> FileHandle {
        guard offset >= 0 else { throw POSIXError(.EINVAL) }
        let flags = O_WRONLY | (offset == 0 ? O_CREAT | O_EXCL : 0)
        return try openRegular(url, flags: flags, resume: offset)
    }

    private static func openRegular(_ url: URL, flags: Int32, resume: Int64?) throws -> FileHandle {
        guard url.isFileURL else { throw POSIXError(.EINVAL) }
        let fd = Darwin.open(url.path, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var attrs = stat()
        guard fstat(fd, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFREG,
            resume == nil || (attrs.st_nlink == 1 && attrs.st_size == resume && attrs.st_uid == geteuid())
        else {
            Darwin.close(fd)
            throw Failure(L("文件或续传位置已变化，请重新选择文件", "File or resume position changed. Select the file again."))
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
