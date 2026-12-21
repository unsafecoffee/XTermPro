import AppKit
import Testing

@testable import XTermPro

@Test @MainActor func galleryUsesBundledArtWithoutImporting() async throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let catalog = Catalog(root: root)
    let presets = WallpaperPreset.allCases
    #expect(catalog.prefs.wallpaperSource == .solid)
    #expect(presets.count == 28)
    #expect(WallpaperTheme.allCases.flatMap(\.items) == presets)
    #expect(WallpaperTheme.genshin.items == [.liyue, .inazuma, .kazuha, .childe, .hutao, .ganyu, .nahida, .furina])
    #expect(WallpaperTheme.childhood.items == [.console, .school, .courtyard, .newyear])
    #expect(WallpaperTheme.scenery.items == [.aurora, .mist, .cape, .forest, .dunes, .canal, .train, .reef])
    #expect(WallpaperTheme.colors.items.count == 8)
    #expect(Set(WallpaperTheme.genshin.items.compactMap(\.character)).count == 8)
    #expect(Set(presets.compactMap(\.url)).count == presets.count)
    for item in presets {
        let thumb = await WallpaperThumbnails.shared.image(for: item)
        try await catalog.selectWallpaper(.preset(item))
        if item.theme == .colors {
            #expect(item.swatch != nil && thumb == nil && catalog.wallpaper == nil)
        } else {
            let small = try #require(thumb)
            let pixels = try #require(catalog.wallpaper)
            #expect(small.width <= 480 && small.height > 0)
            #expect(pixels.width > small.width && pixels.width > pixels.height)
        }
        #expect(catalog.prefs.wallpaperID == nil)
        #expect(catalog.prefs.wallpaperSource == .preset(item))
        let restored = Catalog(root: root)
        #expect(restored.prefs.wallpaperSource == .preset(item))
        #expect((restored.wallpaper != nil) == (item.theme != .colors))
        let revision = catalog.data.revision
        try await catalog.selectWallpaper(.preset(item))
        #expect(catalog.data.revision == revision)
    }
    #expect(!Files.fm.fileExists(atPath: root.appendingPathComponent("Backgrounds").path))
    #expect(!catalog.prefs.portable.keys.contains { $0.hasPrefix("device.wallpaper") })
    let reopened = Catalog(root: root)
    #expect(reopened.prefs.wallpaperSource == .preset(.lilac))
    #expect(reopened.wallpaper == nil)
    try await reopened.selectWallpaper(.solid)
    #expect(reopened.wallpaper == nil)
    #expect(Catalog(root: root).prefs.wallpaperSource == .solid)
}

@Test func galleryFindsThemesByNameCharacterAndSwatch() {
    #expect(WallpaperTheme.matching("") == nil)
    #expect(WallpaperTheme.matching("Kazuha") == .genshin)
    #expect(WallpaperTheme.matching("达达利亚") == .genshin)
    #expect(WallpaperTheme.matching("school") == .childhood)
    #expect(WallpaperTheme.matching("train") == .scenery)
    #expect(WallpaperTheme.matching("#F8F1E4") == .colors)
    #expect(SettingsID.terminal.contains("童年回忆"))
    #expect(SettingsID.terminal.contains("wallpaper Ganyu"))
}

@Test func gallerySolidColorsMatchBundledFilesAndKeepPreferences() throws {
    let swatches = WallpaperTheme.colors.items
    #expect(Set(swatches.compactMap { $0.swatch?.rgb }).count == 8)
    #expect(swatches.filter { $0.swatch?.light == true }.count == 4)
    for item in swatches {
        let swatch = try #require(item.swatch)
        let url = try #require(item.url)
        let png = try #require(TerminalWallpaper.read(url, maxDimension: 1))
        let context = try #require(
            CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(png, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(context.data).load(as: UInt32.self).bigEndian
        #expect(Int(pixel >> 8) == swatch.rgb)
        var prefs = Preferences()
        prefs["theme"] = swatch.light ? "dark" : "light"
        prefs["darkBG"] = "112233"
        prefs["lightBG"] = "FDFCFB"
        prefs["device.wallpaperOpacity"] = "44"
        let original = prefs
        try prefs.selectWallpaper(.preset(item))
        #expect(prefs.terminalIsLight == swatch.light)
        #expect(prefs.terminalBackground.hex == String(swatch.hex.dropFirst()))
        #expect(prefs.terminalForeground.hex == (swatch.light ? "192F44" : "DFEAF7"))
        #expect(prefs.terminalCursor.hex == (swatch.light ? "046C9B" : "89D9FF"))
        #expect(prefs["theme"] == original["theme"] && prefs.wallpaperOpacity == 44)
        try prefs.selectWallpaper(.solid)
        #expect(prefs == original)
    }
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
