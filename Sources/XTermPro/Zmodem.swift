import Darwin
import Foundation

// ZMODEM runs on a separate SSH exec channel with no PTY. Neither the terminal
// decoder nor a command recorder sees any part of a binary transfer.
enum ZFrame: UInt8 {
    case request = 0
    case ready, settings, ack, file, skip, nak, abort, finish, position, data, eof, fileError, crc, challenge, complete,
        cancel, free, command, diagnostic
}

struct ZHeader {
    let type: ZFrame
    let offset: UInt32
    let wide: Bool
}

enum ZFormat {
    static let pad: UInt8 = 0x2a, dle: UInt8 = 0x18
    static let end: UInt8 = 0x68, more: UInt8 = 0x69, query: UInt8 = 0x6a, wait: UInt8 = 0x6b
    static let hex = [UInt8]("0123456789abcdef".utf8)
    private static let table16: [UInt16] = (0...255).map { i in
        var n = UInt16(i) << 8
        for _ in 0..<8 { n = n & 0x8000 == 0 ? n << 1 : (n << 1) ^ 0x1021 }
        return n
    }
    private static let table32: [UInt32] = (0...255).map { i in
        var n = UInt32(i)
        for _ in 0..<8 { n = n & 1 == 0 ? n >> 1 : (n >> 1) ^ 0xedb8_8320 }
        return n
    }
    static func little(_ n: UInt32) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n >> 16),
            UInt8(truncatingIfNeeded: n >> 24),
        ]
    }
    static func checksum(_ bytes: [UInt8], wide: Bool = false) -> [UInt8] {
        if wide {
            var n = UInt32.max
            for b in bytes { n = (n >> 8) ^ table32[Int((n & 255) ^ UInt32(b))] }
            return little(~n)
        }
        var n: UInt16 = 0
        for b in bytes { n = (n << 8) ^ table16[Int((n >> 8) ^ UInt16(b))] }
        return [UInt8(n >> 8), UInt8(truncatingIfNeeded: n)]
    }
    static func escaped(_ data: [UInt8], _ buffer: inout [UInt8]) {
        for byte in data {
            if byte & 0x60 == 0 {
                buffer.append(dle)
                buffer.append(byte ^ 0x40)
            } else {
                buffer.append(byte)
            }
        }
    }
    static func header(_ type: ZFrame, _ value: UInt32 = 0, binary: Bool = false) -> [UInt8] {
        var body = [type.rawValue] + little(value)
        body += checksum(body)
        if binary {
            var bytes: [UInt8] = [pad, dle, 0x41]
            escaped(body, &bytes)
            return bytes
        }
        var bytes: [UInt8] = [pad, pad, dle, 0x42]
        for byte in body { bytes += [hex[Int(byte >> 4)], hex[Int(byte & 15)]] }
        bytes += [13, 10]
        if type != .finish && type != .ack { bytes.append(17) }
        return bytes
    }
    static func packet(_ data: Data, _ end: UInt8) -> [UInt8] {
        var buffer = [UInt8]()
        var body = Array(data)
        buffer.reserveCapacity(data.count + 12)
        escaped(body, &buffer)
        body.append(end)
        buffer.append(dle)
        buffer.append(end)
        escaped(checksum(body), &buffer)
        if end == wait { buffer.append(17) }
        return buffer
    }
    static var invalid: Failure { Failure(L("Zmodem 数据帧无效或传输校验失败", "Invalid Zmodem frame or checksum")) }
    static var size: Failure {
        Failure(L("Zmodem 需要小于 4 GiB 的普通文件", "Zmodem requires regular files smaller than 4 GiB"))
    }
    static var refused: Failure { Failure(L("对方跳过或拒绝了此文件", "The other side skipped or rejected the file")) }
    static var disconnected: Failure {
        Failure(L("Zmodem 连接提前结束，请检查远端是否安装 rz 和 sz", "Zmodem closed early. Check for rz and sz on the host."))
    }
}

