import Foundation
import Testing

@testable import XTermPro

@MainActor
private func editSettings(_ store: Catalog) -> SettingsDraft {
    SettingsDraft(store: store, automatic: false, openAtLogin: false)
}

@MainActor
private func finishSettings(_ draft: SettingsDraft) throws {
    try draft.commit(
        setLogin: { _ in Issue.record("Unexpected login item change") },
        setAutomatic: { _ in Issue.record("Unexpected update preference change") })
}

@Test @MainActor func settingsCancelDiscardsEveryPaneWithoutSaving() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    store.set("fontSize", "25")
    store.set("monitor", "1")
    let url = root.appendingPathComponent("Library.xtdata")
    let before = try Data(contentsOf: url)
    let saved = store.data
    let draft = editSettings(store)
    draft.reset(nil)
    draft.choice("theme").wrappedValue = "light"
    draft.flag("rememberPassword").wrappedValue = false
    draft.set("key.new", "cmd+opt+n")
    draft.set("fixedPath", "/test")
    draft.set("log.path", root.path)
    draft.set("storage", "folder")
    draft.set("sync.path", root.path)
    draft.set("backup.frequency", "weekly")
    draft.backupPassword = UUID().uuidString
    draft.openAtLogin = true
    draft.automatic = true
    #expect(draft.hasChanges)
    #expect(store.data == saved)
    #expect(try Data(contentsOf: url) == before)
    draft.close()
    #expect(throws: CancellationError.self) { try finishSettings(draft) }
    #expect(try Data(contentsOf: url) == before)
    let reopened = Catalog(root: root)
    #expect(editSettings(reopened).prefs == saved.preferences)
    #expect(reopened.secrets.backupPassword == nil)
    #expect(!Files.fm.fileExists(atPath: root.appendingPathComponent("XTerm Pro").path))
}

@Test @MainActor func settingsDoneMergesWithLatestSessionsAndOtherWindows() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    store.set("fontSize", "24")
    let draft = editSettings(store)
    draft.reset(SettingsID.terminal.keys)
    draft.set("theme", "light")
    draft.flag("rememberPassword").wrappedValue = false
    draft.choice("redact").wrappedValue = "one,two"
    draft.set("key.new", "cmd+opt+n")
    draft.automatic = true
    draft.openAtLogin = true
    let host = Host(host: "fixture.invalid")
    let secret = UUID().uuidString
    #expect(
        store.change { data, secrets in
            data.hosts.append(host)
            data.preferences["monitor"] = "1"
            data.preferences["composerHeight"] = "89"
            secrets[host.id] = secret
            secrets.backupPassword = secret
        })
    var writes = 0
    store.onLibraryUpdate = { _, _ in writes += 1 }
    var logins = [Bool]()
    var updateChecks = [Bool]()
    try draft.commit(setLogin: { logins.append($0) }, setAutomatic: { updateChecks.append($0) })
    #expect(logins == [true] && updateChecks == [true])
    #expect(writes == 1)
    let reopened = Catalog(root: root)
    #expect(reopened.prefs.values["fontSize"] == nil)
    #expect(reopened.prefs["theme"] == "light" && !reopened.prefs.enabled("rememberPassword"))
    #expect(reopened.prefs["redact"] == "one,two" && reopened.prefs["key.new"] == "cmd+opt+n")
    #expect(reopened.prefs["composerHeight"] == "89" && reopened.prefs.enabled("monitor"))
    #expect(reopened.data.hosts == [host] && reopened.secrets[host.id] == secret)
    #expect(reopened.secrets.backupPassword == secret)
}

@Test @MainActor func settingsRevertedChangesAndConflictsDoNotRewriteTheLibrary() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let initial = store.data.revision
    let draft = editSettings(store)
    draft.flag("background").wrappedValue = true
    draft.flag("background").wrappedValue = false
    draft.set("theme", "light")
    draft.set("theme", "dark")
    #expect(!draft.hasChanges)
    try finishSettings(draft)
    #expect(store.data.revision == initial)
    let next = editSettings(store)
    next.set("fontSize", "18")
    next.set("theme", "light")
    store.set("fontSize", "21")
    let updated = store.data
    #expect(throws: Failure.self) { try finishSettings(next) }
    #expect(store.data == updated && next.hasChanges)
    next.close()
    #expect(Catalog(root: root).data == updated)
}

@Test @MainActor func settingsWallpaperLivesInDraftUntilDone() async throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let source = try #require(WallpaperPreset.forest.url)
    try await store.chooseWallpaper(source)
    let original = try #require(store.prefs.wallpaperID)
    let file = TerminalWallpaper.file(original, in: root)
    let bytes = try Data(contentsOf: file)
    let discard = editSettings(store)
    discard.removeWallpaper()
    #expect(discard.wallpaper == nil && store.wallpaper != nil)
    try await discard.chooseWallpaper(source)
    let ignored = try #require(discard.prefs.wallpaperID)
    discard.close()
    #expect(try Data(contentsOf: file) == bytes)
    #expect(!Files.fm.fileExists(atPath: TerminalWallpaper.file(ignored, in: root).path))
    let draft = editSettings(store)
    try await draft.chooseWallpaper(source)
    let replacement = try #require(draft.prefs.wallpaperID)
    let newFile = TerminalWallpaper.file(replacement, in: root)
    try await draft.selectWallpaper(.preset(.dunes))
    try await draft.selectWallpaper(.custom(replacement))
    #expect(draft.wallpaper != nil && !Files.fm.fileExists(atPath: newFile.path))
    try await draft.selectWallpaper(.preset(.aurora))
    try finishSettings(draft)
    #expect(!Files.fm.fileExists(atPath: file.path) && Files.fm.fileExists(atPath: newFile.path))
    let reopened = Catalog(root: root)
    #expect(reopened.prefs.wallpaperSource == .preset(.aurora) && reopened.prefs.wallpaperID == replacement)
    let reset = editSettings(reopened)
    reset.reset(SettingsID.terminal.keys)
    #expect(reset.wallpaper == nil)
    reset.close()
    #expect(reopened.wallpaper != nil && Files.fm.fileExists(atPath: newFile.path))
}

