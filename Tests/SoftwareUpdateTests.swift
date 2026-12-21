import AppKit
import Testing

@testable import XTermPro

private func releaseMetadata(_ tag: String, draft: Bool = false, beta: Bool = false, feed: Bool = true) throws -> Data {
    var assets: [[String: Any]] = [["name": "XTerm-Pro-universal.zip", "state": "uploaded", "size": 12345]]
    if feed { assets.append(["name": "appcast.xml", "state": "uploaded", "size": 456]) }
    return try JSONSerialization.data(withJSONObject: [
        "tag_name": tag, "draft": draft, "prerelease": beta, "assets": assets, "html_url": "https://example.invalid/",
    ])
}

@Test func updateUsesStableNewerReleasesOnly() throws {
    let old = try #require(UpdateVersion("1.0.2"))
    let next = try #require(UpdateVersion("1.0.10"))
    let missing = try releaseMetadata("v1.0.2", feed: false)
    #expect(try ReleaseLookup.decode(missing, current: "1.0.5") == .ahead(old))
    #expect(try ReleaseLookup.decode(missing, current: "1.0.2") == .current)
    #expect(try ReleaseLookup.decode(missing, current: "1.0.1") == .incomplete(old))
    let result = try ReleaseLookup.decode(releaseMetadata("v1.0.10"), current: "1.0.9")
    #expect(result == .available(UpdateRelease(version: next, size: 12345)))
    for tag in ["1.0.6", "v1.02.0", "v1.2", "v1.0.7-beta", "v2.-1.0", "v2.0.0/..", "v2.0.0\n", "v2.0.+1"] {
        let data = try releaseMetadata(tag)
        #expect(throws: Failure.self) { try ReleaseLookup.decode(data) }
    }
    for data in try [releaseMetadata("v2.0.0", draft: true), releaseMetadata("v2.0.0", beta: true), Data()] {
        #expect(throws: Failure.self) { try ReleaseLookup.decode(data) }
    }
    #expect(
        ReleaseLookup.request.url?.absoluteString
            == "https://api.github.com/repos/unsafecoffee/XTermPro/releases/latest")
    #expect(ReleaseLookup.request.httpBody == nil)
    #expect(ReleaseLookup.request.value(forHTTPHeaderField: "Authorization") == nil)
}

@Test func updatePinsReleaseTagPackageAndBuild() throws {
    let version = try #require(UpdateVersion("1.0.6"))
    let choice = UpdateRelease(version: version, size: 12345)
    let base = "https://github.com/unsafecoffee/XTermPro/releases/download/v1.0.6/"
    let archive = base + "XTerm-Pro-universal.zip"
    #expect(choice.feed == base + "appcast.xml")
    func accepts(_ url: String, build: String = "106", display: String = "1.0.6", size: UInt64 = 12345) -> Bool {
        choice.matches(version: display, build: build, installedBuild: "105", url: URL(string: url), length: size)
    }
    #expect(accepts(archive))
    #expect(!accepts(archive, build: "105"))
    #expect(!accepts(archive, build: "104"))
    #expect(!accepts(archive, display: "1.0.7"))
    #expect(!accepts(archive, size: 12346))
    #expect(!accepts(base + "XTerm-Pro-source.zip"))
    #expect(!accepts(archive.replacingOccurrences(of: "github.com", with: "example.invalid")))
    #expect(!accepts(archive + "?url=other"))
}

@Test @MainActor func updateScheduleAndSparkleHooks() throws {
    let root = try temporary()
    let suite = "XTermPro.UpdateTests." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer {
        prefs.removePersistentDomain(forName: suite)
        try? Files.fm.removeItem(at: root)
    }
    let studio = Studio(store: Catalog(root: root))
    let model = SoftwareUpdates(studio: studio, defaults: prefs)
    for name in [
        "updater:mayPerformUpdateCheck:error:", "feedURLStringForUpdater:",
        "updater:shouldProceedWithUpdate:updateCheck:error:", "updaterShouldRelaunchApplication:",
        "updater:didFinishUpdateCycleForUpdateCheck:error:",
    ] {
        #expect(model.responds(to: NSSelectorFromString(name)), "\(name)")
    }
    let now = Date()
    #expect(!model.due(at: now))
    model.automatic = true
    #expect(model.due(at: now))
    prefs.set(now, forKey: "XTP.LastReleaseCheck")
    let reopened = SoftwareUpdates(studio: studio, defaults: prefs)
    #expect(!reopened.due(at: now.addingTimeInterval(86399)))
    #expect(reopened.due(at: now.addingTimeInterval(86401)))
    reopened.automatic = false
    #expect(!reopened.due(at: now.addingTimeInterval(172800)))
    #expect(SettingsID.about.contains("检查更新") && SettingsID.about.contains("updates"))
}

