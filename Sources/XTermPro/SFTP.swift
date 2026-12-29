import Darwin
import Foundation

struct SFTPError: LocalizedError {
    let code: UInt32
    let text: String
    var errorDescription: String? { "SFTP \(code) · \(text)" }
    static let invalid = SFTPError(code: 5, text: "Invalid SFTP packet")
    static let closed = SFTPError(code: 7, text: "Channel closed")
}
private struct Packet {
    var d = Data()
    var at = 0
    mutating func u8(_ v: UInt8) { d.append(v) }
    mutating func u32(_ v: UInt32) {
        var n = v.bigEndian
        withUnsafeBytes(of: &n) { d.append(contentsOf: $0) }
    }
    mutating func u64(_ v: UInt64) {
        var n = v.bigEndian
        withUnsafeBytes(of: &n) { d.append(contentsOf: $0) }
    }
    mutating func raw(_ bytes: Data) {
        u32(UInt32(bytes.count))
        d.append(bytes)
    }
    mutating func string(_ str: String) { raw(str.utf8Data) }
    mutating func bytes(_ count: Int) throws -> Data {
        guard count >= 0, count <= d.count - at else { throw SFTPError.invalid }
        defer { at += count }
        return d.subdata(in: at..<(at + count))
    }
    mutating func byte() throws -> UInt8 {
        guard at < d.count else { throw SFTPError.invalid }
        defer { at += 1 }
        return d[at]
    }
    mutating func int() throws -> UInt32 {
        guard at <= d.count - 4 else { throw SFTPError.invalid }
        defer { at += 4 }
        return d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self).bigEndian }
    }
    mutating func long() throws -> UInt64 {
        let hi = try int()
        let lo = try int()
        return UInt64(hi) << 32 | UInt64(lo)
    }
    mutating func blob() throws -> Data {
        let n = try int()
        return try bytes(Int(n))
    }
    mutating func str() throws -> String {
        guard let v = String(data: try blob(), encoding: .utf8) else {
            throw Failure(L("服务器返回的文件名不是 UTF-8 编码", "The server returned a non-UTF-8 filename"))
        }
        return v
    }
    mutating func attrs(_ path: String) throws -> FileEntry {
        let flags = try int()
        let size = flags & 1 != 0 ? try long() : 0
        var uid: String?
        var gid: String?
        var mode: UInt32?
        var date: Date?
        if flags & 2 != 0 {
            uid = String(try int())
            gid = String(try int())
        }
        if flags & 4 != 0 { mode = try int() }
        if flags & 8 != 0 {
            _ = try int()
            date = Date(timeIntervalSince1970: TimeInterval(try int()))
        }
        if flags & 0x8000_0000 != 0 {
            let count = try int()
            guard count <= 1024 else { throw SFTPError.invalid }
            for _ in 0..<count {
                _ = try blob()
                _ = try blob()
            }
        }
        let kind: EntryKind
        switch (mode ?? 0) & 0o170000 {
        case 0o040000: kind = .directory
        case 0o120000: kind = .link
        case 0o100000, 0: kind = .file
        default: kind = .other
        }
        return FileEntry(
            path: path, kind: kind, size: Int64(clamping: size), date: date, mode: mode, owner: uid, group: gid)
    }
}

