import AppKit
import Testing

@testable import XTermPro

@Test @MainActor func galleryUsesBundledArtWithoutImporting() async throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let catalog = Catalog(root: root)
    let presets = WallpaperPreset.allCases
    #expect(catalog.prefs.wallpaperSource == .solid)
    #expect(presets.count == 7)
    #expect(Set(presets.compactMap(\.url)).count == presets.count)
    for item in presets {
        let thumb = try #require(WallpaperPreset.thumbnails[item])
        #expect(thumb.width <= 480 && thumb.height > 0)
        try await catalog.selectWallpaper(.preset(item))
        let pixels = try #require(catalog.wallpaper)
        #expect(pixels.width > thumb.width && pixels.width > pixels.height)
        #expect(catalog.prefs.wallpaperID == nil)
        #expect(catalog.prefs.wallpaperSource == .preset(item))
        let revision = catalog.data.revision
        try await catalog.selectWallpaper(.preset(item))
        #expect(catalog.data.revision == revision)
    }
    #expect(!Files.fm.fileExists(atPath: root.appendingPathComponent("Backgrounds").path))
    #expect(!catalog.prefs.portable.keys.contains { $0.hasPrefix("device.wallpaper") })
    let reopened = Catalog(root: root)
    #expect(reopened.prefs.wallpaperSource == .preset(.dunes))
    #expect(reopened.wallpaper != nil)
    try await reopened.selectWallpaper(.solid)
    #expect(reopened.wallpaper == nil)
    #expect(Catalog(root: root).prefs.wallpaperSource == .solid)
}

@Test @MainActor func galleryPreservesPreviousCustomImage() async throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let original = try #require(WallpaperPreset.liyue.url)
    let store = Catalog(root: root)
    try await store.chooseWallpaper(original)
    let id = try #require(store.prefs.wallpaperID)
    let local = TerminalWallpaper.file(id, in: root)
    // Profiles from 1.0.3 have no source key.
    #expect(store.prefs.values["device.wallpaperSource"] == nil)
    let upgraded = Catalog(root: root)
    #expect(upgraded.prefs.wallpaperSource == .custom(id))
    upgraded.set("device.wallpaperOpacity", "39")
    upgraded.set("device.wallpaperMode", "fit")
    try await upgraded.selectWallpaper(.preset(.forest))
    let reopened = Catalog(root: root)
    #expect(reopened.prefs.wallpaperSource == .preset(.forest))
    #expect(reopened.prefs.wallpaperID == id)
    #expect(Files.fm.fileExists(atPath: local.path))
    try await reopened.selectWallpaper(.solid)
    #expect(reopened.wallpaper == nil)
    #expect(Catalog(root: root).prefs.wallpaperSource == .solid)
    try await reopened.selectWallpaper(.custom(id))
    #expect(reopened.wallpaper != nil)
    #expect(reopened.prefs.wallpaperOpacity == 39 && reopened.prefs.wallpaperMode == .fit)
    try await reopened.selectWallpaper(.preset(.aurora))
    reopened.removeWallpaper()
    #expect(!Files.fm.fileExists(atPath: local.path))
    #expect(reopened.wallpaper != nil && reopened.prefs.wallpaperSource == .preset(.aurora))
    #expect(
        reopened.update { next in
            for key in SettingsID.terminal.keys { next.preferences.values[key] = nil }
        })
    #expect(reopened.prefs.wallpaperSource == .solid && reopened.wallpaper == nil)
    #expect(Files.fm.fileExists(atPath: original.path))
}