@Test @MainActor func updateDefersDuringActiveWork() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    defer { studio.windows.removeAll() }
    try studio.checkUpdateSafety()
    let tab = Session(desk: desk, item: Host(host: "test.invalid"))
    desk.tabs = [tab]
    for state in [SessionState.connecting, .authenticating, .waiting, .online] {
        tab.state = state
        #expect(throws: Failure.self) { try studio.checkUpdateSafety() }
    }
    tab.state = .offline
    try studio.checkUpdateSafety()
    studio.tunnels[UUID()] = tab.serial
    #expect(throws: Failure.self) { try studio.checkUpdateSafety() }
    studio.tunnels.removeAll()
    let transfer = TransferRecord(
        hostID: UUID(), title: "test", direction: .upload, name: "file", remote: "/test", local: root, status: .paused)
    studio.transfers.list = [TransferJob(transfer)]
    #expect(throws: Failure.self) { try studio.checkUpdateSafety() }
    studio.transfers.list = []
    desk.results = [BatchResult(tab, "echo test")]
    #expect(throws: Failure.self) { try studio.checkUpdateSafety() }
    desk.results = []
    studio.archives.busy = true
    #expect(throws: Failure.self) { try studio.checkUpdateSafety() }
    studio.archives.busy = false
    try studio.checkUpdateSafety()
}

@Test func updateRejectsEmbeddedDataAndMissingRecoveryStorage() throws {
    let base = try temporary()
    defer { try? Files.fm.removeItem(at: base) }
    let app = base.appendingPathComponent("App.app")
    let subfolder = app.appendingPathComponent("Contents")
    try Files.ensure(subfolder)
    let alias = base.appendingPathComponent("alias")
    try Files.fm.createSymbolicLink(at: alias, withDestinationURL: subfolder)
    for folder in [app, subfolder, alias] {
        #expect(throws: Failure.self) { try UpdateProtection.checkLocations(app: app, data: [folder]) }
    }
    try UpdateProtection.checkLocations(app: app, data: [base.appendingPathComponent("App.app-data")])
    let store = Catalog(root: base.appendingPathComponent("Profile"))
    let library = store.root.appendingPathComponent("Library.xtdata")
    let original = try Data(contentsOf: library)
    let path = store.root.appendingPathComponent("Recovery")
    try Files.write("existing file".utf8Data, to: path)
    #expect(throws: (any Error).self) { try UpdateProtection.checkpoint(store: store, history: []) }
    #expect(try Data(contentsOf: library) == original)
    #expect(try Data(contentsOf: path) == "existing file".utf8Data)
}

private func existingProfileFiles(_ root: URL) throws -> [URL: Data] {
    let walk = try #require(Files.fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
    var original = [URL: Data]()
    for case let file as URL in walk where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
        original[file] = try Data(contentsOf: file)
    }
    return original
}

