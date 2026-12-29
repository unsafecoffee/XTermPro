import AppKit
import Combine
import CryptoKit
import Foundation

enum TransferDirection: String, Codable { case upload, download }
enum ConflictChoice { case skip, replace, rename, cancel }
enum TransferState: String, Codable {
    case waiting, running, paused, checking, done, failed, cancelled, skipped
    var active: Bool { self == .waiting || self == .running || self == .paused || self == .checking }
    var label: String {
        switch self {
        case .waiting: return L("等待", "Waiting")
        case .running: return L("传输中", "Transferring")
        case .paused: return L("已暂停", "Paused")
        case .checking: return L("校验中", "Verifying")
        case .done: return L("已完成", "Done")
        case .failed: return L("失败", "Failed")
        case .cancelled: return L("已取消", "Cancelled")
        case .skipped: return L("已跳过", "Skipped")
        }
    }
}
struct TransferRecord: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    var hostID: UUID
    var title: String
    var direction: TransferDirection
    var name: String
    var remote: String
    var local: URL
    var status = TransferState.waiting
    var detail = ""
    var scp = false
    var filtered: Bool? = nil
    var zmodem: Bool? = nil
    var endpoint: String? = nil
    var transport: Transport? = nil
}
struct TransferReport {
    var skipped = 0, files = 0, verified = 0
    var total: Int64 = 0
    var finalPath = ""
    var frameCheck = false
    var explanation: String {
        var text = L("完成 \(files) 个文件", "\(files) files")
        if frameCheck { return text + L(" · Zmodem 帧校验通过", " · Zmodem frame checks passed") }
        if files > 0 {
            text +=
                " · "
                + (verified == files
                    ? L("已校验", "Verified") : L("校验 \(verified)/\(files)", "Verified \(verified)/\(files)"))
        }
        if skipped > 0 { text += " · " + L("跳过 \(skipped)", "Skipped \(skipped)") }
        return text
    }
}
struct TransferEngine {
    let site: RemoteSite
    let request: TransferRecord
    let control: TransferControl
    let verify: Bool
    var scp: Bool { request.scp && site.ssh != nil }
    var conflict: (String) -> ConflictChoice
    var progress: (Int64, Bool) -> Void
    var verifyState: (Bool) -> Void = { _ in }

