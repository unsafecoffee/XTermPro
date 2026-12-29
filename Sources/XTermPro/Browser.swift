import AppKit
import SwiftUI

final class Browser: ObservableObject {
    unowned let desk: Desk
    @Published var advanced: FileFilterModel?
    func closeFilter() {
        advanced?.invalidate()
        if advanced != nil { advanced = nil }
    }
    @Published var local = FileManager.default.homeDirectoryForCurrentUser
    @Published var localItems: [FileEntry] = []
    @Published var localPick = Set<String>()
    @Published var path = ""
    @Published var remoteItems: [FileEntry] = []
    @Published var remotePick = Set<String>()
    @Published var hidden = false { didSet { if hidden != oldValue { advanced?.invalidate() } } }
    @Published var query = ""
    @Published var localQuery = ""
    @Published var busy = false
    @Published private(set) var localBusy = false
    private var localRequest: URL?
    private var refreshLocalOnFinish = false
    private var refreshRemoteOnFinish = false
    private var nextFollow: String?
    private let localVersion = Guarded(UUID())
    @Published var problem: String?
    @Published var free = ""
    @Published var showQueue = true
    @Published var useSCP = false
    @Published var copied: [FileEntry] = []
    @Published var cut = false
    var clipboardToken: Int?
    @Published var edits: [RemoteDocument] = []
    private var serial = UUID()
    private var bound: EndpointToken?
    private var homePaths = [UUID: (token: EndpointToken, path: String)]()
    var session: Session? { desk.active }
    var endpoint: RemoteSite? { session?.site }
    var bookmarks: [String] { desk.library.bookmarks[session?.host?.id.uuidString ?? ""] ?? [] }
    var selection: [FileEntry] { remotePick.isEmpty ? [] : remoteItems.filter { remotePick.contains($0.path) } }
    var localFiles: [URL] { localItems.filter { localPick.contains($0.path) }.map { URL(fileURLWithPath: $0.path) } }
    init(desk: Desk) {
        self.desk = desk
        #if DEBUG
            if ProcessInfo.processInfo.environment["XTP_LAB"] != nil {
                local = Files.home.appendingPathComponent("Local")
                try? Files.ensure(local)
            }
        #endif
    }
    func unbind() {
        closeFilter()
        serial = UUID()
        bound = nil
        refreshRemoteOnFinish = false
        nextFollow = nil
        path = ""
        busy = false
        remoteItems = []
        remotePick = []
        copied = []
        free = ""
        problem = nil
    }
    func rebind(force: Bool = false) {
        if !force, session?.serial == bound, !path.isEmpty { return }
        unbind()
        guard let session, session.live, endpoint != nil else { return }
        guard
            force || desk.section == .files || desk.right == .files || desk.filesBelow
                || session.prefs.enabled("sftpAuto")
        else { return }
        bound = session.serial
        if desk.section == .files { loadLocal(local) }
        let last = homePaths[session.id]
        let previous = last?.token == session.serial ? last?.path : nil
        let follow = session.prefs.enabled("followShell") && !session.nested && !session.cwdUnverified
        load(follow ? session.directory ?? previous : previous)
    }
    func refreshAfterTransfer(_ record: TransferRecord) {
        if record.direction == .download {
            guard desk.section == .files else { return }
            if localBusy { refreshLocalOnFinish = true } else { loadLocal(local) }
        } else if record.hostID == session?.host?.id {
            if busy { refreshRemoteOnFinish = true } else if !path.isEmpty { load(path) }
        }
    }
    func follow(_ path: String) {
        guard endpoint?.ssh != nil, !desk.store.isLocked, session?.nested == false, session?.cwdUnverified == false
        else { return }
        if busy { nextFollow = path } else if path != self.path { load(path) }
    }
    private func finishRemoteListing() {
        let refresh = refreshRemoteOnFinish
        refreshRemoteOnFinish = false
        let next = nextFollow
        nextFollow = nil
        if let next, next != path, session?.directory == next {
            follow(next)
        } else if refresh && !path.isEmpty {
            load(path)
        }
    }
    func loadLocal(_ dir: URL) {
        if localBusy && localRequest == dir { return }
        let id = UUID()
        let current = localVersion
        current.with { $0 = id }
        localRequest = dir
        localBusy = true
        let sameFolder = dir.standardizedFileURL == local.standardizedFileURL
        // Enumerating a large network volume can block for seconds. Keep the
        // last confirmed path until the requested listing actually succeeds.
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak owner = desk] in
            let result = Result { () throws -> [FileEntry] in
                let contents = try Files.fm.contentsOfDirectory(
                    at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [])
                var entries = [FileEntry]()
                entries.reserveCapacity(contents.count)
                for (index, url) in contents.enumerated() {
                    if index.isMultiple(of: 128) && current.snapshot != id { throw CancellationError() }
                    if let entry = try? FileEntry.local(url) { entries.append(entry) }
                }
                return FileEntry.sorted(entries)
            }
            DispatchQueue.main.async { [weak self, weak owner] in
                guard let owner, !owner.isClosing, let self, current.snapshot == id else { return }
                self.localBusy = false
                self.localRequest = nil
                switch result {
                case .success(let entries):
                    self.localItems = entries
                    self.local = dir
                    if sameFolder {
                        self.localPick.formIntersection(Set(entries.map(\.path)))
                    } else {
                        self.localPick = []
                        self.localQuery = ""
                    }
                case .failure(let error):
                    owner.message(error.localizedDescription)
                }
                if self.refreshLocalOnFinish {
                    self.refreshLocalOnFinish = false
                    self.loadLocal(self.local)
                }
            }
        }
    }
    func load(_ path: String? = nil, clicked: Bool = false) {
        guard let site = endpoint, let session else { return }
        if let path, !path.hasPrefix("/") || !path.isLine || path.split(separator: "/").contains("..") {
            problem = L("请输入远端绝对路径", "Please enter an absolute remote path")
            return
        }
        advanced?.invalidate()
        let job = UUID()
        serial = job
        busy = true
        problem = nil
        if clicked { nextFollow = nil }
        let tabID = session.id
        let token = session.serial
        bound = token
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak session] in
            let result = Result { () throws -> (String, [FileEntry], String) in
                let channel = try site.open()
                defer { channel.close() }
                let target = try path ?? channel.home()
                let files = try channel.list(target)
                var free = ""
                if let ssh = site.ssh, target.hasPrefix("/"), target.isLine {
                    let text =
                        (try? ssh.execute("df -Pk " + target.shellQuoted + " | awk 'NR==2{print $4}'", timeout: 6).text
                            .clean) ?? ""
                    if let kb = Int64(text), kb > 0, kb < Int64.max / 1024 { free = bytes(kb * 1024) }
                }
                return (target, files, free)
            }
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, let session, job == self.serial, token == session.serial else { return }
                self.busy = false
                switch result {
                case .success(let tuple):
                    let sameFolder = self.path == tuple.0
                    self.path = tuple.0
                    self.homePaths[tabID] = (token, tuple.0)
                    self.remoteItems = tuple.1
                    self.free = tuple.2
                    if sameFolder {
                        self.remotePick.formIntersection(Set(tuple.1.map(\.path)))
                    } else {
                        self.remotePick = []
                        self.query = ""
                    }
                    if clicked && session.prefs.enabled("followFiles") && session.directory != tuple.0 {
                        self.changeDirectory(tuple.0)
                    }
                case .failure(let err): self.problem = err.localizedDescription
                }
                self.finishRemoteListing()
            }
        }
    }
    func changeDirectory(_ dir: String) {
        guard let tab = session, tab.readyForInput, !tab.nested, !tab.cwdUnverified,
            !desk.studio.windows.contains(where: { $0.sync && $0.marked.contains(tab.id) }),
            !tab.view.terminal.isCurrentBufferAlternate,
            dir.hasPrefix("/"), dir.isLine
        else {
            desk.message(L("终端正忙或当前主机不确定", "Terminal busy or destination unknown"))
            return
        }
        let prompt = tab.view.currentLine.clean
        if !prompt.matches(#"[#$%❯>]\s*$"#) {
            desk.message(L("无法确认命令行就绪，终端目录保持不变", "No ready shell prompt. Terminal directory unchanged."))
            return
        }
        tab.directory = nil
        tab.enter("cd -- " + dir.shellQuoted + " && " + DirectoryReport.printCWD)
    }
    func bookmark() {
        guard let id = session?.host?.id.uuidString, !path.isEmpty else { return }
        var list = bookmarks
        if list.contains(path) { list.removeAll { $0 == path } } else { list.append(path) }
        desk.store.update { $0.bookmarks[id] = list }
        objectWillChange.send()
    }
    func perform(_ work: @escaping (RemoteFS, RemoteSite) throws -> Void, after: (() -> Void)? = nil) {
        guard let site = endpoint, !busy, !desk.store.isLocked, bound == session?.serial else { return }
        let job = UUID()
        serial = job
        busy = true
        problem = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () throws -> Void in
                let channel = try site.open()
                defer { channel.close() }
                try work(channel, site)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, job == self.serial else { return }
                self.busy = false
                switch result {
                case .success: if let after { after() } else { self.load(self.path) }
                case .failure(let err): self.problem = err.localizedDescription
                }
            }
        }
    }
    func create(_ directory: Bool) {
        guard let name = Dialog.input(directory ? L("新建目录", "New folder") : L("新建文件", "New file"))?.clean,
            FileEntry.legalLeaf(name)
        else { return }
        let full = path.remoteAppending(name)
        perform { fs, _ in
            if directory {
                try fs.mkdir(full)
            } else {
                if try fs.stat(full) != nil { throw Failure(L("文件已存在", "Already exists")) }
                let file = Files.cache.appendingPathComponent(UUID().uuidString)
                try Files.write(Data(), to: file)
                defer { try? Files.fm.removeItem(at: file) }
                try fs.send(file, to: full, offset: 0, control: TransferControl())
            }
        }
    }
    func rename(_ item: FileEntry) {
        guard let value = Dialog.input(L("重命名", "Rename"), item.name)?.clean, FileEntry.legalLeaf(value),
            value != item.name
        else { return }
        perform { fs, _ in try fs.rename(item.path, to: item.path.remoteParent.remoteAppending(value), replace: false) }
    }
    func remove(_ files: [FileEntry]) {
        guard !files.isEmpty,
            Dialog.confirm(
                L("永久删除 \(files.count) 个远端项目？", "Permanently delete \(files.count) remote items?"),
                (session?.title ?? "") + "\n" + files.map(\.path).prefix(6).joined(separator: "\n") + "\n"
                    + L("包含子目录，删除后无法撤销。", "Includes subfolders. This cannot be undone."), L("永久删除", "Delete"))
        else { return }
        perform { fs, _ in
            for file in files {
                for item in try fs.walk(file).reversed() { try fs.remove(item) }
            }
        }
    }
    func archive(_ files: [FileEntry], extract: Bool) {
        guard !files.isEmpty, endpoint?.ssh != nil else { return }
        let folder = path
        let cmd: String
        if extract {
            guard files.count == 1, let first = files.first,
                first.name.hasSuffix(".tar.gz") || first.name.hasSuffix(".tgz") || first.name.hasSuffix(".tar")
            else {
                desk.message(L("请选择 tar、tar.gz 或 tgz 文件", "Select a .tar, .tar.gz or .tgz file"))
                return
            }
            guard
                Dialog.confirm(
                    L("解压到新的同名目录？", "Extract to a new directory?"),
                    L("仅解压来源可信的压缩文件。", "Extract trusted archives only.") + "\n" + first.path, L("解压", "Extract"))
            else { return }
            let dest = (first.path + ".unpacked").shellQuoted
            cmd = "mkdir -- " + dest + " && tar -xf " + first.path.shellQuoted + " -C " + dest
        } else {
            guard let name = Dialog.input(L("压缩文件名", "Archive name"), "archive.tar.gz"), FileEntry.legalLeaf(name)
            else { return }
            let dest = folder.remoteAppending(name).shellQuoted
            cmd =
                "cd " + folder.shellQuoted + " && test ! -e " + dest + " && tar -czf " + dest + " -- "
                + files.map { $0.name.shellQuoted }.joined(separator: " ")
        }
        perform { _, site in _ = try site.ssh?.execute(cmd, timeout: 900).checked() }
    }
    func copyRemote(_ items: [FileEntry], cut: Bool) {
        copied = items
        self.cut = cut
        Dialog.copy(items.map(\.path).joined(separator: "\n"))
        clipboardToken = NSPasteboard.general.changeCount
        desk.message(
            cut
                ? L("选择目标目录后点击移动到这里", "Choose destination and select Move here")
                : L("选择目标目录后点击粘贴", "Choose destination, then Paste"))
    }
    func pasteRemote() {
        guard !copied.isEmpty else { return }
        let items = copied
        let folder = path
        let moving = cut
        perform { fs, site in
            for item in items {
                let dest = folder.remoteAppending(item.name)
                guard item.path != dest, !dest.hasPrefix(item.path + "/"), try fs.stat(dest) == nil else {
                    throw Failure(L("目标已存在或位于源目录内", "Destination exists or is inside the source"))
                }
                if moving {
                    try fs.rename(item.path, to: dest, replace: false)
                } else if let ssh = site.ssh {
                    _ = try ssh.execute("cp -RP -- " + item.path.shellQuoted + " " + dest.shellQuoted, timeout: 1800)
                        .checked()
                } else {
                    for child in try fs.walk(item) {
                        let target = dest + String(child.path.dropFirst(item.path.count))
                        if child.directory {
                            try fs.mkdir(target)
                        } else if child.kind == .file {
                            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                            defer { try? Files.fm.removeItem(at: url) }
                            try fs.receive(child.path, to: url, size: child.size, offset: 0, control: TransferControl())
                            try fs.send(url, to: target, offset: 0, control: TransferControl())
                        } else {
                            throw Failure(L("不支持复制链接", "Cannot copy links"))
                        }
                    }
                }
            }
        } after: { [weak self] in
            self?.copied = []
            self?.load(folder)
        }
    }
    func download(_ items: [FileEntry], folder: URL) {
        guard let tab = session, let host = tab.host, !desk.store.isLocked, bound == tab.serial else {
            return
        }
        for file in items where FileEntry.legalLeaf(file.name) {
            let record = TransferRecord(
                hostID: host.id, title: tab.title, direction: .download, name: file.name, remote: file.path,
                local: folder.appendingPathComponent(file.name), scp: useSCP)
            desk.studio.transfers.add(record, session: tab)
        }
        showQueue = true
    }
}
extension Desk {
    func upload(_ urls: [URL], target: Session, directory: String?, scp: Bool = false, confirmed: Bool = false) {
        guard !urls.isEmpty, target.site != nil, target.live, let host = target.host else {
            message(L("请先建立文件连接", "Connect to a file server first"))
            return
        }
        guard let directory, directory.hasPrefix("/"), directory.isLine,
            !directory.split(separator: "/").contains(".."), confirmed || !target.nested || section == .files
        else {
            show(TransferPicker(desk: self, urls: urls, initial: target, remote: directory ?? "", batch: false))
            return
        }
        for url in urls {
            let task = TransferRecord(
                hostID: host.id, title: target.title, direction: .upload, name: url.lastPathComponent,
                remote: directory.remoteAppending(url.lastPathComponent), local: url, scp: scp)
            studio.transfers.add(task, session: target)
        }
        fileBrowser.showQueue = true
        message(L("已加入传输队列", "Queued") + " · " + target.title + " → " + directory)
    }
    func pickUpload(_ tab: Session) {
        let urls = Dialog.files(multiple: true, either: true)
        if !urls.isEmpty { reviewUpload(urls, to: tab) }
    }
    func fileMode(_ mode: String) {
        store.set("fileStyle", mode)
        if mode == "dual" {
            right = .none
            filesBelow = false
            activate(.files)
        } else {
            right = mode == "side" ? .files : .none
            filesBelow = mode == "bottom"
            activate(.terminal)
            fileBrowser.rebind(force: true)
        }
    }
    func openFiles() {
        if active?.hasTerminal == true, active?.host != nil { fileMode(prefs["fileStyle"]) } else { activate(.files) }
    }
}
