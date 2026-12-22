import SwiftUI

/// One visit to Settings in one window. No preference observer runs until Done succeeds.
@MainActor
final class SettingsDraft: ObservableObject {
    let store: Catalog
    private let initial: Preferences
    private let initialAutomatic: Bool
    private let initialLogin: Bool
    private let initialBackupPassword: String?
    @Published private(set) var prefs: Preferences
    @Published var automatic: Bool
    @Published var openAtLogin: Bool
    @Published var backupPassword: String?
    @Published var master: Catalog.MasterEdit?
    @Published var lock: Catalog.LockEdit?
    var hasMaster: Bool { master?.enabled ?? store.hasMaster }
    var appPasswordSet: Bool { lock?.enabled ?? store.appPasswordSet }
    var lockConfigured: Bool { hasMaster || appPasswordSet }

    @Published private(set) var wallpaper: CGImage?
    @Published private var loadingID: UUID?
    private var imported: (id: UUID, pixels: CGImage, bytes: Data)?
    private var closed = false
    var loading: Bool { loadingID != nil }

    init(store: Catalog, automatic: Bool, openAtLogin: Bool) {
        self.store = store
        initial = store.prefs
        prefs = store.prefs
        wallpaper = store.wallpaper
        initialAutomatic = automatic
        self.automatic = automatic
        initialLogin = openAtLogin
        self.openAtLogin = openAtLogin
        initialBackupPassword = store.secrets.backupPassword
        backupPassword = initialBackupPassword
    }

    private var libraryChanged: Bool {
        prefs != initial || backupPassword != initialBackupPassword || master != nil || lock != nil
    }
    var hasChanges: Bool {
        !closed && (libraryChanged || automatic != initialAutomatic || openAtLogin != initialLogin)
    }
    func set(_ key: String, _ value: String) {
        guard !closed, prefs[key] != value else { return }
        // Toggling back to an inherited value should not create a new override.
        prefs.values[key] = value == initial[key] ? initial.values[key] : value
    }
    func choice(_ key: String) -> Binding<String> {
        Binding(get: { self.prefs[key] }, set: { self.set(key, $0) })
    }
    func flag(_ key: String, invert: Bool = false) -> Binding<Bool> {
        Binding(
            get: { self.prefs.enabled(key) != invert },
            set: { value in
                guard !self.closed else { return }
                let enabled = value != invert
                if enabled == self.initial.enabled(key) {
                    self.prefs.values[key] = self.initial.values[key]
                } else {
                    self.set(key, enabled ? "1" : "0")
                }
            })
    }
    func reset(_ keys: [String]?) {
        if keys?.contains("device.wallpaper") ?? true {
            loadingID = nil
            imported = nil
            wallpaper = nil
        }
        if let keys {
            var updated = prefs
            for key in keys { updated.values[key] = nil }
            prefs = updated
        } else {
            prefs = Preferences()
        }
    }

    // Keep the imported PNG in memory. Replacing or removing a picture must never delete
    // the current file before the catalog has successfully switched to its successor.
    func chooseWallpaper(_ url: URL) async throws {
        guard !closed, !loading else { throw CancellationError() }
        let id = UUID()
        loadingID = id
        defer { if loadingID == id { loadingID = nil } }
        let (pixels, bytes) = try await offMain { try TerminalWallpaper.prepare(url) }
        try Task.checkCancellation()
        guard loadingID == id else { throw CancellationError() }
        imported = (id, pixels, bytes)
        prefs.values["device.wallpaperSource"] = nil
        prefs["device.wallpaper"] = id.uuidString
        wallpaper = pixels
    }
    func selectWallpaper(_ source: WallpaperSource) async throws {
        guard !closed, !loading else { throw CancellationError() }
        if source == prefs.wallpaperSource && (!source.usesImage || wallpaper != nil) { return }
        let token = UUID()
        loadingID = token
        defer { if loadingID == token { loadingID = nil } }
        let pixels: CGImage?
        if !source.usesImage {
            pixels = nil
        } else if let imported, source == .custom(imported.id) {
            pixels = imported.pixels
        } else {
            guard let url = source.file(in: store.root),
                let image = try await offMain({ TerminalWallpaper.read(url) })
            else { throw Failure(L("无法读取这张背景图，请选择其他图片。", "Cannot open this background. Choose another image.")) }
            pixels = image
        }
        try Task.checkCancellation()
        guard loadingID == token else { throw CancellationError() }
        try prefs.selectWallpaper(source)
        wallpaper = pixels
    }
    func removeWallpaper() {
        loadingID = nil
        imported = nil
        prefs.removeWallpaper()
        if prefs.wallpaperSource == .solid { wallpaper = nil }
    }

    /// Merge only the edited keys into the latest library, never a snapshot of sessions or secrets.
    private func mergedPreferences() throws -> Preferences {
        var result = store.prefs
        let changed = Set(initial.values.keys).union(prefs.values.keys).filter {
            initial.values[$0] != prefs.values[$0]
        }
        let conflict = Failure(
            L("其他窗口修改了同一项设置。请关闭设置后重新编辑。", "This setting changed in another window. Close Settings and try again."))
        for group in [["device.wallpaper", "device.wallpaperSource"], ["storage", "sync.path"]] {
            if !changed.isDisjoint(with: group), group.contains(where: { initial[$0] != result[$0] }),
                group.contains(where: { prefs[$0] != result[$0] })
            {
                throw conflict
            }
        }
        for key in changed {
            guard result[key] == initial[key] || result[key] == prefs[key] else { throw conflict }
            result.values[key] = prefs.values[key]
        }
        if backupPassword != initialBackupPassword, store.secrets.backupPassword != initialBackupPassword,
            store.secrets.backupPassword != backupPassword
        {
            throw conflict
        }
        return result
    }

    func commit(setLogin: (Bool) throws -> Void, setAutomatic: (Bool) -> Void) throws {
        guard !closed, !loading else { throw CancellationError() }
        guard store.canSave else { throw Failure(L("请先解锁", "Unlock first")) }
        var next = store.data
        next.preferences = try mergedPreferences()
        if next.preferences.enabled("regexSelection"),
            next.preferences["wordPattern"] != initial["wordPattern"] || !initial.enabled("regexSelection")
        {
            _ = try WordSelection(next.preferences["wordPattern"])
        }
        var secrets = store.secrets
        if backupPassword != initialBackupPassword { secrets.backupPassword = backupPassword }
        let wallpaperChanged = next.preferences.wallpaperSource != store.prefs.wallpaperSource
        var created: URL?
        var loginChanged = false
        do {
            if let imported, next.preferences.wallpaperID == imported.id {
                let file = TerminalWallpaper.file(imported.id, in: store.root)
                try Files.write(imported.bytes, to: file)
                created = file
            }
            if openAtLogin != initialLogin {
                try setLogin(openAtLogin)
                loginChanged = true
            }
            if libraryChanged {
                try store.save(
                    library: next, values: secrets, wallpaperImage: wallpaperChanged ? wallpaper : nil,
                    master: master, lock: lock)
            }
        } catch {
            if let created { try? Files.fm.removeItem(at: created) }
            if loginChanged { try setLogin(initialLogin) }
            throw error
        }
        if automatic != initialAutomatic { setAutomatic(automatic) }
        close()
    }

    func close() {
        guard !closed else { return }
        closed = true
        loadingID = nil
        imported = nil
        master = nil
        lock = nil
        backupPassword = nil
    }
}
