import AppKit
import CryptoKit
import SwiftUI

struct RemoteText {
    static let limit: Int64 = 4 * 1024 * 1024
    static func check(_ file: FileEntry) throws {
        guard file.kind == .file, file.size >= 0, file.size <= limit, FileEntry.legalLeaf(file.name) else {
            throw Failure(L("编辑器仅打开不超过 4 MB 的普通 UTF-8 文本文件。", "Open a regular UTF-8 text file up to 4 MB."))
        }
    }
    static func read(_ server: RemoteFS, _ path: String, cache: URL) throws -> Data {
        guard let item = try server.stat(path) else { throw Failure(L("远端文件已被删除", "Remote file removed")) }
        try check(item)
        try Files.ensure(cache)
        let file = cache.appendingPathComponent("read-" + UUID().uuidString)
        defer { try? Files.fm.removeItem(at: file) }
        try server.receive(path, to: file, size: item.size, offset: 0, control: TransferControl())
        let bytes = try Data(contentsOf: file)
        guard bytes.count == item.size, !bytes.contains(0), String(data: bytes, encoding: .utf8) != nil else {
            throw Failure(
                L("文件包含二进制数据、编码不支持或读取时发生变化。", "Binary data, unsupported encoding or file changed during read."))
        }
        return bytes
    }
    static func replace(_ server: RemoteFS, _ file: FileEntry, expected: Data, updated: Data, cache: URL, backup: Bool)
        throws -> String?
    {
        guard updated.count <= limit, !updated.contains(0), String(data: updated, encoding: .utf8) != nil else {
            throw Failure(L("请保存为小于 4 MB 的 UTF-8 文件", "Save a UTF-8 text file under 4 MB"))
        }
        let conflict = Failure(
            L(
                "远端内容已变化，未覆盖。请将草稿另存为本地文件，再重新打开远端版本。",
                "Remote content changed. Save a local copy before reopening the remote file."))
        let path = file.path
        guard try read(server, path, cache: cache) == expected, let before = try server.stat(path) else {
            throw conflict
        }
        let id = UUID().uuidString
        let local = cache.appendingPathComponent(id)
        let stage = path.remoteParent.remoteAppending(".xtp-edit-" + id)
        var backupPath: String?
        try Files.write(updated, to: local)
        defer { try? Files.fm.removeItem(at: local) }
        func stageFile(_ url: URL, _ target: String, _ content: Data) throws {
            guard try server.stat(target) == nil else { throw Failure(L("同名文件已存在", "File already exists")) }
            try server.send(url, to: target, offset: 0, control: TransferControl())
            if let mode = before.mode {
                let modeOnly = mode & 0o777
                if let new = try server.stat(target), new.mode.map({ $0 & 0o777 }) != modeOnly {
                    try server.permissions(target, mode: modeOnly, uid: nil, gid: nil)
                }
            }
            guard try read(server, target, cache: cache) == content else {
                throw Failure(L("写入校验失败", "Verification failed"))
            }
        }
        do {
            try stageFile(local, stage, updated)
            if let staged = try server.stat(stage), let oldOwner = before.owner, let oldGroup = before.group,
                let u = UInt32(oldOwner), let g = UInt32(oldGroup), staged.owner != oldOwner || staged.group != oldGroup
            {
                try server.permissions(stage, mode: nil, uid: u, gid: g)
            }
            if backup {
                let safe = String(file.name.prefix(50))
                let copy = path.remoteParent.remoteAppending(
                    safe + ".bak-" + Date().stamp("yyyyMMdd-HHmmss") + "-" + String(id.prefix(5)))
                try Files.write(expected, to: local)
                try stageFile(local, copy, expected)
                backupPath = copy
            }
            guard try read(server, path, cache: cache) == expected else { throw conflict }
            try server.rename(stage, to: path, replace: true)
        } catch {
            if let tmp = try? server.stat(stage), tmp.kind == .file { try? server.remove(tmp) }
            throw error
        }
        return backupPath
    }
    static func diff(_ old: Data, _ new: Data, _ folder: URL) throws -> String {
        let before = folder.appendingPathComponent("before-" + UUID().uuidString)
        let after = folder.appendingPathComponent("after-" + UUID().uuidString)
        defer {
            try? Files.fm.removeItem(at: before)
            try? Files.fm.removeItem(at: after)
        }
        try Files.write(old, to: before)
        try Files.write(new, to: after)
        let output = try Child.run("/usr/bin/diff", ["-u", before.path, after.path], timeout: 10, limit: 262144)
        guard output.code == 0 || output.code == 1, !output.timedOut else { throw Failure(output.errors) }
        return output.text.components(separatedBy: "\n").dropFirst(2).joined(separator: "\n")
            + (output.truncated ? L("\n[差异预览已截断]", "\n[Preview truncated]") : "")
    }
}
final class RemoteDocument: ObservableObject, Identifiable {
    let id = UUID()
    let token: EndpointToken
    let site: RemoteSite
    let file: FileEntry
    let cache: URL
    let title: String
    weak var tab: Session?
    weak var browser: Browser?
    @Published var original: String
    @Published var draft: String
    @Published var difference = ""
    @Published var busy = false
    @Published var error = ""
    @Published var info = ""
    @Published var external = false
    @Published var automatic = false
    private var timer: Timer?
    private var last: Data?
    var address: URL { cache.appendingPathComponent("Editable").appendingPathComponent(file.name) }
    var dirty: Bool { !draft.utf8.elementsEqual(original.utf8) }
    var valid: Bool { tab?.serial == token && tab?.live == true && tab?.desk?.store.isLocked == false }
    init(_ browser: Browser, _ session: Session, _ site: RemoteSite, _ entry: FileEntry, _ data: Data, _ cache: URL) {
        self.browser = browser
        self.tab = session
        self.site = site
        self.file = entry
        self.cache = cache
        self.token = session.serial
        self.title = session.title + " · " + entry.name
        self.original = data.string
        self.draft = data.string
        automatic = session.prefs.enabled("editAuto")
    }
    func openExternal() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else { return }
        let option = Dialog.pick(
            L("选择外部编辑器", "Choose an editor"), file.path, [L("取消", "Cancel"), "TextEdit", L("选择应用…", "Other…")])
        var app = url
        if option == 2 {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            guard panel.runModal() == .OK, let editor = panel.url else { return }
            app = editor
        } else if option != 1 {
            return
        }
        do {
            if !external {
                try Files.write(draft.utf8Data, to: address)
                last = draft.utf8Data
            }
            external = true
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([address], withApplicationAt: app, configuration: config) { [weak self] _, e in
                if let e {
                    DispatchQueue.main.async {
                        self?.error = e.localizedDescription
                        self?.external = false
                    }
                }
            }
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in self?.poll() }
        } catch { self.error = error.localizedDescription }
    }
    func poll() {
        guard external, !busy, valid else { return }
        do {
            let entry = try FileEntry.local(address)
            try RemoteText.check(entry)
            if let date = entry.date, Date().timeIntervalSince(date) < 0.8 { return }
            let bytes = try Data(contentsOf: address)
            if last == bytes { return }
            guard let text = String(data: bytes, encoding: .utf8), !bytes.contains(0) else {
                throw Failure(L("请保存为 UTF-8 纯文本。", "Save as plain UTF-8."))
            }
            last = bytes
            draft = text
            difference = ""
            if automatic && dirty {
                if tab?.prefs.enabled("editCompare") == true { preview() } else { upload() }
            } else {
                info = L("外部编辑已更新，请点击保存到远端。", "External copy updated. Save to remote when ready.")
            }
        } catch { self.error = error.localizedDescription }
    }
    func preview() {
        guard dirty, !busy else { return }
        do {
            difference = try RemoteText.diff(original.utf8Data, draft.utf8Data, cache)
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    func save() {
        if tab?.prefs.enabled("editCompare") == true && difference.isEmpty {
            preview()
            return
        }
        upload()
    }
    func upload() {
        guard !busy, valid, dirty else {
            if !valid { error = L("原连接已断开，请另存草稿。", "Original connection closed. Save a copy.") }
            return
        }
        let old = original.utf8Data
        let new = draft.utf8Data
        let shouldBackUp = tab?.prefs.enabled("editBackup") == true
        let site = site
        let path = file
        let cache = cache
        busy = true
        error = ""
        info = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                let copy = try await offMain {
                    let fs = try site.open()
                    defer { fs.close() }
                    return try RemoteText.replace(
                        fs, path, expected: old, updated: new, cache: cache, backup: shouldBackUp)
                }
                original = new.string
                difference = ""
                info = L("已保存并校验", "Saved and verified") + (copy.map { "  ·  " + L("备份 ", "Backup ") + $0 } ?? "")
                if browser?.session?.serial == token, let dir = browser?.path, !dir.isEmpty { browser?.load(dir) }
                tab?.stream?.record("files", "Edit · " + path.path)
            } catch {
                self.error = error.localizedDescription
                automatic = false
            }
        }
    }
    func export() {
        if let url = Dialog.destination(file.name) {
            do {
                try Files.write(draft.utf8Data, to: url)
                info = url.path
            } catch { self.error = error.localizedDescription }
        }
    }
    func finish() {
        timer?.invalidate()
        timer = nil
        try? Files.fm.removeItem(at: cache)
        browser?.edits.removeAll { $0.id == id }
    }
    deinit { timer?.invalidate() }
}
extension Browser {
    func edit(_ file: FileEntry, external: Bool = false) {
        guard let tab = session, let site = endpoint, !busy else { return }
        if let existing = edits.first(where: { $0.token == tab.serial && $0.file.path == file.path }) {
            desk.show(DocumentSheet(desk: desk, doc: existing))
            return
        }
        let token = tab.serial
        let dir = Files.cache.appendingPathComponent("Edit-" + UUID().uuidString)
        busy = true
        problem = nil
        Task { @MainActor [weak self] in
            do {
                let data = try await offMain {
                    try RemoteText.check(file)
                    let fs = try site.open()
                    defer { fs.close() }
                    return try RemoteText.read(fs, file.path, cache: dir)
                }
                guard let self, self.session?.serial == token, !self.desk.store.isLocked else {
                    try? Files.fm.removeItem(at: dir)
                    return
                }
                self.busy = false
                let doc = RemoteDocument(self, tab, site, file, data, dir)
                self.edits.append(doc)
                self.desk.show(DocumentSheet(desk: self.desk, doc: doc))
                if external { DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { doc.openExternal() } }
            } catch {
                self?.busy = false
                self?.problem = error.localizedDescription
                try? Files.fm.removeItem(at: dir)
            }
        }
    }
    func properties(_ entry: FileEntry) {
        desk.show(
            PropertiesView(
                browser: self, item: entry, mode: entry.perm == "—" ? "" : entry.perm, uid: entry.owner ?? "",
                gid: entry.group ?? ""))
    }
}
struct DocumentSheet: View {
    let desk: Desk
    @ObservedObject var doc: RemoteDocument
    @Environment(\.dismiss) var dismiss
    var body: some View {
        SheetShell(doc.title, "square.and.pencil", width: 842) {
            HStack {
                Text(doc.file.path).textSelection(.enabled).lineLimit(1).truncationMode(.middle).font(
                    .system(size: 12, design: .monospaced)
                ).foregroundStyle(Color.muted)
                Spacer()
                if doc.dirty { Text(L("未保存", "Edited")).font(.caption).foregroundStyle(Color.hot) }
                if doc.busy { ProgressView().controlSize(.small) }
                if doc.external { Toggle(L("保存后自动上传", "Auto upload"), isOn: $doc.automatic).controlSize(.small) }
            }
            if doc.external {
                Hint(
                    doc.automatic && desk.prefs.enabled("editCompare")
                        ? L(
                            "监听外部文件的保存操作。差异预览开启时，需要在此确认上传。",
                            "Watching external saves. Confirm the diff here before uploading.")
                        : L(
                            "正在监听外部编辑器。关闭编辑前，请先保存并关闭外部文件。",
                            "Watching external edits. Save and close the external copy first."))
            }
            Group {
                if !doc.difference.isEmpty {
                    CodePad(text: .constant(doc.difference), editable: false)
                } else {
                    ScriptField(source: $doc.draft).disabled(doc.busy || doc.external)
                }
            }.frame(height: min(430, max(190, (NSScreen.main?.visibleFrame.height ?? 800) - 385)))
            if !doc.error.isEmpty {
                Hint(doc.error, warning: true)
            } else if !doc.info.isEmpty {
                Text(doc.info).textSelection(.enabled).foregroundStyle(Color.ice).font(.caption)
            } else {
                Text(L("点右上角可暂时收起，草稿保留在文件面板。", "Use × to keep the draft in the file pane.")).font(.caption)
                    .foregroundStyle(Color.muted)
            }
        } actions: {
            Button(L("另存本地", "Save locally")) { doc.export() }.buttonStyle(IceButton(compact: true))
            Button(L("外部编辑…", "Open externally…")) { doc.openExternal() }.buttonStyle(IceButton(compact: true))
                .disabled(doc.busy)
            if !doc.dirty { Button(L("完成", "Done")) { close() }.buttonStyle(.plain) }
            Spacer()
            if doc.dirty {
                Button(L("放弃草稿", "Discard")) { close() }.buttonStyle(.plain).foregroundStyle(Color.bad).disabled(
                    doc.busy)
            }
            if !doc.difference.isEmpty {
                Button(L("返回编辑", "Back")) { doc.difference = "" }.buttonStyle(IceButton())
            } else if !desk.prefs.enabled("editCompare") {
                Button(L("查看差异", "Compare")) { doc.preview() }.buttonStyle(IceButton()).disabled(!doc.dirty)
            }
            Button(
                doc.difference.isEmpty && desk.prefs.enabled("editCompare")
                    ? L("对比并保存", "Review & save") : L("保存到远端", "Save to remote")
            ) { doc.save() }.buttonStyle(IceButton(primary: true)).keyboardShortcut("s", modifiers: .command).disabled(
                !doc.dirty || doc.busy)
        }
    }
    func close() {
        guard !doc.busy else { return }
        if doc.dirty || doc.external {
            guard
                Dialog.confirm(
                    L("结束编辑？", "Finish editing?"),
                    L("此操作会移除临时副本，尚未上传的修改将丢失。", "The temporary copy will be removed. Unsaved changes will be lost."),
                    L("结束编辑", "Finish"))
            else { return }
        }
        dismiss()
        doc.finish()
    }
}
struct PropertiesView: View {
    @ObservedObject var browser: Browser
    let item: FileEntry
    @Local var mode: String
    @Local var uid: String
    @Local var gid: String
    @Local var error = ""
    @Environment(\.dismiss) var dismiss
    var body: some View {
        SheetShell(item.name, "info.circle") {
            Text(item.path).textSelection(.enabled).foregroundStyle(Color.ice)
            Text(item.sizeLabel + "  ·  " + (item.date?.stamp() ?? "—"))
            HStack {
                EditField(L("权限（八进制）", "Mode (octal)"), $mode, "644")
                EditField("UID", $uid).disabled(browser.endpoint?.ssh == nil)
                EditField("GID", $gid).disabled(browser.endpoint?.ssh == nil)
            }
            if !error.isEmpty { Text(error).foregroundStyle(Color.bad) }
        } actions: {
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button(L("应用", "Apply")) { commit() }.buttonStyle(IceButton(primary: true)).disabled(item.kind == .link)
        }
    }
    func commit() {
        let change = uid != item.owner ?? "" || gid != item.group ?? ""
        let perm = UInt32(mode, radix: 8)
        if !mode.isEmpty && (perm == nil || !mode.matches(#"^[0-7]{3,4}$"#)) {
            error = L("请输入 3 至 4 位八进制权限", "Use 3 or 4 octal digits")
            return
        }
        if change && (UInt32(uid) == nil || UInt32(gid) == nil) {
            error = L("UID 和 GID 须为数字", "Use numeric UID and GID")
            return
        }
        if change || (perm != nil && mode != item.perm) {
            let owner = change ? UInt32(uid) : nil
            let group = change ? UInt32(gid) : nil
            if Dialog.confirm(
                L("更新文件属性？", "Change attributes?"), item.path + "\n" + mode + "  " + uid + ":" + gid, L("应用", "Apply"))
            {
                browser.perform { fs, _ in try fs.permissions(item.path, mode: perm, uid: owner, gid: group) }
            } else {
                return
            }
        }
        dismiss()
    }
}
