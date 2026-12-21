import AppKit
import Combine
import Foundation

struct ArchiveStatus: Codable {
    var device = UUID()
    var previousVersion = ""
    var lastBackup: Date?
    var lastSlot = ""
    var lastSync: Date?
    var lastSyncID: UUID?
    var peers: [String: UUID] = [:]
    var known = [String]()
}
struct Timetable {
    static func slot(_ settings: Preferences, at now: Date, cal: Calendar = .current) -> String? {
        let type = settings["backup.frequency"]
        guard ["daily", "weekly", "monthly"].contains(type) else { return nil }
        let fields = settings["backup.time"].split(separator: ":").compactMap { Int($0) }
        guard fields.count == 2, (0...23).contains(fields[0]), (0...59).contains(fields[1]) else { return nil }
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: now)
        if type == "weekly" && comps.weekday != settings.number("backup.weekday", 1...7) { return nil }
        if type == "monthly" {
            let last = cal.range(of: .day, in: .month, for: now)?.count ?? 28
            if comps.day != min(last, settings.number("backup.day", 1...31)) { return nil }
        }
        guard (comps.hour ?? 0) * 60 + (comps.minute ?? 0) >= fields[0] * 60 + fields[1] else { return nil }
        return type + "-" + String(comps.year ?? 0) + "-" + String(comps.month ?? 0) + "-" + String(comps.day ?? 0)
    }
}
final class ArchiveManager: ObservableObject {
    unowned let studio: Studio
    var store: Catalog { studio.store }
    var journal: Journal { studio.journal }
    @Published var status = ArchiveStatus()
    @Published var busy = false
    @Published var report = ""
    @Published var issue = false
    @Published var available: [URL] = []
    private let jobs = DispatchQueue(label: "local.xtermpro.archive", qos: .utility)
    private var next = Date.distantPast
    private var autoAfter: Date?
    private var syncAfter: Date?
    private var nextSyncCheck = Date.distantPast
    private var nextCleanup = Date().addingTimeInterval(3600)
    private var attempted = ""
    private var applying = false
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
    private var stateURL: URL { store.root.appendingPathComponent("Schedule.xtdata") }
    var backupRoot: URL { resolveBackupRoot(for: store.prefs) }
    func resolveBackupRoot(for prefs: Preferences) -> URL {
        prefs["backup.path"].nilIfEmpty.map { URL(fileURLWithPath: $0.expandedPath) }
            ?? store.root.appendingPathComponent("Backups")
    }
    var recoveryRoot: URL { store.root.appendingPathComponent("Recovery") }
    var syncFolder: URL? { resolveSyncFolder(for: store.prefs) }
    func resolveSyncFolder(for prefs: Preferences) -> URL? {
        guard prefs["storage"] != "local", let path = prefs["sync.path"].nilIfEmpty else { return nil }
        return URL(fileURLWithPath: path).appendingPathComponent("XTerm Pro")
    }
    init(_ studio: Studio) { self.studio = studio }
    func start() {
        if let bytes = try? Data(contentsOf: stateURL),
            let s = try? JSONDecoder().decode(ArchiveStatus.self, from: bytes)
        {
            status = s
        }
        let upgrade = !status.previousVersion.isEmpty && status.previousVersion != version
        if upgrade && store.prefs.enabled("backup.upgrade") {
            automatic("upgrade")
        } else if status.previousVersion != version {
            status.previousVersion = version
            saveState()
        }
        if syncFolder != nil { syncAfter = Date().addingTimeInterval(3) }
    }
    private func saveState() {
        do { try Files.write(Files.encoded(status), to: stateURL) } catch { self.error(error.localizedDescription) }
    }
    func onChange(_ previous: Library, _ current: Library) {
        if resolveSyncFolder(for: previous.preferences) != resolveSyncFolder(for: current.preferences) {
            available = []
            nextSyncCheck = .distantPast
            syncAfter = nil
        }
        guard !applying else { return }
        let modified =
            previous.hosts != current.hosts || previous.folders != current.folders
            || previous.credentials != current.credentials || previous.defaultCredential != current.defaultCredential
        if modified && current.preferences.enabled("backup.changes") { autoAfter = Date().addingTimeInterval(2.5) }
        if previous.preferences != current.preferences {
            next = .distantPast
            attempted = ""
        }
        if syncFolder != nil
            && (modified || previous.snippets != current.snippets || previous.recents != current.recents
                || previous.tunnels != current.tunnels || previous.workspaces != current.workspaces
                || previous.preferences != current.preferences)
        {
            syncAfter = Date().addingTimeInterval(4)
        }
    }
    func tick() {
        guard !busy, store.canSave else { return }
        let now = Date()
        if let date = autoAfter, date <= now {
            autoAfter = nil
            automatic("change")
            return
        }
        if let date = syncAfter, date <= now {
            syncAfter = nil
            sync()
            return
        }
        if now > nextSyncCheck && syncFolder != nil {
            nextSyncCheck = now.addingTimeInterval(90)
            checkPeers()
        }
        if now > nextCleanup {
            nextCleanup = now.addingTimeInterval(3600)
            journal.queue.async { [weak self] in
                do { try self?.journal.cleanup() } catch { self?.journal.report(error.localizedDescription) }
            }
        }
        if now < next { return }
        next = now.addingTimeInterval(25)
        if let slot = Timetable.slot(store.prefs, at: now), slot != status.lastSlot, slot != attempted {
            attempted = slot
            automatic(slot)
        }
    }
    func error(_ text: String) {
        issue = true
        report = text
        if !store.isLocked { studio.current?.message(text, for: 7) }
    }
    func notice(_ text: String) {
        issue = false
        report = text
    }
    func automatic(_ slot: String) {
        let parts = store.prefs.archiveParts
        let pass = store.secrets.backupPassword
        if parts.contains(where: \.secret) && (pass ?? "").isEmpty {
            error(
                L(
                    "自动备份未执行。所选内容需要独立的自动备份密码。",
                    "Automatic backup skipped. The selected sections require an automatic backup password."))
            return
        }
        let protect = pass.map(ArchiveProtection.password) ?? .plain
        let url = backupRoot.appendingPathComponent(
            "XTermPro-\(Date().stamp("yyyyMMdd-HHmmss"))-\(UUID().uuidString).xtp")
        save(parts: parts, url: url, protection: protect, slot: slot)
    }
    func save(parts: Set<ArchivePart>, url: URL, protection: ArchiveProtection, slot: String? = nil, sync: Bool = false)
    {
        guard store.canSave, !busy else { return }
        let data = store.data
        let secrets = store.secrets
        let history = journal.history
        let origin = status.device.uuidString
        busy = true
        notice(L("正在写入并验证…", "Writing and verifying…"))
        jobs.async { [weak self] in
            guard let self else { return }
            let result = Result { () throws -> Void in
                let logs = parts.contains(.logs) ? self.journal.queue.sync { self.journal.index() } : []
                let snapshot = try Snapshot.capture(
                    data, secrets: secrets, parts: parts, history: history, logCount: logs.count, source: origin)
                try ArchiveFile.write(snapshot, logs: logs, logKey: secrets.logKey, protection: protection, url: url)
            }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .failure(let e): self.error(e.localizedDescription)
                case .success:
                    if sync {
                        self.status.lastSync = Date()
                        self.status.lastSyncID = data.revision
                        self.notice(L("已更新非敏感配置快照", "Configuration snapshot updated"))
                        self.checkPeers()
                    } else {
                        self.status.lastBackup = Date()
                        if let slot {
                            if slot == "upgrade" { self.status.previousVersion = self.version }
                            if !["change", "upgrade"].contains(slot) { self.status.lastSlot = slot }
                            self.track(url)
                        }
                        let message = L("已验证备份", "Backup verified") + " · " + url.lastPathComponent
                        self.notice(message)
                        if slot == nil && !self.store.isLocked { self.studio.current?.message(message) }
                    }
                    self.saveState()
                }
            }
        }
    }
    private func track(_ url: URL) {
        let base = url.deletingLastPathComponent().standardizedFileURL.path
        var here = status.known.filter {
            URL(fileURLWithPath: $0).deletingLastPathComponent().standardizedFileURL.path == base
        }
        let elsewhere = status.known.filter {
            URL(fileURLWithPath: $0).deletingLastPathComponent().standardizedFileURL.path != base
        }
        here.insert(url.path, at: 0)
        let keep = store.prefs.number("backup.count", 1...365)
        for item in here.dropFirst(keep) {
            let file = URL(fileURLWithPath: item)
            if file.lastPathComponent.hasPrefix("XTermPro-"), file.pathExtension == "xtp",
                (try? ArchiveFile.kind(file)) != nil
            {
                do { try Files.fm.removeItem(at: file) } catch { self.error(error.localizedDescription) }
            }
        }
        status.known = Array(here.prefix(keep)) + elsewhere
    }
    func restore(
        _ reader: ArchiveReader, parts: Set<ArchivePart>, policy: RestorePolicy, revision: UUID,
        done: @escaping (Bool) -> Void
    ) {
        guard !busy, store.canSave else {
            done(false)
            return
        }
        guard studio.tunnels.isEmpty || !parts.contains(.sessions) else {
            error(L("请先停止正在运行的隧道，再替换会话配置。", "Stop running tunnels before restoring sessions."))
            done(false)
            return
        }
        let transaction = ArchiveTransaction(
            catalog: store, journal: journal, archive: reader, sections: parts, policy: policy, baseline: revision)
        busy = true
        applying = true
        notice(L("正在验证并创建恢复前备份…", "Validating and saving a recovery point…"))
        jobs.async { [weak self] in
            let result = Result { try transaction.perform() }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.applying = false
                switch result {
                case .failure(let e):
                    self.error(e.localizedDescription)
                    done(false)
                case .success(let summary):
                    self.notice(L("恢复完成。原数据保存在 ", "Restored. Recovery point at ") + summary.recovery.path)
                    self.status.peers[reader.snapshot.source] = reader.snapshot.library.revision
                    self.saveState()
                    for desk in self.studio.windows {
                        desk.resetBatch()
                        desk.sideSelection = []
                        desk.quickVisible = self.store.prefs.enabled("quickVisible")
                        desk.composerVisible = self.store.prefs.enabled("composerVisible")
                    }
                    self.checkPeers()
                    done(true)
                }
            }
        }
    }
    func preview(_ url: URL, desk: Desk, limited: Set<ArchivePart>? = nil) {
        guard !busy && store.canSave else { return }
        let protection: ArchiveProtection
        do {
            switch try ArchiveFile.kind(url) {
            case 1:
                guard
                    let pass = Dialog.input(L("输入备份密码", "Backup password"), detail: url.lastPathComponent, secret: true)
                else { return }
                protection = .password(pass)
            case 2: protection = .device(store.secrets.logKey)
            default: protection = .plain
            }
        } catch {
            self.error(error.localizedDescription)
            return
        }
        busy = true
        notice(L("正在读取备份…", "Reading archive…"))
        jobs.async {
            let result = Result { try ArchiveReader(url: url, protection: protection) }
            DispatchQueue.main.async {
                self.busy = false
                guard self.store.canSave else { return }
                switch result {
                case .failure(let e): self.error(e.localizedDescription)
                case .success(let reader):
                    let options = reader.snapshot.sections.intersection(limited ?? Set(ArchivePart.allCases))
                    if options.isEmpty {
                        self.error(L("备份中没有所选类别", "No matching sections"))
                        return
                    }
                    self.notice("")
                    desk.show(
                        RestoreSheet(
                            manager: self, reader: reader, baseline: self.store.data, available: options, parts: options
                        ))
                }
            }
        }
    }
    func sync() {
        guard let folder = syncFolder else { return }
        // One file per device prevents a stale Mac from overwriting another's changes.
        let target = folder.appendingPathComponent("Mac-" + status.device.uuidString + ".xtp")
        let parts: Set<ArchivePart> = [.sessions, .folders, .preferences, .shortcuts, .recents]
        save(parts: parts, url: target, protection: .plain, sync: true)
    }
    func checkPeers() {
        guard let folder = syncFolder else {
            available = []
            return
        }
        let peers = status.peers
        let id = status.device.uuidString
        jobs.async { [weak self] in
            let files =
                (try? Files.fm.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            let pending = files.filter { f in
                guard f.lastPathComponent.hasPrefix("Mac-"), f.pathExtension == "xtp",
                    !f.lastPathComponent.contains(id),
                    let reader = try? ArchiveReader(url: f, protection: .plain)
                else { return false }
                let item = reader.snapshot
                return item.source != id && peers[item.source] != item.library.revision
            }
            DispatchQueue.main.async {
                guard let self, self.syncFolder?.path == folder.path else { return }
                if self.available != pending && !pending.isEmpty && self.store.canSave {
                    self.studio.current?.message(
                        L("发现其他 Mac 的配置更新，请在备份页预览合并。", "Another Mac published changes. Review in Backup."))
                }
                self.available = pending
            }
        }
    }
}
