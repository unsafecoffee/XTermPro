import CryptoKit
import Darwin
import Foundation

/// A filtered selection is a snapshot of individual files, not permission
/// to recursively download the entire root. Its manifest never goes into
/// transfer history. The original folder and credentials stay untouched.
struct FileSubset {
    let entries: [FilterHit]
    let extract: FileCriteria?
    var exactName: String? = nil  // Finder supplies the final name and handles clashes.
    struct Destination: Equatable {
        let device: dev_t
        let inode: ino_t
    }
    var destination: Destination?

    /// Worker-local completion state. Neither the filter nor the manifest is
    /// serialized to history. A retry starts each unfinished file from scratch.
    final class Attempt {
        fileprivate var finished = IndexSet()
        fileprivate var destination: Destination?

        func remaining(_ subset: FileSubset) -> FileSubset? {
            guard finished.count < subset.entries.count else { return nil }
            var pending = subset
            if !finished.isEmpty {
                let rows = subset.entries.indices.compactMap { finished.contains($0) ? nil : subset.entries[$0] }
                pending = FileSubset(entries: rows, extract: subset.extract, exactName: subset.exactName)
            }
            pending.destination = subset.destination ?? destination
            return pending
        }
    }
    var displayName: String {
        (extract == nil ? L("下载原文件", "Download originals") : L("按时间导出", "Export time range"))
            + " · \(entries.count)"
    }
    private static func systemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    private func install(_ temp: String, root: Int32, relative: String) throws -> String {
        var components = relative.components(separatedBy: "/")
        guard components.count <= 34, components.allSatisfy(FileEntry.legalLeaf), let leaf = components.popLast()
        else { throw Failure(L("无效相对路径", "Invalid relative path")) }
        var dir = dup(root)
        guard dir >= 0 else { throw Self.systemError() }
        defer { Darwin.close(dir) }
        for part in components {
            if mkdirat(dir, part, 0o700) != 0 && errno != EEXIST { throw Self.systemError() }
            let next = openat(dir, part, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            guard next >= 0 else { throw Self.systemError() }
            Darwin.close(dir)
            dir = next
        }
        let original = leaf + (extract == nil ? "" : ".filtered.log")
        let body = (original as NSString).deletingPathExtension
        let suffix = String(original.dropFirst(body.count))
        for n in 1...1000 {
            let name = n == 1 ? original : "\(body) (\(n))\(suffix)"
            guard FileEntry.legalLeaf(name) else { throw Failure(L("文件名过长", "Filename is too long")) }
            if renameatx_np(root, temp, dir, name, UInt32(RENAME_EXCL)) == 0 {
                return (components + [name]).joined(separator: "/")
            }
            guard errno == EEXIST, exactName == nil else { throw Self.systemError() }
        }
        throw Failure(L("同名文件过多", "Too many duplicate names"))
    }

    private func save(
        _ item: FilterHit, fs: RemoteFS, size: Int64, root: Int32, times: FileStampReader?,
        control: TransferControl, verify: Bool, planned: (Int64, Int64) throws -> Void
    ) throws -> String? {
        let tmp = ".xtp-\(UUID().uuidString).part"
        let descriptor = openat(root, tmp, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw Self.systemError() }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var installed = false
        defer {
            try? file.close()
            if !installed { unlinkat(root, tmp, 0) }
        }
        var hash = SHA256()
        let write: (Data) throws -> Void = { chunk in
            try file.write(contentsOf: chunk)
            if verify { hash.update(data: chunk) }
        }
        let lines = times.map { RecordExtractor($0, control: control, write: write) }
        var received: Int64 = 0, expected = size
        let consume: (Data) throws -> Void = { chunk in
            received += Int64(chunk.count)
            if let lines { try lines.feed(chunk) } else { try write(chunk) }
        }
        if extract?.ordered == true, let times, let sftp = fs as? SFTP, size >= FileStampReader.orderedLogMin {
            try sftp.readRange(
                item.file.path, from: 0, until: size, control: control, ordered: times,
                planned: { length, probes in
                    expected = length
                    try planned(length, probes)
                }, sink: consume)
        } else {
            try fs.read(item.file.path, from: 0, until: size, control: control, sink: consume)
        }
        guard received == expected else { throw Failure(L("读取时文件大小发生变化", "File size changed while reading")) }
        if let lines {
            try lines.finish()
            if lines.matched == 0 { return nil }
        }
        try file.synchronize()
        if verify {
            try file.seek(toOffset: 0)
            var readBack = SHA256()
            while let data = try file.readTransferChunk(upToCount: 256 * 1024), !data.isEmpty {
                try control.wait()
                readBack.update(data: data)
            }
            guard readBack.finalize() == hash.finalize() else { throw Failure(L("文件校验失败", "File verification failed")) }
        }
        try control.wait()
        var opened = stat()
        var named = stat()
        guard fstat(descriptor, &opened) == 0, fstatat(root, tmp, &named, AT_SYMLINK_NOFOLLOW) == 0,
            opened.st_dev == named.st_dev, opened.st_ino == named.st_ino, opened.st_nlink == 1
        else { throw Failure(L("临时文件已变化", "Temporary file changed")) }
        let saved = try install(tmp, root: root, relative: exactName ?? item.relative)
        installed = true
        return saved
    }

    func perform(
        fs: RemoteFS, folder: URL, control: TransferControl, verify: Bool,
        progress: (Int64, Bool) -> Void = { _, _ in }, attempt: Attempt? = nil
    ) throws -> TransferReport {
        guard folder.isFileURL, !entries.isEmpty, entries.count <= FileScanner.maxEntries,
            extract?.mode != FileTimeMode.none,
            exactName == nil || (entries.count == 1 && FileEntry.legalLeaf(exactName!))
        else { throw Failure(L("请重新选择文件和时间", "Check the selection and time range")) }
        try control.wait()
        let root = Darwin.open(folder.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw Self.systemError() }
        defer { Darwin.close(root) }
        var st = stat()
        guard fstat(root, &st) == 0 else { throw Self.systemError() }
        let opened = Destination(device: st.st_dev, inode: st.st_ino)
        guard destination == nil || destination == opened else {
            throw Failure(L("接收目录已变化，请重新选择", "Destination changed. Select it again."))
        }
        attempt?.destination = opened
        let times = try extract.map(FileStampReader.init)
        var report = TransferReport()
        for item in entries {
            guard item.file.kind == .file, item.file.size >= 0, item.file.path.hasPrefix("/"),
                !item.file.path.split(separator: "/").contains(".."),
                item.relative.components(separatedBy: "/").allSatisfy(FileEntry.legalLeaf),
                report.total <= Int64.max - item.file.size
            else { throw Failure(L("文件路径或大小无效", "Invalid file name or size")) }
            if times == nil || !item.archive { report.total += item.file.size }
        }
        progress(report.total, false)
        // A normal FTP stat lists the entire parent. The scan yields siblings
        // next to each other, so retain just one directory for this batch.
        var cachedDirectory = ""
        var siblings = [String: FileEntry]()
        func info(_ path: String) throws -> FileEntry? {
            guard let ftp = fs as? FTP else { return try fs.stat(path) }
            let parent = path.remoteParent
            if parent != cachedDirectory {
                siblings.removeAll(keepingCapacity: true)
                for file in try ftp.filterList(parent, control: control) where file.kind == .file {
                    siblings[file.path] = file
                }
                cachedDirectory = parent
            }
            return siblings[path]
        }
        var done: Int64 = 0
        var missing: String?
        for (index, item) in entries.enumerated() {
            try control.wait()
            if times != nil && item.archive {
                report.skipped += 1
                attempt?.finished.insert(index)
                continue
            }
            guard let info = try info(item.file.path), info.kind == .file, info.size >= 0 else {
                // One rotated file should not prevent downloading its siblings.
                if missing == nil { missing = item.relative }
                continue
            }
            guard report.total - item.file.size <= Int64.max - info.size else {
                throw Failure(L("文件大小无效", "Invalid file size"))
            }
            if info.size != item.file.size {
                report.total += info.size - item.file.size
                progress(report.total, false)
            }
            if times != nil && info.size == 0 {
                report.skipped += 1
                attempt?.finished.insert(index)
                continue
            }
            control.progressBase = done
            var amount = info.size
            do {
                if let saved = try save(
                    item, fs: fs, size: info.size, root: root, times: times, control: control, verify: verify,
                    planned: { length, probes in
                        let planned = report.total - info.size + length
                        guard planned <= Int64.max - probes else { throw Failure(L("文件大小无效", "Invalid file size")) }
                        amount = length + probes
                        report.total = planned + probes
                        progress(report.total, false)
                    })
                {
                    report.files += 1
                    if verify { report.verified += 1 }
                    report.finalPath = folder.appendingPathComponent(saved).path
                } else {
                    report.skipped += 1
                }
            } catch is RecordExtractor.BinaryInput { report.skipped += 1 }
            attempt?.finished.insert(index)
            done += amount
        }
        if let missing {
            throw Failure(L("源文件已变化", "Source file changed") + " · " + missing)
        }
        if times != nil && report.files == 0 {
            throw Failure(
                L("没有匹配记录，已跳过压缩包、二进制和无匹配的文件", "No matching records. Archives, binary and unmatched files were skipped.")
            )
        }
        return report
    }
}