/// Blocking I/O belongs on the transfer worker. Timeouts are for inactivity,
/// never total duration. Polling both ends allows a stalled peer to be cancelled.
final class ZLink {
    let input: Int32
    let output: Int32
    let cancelled: () -> Bool
    let limit: Double
    private var buffer = [UInt8](repeating: 0, count: 65536)
    private var used = 0
    private var index = 0
    init(input: Int32, output: Int32, timeout: Double = 30, cancelled: @escaping () -> Bool) {
        self.input = input
        self.output = output
        self.cancelled = cancelled
        limit = timeout
        _ = fcntl(output, F_SETFL, fcntl(output, F_GETFL) | O_NONBLOCK)
    }
    func wait(_ fd: Int32, _ event: Int32) throws {
        let deadline = DispatchTime.now() + limit
        var state = pollfd(fd: fd, events: Int16(event), revents: 0)
        repeat {
            if cancelled() { throw CancellationError() }
            let n = poll(&state, 1, 120)
            if n > 0 {
                guard state.revents & Int16(event) != 0 else { throw ZFormat.disconnected }
                return
            }
            if n < 0 && errno != EINTR { throw ZFormat.disconnected }
        } while DispatchTime.now() < deadline
        throw Failure(L("等待 Zmodem 响应超时", "Zmodem timed out"))
    }
    func write(_ bytes: [UInt8]) throws {
        if cancelled() { throw CancellationError() }
        try bytes.withUnsafeBytes { p in
            guard let start = p.baseAddress else { return }
            var i = 0
            while i < bytes.count {
                let n = Darwin.write(output, start + i, bytes.count - i)
                if n > 0 {
                    i += n
                } else if n < 0 && (errno == EINTR || errno == EAGAIN) {
                    try wait(output, POLLOUT)
                } else {
                    throw ZFormat.disconnected
                }
            }
        }
    }
    func read() throws -> UInt8 {
        if index >= used {
            try wait(input, POLLIN)
            used = buffer.withUnsafeMutableBytes { Darwin.read(input, $0.baseAddress!, $0.count) }
            guard used > 0 else { throw ZFormat.disconnected }
            index = 0
        }
        defer { index += 1 }
        return buffer[index]
    }
    func symbol() throws -> UInt8 {
        for _ in 0..<4096 {
            let b = try read()
            if b & 127 != 17 && b & 127 != 19 { return b }
        }
        throw ZFormat.invalid
    }
    func decoded() throws -> Int {
        let b = try symbol()
        if b != ZFormat.dle { return Int(b) }
        let t = try symbol()
        switch t {
        case 0x68...0x6b: return 256 + Int(t)
        case 0x6c: return 127
        case 0x6d: return 255
        case 0x18: throw CancellationError()
        default:
            guard t & 0x60 == 0x40 else { throw ZFormat.invalid }
            return Int(t ^ 0x40)
        }
    }
    func nibble() throws -> UInt8 {
        let c = try symbol()
        switch c {
        case 48...57: return c - 48
        case 97...102: return c - 87
        case 65...70: return c - 55
        default: throw ZFormat.invalid
        }
    }
    func octet(_ hex: Bool) throws -> UInt8 {
        if hex { return try (nibble() << 4) | nibble() }
        guard let byte = UInt8(exactly: try decoded()) else { throw ZFormat.invalid }
        return byte
    }
    func check(_ body: [UInt8], _ hex: Bool, _ wide: Bool) throws {
        for byte in ZFormat.checksum(body, wide: wide) {
            guard try octet(hex) == byte else { throw ZFormat.invalid }
        }
    }
    func header() throws -> ZHeader {
        var padded = false
        var esc = false
        var cancels = 0
        for _ in 0..<65536 {
            let byte = try symbol()
            if byte == ZFormat.dle {
                cancels += 1
                if cancels >= 5 { throw CancellationError() }
                esc = padded
                continue
            }
            cancels = 0
            if byte == ZFormat.pad {
                padded = true
                esc = false
                continue
            }
            defer {
                padded = false
                esc = false
            }
            guard esc, byte >= 65, byte <= 67 else { continue }
            let hex = byte == 66
            let wide = byte == 67
            let v = try (0..<5).map { _ in try octet(hex) }
            try check(v, hex, wide)
            guard let type = ZFrame(rawValue: v[0]) else { throw ZFormat.invalid }
            let offset = UInt32(v[1]) | (UInt32(v[2]) << 8) | (UInt32(v[3]) << 16) | (UInt32(v[4]) << 24)
            // Only file traffic is legal here. Commands and auxiliary channels
            // never receive an acknowledgement or get evaluated locally.
            switch type {
            case .command, .diagnostic, .abort, .fileError, .cancel: throw ZFormat.refused
            default: return ZHeader(type: type, offset: offset, wide: wide)
            }
        }
        throw ZFormat.invalid
    }
    func packet(wide: Bool) throws -> (Data, UInt8) {
        var bytes = [UInt8]()
        while bytes.count <= 65536 {
            let val = try decoded()
            if val <= 255 {
                bytes.append(UInt8(val))
                continue
            }
            let end = UInt8(val - 256)
            bytes.append(end)
            try check(bytes, false, wide)
            bytes.removeLast()
            return (Data(bytes), end)
        }
        throw ZFormat.invalid
    }
}