/// SFTP v3 over a multiplexed OpenSSH subsystem. Instances belong to a single worker.
/// Paths are length-prefixed fields and are never parsed by a command shell.
final class SFTP: RemoteFS {
    private let proc: Process
    private let input = Pipe()
    private let output = Pipe()
    private let err = Pipe()
    private let errors: PipeTail
    private var sequence: UInt32 = 0
    private var extensions = Set<String>()
    private var closed = false
    private weak var transfer: TransferControl?
    private var pending = [UInt32: (UInt8, Packet)]()
    private let maxPending = 12
    private let chunk = 32 * 1024
    private var reader: FileHandle { output.fileHandleForReading }
    private var writer: FileHandle { input.fileHandleForWriting }
    init(_ master: SSHMaster) throws {
        guard master.connected else { throw SFTPError.closed }
        proc = Child.make(Child.ssh, master.channel(["-s"], command: "sftp"))
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = err
        errors = try PipeTail(err.fileHandleForReading, limit: 4096)
        try proc.run()
        do {
            let fd = writer.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw SFTPError.closed }
            var p = Packet()
            p.u8(1)
            p.u32(3)
            try sendPacket(p)
            var info = try frame()
            guard try info.byte() == 2, try info.int() == 3 else { throw SFTPError.invalid }
            while info.at < info.d.count {
                extensions.insert(try info.str())
                _ = try info.blob()
            }
        } catch {
            close()
            if let reason = errors.text.clean.nilIfEmpty { throw Failure(reason) }
            throw error
        }
    }
    func close() {
        guard !closed else { return }
        closed = true
        try? writer.close()
        try? reader.close()
        Child.stop(proc)
    }
    deinit { close() }
    /// Keep cancellation responsive even when SSH stops draining its input.
    /// Timeouts apply to stalled I/O, not to a user-requested pause.
    private func waitForIO(_ fd: Int32, _ event: Int32) throws {
        let deadline = DispatchTime.now() + 30
        var watch = pollfd(fd: fd, events: Int16(event), revents: 0)
        while !closed {
            if transfer?.cancelled == true { throw CancellationError() }
            if DispatchTime.now() >= deadline { throw Failure(L("SFTP 响应超时", "SFTP response timeout")) }
            let rc = Darwin.poll(&watch, 1, 200)
            if rc == 0 || (rc < 0 && errno == EINTR) { continue }
            guard rc > 0, watch.revents & Int16(event) != 0 else { throw SFTPError.closed }
            return
        }
        throw SFTPError.closed
    }
    private func readN(_ count: Int) throws -> Data {
        guard !closed else { throw SFTPError.closed }
        var data = Data()
        while data.count < count {
            try waitForIO(reader.fileDescriptor, POLLIN)
            let part = try reader.readTransferChunk(upToCount: min(65536, count - data.count)) ?? Data()
            guard !part.isEmpty else { throw SFTPError.closed }
            data.append(part)
        }
        return data
    }
    private func frame() throws -> Packet {
        var header = Packet(d: try readN(4))
        let count = try header.int()
        guard count > 0, count <= 4 * 1024 * 1024 else { throw SFTPError.invalid }
        return Packet(d: try readN(Int(count)))
    }
    private func sendPacket(_ p: Packet) throws {
        var frame = Packet()
        frame.raw(p.d)
        let fd = writer.fileDescriptor
        try frame.d.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                if transfer?.cancelled == true { throw CancellationError() }
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: written), bytes.count - written)
                if n < 0 && errno == EINTR { continue }
                if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    try waitForIO(fd, POLLOUT)
                    continue
                }
                guard n > 0 else { throw SFTPError.closed }
                written += n
            }
        }
    }
    private func issue(_ kind: UInt8, _ build: (inout Packet) -> Void) throws -> UInt32 {
        guard !closed else { throw SFTPError.closed }
        sequence &+= 1
        var p = Packet()
        p.u8(kind)
        p.u32(sequence)
        build(&p)
        try sendPacket(p)
        return sequence
    }
    private func response(_ id: UInt32, _ expected: UInt8) throws -> Packet {
        while pending[id] == nil {
            var p = try frame()
            let kind = try p.byte()
            let rid = try p.int()
            guard pending.count < maxPending + 2, rid <= sequence, pending[rid] == nil else { throw SFTPError.invalid }
            pending[rid] = (kind, p)
        }
        guard let (kind, packet) = pending.removeValue(forKey: id) else { throw SFTPError.invalid }
        var p = packet
        if kind == 101 {
            let code = try p.int()
            if code != 0 { throw SFTPError(code: code, text: (try? p.str()) ?? "SFTP error") }
        }
        guard kind == expected else { throw SFTPError.invalid }
        return p
    }
    @discardableResult private func request(_ kind: UInt8, _ expected: UInt8 = 101, _ build: (inout Packet) -> Void)
        throws -> Packet
    {
        try response(issue(kind, build), expected)
    }
    private func release(_ handle: Data) { _ = try? request(4) { $0.raw(handle) } }
    func home() throws -> String {
        var packet = try request(16, 104) { $0.string(".") }
        guard try packet.int() > 0 else { throw SFTPError.invalid }
        return try packet.str()
    }
    func stat(_ path: String) throws -> FileEntry? {
        do {
            var p = try request(7, 105) { $0.string(path) }
            return try p.attrs(path)
        } catch let e as SFTPError where e.code == 2 { return nil }
    }
    func list(_ path: String) throws -> [FileEntry] { try listing(path, scanning: false) }
    private func listing(_ path: String, scanning: Bool) throws -> [FileEntry] {
        var p = try request(11, 102) { $0.string(path) }
        let h = try p.blob()
        defer { release(h) }
        var files = [FileEntry]()
        while true {
            do {
                var out = try request(12, 104) { $0.raw(h) }
                let n = try out.int()
                guard n > 0, n <= 100000, files.count < 500000 else { throw SFTPError.invalid }
                for _ in 0..<n {
                    let name = try out.str()
                    _ = try out.blob()
                    let entry = try out.attrs(path.remoteAppending(name))
                    if FileEntry.legalLeaf(name) { files.append(entry) }
                    // One extra item lets the scanner report truncation. The
                    // rest of this packet is already buffered, so CLOSE is safe.
                    if scanning && files.count > FileScanner.maxEntries { return files }
                }
            } catch let e as SFTPError where e.code == 1 { break }
        }
        return scanning ? files : FileEntry.sorted(files)
    }
    func mkdir(_ path: String) throws {
        try request(14) {
            $0.string(path)
            $0.u32(0)
        }
    }
    func remove(_ entry: FileEntry) throws {
        guard entry.path != "/", FileEntry.legalLeaf(entry.name) else { throw SFTPError.invalid }
        try request(entry.directory ? 15 : 13) { $0.string(entry.path) }
    }
    func rename(_ path: String, to: String, replace: Bool = false) throws {
        if replace && extensions.contains("posix-rename@openssh.com") {
            try request(200) {
                $0.string("posix-rename@openssh.com")
                $0.string(path)
                $0.string(to)
            }
        } else if replace, let old = try stat(to) {
            guard old.kind == .file else { throw Failure(L("不能覆盖目录或链接", "Cannot replace a folder or symlink")) }
            let tmp = to.remoteParent.remoteAppending(".xtp-previous-" + UUID().uuidString)
            try rename(to, to: tmp)
            do { try rename(path, to: to) } catch {
                try? rename(tmp, to: to)
                throw error
            }
            try remove(FileEntry(path: tmp, kind: .file, size: old.size))
        } else {
            try request(18) {
                $0.string(path)
                $0.string(to)
            }
        }
    }
    func permissions(_ path: String, mode: UInt32?, uid: UInt32?, gid: UInt32?) throws {
        let changeOwner = uid != nil && gid != nil
        try request(9) { p in
            p.string(path)
            p.u32((mode != nil ? 4 : 0) | (changeOwner ? 2 : 0))
            if let uid, let gid {
                p.u32(uid)
                p.u32(gid)
            }
            if let mode { p.u32(mode & 0o7777) }
        }
    }
    func send(_ local: URL, to remote: String, offset: Int64, control: TransferControl) throws {
        transfer = control
        defer { transfer = nil }
        let file = try TransferFile.source(local)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        guard offset >= 0, UInt64(offset) <= length else { throw SFTPError.invalid }
        try file.seek(toOffset: UInt64(offset))
        var packet = try request(3, 102) {
            $0.string(remote)
            $0.u32(offset > 0 ? 2 : 2 | 8 | 32)
            $0.u32(4)
            $0.u32(0o600)
        }
        let h = try packet.blob()
        var position = offset
        var queue = [(UInt32, Int64)]()
        do {
            var eof = false
            control.reset(offset)
            while !eof || !queue.isEmpty {
                try control.wait()
                while queue.count < maxPending && !eof {
                    guard let bytes = try file.readTransferChunk(upToCount: chunk), !bytes.isEmpty else {
                        eof = true
                        break
                    }
                    let id = try issue(6) {
                        $0.raw(h)
                        $0.u64(UInt64(position))
                        $0.raw(bytes)
                    }
                    position += Int64(bytes.count)
                    queue.append((id, position))
                }
                if !queue.isEmpty {
                    let (id, pos) = queue.removeFirst()
                    _ = try response(id, 101)
                    try control.report(pos)
                }
            }
            try request(4) { $0.raw(h) }
            guard position == length else { throw Failure(L("传输时文件发生了变化", "File changed during transfer")) }
            try control.report(position, force: true)
        } catch {
            close()
            throw error
        }
    }
    func receive(_ remote: String, to local: URL, size: Int64, offset: Int64, control: TransferControl) throws {
        let file = try TransferFile.destination(local, offset: offset)
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(offset))
        try read(remote, from: offset, until: size, control: control) { try file.write(contentsOf: $0) }
        try file.synchronize()
    }
    func filterList(_ path: String, control: TransferControl) throws -> [FileEntry] {
        transfer = control
        defer { transfer = nil }
        return try listing(path, scanning: true)
    }
    func read(
        _ remote: String, from offset: Int64, until size: Int64, control: TransferControl,
        sink: @escaping (Data) throws -> Void
    ) throws {
        try readRange(remote, from: offset, until: size, control: control, ordered: nil, planned: { _, _ in }, sink: sink)
    }

    /// Open once for both ends and pipeline the two small reads. FSTAT
    /// resolves the size on the open handle after the directory scan.
    func sample(_ entry: inout FileEntry, control: TransferControl) throws -> (Data, Data) {
        transfer = control
        defer { transfer = nil }
        var packet = try request(3, 102) {
            $0.string(entry.path)
            $0.u32(1)
            $0.u32(0)
        }
        let handle = try packet.blob()
        defer { release(handle) }
        var attributes = try request(8, 105) { $0.raw(handle) }
        let info = try attributes.attrs(entry.path)
        guard info.kind == .file, info.size > 0 else { throw SFTPError.invalid }
        entry.size = info.size
        entry.date = info.date ?? entry.date
        let count = FileScanner.sampleSize
        if info.size <= Int64(2 * count) {
            return (try block(handle, at: 0, count: Int(info.size), control: control), Data())
        }
        let tailStart = info.size - Int64(count)
        let first = try queueRead(handle, at: 0, count: count)
        let last = try queueRead(handle, at: tailStart, count: count)
        let head = try block(handle, at: 0, count: count, control: control, initial: first)
        let tail = try block(handle, at: tailStart, count: count, control: control, initial: last)
        return (head, tail)
    }

    private func queueRead(_ handle: Data, at offset: Int64, count: Int) throws -> UInt32 {
        try issue(5) {
            $0.raw(handle)
            $0.u64(UInt64(offset))
            $0.u32(UInt32(count))
        }
    }

    private func block(
        _ handle: Data, at offset: Int64, count: Int, control: TransferControl, initial: UInt32? = nil
    ) throws -> Data {
        var data = Data()
        var pendingID = initial
        while data.count < count {
            try control.wait()
            let id = try pendingID ?? queueRead(handle, at: offset + Int64(data.count), count: count - data.count)
            pendingID = nil
            var reply = try response(id, 103)
            let bytes = try reply.blob()
            guard !bytes.isEmpty, bytes.count <= count - data.count else { throw SFTPError.invalid }
            data.append(bytes)
        }
        return data
    }

    /// The same handle is used for probing and streaming, even if the name
    /// starts referring to a new file while the log is being rotated.
    func readRange(
        _ remote: String, from origin: Int64, until limit: Int64, control: TransferControl,
        ordered: FileStampReader?, planned: (Int64, Int64) throws -> Void, sink: @escaping (Data) throws -> Void
    ) throws {
        var offset = origin, size = limit
        guard offset >= 0, size >= offset else { throw SFTPError.invalid }
        transfer = control
        defer { transfer = nil }
        var packet = try request(3, 102) {
            $0.string(remote)
            $0.u32(1)
            $0.u32(0)
        }
        let h = try packet.blob()
        control.reset(origin)
        var overhead: Int64 = 0
        if let ordered, origin == 0, limit >= FileStampReader.orderedLogMin {
            do {
                let choice = try ordered.orderedRange(size: limit) { at, count in
                    let data = try self.block(h, at: at, count: count, control: control)
                    overhead += Int64(data.count)
                    try control.report(overhead)
                    return data
                }
                offset = choice.range.lowerBound
                size = choice.range.upperBound
                try planned(size - offset, choice.probed)
            } catch {
                release(h)
                throw error
            }
        }
        var next = offset
        var position = offset
        var queue = [(UInt32, Int)]()
        var sinkError: Error?
        do {
            while position < size {
                try control.wait()
                while next < size && queue.count < maxPending {
                    let count = min(chunk, Int(size - next))
                    let id = try queueRead(h, at: next, count: count)
                    next += Int64(count)
                    queue.append((id, count))
                }
                guard !queue.isEmpty else { throw SFTPError.invalid }
                let (id, n) = queue.removeFirst()
                var reply = try response(id, 103)
                let part = try reply.blob()
                guard !part.isEmpty, part.count <= n else { throw SFTPError.invalid }
                do { try sink(part) } catch {
                    // A text extractor may reject a binary input. Only drain
                    // already-issued requests and release this handle so the
                    // following file can keep using the same SFTP channel.
                    try control.wait()
                    for (pendingID, _) in queue { _ = try response(pendingID, 103) }
                    sinkError = error
                    break
                }
                position += Int64(part.count)
                if part.count < n {
                    let left = n - part.count
                    let extra = try issue(5) {
                        $0.raw(h)
                        $0.u64(UInt64(position))
                        $0.u32(UInt32(left))
                    }
                    queue.insert((extra, left), at: 0)
                }
                try control.report(position - offset + origin + overhead)
            }
            try request(4) { $0.raw(h) }
            try control.report(position - offset + origin + overhead, force: true)
        } catch {
            close()
            throw error
        }
        if let sinkError { throw sinkError }
    }
}