@Test @MainActor func updatePreservesEntireExistingProfile() async throws {
    let base = try temporary()
    defer { try? Files.fm.removeItem(at: base) }
    let root = base.appendingPathComponent("Application Support/XTerm Pro")
    let store = Catalog(root: root)
    let sharedPassword = UUID().uuidString
    let individualPassword = UUID().uuidString
    let account = Credential(name: "Shared", login: Login(user: "ops", method: .password, remember: true))
    let host = Host(host: "fixture.invalid", login: Login(user: "ops", method: .password, remember: true))
    try #require(store.saveCredential(account, password: sharedPassword, makeDefault: true))
    try #require(store.saveHost(host, password: individualPassword))
    let group = Folder(name: "Fixtures")
    let tab = SavedTab(hostID: host.id, customName: "Important", pinned: true, color: "")
    let layout = Layout(name: "My layout", tabs: [tab], style: .single, panes: [0])
    try #require(
        store.update { data in
            data.folders = [group]
            data.hosts += (1...499).map {
                Host(host: "fixture-\($0).invalid", folder: group.id, credential: account.id)
            }
            data.lastWindows = [layout]
            data.workspaces = [layout]
            data.preferences["theme"] = "light"
            data.preferences["log.encrypt"] = "1"
        })
    let image = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Docs/Images/icon.png")
    try await store.chooseWallpaper(image)
    let imageID = try #require(store.prefs.wallpaperID)
    let studio = Studio(store: store)
    studio.windows = [Desk(studio)]
    defer { studio.windows.removeAll() }
    let journal = studio.journal
    let log = LogStream(journal, host, id: UUID())
    log.record("output", "fixture log\n", display: true)
    log.stop()
    journal.remember("echo fixture", host: host)
    journal.queue.sync {}
    let transfer = TransferRecord(
        hostID: host.id, title: "test", direction: .download, name: "report", remote: "/test", local: root,
        status: .done)
    studio.transfers.list = [TransferJob(transfer)]
    try #require(studio.transfers.db.deletingLastPathComponent().path == root.path)
    studio.transfers.persist()
    let oldBackup = root.appendingPathComponent("Recovery/Older.xtp")
    try Files.write("old".utf8Data, to: oldBackup)
    let original = try existingProfileFiles(root)
    let names = Set(original.keys.map(\.lastPathComponent))
    #expect(
        names.isSuperset(of: [
            "Library.xtdata", ".device", "History.xtdata", "Transfers.xtdata", "Older.xtp", imageID.uuidString + ".png",
        ]))
    #expect(names.contains { $0.hasSuffix(".xtlog") })
    let initial = try studio.updates.ensureRecovery()
    #expect(!studio.updates.isRestarting)
    let point = try studio.updates.ensureRecovery(restarting: true)
    #expect(point == initial)
    #expect(studio.applicationShouldTerminate(.shared) == .terminateNow)
    let encrypted = try Data(contentsOf: point)
    #expect(!encrypted.string.contains(individualPassword))
    #expect(!encrypted.string.contains(sharedPassword))
    #expect(!encrypted.string.contains("fixture.invalid"))
    #expect(try ArchiveFile.kind(point) == 2)
    let after = Catalog(root: root)
    let recovery = try ArchiveReader(url: point, protection: .device(after.secrets.logKey)).snapshot
    #expect(recovery.library.hosts.count == 500)
    #expect(recovery.passwords?[host.id.uuidString] == individualPassword)
    #expect(recovery.passwords?[account.id.uuidString] == sharedPassword)
    #expect(recovery.history?.first?.command == "echo fixture")
    #expect(after.data.hosts.count == 500)
    #expect(after.data.lastWindows == [layout])
    #expect(after.prefs["theme"] == "light")
    #expect(after.prefs.wallpaperID == imageID && after.wallpaper != nil)
    #expect(try after.resolve(after.data.hosts[0]).password == individualPassword)
    #expect(try after.resolve(after.data.hosts[499]).password == sharedPassword)
    #expect(Journal(after).history.first?.command == "echo fixture")
    let loaded = Studio(store: after)
    loaded.transfers.load(after.secrets.logKey)
    #expect(loaded.transfers.list.first?.record.id == transfer.id)
    for (path, originalBytes) in original {
        #expect(try Data(contentsOf: path) == originalBytes, "Changed \(path.lastPathComponent)")
    }
}

@Test @MainActor func updateRespectsLocksAndChangesWhileDownloading() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let master = UUID().uuidString
    let store = Catalog(root: root)
    let marker = store.secrets.logKey
    try store.changeMaster(old: "", new: master)
    let studio = Studio(store: store)
    store.onLibraryUpdate = nil
    store.lock()
    #expect(throws: Failure.self) { try studio.updates.ensureRecovery() }
    #expect(!Files.fm.fileExists(atPath: studio.archives.recoveryRoot.path))
    try store.unlock(master)
    let beforeEdit = try studio.updates.ensureRecovery()
    store.set("theme", "light")
    let edited = try studio.updates.ensureRecovery()
    #expect(edited != beforeEdit)
    try Data("unexpected".utf8).write(to: edited)
    let copy = try studio.updates.ensureRecovery(restarting: true)
    #expect(copy != edited)
    studio.archives.busy = true
    #expect(studio.applicationShouldTerminate(.shared) == .terminateCancel)
    #expect(!studio.updates.isRestarting)
    let reopened = Catalog(root: root)
    #expect(reopened.isLocked && reopened.needsUnlock)
    try reopened.unlock(master)
    #expect(reopened.secrets.logKey == marker)
    #expect(!Files.fm.fileExists(atPath: root.appendingPathComponent(".device").path))
    _ = try ArchiveReader(url: copy, protection: .device(reopened.secrets.logKey))
}
