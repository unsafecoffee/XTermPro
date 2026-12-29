import Foundation

struct FilterHit {
    enum Source {
        case file, name, modified, content, unknown
        var title: String {
            switch self {
            case .file: return L("文件", "File")
            case .name: return L("文件名", "Filename")
            case .modified: return L("修改时间", "Modified")
            case .content: return L("内容估计", "Sample")
            case .unknown: return L("待确认", "Uncertain")
            }
        }
    }
    let token: EndpointToken
    let file: FileEntry
    let relative: String
    let source: Source
    let span: FileSpan?
    let reason: String
    var archive: Bool { Self.compressed(file.name) }
    private static let extensions: Set<String> = [
        "gz", "bz2", "xz", "tar", "zip", "tgz", "tbz", "tbz2", "txz", "rar", "7z", "zst", "zstd", "lz4", "z",
        "bz", "jar", "lzma", "br",
    ]
    static func compressed(_ name: String) -> Bool {
        extensions.contains((name as NSString).pathExtension.lowercased())
    }
}

struct FileMatches {
    var hits = [FilterHit]()
    var unknown = [FilterHit]()
    var scanned = 0, sampled = 0, skipped = 0
    var limited = false
}

final class FileScanner {
    static let maxEntries = 50_000
    static let maxDirectories = 512
    static let maxSamples = 32
    static let sampleSize = 8 * 1024
    let spec: FileCriteria
    let times: FileStampReader
    let control: TransferControl
    let regex: NSRegularExpression?

    init(_ spec: FileCriteria, control: TransferControl) throws {
        self.spec = spec
        self.control = control
        times = try FileStampReader(spec)
        guard spec.name.utf8.count <= 512 else { throw Failure(L("文件名条件过长", "Filename filter is too long")) }
        if spec.regex && !spec.name.isEmpty {
            do { regex = try NSRegularExpression(pattern: spec.name, options: .caseInsensitive) } catch {
                throw Failure(L("文件名正则无效", "Invalid filename regular expression"))
            }
        } else {
            regex = nil
        }
    }

    private func matches(_ name: String) throws -> Bool {
        guard !spec.name.isEmpty else { return true }
        guard let regex else { return name.range(of: spec.name, options: .caseInsensitive) != nil }
        var hit = false
        var stopped = false
        let started = DispatchTime.now().uptimeNanoseconds
        regex.enumerateMatches(in: name, options: [.reportProgress], range: NSRange(name.startIndex..., in: name)) {
            result, flags, stop in
            if result != nil {
                hit = true
                stop.pointee = true
            } else if flags.contains(.internalError) || self.control.cancelled
                || DispatchTime.now().uptimeNanoseconds - started > 30_000_000
            {
                stopped = true
                stop.pointee = true
            }
        }
        if stopped {
            try control.wait()
            throw Failure(L("正则表达式计算时间过长，请简化后重试", "Regular expression too complex. Simplify it and retry."))
        }
        return hit
    }

    /// Only supply a listing captured for this scan (e.g. a benchmark).
    /// The browser always asks for a fresh root and reuses the channel.
    func scan(
        root: String, current: [FileEntry]?, token: EndpointToken, group: String = "", hidden: Bool,
        open: () throws -> RemoteFS, into result: inout FileMatches
    ) throws {
        var channel: RemoteFS?
        defer { channel?.close() }
        func connection() throws -> RemoteFS {
            if let channel { return channel }
            let value = try open()
            channel = value
            return value
        }
        var sampled = 0
        var queue = [(root, group, 0)]
        var index = 0
        while index < queue.count {
            try control.wait()
            if result.scanned >= Self.maxEntries {
                result.limited = true
                return
            }
            let (dir, relative, depth) = queue[index]
            index += 1
            let listing: [FileEntry]
            if depth == 0, let current {
                listing = current
            } else {
                do { listing = try connection().filterList(dir, control: control) } catch {
                    try control.wait()
                    if depth == 0 { throw error }
                    result.skipped += 1
                    continue
                }
            }
            for var entry in listing {
                if control.cancelled { throw CancellationError() }
                if result.scanned >= Self.maxEntries {
                    result.limited = true
                    return
                }
                result.scanned += 1
                let name = entry.name
                guard hidden || !name.hasPrefix("."), FileEntry.legalLeaf(name),
                    entry.path == dir.remoteAppending(name), entry.size >= 0
                else { continue }
                let output = relative.isEmpty ? name : relative + "/" + name
                if entry.directory {
                    if spec.recursive {
                        if queue.count >= Self.maxDirectories || depth >= 32 {
                            result.limited = true
                        } else {
                            queue.append((entry.path, output, depth + 1))
                        }
                    }
                    continue
                }
                guard entry.kind == .file, try matches(name) else { continue }
                var span: FileSpan?
                var source: FilterHit.Source = .file
                var reason = ""
                switch spec.mode {
                case .none: break
                case .auto, .name:
                    source = .name
                    span = times.filename(name)
                case .modified:
                    source = .modified
                    if let date = entry.date, date.timeIntervalSince1970 > 0 {
                        span = FileSpan(Int64(floor(date.timeIntervalSince1970 * 1000)))
                    }
                case .content: break
                }
                if span == nil && spec.samples {
                    if FilterHit.compressed(name) {
                        reason = L("压缩文件未解包", "Archive not unpacked")
                    } else if entry.size == 0 {
                        reason = L("空文件", "Empty file")
                    } else if sampled >= Self.maxSamples {
                        reason = L("超过抽样上限", "Sample limit reached")
                    } else {
                        sampled += 1
                        result.sampled += 1
                        do {
                            span = try sample(&entry, on: connection())
                            source = .content
                            if span == nil { reason = L("首尾未识别或乱序", "No ordered timestamps") }
                        } catch {
                            try control.wait()
                            reason = L("未能抽样，可尝试导出", "Sample unavailable")
                            channel?.close()
                            channel = nil
                        }
                    }
                }
                if let span {
                    guard times.window.overlaps(span) else { continue }
                } else if spec.mode != .none {
                    source = .unknown
                    if reason.isEmpty { reason = L("未识别时间", "No timestamp") }
                }
                let hit = FilterHit(
                    token: token, file: entry, relative: output, source: source, span: span, reason: reason)
                if source == .unknown { result.unknown.append(hit) } else { result.hits.append(hit) }
            }
        }
    }

