import Foundation

enum UpdateProtection {
    /// The updater may replace the entire .app, including anything stored under it.
    static func checkLocations(app: URL, data: [URL]) throws {
        let appPath = app.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        for location in data {
            let path = location.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
            if path == appPath || path.hasPrefix(appPath + "/") {
                throw Failure(L("数据目录位于应用包内，请先移至包外。", "Move user data outside the app bundle before updating."))
            }
        }
    }

    /// Use the existing verified, device-encrypted archive format. No writes to live profile files.
    @discardableResult
    static func checkpoint(store: Catalog, history: [HistoryItem]) throws -> URL {
        guard store.canSave else { throw Failure(L("请先解锁资料库。", "Unlock the library before updating.")) }
        let key = store.secrets.logKey
        let snapshot = try Snapshot.capture(
            store.data, secrets: store.secrets, parts: ArchivePart.portable.union([.credentials, .history]),
            history: history, source: "recovery")
        let recovery = try Files.inside(store.root, "Recovery")
        try Files.ensure(recovery)
        let destination = try Files.inside(
            store.root, "Recovery/BeforeUpdate-\(UpdateVersion.current)-\(UUID().uuidString).xtp")
        try ArchiveFile.write(snapshot, logKey: key, protection: .device(key), url: destination)
        return destination
    }
}

extension Studio {
    /// Called at download, at the install decision, and again during application shutdown.
    func checkUpdateSafety() throws {
        guard store.canSave else { throw Failure(L("请先解锁资料库。", "Unlock the library before updating.")) }
        guard !allSessions.contains(where: { $0.state.live }), tunnels.isEmpty, connections.operationCount == 0 else {
            throw Failure(L("请先断开终端连接并关闭隧道，再安装更新。", "Disconnect active terminals and tunnels before updating."))
        }
        guard !transfers.active, transfers.pool.operationCount == 0, tasks.operationCount == 0, !archives.busy,
            !windows.contains(where: { desk in
                desk.fileBrowser.busy || desk.fileBrowser.localBusy
                    || desk.results.contains { $0.status == .queued || $0.status == .running }
            })
        else {
            throw Failure(L("请等传输、命令和备份任务完成后再安装。", "Wait for transfers, commands and backups to finish."))
        }
        guard
            !windows.contains(where: { desk in
                desk.modal != nil || desk.window?.attachedSheet != nil
                    || desk.fileBrowser.edits.contains { $0.dirty || $0.busy || $0.external }
            })
        else {
            throw Failure(L("请先保存编辑内容并关闭对话框。", "Save your edits and close open dialogs before updating."))
        }
        let locations = [
            store.root, archives.backupRoot, archives.syncFolder, journal.root,
            store.root.appendingPathComponent("Backgrounds"), archives.recoveryRoot,
        ]
        try UpdateProtection.checkLocations(app: Bundle.main.bundleURL, data: locations.compactMap { $0 })
    }
}