@Test @MainActor func wallpaperThemeChangesRespectCancelAndKeepTheLocalCopy() async throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    try await store.chooseWallpaper(try #require(WallpaperPreset.inazuma.url))
    let id = try #require(store.prefs.wallpaperID)
    let file = TerminalWallpaper.file(id, in: root)
    let original = try Data(contentsOf: file)
    let initial = store.data
    let cancelled = editSettings(store)
    try await cancelled.selectWallpaper(.preset(.ganyu))
    try await cancelled.selectWallpaper(.preset(.ricePaper))
    #expect(cancelled.wallpaper == nil && cancelled.prefs.terminalIsLight)
    cancelled.close()
    #expect(store.data == initial && store.wallpaper != nil)
    #expect(Catalog(root: root).prefs.wallpaperSource == .custom(id))
    let draft = editSettings(store)
    try await draft.selectWallpaper(.preset(.courtyard))
    try await draft.selectWallpaper(.preset(.train))
    draft.set("device.wallpaperOpacity", "33")
    try await draft.selectWallpaper(.preset(.whiteTea))
    try finishSettings(draft)
    let reopened = Catalog(root: root)
    #expect(reopened.wallpaper == nil && reopened.prefs.wallpaperSource == .preset(.whiteTea))
    #expect(reopened.prefs.wallpaperID == id && reopened.prefs.wallpaperOpacity == 33)
    let restore = editSettings(reopened)
    try await restore.selectWallpaper(.solid)
    try await restore.selectWallpaper(.custom(id))
    try finishSettings(restore)
    #expect(reopened.wallpaper != nil && reopened.prefs.wallpaperSource == .custom(id))
    #expect(try Data(contentsOf: file) == original)
}

@Test @MainActor func settingsFailedSaveKeepsDraftAndRollsBackEffects() async throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let url = root.appendingPathComponent("Library.xtdata")
    let original = try Data(contentsOf: url)
    let draft = editSettings(store)
    draft.openAtLogin = true
    draft.automatic = true
    draft.set("theme", "light")
    try await draft.chooseWallpaper(try #require(WallpaperPreset.dunes.url))
    let id = try #require(draft.prefs.wallpaperID)
    let file = TerminalWallpaper.file(id, in: root)
    var logins = [Bool]()
    var updates = [Bool]()
    func save() throws {
        try draft.commit(setLogin: { logins.append($0) }, setAutomatic: { updates.append($0) })
    }
    // A directory occupying the destination forces the final atomic file replacement to fail.
    try Files.fm.removeItem(at: url)
    try Files.ensure(url)
    #expect(throws: (any Error).self) { try save() }
    #expect(draft.hasChanges && store.prefs["theme"] == "dark")
    #expect(logins == [true, false] && updates.isEmpty)
    #expect(!Files.fm.fileExists(atPath: file.path))
    try Files.fm.removeItem(at: url)
    try Files.write(original, to: url)
    try save()
    #expect(logins == [true, false, true] && updates == [true])
    #expect(Catalog(root: root).wallpaper != nil)
}

@Test @MainActor func settingsPasswordsOnlyChangeOnDone() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let device = root.appendingPathComponent(".device")
    let oldKey = try Data(contentsOf: device)
    let master = UUID().uuidString
    let lock = UUID().uuidString
    let backup = UUID().uuidString
    let original = store.data.revision
    for shouldSave in [false, true] {
        let draft = editSettings(store)
        draft.master = try store.prepareMaster(old: "", new: master)
        draft.lock = try store.prepareLock(old: "", new: lock)
        draft.backupPassword = backup
        #expect(!store.lockConfigured && draft.lockConfigured)
        if shouldSave {
            try finishSettings(draft)
        } else {
            draft.close()
            #expect(!store.lockConfigured && store.data.revision == original)
            #expect(try Data(contentsOf: device) == oldKey)
            #expect(Catalog(root: root).canSave)
        }
    }
    let reopened = Catalog(root: root)
    #expect(reopened.isLocked && reopened.needsUnlock && !Files.fm.fileExists(atPath: device.path))
    try reopened.unlock(master)
    #expect(reopened.isLocked)
    try reopened.unlock(lock)
    #expect(reopened.canSave && reopened.secrets.backupPassword == backup)
    let discard = editSettings(reopened)
    discard.master = try reopened.prepareMaster(old: master, new: "")
    discard.lock = try reopened.prepareLock(old: lock, new: "")
    discard.backupPassword = nil
    discard.close()
    #expect(!Files.fm.fileExists(atPath: device.path))
    #expect(reopened.hasMaster && reopened.appPasswordSet && reopened.secrets.backupPassword == backup)
}
