import AppKit
import Foundation

extension TransferEngine {
    func performZmodem() throws -> TransferReport {
        let remote = request.remote
        let local = request.local
        let name = request.name
        guard let ssh = site.ssh, ssh.connected, remote.hasPrefix("/"), remote.isLine,
            !remote.split(separator: "/").contains(".."), FileEntry.legalLeaf(name),
            name == remote.leaf, name == local.lastPathComponent
        else { throw ZFormat.invalid }
        let sending = request.direction == .upload
        let command =
            "cd " + remote.remoteParent.shellQuoted + " && exec "
            + (sending ? "rz -b -p -q" : "sz -b -q -- " + name.shellQuoted)
        let process = Child.make(Child.ssh, ssh.channel(["-T"], command: command))
        let batch = ZBatch()
        control.reset()
        batch.control = control
        var total: Int64 = 0
        batch.progress = { _, _, size in
            if total != size {
                total = size
                progress(size, true)
            }
        }
        let files = try batch.run(
            process, send: sending ? [local] : [], receive: sending ? nil : local.deletingLastPathComponent(),
            expected: name)
        return TransferReport(
            files: files.count, total: total, finalPath: sending ? remote : local.path, frameCheck: true)
    }
}

extension Desk {
    func zmodem(_ tab: Session, upload: Bool) {
        guard tab.live, let host = tab.displayHost, tab.master != nil, !store.isLocked else { return }
        let token = tab.serial
        let initial = fileBrowser.selection.first(where: { $0.kind == .file })?.path
        let folder = (section == .files ? fileBrowser.path.nilIfEmpty : nil) ?? tab.uploadFolder ?? fileBrowser.path
        let info =
            L("通过独立 SSH 通道连接 ", "Use a separate SSH channel to ") + host.address
            + L(
                "。远端需有 rz / sz。仅收发小于 4 GiB 的普通文件，同名时保留原件。",
                ". The host needs rz / sz. Regular files under 4 GiB. Existing files are protected.")
        var urls = [URL]()
        if upload {
            urls = Dialog.files(multiple: true)
            if urls.isEmpty { return }
        }
        let title =
            upload
            ? L("Zmodem · 远端目标目录", "Zmodem · Remote destination folder")
            : L("Zmodem · 远端文件路径", "Zmodem · Remote file path")
        let start = upload ? folder : (initial ?? (folder.isEmpty ? "" : folder.remoteAppending("")))
        guard
            let path = Dialog.input(title, start, hint: upload ? "/var/tmp" : "/var/tmp/example.txt", detail: info)?
                .clean
        else { return }
        guard path.first == "/", path.isLine, !path.split(separator: "/").contains(".."),
            upload || (!path.hasSuffix("/") && FileEntry.legalLeaf(path.leaf))
        else {
            message(L("请输入远端绝对路径", "Enter an absolute remote path"))
            return
        }
        if !upload {
            guard let local = Dialog.files(folders: true).first else { return }
            urls = [local.appendingPathComponent(path.leaf)]
        }
        guard tab.serial == token, tab.live, !store.isLocked else {
            message(L("连接已变化，请重新选择", "The connection changed. Select again."))
            return
        }
        for url in urls {
            let record = TransferRecord(
                hostID: host.id, title: tab.title, direction: upload ? .upload : .download, name: url.lastPathComponent,
                remote: upload ? path.remoteAppending(url.lastPathComponent) : path, local: url, zmodem: true)
            studio.transfers.add(record, session: tab)
        }
        fileBrowser.showQueue = true
        message(L("Zmodem 已加入传输队列", "Zmodem transfer queued") + " · " + tab.title + " · " + path)
    }
}