    private func remoteHash(_ remote: String) throws -> String? {
        guard let master = site.ssh else { return nil }
        let cmd =
            "if command -v sha256sum >/dev/null; then sha256sum < " + remote.shellQuoted
            + "; elif command -v shasum >/dev/null; then shasum -a 256 < " + remote.shellQuoted + "; else exit 1; fi"
        let r = try master.execute(cmd, timeout: 120, cancel: { control.cancelled })
        guard r.code == 0, let s = r.text.split(whereSeparator: \.isWhitespace).first,
            s.range(of: #"^[a-fA-F0-9]{64}$"#, options: .regularExpression) != nil
        else { return nil }
        return s.lowercased()
    }
    private func compare(_ fs: RemoteFS, _ local: URL, _ path: String, _ size: Int64) throws {
        try control.wait()
        verifyState(true)
        defer { verifyState(false) }
        let a = try hashFile(local, control: control)
        let b: String
        if let remote = try remoteHash(path) {
            b = remote
        } else {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("XTP-Check-" + UUID().uuidString)
            defer { try? Files.fm.removeItem(at: temp) }
            let saved = control.update
            control.update = nil
            defer { control.update = saved }
            try fs.receive(path, to: temp, size: size, offset: 0, control: control)
            b = try hashFile(temp, control: control)
        }
        guard a == b else { throw Failure(L("校验失败，未替换目标文件", "Checksum mismatch. Destination left intact.")) }
    }
    private func copySCP(_ local: URL, _ path: String, size: Int64) throws {
        guard let master = site.ssh, master.connected, path.first == "/", path.isLine, path.matches(#"^[/\w @.+=,-]+$"#)
        else {
            throw Failure(L("该路径不适合传统 SCP，请改用 SFTP", "Use SFTP for this path"))
        }
        let remote = site.host.literal + ":" + path.replacingOccurrences(of: " ", with: "\\ ")
        let pair = request.direction == .upload ? [local.path, remote] : [remote, local.path]
        let limit = control.speed > 0 ? ["-l", String(max(1, control.speed / 128))] : []
        _ = try Child.run(
            "/usr/bin/scp", ["-O", "-q"] + limit + master.scpOptions + ["--"] + pair, timeout: 86400,
            cancel: { control.cancelled }
        ).checked()
        try control.report(size, force: true)
    }
    private func plan(_ fs: RemoteFS) throws -> [(FileEntry, URL, String)] {
        var items = [(FileEntry, URL, String)]()
        let root = request.local
        let remote = request.remote
        guard remote.hasPrefix("/"), remote.isLine, !remote.split(separator: "/").contains("..") else {
            throw Failure(L("请输入远端绝对路径", "Enter an absolute remote path"))
        }
        if request.direction == .upload {
            guard FileEntry.legalLeaf(root.lastPathComponent) else { throw Failure(L("文件名无效", "Invalid name")) }
            var todo = [(root, remote)]
            while let (url, dest) = todo.popLast() {
                try control.wait()
                let entry = try FileEntry.local(url)
                guard items.count < 50000, FileEntry.legalLeaf(entry.name), entry.kind == .file || entry.directory
                else {
                    throw Failure(
                        L("不跟随链接或特殊文件，或条目超过上限", "Refusing links, special files or too many entries") + " · "
                            + url.lastPathComponent)
                }
                items.append((entry, url, dest))
                if entry.directory {
                    let children = try Files.fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                    todo += children.map { ($0, dest.remoteAppending($0.lastPathComponent)) }
                }
            }
        } else {
            guard let first = try fs.stat(remote) else { throw Failure(L("远端文件不存在", "Remote file not found")) }
            for item in try fs.walk(first, limit: 50000, cancel: { control.cancelled }) {
                guard item.directory || item.kind == .file else {
                    throw Failure(L("请直接选择原始文件，无法跟随链接", "Select the original file, not a link"))
                }
                let suffix = String(item.path.dropFirst(remote.count)).trimmingCharacters(
                    in: CharacterSet(charactersIn: "/"))
                let local = suffix.isEmpty ? root : try Files.inside(root, suffix)
                items.append((item, local, item.path))
            }
        }
        return items
    }
    private func freshRemote(_ fs: RemoteFS, _ path: String) throws -> String {
        let base = (path as NSString).deletingPathExtension
        let ext = (path as NSString).pathExtension
        for i in 1...10000 {
            let candidate = base + " (\(i))" + (ext.isEmpty ? "" : "." + ext)
            if try fs.stat(candidate) == nil { return candidate }
        }
        throw Failure(L("无法生成新名称", "Cannot generate a unique name"))
    }
    func perform() throws -> TransferReport {
        try control.wait()
        if request.zmodem == true { return try performZmodem() }
        let fs = try site.open()
        defer { fs.close() }
        let list = try plan(fs)
        var report = TransferReport()
        for (entry, _, _) in list where !entry.directory {
            guard entry.size >= 0, report.total <= Int64.max - entry.size else { throw Failure("Invalid file size") }
            report.total += entry.size
        }
        progress(report.total, !list.isEmpty)
        control.progressBase = 0
        var completed: Int64 = 0
        for (ordinal, triple) in list.enumerated() {
            let entry = triple.0
            var local = triple.1
            var remote = triple.2
            try control.wait()
            let up = request.direction == .upload
            if entry.directory {
                if up {
                    try fs.mkdirs(remote)
                } else {
                    if let existing = try? FileEntry.local(local), !existing.directory {
                        throw Failure(L("目标不是目录", "Expected a folder"))
                    }
                    try Files.ensure(local)
                }
                continue
            }
            control.progressBase = completed
            control.reset()
            defer { completed += entry.size }
            let suffix = ".xtp-" + request.id.uuidString + "-\(ordinal).part"
            var replace = false
            let prior = up ? try fs.stat(remote) : try? FileEntry.local(local)
            if let prior {
                guard prior.kind == .file else {
                    throw Failure(L("目标为目录、链接或特殊文件，未覆盖", "Destination is a directory, link or special file"))
                }
                switch conflict(up ? remote : local.path) {
                case .cancel: throw CancellationError()
                case .skip:
                    report.skipped += 1
                    continue
                case .replace: replace = true
                case .rename: if up { remote = try freshRemote(fs, remote) } else { local = Files.available(local) }
                }
            }
            if up {
                let tmp = remote.remoteParent.remoteAppending(suffix)
                var offset: Int64 = 0
                if let old = try fs.stat(tmp) {
                    guard old.kind == .file else { throw Failure(L("传输临时文件异常", "Invalid temporary file")) }
                    if old.size >= entry.size || scp || !verify { try fs.remove(old) } else { offset = old.size }
                }
                if scp {
                    try copySCP(local, tmp, size: entry.size)
                } else {
                    try fs.send(local, to: tmp, offset: offset, control: control)
                }
                guard try fs.stat(tmp)?.size == entry.size else {
                    throw Failure(L("传输长度不一致", "Transfer length mismatch"))
                }
                if verify {
                    try compare(fs, local, tmp, entry.size)
                    report.verified += 1
                }
                try control.wait()
                try fs.rename(tmp, to: remote, replace: replace)
                report.finalPath = remote
            } else {
                try Files.ensure(local.deletingLastPathComponent())
                let tmp = local.deletingLastPathComponent().appendingPathComponent(suffix)
                var offset: Int64 = 0
                if let old = try? FileEntry.local(tmp) {
                    guard old.kind == .file else { throw Failure(L("传输临时文件异常", "Invalid temporary file")) }
                    if old.size >= entry.size || scp || !verify {
                        try Files.fm.removeItem(at: tmp)
                    } else {
                        offset = old.size
                    }
                }
                if scp {
                    try copySCP(tmp, remote, size: entry.size)
                } else {
                    try fs.receive(remote, to: tmp, size: entry.size, offset: offset, control: control)
                }
                guard try FileEntry.local(tmp).size == entry.size else {
                    throw Failure(L("传输长度不一致", "Transfer length mismatch"))
                }
                if verify {
                    try compare(fs, tmp, remote, entry.size)
                    report.verified += 1
                }
                try control.wait()
                if replace {
                    _ = try Files.fm.replaceItemAt(local, withItemAt: tmp)
                } else {
                    try Files.fm.moveItem(at: tmp, to: local)
                }
                report.finalPath = local.path
            }
            report.files += 1
        }
        return report
    }
}

final class TransferJob: ObservableObject, Identifiable {
    @Published var record: TransferRecord
    @Published var progress: Int64 = 0
    @Published var total: Int64 = 0
    @Published var rate: Double = 0
    var id: UUID { record.id }
    var control: TransferControl
    var sessionToken: EndpointToken?
    var retrySubset: FileSubset?
    var interrupted = false
    var state: TransferState { record.status }
    var fraction: Double { total <= 0 ? (state == .done ? 1 : 0) : min(1, Double(progress) / Double(total)) }
    var eta: String { rate > 0 ? prettyDuration(Double(max(0, total - progress)) / rate) : "—" }
    init(_ record: TransferRecord, limit: Int = 0) {
        self.record = record
        control = TransferControl(kilobytes: limit)
    }
    func pause() {
        guard state == .paused || state == .running else { return }
        let on = state != .paused
        control.pause(on)
        record.status = on ? .paused : .running
    }
}
final class Transfers: ObservableObject {
    let pool = OperationQueue()
    weak var studio: Studio?
    @Published var list = [TransferJob]()
    var active: Bool { list.contains { $0.state.active } }
    var db: URL { (studio?.store.root ?? Files.home).appendingPathComponent("Transfers.xtdata") }
    func load(_ key: Data) {
        guard let encrypted = try? Data(contentsOf: db),
            let raw = try? Cipher.open(encrypted, key: key, context: "xtp.transfers.1"),
            let items = try? JSONDecoder().decode([TransferRecord].self, from: raw)
        else { return }
        list = items.map { v in
            var r = v
            if r.status.active {
                r.status = .failed
                r.detail = L("上次传输中断", "Interrupted")
            }
            return TransferJob(r)
        }
    }
    func persist() {
        guard let studio, !studio.store.needsUnlock else { return }
        let key = studio.store.secrets.logKey
        do {
            let bytes = try Files.encoded(Array(list.map(\.record).prefix(1000)))
            try Files.write(Cipher.seal(bytes, key: key, context: "xtp.transfers.1"), to: db)
        } catch { studio.focused?.message(error.localizedDescription) }
    }
    func retry(_ job: TransferJob) {
        let pending = job.retrySubset
        guard job.record.filtered != true || pending != nil, let studio, !studio.store.isLocked, !job.state.active,
            let tab = studio.allSessions.first(where: {
                $0.host?.id == job.record.hostID && $0.live
                    && (job.record.endpoint == nil || job.record.endpoint == $0.displayHost?.address)
                    && (job.record.transport == nil || job.record.transport == $0.displayHost?.transport)
            })
        else {
            Dialog.warn(L("请先重新连接原服务器", "Reconnect to the original server first"))
            return
        }
        let original = tab.serial
        let action = pending.map {
            L("仅重试未完成的 \($0.entries.count) 个文件", "Retry \($0.entries.count) unfinished files")
        } ?? L("重试传输？", "Retry transfer?")
        guard
            Dialog.confirm(
                action,
                (tab.displayHost?.address ?? tab.title) + "\n" + job.record.local.path + "\n" + job.record.remote,
                L("重试", "Retry"), destructive: false)
        else { return }
        guard !studio.store.isLocked, tab.serial == original, tab.live, tab.site != nil,
            list.contains(where: { $0 === job })
        else {
            Dialog.warn(L("连接已变化，未开始重试", "Connection changed. Retry cancelled."))
            return
        }
        list.removeAll { $0.id == job.id }
        var r = job.record
        r.status = .waiting
        r.date = Date()
        r.detail = ""
        if let pending { r.name = pending.displayName }
        add(r, session: tab, subset: pending)
    }
    func add(_ record: TransferRecord, session: Session, subset: FileSubset? = nil) {
        guard let studio, !studio.store.isLocked, let site = session.site, session.live else { return }
        let prefs = studio.store.prefs
        pool.maxConcurrentOperationCount = prefs.number("parallel", 1...12)
        var record = record
        record.endpoint = session.displayHost?.address
        record.transport = session.displayHost?.transport
        if site.ssh == nil || subset != nil { record.scp = false }
        if subset != nil { record.filtered = true }
        let job = TransferJob(record, limit: prefs.number(record.direction == .upload ? "upLimit" : "downLimit"))
        let token = session.serial
        job.sessionToken = token
        list.insert(job, at: 0)
        persist()
        var lastProgress = 0.0
        let throttle = subset != nil
        job.control.update = { [weak job] count, speed in
            if throttle {
                let now = ProcessInfo.processInfo.systemUptime
                guard now - lastProgress >= 0.12 else { return }
                lastProgress = now
            }
            DispatchQueue.main.async {
                job?.progress = count
                job?.rate = speed
            }
        }
        let engine = TransferEngine(
            site: site, request: record, control: job.control, verify: prefs.enabled("verify"),
            conflict: { [weak studio] path in
                mainSync {
                    guard studio?.store.isLocked == false, !job.control.cancelled else { return .cancel }
                    let choice = Dialog.pick(
                        L("目标存在同名文件", "Destination already exists"), record.title + "\n" + path,
                        [L("跳过", "Skip"), L("重命名", "Rename"), L("覆盖", "Replace"), L("取消传输", "Cancel transfer")])
                    guard studio?.store.isLocked == false, !job.control.cancelled, (0...2).contains(choice) else {
                        return .cancel
                    }
                    return [ConflictChoice.skip, .rename, .replace][choice]
                }
            }, progress: { total, _ in DispatchQueue.main.async { job.total = total } },
            verifyState: { active in DispatchQueue.main.async { job.record.status = active ? .checking : .running } })
        pool.addOperation { [weak self, weak session] in
            DispatchQueue.main.async { job.record.status = .running }
            let attempt = FileSubset.Attempt()
            let outcome = Result { () throws -> TransferReport in
                try job.control.wait()
                guard mainSync({ session?.serial == token && session?.live == true }) else { throw SFTPError.closed }
                if let subset {
                    let fs = try site.open()
                    defer { fs.close() }
                    return try subset.perform(
                        fs: fs, folder: record.local, control: job.control, verify: engine.verify,
                        progress: engine.progress, attempt: attempt)
                }
                return try engine.perform()
            }
            let remaining: FileSubset?
            if case .failure = outcome, let subset {
                remaining = attempt.remaining(subset)
            } else { remaining = nil }
            DispatchQueue.main.async { [weak session] in
                guard let self else { return }
                switch outcome {
                case .success(let value):
                    job.record.status = value.files == 0 && value.skipped > 0 ? .skipped : .done
                    job.record.detail = value.explanation
                    if value.files == 1 && !value.finalPath.isEmpty { job.record.detail += " · " + value.finalPath }
                    job.progress = value.total
                case .failure(let err):
                    let cancelled = (err is CancellationError || job.control.cancelled)
                        && !(job.interrupted && remaining != nil)
                    if !cancelled, let remaining {
                        // Keep at most one full search budget across failed jobs.
                        let used = self.list.reduce(0) { $0 + ($1.retrySubset?.entries.count ?? 0) }
                        if used + remaining.entries.count <= FileScanner.maxEntries {
                            job.retrySubset = remaining
                        }
                    }
                    job.record.status = cancelled ? .cancelled : .failed
                    job.record.detail = cancelled ? "" : err.localizedDescription
                    if !cancelled, let remaining {
                        let count = remaining.entries.count
                        let reason = job.interrupted ? L("连接已断开", "Disconnected") : err.localizedDescription
                        let detail = job.retrySubset == nil
                            ? L("请重新筛选", "Filter again")
                            : L("\(count) 个未完成", "\(count) unfinished")
                        job.record.detail = detail + " · " + reason
                    }
                }
                self.persist()
                self.objectWillChange.send()
                if session?.serial == token {
                    session?.stream?.record(
                        "files", record.direction.rawValue + " " + record.name + " · " + job.record.status.label)
                    session?.desk?.fileBrowser.refreshAfterTransfer(record)
                }
                if prefs.enabled("transferNotify") {
                    self.studio?.notify(job.record.status.label, record.title + " · " + record.name)
                }
            }
        }
    }
    func stop(_ token: EndpointToken) {
        for job in list where job.state.active && job.sessionToken == token && !job.control.cancelled {
            job.interrupted = true
            job.control.cancel()
        }
    }
    func stopAll() { for job in list where job.state.active { job.control.cancel() } }
}