    private func sample(_ entry: inout FileEntry, on fs: RemoteFS) throws -> FileSpan? {
        let n = Int64(Self.sampleSize)
        var head = Data()
        var tail = Data()
        if let sftp = fs as? SFTP {
            (head, tail) = try sftp.sample(&entry, control: control)
        } else {
            let split = entry.size > n * 2
            try fs.read(entry.path, from: 0, until: split ? n : entry.size, control: control) { head.append($0) }
            if split {
                try fs.read(entry.path, from: entry.size - n, until: entry.size, control: control) { tail.append($0) }
            }
        }
        if entry.size > n * 2 {
            guard let last = head.lastIndex(of: 10) else { return nil }
            head.removeSubrange(last..<head.endIndex)
            guard let first = tail.firstIndex(of: 10) else { return nil }
            tail.removeSubrange(tail.startIndex...first)
        } else {
            tail = head
        }
        guard !RecordExtractor.binary(head), !tail.contains(0) else { return nil }
        func read(_ data: Data.SubSequence) -> FileSpan? {
            data.withUnsafeBytes { times.record($0.bindMemory(to: UInt8.self)) }
        }
        guard let first = head.split(separator: 10).lazy.compactMap(read).first,
            let last = tail.split(separator: 10).reversed().lazy.compactMap(read).first,
            last.end >= first.start
        else { return nil }
        return FileSpan(first.start, last.end)
    }
}

/// UTF-8/ASCII timestamp prefixes only. The log itself stays byte-for-byte
/// intact, including BOM, CRLF, stack traces and an unterminated final line.
final class RecordExtractor {
    static let maxLine = 2 * 1024 * 1024
    private let times: FileStampReader
    private let control: TransferControl
    private var pending = Data(), output = Data()
    private var include = false
    private var prefix = Data()
    struct BinaryInput: LocalizedError {
        var errorDescription: String? { L("含二进制内容，请下载原文件", "Binary data. Download the original instead.") }
    }
    private(set) var matched = 0
    private let write: (Data) throws -> Void

    init(_ times: FileStampReader, control: TransferControl, write: @escaping (Data) throws -> Void) {
        self.times = times
        self.control = control
        self.write = write
    }
    static func binary(_ data: Data) -> Bool {
        data.contains(0) || data.starts(with: [31, 139]) || data.starts(with: [80, 75, 3, 4])
            || data.starts(with: [66, 90, 104]) || data.starts(with: [253, 55, 122, 88, 90])
            || data.starts(with: [40, 181, 47, 253])
    }
    private func flush() throws {
        if !output.isEmpty {
            try write(output)
            output.removeAll(keepingCapacity: true)
        }
    }
    private func line(_ bytes: UnsafeBufferPointer<UInt8>) throws {
        if let stamp = times.record(bytes) {
            include = times.window.overlaps(stamp)
            if include { matched += 1 }
        }
        if include {
            output.append(contentsOf: bytes)
            if output.count >= 64 * 1024 { try flush() }
        }
    }
    func feed(_ data: Data) throws {
        try control.wait()
        if data.contains(0) { throw BinaryInput() }
        // A network chunk may start anywhere in a line. Only interpret
        // archive magic at offset zero, even if it spans several reads.
        if prefix.count < 5 {
            prefix.append(contentsOf: data.prefix(5 - prefix.count))
            if Self.binary(prefix) { throw BinaryInput() }
        }
        try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var pos = 0
            while pos < bytes.count {
                let nl = bytes[pos...].firstIndex(of: 10)
                let end = nl.map { $0 + 1 } ?? bytes.count
                guard pending.count + end - pos <= Self.maxLine else {
                    throw Failure(L("单行超过 2 MiB，请下载原文件", "Line exceeds 2 MiB. Download the original."))
                }
                let part = UnsafeBufferPointer(rebasing: bytes[pos..<end])
                if nl == nil || !pending.isEmpty {
                    pending.append(contentsOf: part)
                    if nl != nil {
                        try pending.withUnsafeBytes { try line($0.bindMemory(to: UInt8.self)) }
                        pending.removeAll(keepingCapacity: true)
                    }
                } else {
                    try line(part)
                }
                pos = end
            }
        }
    }
    func finish() throws {
        try control.wait()
        if !pending.isEmpty {
            try pending.withUnsafeBytes { try line($0.bindMemory(to: UInt8.self)) }
            pending.removeAll()
        }
        try flush()
    }
}
