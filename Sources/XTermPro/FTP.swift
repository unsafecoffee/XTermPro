import Bridge
import Foundation

private final class FTPProgress {
    var control: TransferControl
    var offset: Int64
    var sink: ((Data) throws -> Void)?
    var failure: Error?
    init(_ c: TransferControl, _ start: Int64) {
        control = c
        offset = start
    }
}
final class FTP: RemoteFS {
    let host: Host
    private let password: String
    private let caFile: String
    init(host: Host, password: String, testTrust: URL? = nil) throws {
        #if DEBUG
            caFile = testTrust?.path ?? ""
        #else
            caFile = ""
        #endif
        try host.validate()
        guard !host.transport.usesSSH, host.login.user.isLine, password.isLine else {
            throw Failure(L("请检查 FTP 配置", "Check FTP settings"))
        }
        self.host = host
        self.password = password
    }
    private func request(
        _ path: String, _ method: String = "", commands: [String] = [], file: String = "", offset: Int64 = 0,
        control: TransferControl? = nil, until end: Int64 = 0, sink: ((Data) throws -> Void)? = nil
    ) throws -> String {
        guard path.isLine, commands.allSatisfy(\.isLine), path.first == "/", !path.split(separator: "/").contains("..")
        else { throw Failure(L("无效 FTP 路径", "Invalid FTP path")) }
        let tls = host.transport == .ftps
        let implicit =
            tls && (host.options.enabled("ftpsImplicit") || (host.port == "990" && host.options["ftpsImplicit"] != "0"))
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~/"))
        guard let escaped = path.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw Failure(L("目录编码错误", "Cannot encode folder name"))
        }
        let url =
            (implicit ? "ftps://" : "ftp://") + host.literal + ":" + (host.port.nilIfEmpty ?? (implicit ? "990" : "21"))
            + "/" + escaped
        var result = XTPFTPResult()
        defer { free(result.result) }
        let tracker = FTPProgress(control ?? TransferControl(), offset)
        tracker.control.reset(offset)
        tracker.sink = sink
        let send: XTPChunk = { ptr, bytes, count in
            guard let ptr, let bytes else { return 1 }
            let context = Unmanaged<FTPProgress>.fromOpaque(ptr).takeUnretainedValue()
            do {
                try context.control.wait()
                try context.sink?(Data(bytes: bytes, count: count))
                return 0
            } catch {
                context.failure = error
                return 1
            }
        }
        let rc = withExtendedLifetime(tracker) {
            xt_ftp(
                url, host.login.user.nilIfEmpty ?? "anonymous", password, tls ? 1 : 0, implicit ? 1 : 0, caFile, method,
                file, offset, commands.joined(separator: "\n"),
                Unmanaged.passUnretained(tracker).toOpaque(),
                { ptr, down, up -> Int32 in
                    guard let ptr else { return 1 }
                    let context = Unmanaged<FTPProgress>.fromOpaque(ptr).takeUnretainedValue()
                    do {
                        try context.control.report(context.offset + max(down, up))
                        return 0
                    } catch { return 1 }
                }, sink == nil ? nil : send, end, &result)
        }
        if control?.cancelled == true { throw CancellationError() }
        if let e = tracker.failure { throw e }
        if rc != 0 {
            throw Failure("\(host.transport.rawValue) \(result.code) · " + String(cString: xt_reason(&result)))
        }
        guard let p = result.result else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: p, count: result.size), as: UTF8.self)
    }
    func read(
        _ remote: String, from offset: Int64, until end: Int64, control: TransferControl,
        sink: @escaping (Data) throws -> Void
    ) throws {
        guard offset >= 0, end >= offset else { throw Failure("Invalid range") }
        if offset == end { return }
        _ = try request(remote, offset: offset, control: control, until: end, sink: sink)
    }
    func home() throws -> String { "/" }
    func close() {}
    func list(_ path: String) throws -> [FileEntry] { try listing(path) }
    func filterList(_ path: String, control: TransferControl) throws -> [FileEntry] {
        // MLSD can report symlinks as their target. Cross-check human-readable
        // entries only when the user explicitly requests a recursive scan.
        let entries = try listing(path, control: control)
        let plain = try listing(path, control: control, plain: true)
        let links = Set(plain.lazy.filter { $0.kind == .link }.map(\.path))
        return entries.filter { !links.contains($0.path) }
    }
    private func listing(_ path: String, control: TransferControl? = nil, plain: Bool = false) throws -> [FileEntry] {
        let target = path.hasSuffix("/") ? path : path + "/"
        var list = [FileEntry]()
        do {
            if plain { throw Failure("LIST") }
            let text = try request(target, "MLSD", control: control)
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = "yyyyMMddHHmmss"
            for row in text.split(whereSeparator: \.isNewline) {
                if control?.cancelled == true { throw CancellationError() }
                let pair = row.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { continue }
                let name = String(pair[1])
                guard FileEntry.legalLeaf(name) else { continue }
                var fields = [String: String]()
                for kv in pair[0].split(separator: ";") {
                    let data = kv.split(separator: "=", maxSplits: 1)
                    if data.count == 2 { fields[data[0].lowercased()] = String(data[1]) }
                }
                let type = fields["type"]?.lowercased()
                guard type == "dir" || type == "file" || type?.contains("slink") == true else { continue }
                let date = fields["modify"].flatMap { df.date(from: String($0.prefix(14))) }
                list.append(
                    FileEntry(
                        path: path.remoteAppending(name),
                        kind: type == "dir" ? .directory : type == "file" ? .file : .link,
                        size: Int64(fields["size"] ?? "") ?? 0, date: date,
                        mode: UInt32(fields["unix.mode"] ?? "", radix: 8), owner: fields["unix.uid"],
                        group: fields["unix.gid"]))
            }
            if list.isEmpty && !text.clean.isEmpty { throw Failure("LIST") }
        } catch {
            try control?.wait()
            let text = try request(target, "LIST", control: control)
            for row in text.split(whereSeparator: \.isNewline) {
                if control?.cancelled == true { throw CancellationError() }
                let p = row.split(maxSplits: 8, whereSeparator: \.isWhitespace).map(String.init)
                guard p.count == 9, let first = p[0].first, "d-l".contains(first) else { continue }
                let name = first == "l" ? p[8].components(separatedBy: " -> ")[0] : p[8]
                guard FileEntry.legalLeaf(name) else { continue }
                let kind: EntryKind = first == "d" ? .directory : (first == "l" ? .link : .file)
                list.append(
                    FileEntry(
                        path: path.remoteAppending(name), kind: kind, size: Int64(p[4]) ?? 0, owner: p[2], group: p[3]))
            }
            if list.isEmpty && !text.clean.isEmpty && text.clean != "total 0" {
                throw Failure(L("无法解读远端目录列表", "Unsupported FTP listing format"))
            }
        }
        return control == nil ? FileEntry.sorted(list) : list
    }
    func stat(_ path: String) throws -> FileEntry? {
        if path == "/" { return FileEntry(path: "/", kind: .directory, size: 0) }
        return try list(path.remoteParent).first { $0.path == path }
    }
    private func perform(_ commands: [String]) throws { _ = try request("/", commands: commands) }
    func mkdir(_ path: String) throws { try perform(["MKD " + path]) }
    func remove(_ item: FileEntry) throws {
        guard item.path != "/" else { throw Failure("Invalid path") }
        try perform([(item.directory ? "RMD " : "DELE ") + item.path])
    }
    func rename(_ path: String, to: String, replace: Bool) throws {
        if !replace, try stat(to) != nil { throw Failure(L("远端已存在同名文件", "File already exists")) }
        try perform(["RNFR " + path, "RNTO " + to])
    }
    func permissions(_ path: String, mode: UInt32?, uid: UInt32?, gid: UInt32?) throws {
        guard let mode, uid == nil, gid == nil else {
            throw Failure(L("FTP 仅支持尝试修改权限", "Only chmod is supported for FTP"))
        }
        try perform(["SITE CHMOD " + String(mode & 0o7777, radix: 8) + " " + path])
    }
    func send(_ local: URL, to remote: String, offset: Int64, control: TransferControl) throws {
        _ = try request(remote, "STOR", file: local.path, offset: offset, control: control)
    }
    func receive(_ remote: String, to local: URL, size: Int64, offset: Int64, control: TransferControl) throws {
        _ = try request(remote, "RETR", file: local.path, offset: offset, control: control)
    }
}