@Test @MainActor func wallpaperStaysLocal() async throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let icon = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Docs/Images/icon.png")
    let source = root.appendingPathComponent("测试图片.png")
    try Files.fm.copyItem(at: icon, to: source)
    let store = Catalog(root: root)
    #expect(store.wallpaper == nil)
    #expect(store.prefs.wallpaperOpacity == 24)
    try await store.chooseWallpaper(source)
    let first = try #require(store.prefs.wallpaperID)
    let cached = TerminalWallpaper.file(first, in: root)
    #expect(store.wallpaper != nil)
    #expect(Files.fm.fileExists(atPath: cached.path))
    store.set("device.wallpaperOpacity", "35")
    store.set("device.wallpaperMode", "fit")
    #expect(!store.prefs.portable.keys.contains { $0.hasPrefix("device.wallpaper") })
    try Files.fm.removeItem(at: source)
    let reopened = Catalog(root: root)
    #expect(reopened.wallpaper != nil)
    #expect(reopened.prefs.wallpaperMode == .fit)
    #expect(reopened.prefs.wallpaperOpacity == 35)
    try Data("not an image".utf8).write(to: source)
    do {
        try await reopened.chooseWallpaper(source)
        Issue.record("An unreadable image replaced the current wallpaper")
    } catch is Failure {}
    #expect(reopened.prefs.wallpaperID == first)
    #expect(reopened.wallpaper != nil)
    try Data(contentsOf: icon).write(to: source)
    try await reopened.chooseWallpaper(source)
    let second = try #require(reopened.prefs.wallpaperID)
    #expect(first != second)
    #expect(!Files.fm.fileExists(atPath: cached.path))
    let updated = TerminalWallpaper.file(second, in: root)
    #expect(Files.fm.fileExists(atPath: updated.path))
    reopened.removeWallpaper()
    #expect(reopened.prefs.wallpaperID == nil)
    #expect(reopened.wallpaper == nil)
    #expect(!Files.fm.fileExists(atPath: updated.path))
    #expect(try Data(contentsOf: source) == Data(contentsOf: icon))
    #expect(Catalog(root: root).prefs.wallpaperID == nil)
}

@Test func wallpaperFallbackAndSizing() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    store.set("device.wallpaper", UUID().uuidString)
    let reopened = Catalog(root: root)
    #expect(reopened.wallpaper == nil && reopened.canSave)
    #expect(reopened.prefs.wallpaperID != nil)
    reopened.removeWallpaper()
    #expect(reopened.prefs.wallpaperID == nil)
    var prefs = Preferences()
    prefs["device.wallpaperMode"] = "invalid"
    prefs["device.wallpaperOpacity"] = "180"
    #expect(prefs.wallpaperMode == .fill)
    #expect(prefs.wallpaperOpacity == 100)
    prefs["device.wallpaperOpacity"] = "-30"
    #expect(prefs.wallpaperOpacity == 0)
    let image = CGSize(width: 200, height: 100)
    let bounds = CGSize(width: 100, height: 100)
    #expect(WallpaperMode.fill.size(image: image, in: bounds) == image)
    #expect(WallpaperMode.fit.size(image: image, in: bounds) == CGSize(width: 100, height: 50))
    #expect(WallpaperMode.stretch.size(image: image, in: bounds) == bounds)
    #expect(WallpaperMode.fit.size(image: .zero, in: bounds) == .zero)
}

@Test func wheelZoomSteps() {
    var wheel = WheelZoom()
    func scroll(
        _ delta: CGFloat, _ time: TimeInterval, precise: Bool = true, inverted: Bool = false, began: Bool = false
    ) -> Int {
        wheel.steps(delta, precise: precise, inverted: inverted, time: time, began: began)
    }
    #expect(scroll(1, 0, precise: false) == 1)
    #expect(scroll(-4, 0.1, precise: false) == -1)
    #expect(scroll(-1, 0.2, precise: false, inverted: true) == 1)
    #expect(scroll(0, 0.3) == 0)
    #expect(scroll(20, 0.4, began: true) == 0)
    #expect(scroll(13, 0.45) == 1)
    #expect(scroll(25, 0.5) == 0)
    #expect(scroll(-20, 0.55) == 0)
    #expect(scroll(-12, 0.6) == -1)
    #expect(scroll(28, 0.7) == 0)
    #expect(scroll(16, 1.2) == 0)
    #expect(scroll(20, 1.3, began: true) == 0)
    #expect(scroll(500, 1.4) == 2)
}