/// A ZMODEM file batch is constrained to the files explicitly selected by
/// the user. No names, paths, ownership or Unix modes are trusted from peers.
final class ZBatch {
    let stop = Guarded(false)
    var progress: ((String, Int64, Int64) -> Void)?
    var timeout: Double = 30
    var control: TransferControl?
    private var last = Date.distantPast
    func update(_ name: String, _ pos: Int64, _ size: Int64) throws {
        try control?.report(pos, force: pos == size)
        if pos == size || Date().timeIntervalSince(last) > 0.12 {
            last = Date()
            progress?(name, pos, size)
        }
    }
    func cancel() { stop.with { $0 = true } }
    func run(_ process: Process, send: [URL] = [], receive: URL? = nil, expected: String? = nil) throws -> [String] {
        guard !stop.snapshot else { throw CancellationError() }
        guard (receive == nil) != send.isEmpty else { throw ZFormat.invalid }
        let stdin = Pipe()
        let out = Pipe()
        let err = Pipe()
        process.standardInput = stdin
        process.standardOutput = out
        process.standardError = err
        let done = DispatchSemaphore(value: 0)
        let errors = try PipeTail(err.fileHandleForReading, limit: 4096)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        defer {
            try? stdin.fileHandleForWriting.close()
            if process.isRunning { Child.stop(process) }
        }
        let link = ZLink(
            input: out.fileHandleForReading.fileDescriptor, output: stdin.fileHandleForWriting.fileDescriptor,
            timeout: timeout
        ) { self.stop.snapshot || self.control?.cancelled == true }
        do {
            let names: [String]
            if let receive {
                names = try download(link, folder: receive, expected: expected)
            } else {
                names = try upload(link, files: send)
            }
            try? stdin.fileHandleForWriting.close()
            guard done.wait(timeout: .now() + 4) == .success, process.terminationStatus == 0 else {
                throw ZFormat.disconnected
            }
            return names
        } catch {
            if error is CancellationError || stop.snapshot || control?.cancelled == true { throw CancellationError() }
            try? stdin.fileHandleForWriting.close()
            // A peer may reject a duplicate after the normal FIN/OO exchange.
            // Let that channel deliver its exit status before it is torn down.
            // Killing ssh here can also terminate the next request on the socket.
            if process.isRunning { _ = done.wait(timeout: .now() + 1) }
            let extra = Sanitize.text(errors.text).clean.cut(320)
            if !extra.isEmpty { throw Failure(error.localizedDescription + "\n" + extra) }
            throw error
        }
    }
    private func upload(_ link: ZLink, files: [URL]) throws -> [String] {
        let items = try files.map { try FileEntry.local($0) }
        let names = items.map(\.name)
        guard Set(names).count == items.count else {
            throw Failure(L("一次只能发送一份同名文件", "Send duplicate filenames in separate batches"))
        }
        guard try link.header().type == .ready else { throw ZFormat.invalid }
        for (idx, item) in items.enumerated() {
            guard item.kind == .file, item.size >= 0, item.size <= Int64(UInt32.max), FileEntry.legalLeaf(item.name)
            else { throw ZFormat.size }
            let fd = open(item.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw Failure(String(cString: strerror(errno))) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size == item.size else {
                throw ZFormat.size
            }
            let stamp = String(Int(item.date?.timeIntervalSince1970 ?? 0), radix: 8)
            let meta = item.name + "\0\(item.size) \(stamp) 100600 0 \(items.count-idx) \(item.size)\0"
            try link.write(
                ZFormat.header(.file, 0x0100_0000, binary: true) + ZFormat.packet(meta.utf8Data, ZFormat.wait))
            var reply = try link.header()
            if reply.type == .skip {
                // Terminate the transaction cleanly so that a receiver
                // doesn't keep trying to write after the exec channel closes.
                try finishSending(link)
                throw ZFormat.refused
            }
            guard reply.type == .position, reply.offset == 0 else { throw ZFormat.refused }
            var count: Int64 = 0
            var retries = 0
            repeat {
                try link.write(ZFormat.header(.data, UInt32(count), binary: true))
                repeat {
                    let want = min(1024, Int(item.size - count))
                    let data = want == 0 ? Data() : try file.readTransferChunk(upToCount: want) ?? Data()
                    guard data.count == want else { throw ZFormat.size }
                    count += Int64(data.count)
                    try link.write(ZFormat.packet(data, count == item.size ? ZFormat.end : ZFormat.more))
                    try update(item.name, count, item.size)
                } while count < item.size
                try link.write(ZFormat.header(.eof, UInt32(count), binary: true))
                reply = try link.header()
                if reply.type == .position {
                    retries += 1
                    guard retries <= 3, Int64(reply.offset) <= item.size else { throw ZFormat.invalid }
                    count = Int64(reply.offset)
                    try file.seek(toOffset: UInt64(count))
                }
            } while reply.type == .position
            guard reply.type == .ready else { throw ZFormat.invalid }
        }
        try finishSending(link)
        return names
    }
    private func finishSending(_ link: ZLink) throws {
        try link.write(ZFormat.header(.finish))
        for _ in 0..<4 {
            let frame = try link.header()
            if frame.type == .finish {
                try link.write([0x4f, 0x4f])
                return
            }
            guard frame.type == .ready else { throw ZFormat.invalid }
        }
        throw ZFormat.invalid
    }
    static func metadata(_ data: Data) throws -> (String, Int64) {
        guard let idx = data.firstIndex(of: 0), let name = String(data: data[..<idx], encoding: .utf8),
            !name.contains(":"), FileEntry.legalLeaf(name), data.count <= 4096,
            let value = String(data: data[(idx + 1)...].prefix(while: { $0 > 32 }), encoding: .ascii),
            let size = UInt32(value)
        else { throw ZFormat.invalid }
        return (name, Int64(size))
    }
    private func download(_ link: ZLink, folder: URL, expected: String?) throws -> [String] {
        let ready = ZFormat.header(.ready, 0x2300_0000)
        var saved = [String]()
        // sz emits ZRQINIT when started by our explicit exec request.
        for _ in 0..<24 {
            let frame = try link.header()
            switch frame.type {
            case .request: try link.write(ready)
            case .settings:
                let (_, end) = try link.packet(wide: frame.wide)
                guard end == ZFormat.wait else { throw ZFormat.invalid }
                try link.write(ZFormat.header(.ack, 1))
            case .file:
                let (meta, end) = try link.packet(wide: frame.wide)
                guard end == ZFormat.wait, saved.isEmpty else { throw ZFormat.invalid }
                let (name, size) = try Self.metadata(meta)
                if let expected, name != expected { throw Failure(L("文件名与请求不符，已拒收", "Received a different filename")) }
                if Files.fm.fileExists(atPath: folder.appendingPathComponent(name).path) {
                    try link.write(ZFormat.header(.skip))
                    if try link.header().type == .finish { try link.write(ZFormat.header(.finish)) }
                    throw Failure(
                        L("本地已有同名文件，请选择其他文件夹", "A local file with this name already exists. Choose another directory."))
                }
                try receiveOne(link, folder: folder, name: name, size: size)
                saved.append(name)
                try link.write(ready)
            case .finish:
                try link.write(ZFormat.header(.finish))
                guard !saved.isEmpty else { throw ZFormat.refused }
                // Ignore the optional trailing OO while keeping the pipe open.
                return saved
            default: throw ZFormat.invalid
            }
        }
        throw ZFormat.invalid
    }
    private func receiveOne(_ link: ZLink, folder: URL, name: String, size: Int64) throws {
        let final = folder.appendingPathComponent(name)
        guard !Files.fm.fileExists(atPath: final.path) else {
            throw Failure(
                L("本地已有同名文件，请选择其他文件夹", "A local file with this name already exists. Choose another directory."))
        }
        let part = folder.appendingPathComponent(".xtp-" + UUID().uuidString + ".part")
        let fd = open(part.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure(String(cString: strerror(errno))) }
        let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer {
            try? f.close()
            try? Files.fm.removeItem(at: part)
        }
        try link.write(ZFormat.header(.position))
        var count: Int64 = 0
        var empty = 0
        while true {
            let header = try link.header()
            guard Int64(header.offset) == count else { throw ZFormat.invalid }
            if header.type == .eof {
                guard count == size, !stop.snapshot else { throw ZFormat.invalid }
                try f.synchronize()
                try f.close()
                try Files.fm.moveItem(at: part, to: final)
                return
            }
            guard header.type == .data else { throw ZFormat.invalid }
            while true {
                let (body, end) = try link.packet(wide: header.wide)
                count += Int64(body.count)
                if body.isEmpty { empty += 1 }
                guard count <= size, empty < 24 else { throw ZFormat.invalid }
                try f.write(contentsOf: body)
                try update(name, count, size)
                if end == ZFormat.wait || end == ZFormat.query { try link.write(ZFormat.header(.ack, UInt32(count))) }
                if end == ZFormat.end || end == ZFormat.wait { break }
            }
        }
    }
}
