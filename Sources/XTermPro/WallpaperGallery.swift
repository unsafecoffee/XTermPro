import AppKit
import SwiftUI

enum WallpaperTheme: String, CaseIterable {
    case genshin, childhood, scenery, colors

    var title: String {
        switch self {
        case .genshin: return L("原神", "Genshin")
        case .childhood: return L("童年回忆", "Childhood")
        case .scenery: return L("风景", "Scenery")
        case .colors: return L("纯色", "Solids")
        }
    }

    var symbol: String {
        switch self {
        case .genshin: return "sparkles"
        case .childhood: return "paperplane"
        case .scenery: return "mountain.2"
        case .colors: return "paintpalette"
        }
    }

    var items: [WallpaperPreset] { WallpaperPreset.allCases.filter { $0.theme == self } }

    static func matching(_ search: String) -> Self? {
        let terms = search.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return nil }
        let matches = allCases.filter { theme in
            let text = ([theme.title, theme.rawValue] + theme.items.map(\.keywords)).joined(separator: " ")
            return terms.contains { text.containsText($0) }
        }
        return matches.count == 1 ? matches.first : nil
    }
}

struct WallpaperSwatch {
    let rgb: Int
    let light: Bool
    var hex: String { String(format: "#%06X", rgb) }
}

enum WallpaperPreset: String, CaseIterable {
    // Raw values also identify existing selections on disk. Order within each theme follows the preview gallery.
    case liyue, inazuma, kazuha, childe, hutao, ganyu, nahida, furina
    case console, school, courtyard, newyear
    case aurora, mist, cape, forest, dunes, canal, train, reef
    case deepSea, graphite, pine, dusk, frost, ricePaper, whiteTea, lilac

    var theme: WallpaperTheme {
        switch self {
        case .liyue, .inazuma, .kazuha, .childe, .hutao, .ganyu, .nahida, .furina: return .genshin
        case .console, .school, .courtyard, .newyear: return .childhood
        case .aurora, .mist, .cape, .forest, .dunes, .canal, .train, .reef: return .scenery
        case .deepSea, .graphite, .pine, .dusk, .frost, .ricePaper, .whiteTea, .lilac: return .colors
        }
    }

    var title: String {
        switch self {
        case .liyue: return L("璃月灯海", "Liyue Lanterns")
        case .inazuma: return L("稻妻月夜", "Inazuma Moon")
        case .kazuha: return L("枫落远帆", "Autumn Sails")
        case .childe: return L("雪港潮声", "Winter Harbor")
        case .hutao: return L("蝶引灯巷", "Lantern Lane")
        case .ganyu: return L("云间清心", "Qingxin in the Clouds")
        case .nahida: return L("林间初醒", "Forest Awakening")
        case .furina: return L("落幕听雨", "Rain after the Opera")
        case .console: return L("暑假开机", "Summer Gaming")
        case .school: return L("放学以后", "After School")
        case .courtyard: return L("蒲扇与流萤", "Firefly Evening")
        case .newyear: return L("年三十的烟花", "New Year’s Eve")
        case .aurora: return L("极光雪湾", "Aurora Bay")
        case .mist: return L("云海松风", "Misty Pines")
        case .cape: return L("晚霞灯塔", "Sunset Beacon")
        case .forest: return L("幽谷飞瀑", "Forest Falls")
        case .dunes: return L("星河沙丘", "Starlit Dunes")
        case .canal: return L("雨落江南", "Jiangnan Rain")
        case .train: return L("雪夜归途", "Snowbound Train")
        case .reef: return L("浅海来信", "Lagoon Sail")
        case .deepSea: return L("深海蓝", "Deep Sea")
        case .graphite: return L("石墨黑", "Graphite")
        case .pine: return L("松针青", "Pine")
        case .dusk: return L("暮山紫", "Dusk")
        case .frost: return L("雾凇蓝", "Frost")
        case .ricePaper: return L("暖宣白", "Rice Paper")
        case .whiteTea: return L("白茶绿", "White Tea")
        case .lilac: return L("丁香灰", "Lilac")
        }
    }

    var character: String? {
        switch self {
        case .liyue: return L("钟离", "Zhongli")
        case .inazuma: return L("雷电将军", "Raiden Shogun")
        case .kazuha: return L("枫原万叶", "Kazuha")
        case .childe: return L("公子", "Childe")
        case .hutao: return L("胡桃", "Hu Tao")
        case .ganyu: return L("甘雨", "Ganyu")
        case .nahida: return L("纳西妲", "Nahida")
        case .furina: return L("芙宁娜", "Furina")
        default: return nil
        }
    }

    // These PNGs are uniform sRGB. Render their exact color without allocating a 4K bitmap per swatch.
    var swatch: WallpaperSwatch? {
        switch self {
        case .deepSea: return WallpaperSwatch(rgb: 0x0D1826, light: false)
        case .graphite: return WallpaperSwatch(rgb: 0x17191F, light: false)
        case .pine: return WallpaperSwatch(rgb: 0x0D2928, light: false)
        case .dusk: return WallpaperSwatch(rgb: 0x292138, light: false)
        case .frost: return WallpaperSwatch(rgb: 0xE5EFF8, light: true)
        case .ricePaper: return WallpaperSwatch(rgb: 0xF8F1E4, light: true)
        case .whiteTea: return WallpaperSwatch(rgb: 0xE5F0E8, light: true)
        case .lilac: return WallpaperSwatch(rgb: 0xEDEAF6, light: true)
        default: return nil
        }
    }

    var detail: String {
        if let character { return title + " · " + character }
        if let swatch { return title + " · " + swatch.hex }
        return title
    }
    var keywords: String {
        detail + " " + rawValue + (self == .childe ? " 达达利亚 Tartaglia" : "")
    }

    var url: URL? {
        // The signed app reads its own resources, even when run alongside the source tree.
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.url(forResource: rawValue, withExtension: "png", subdirectory: "Wallpapers")
        }
        #if DEBUG || XTP_TEST_RESOURCES
            return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Wallpapers/\(rawValue).png")
        #else
            return nil
        #endif
    }
}

/// Serialize thumbnail decoding off the main actor and let macOS evict previews under pressure.
actor WallpaperThumbnails {
    static let shared = WallpaperThumbnails()
    private let cache = NSCache<NSString, CGImage>()

    init() {
        cache.countLimit = 8
        cache.totalCostLimit = 5 * 1024 * 1024
    }

    func image(for item: WallpaperPreset) -> CGImage? {
        guard item.swatch == nil, !Task.isCancelled else { return nil }
        let key = item.rawValue as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let url = item.url, let image = TerminalWallpaper.read(url, maxDimension: 480) else { return nil }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}

enum WallpaperSource: Equatable {
    case solid
    case preset(WallpaperPreset)
    case custom(UUID)

    var preset: WallpaperPreset? {
        if case .preset(let item) = self { return item }
        return nil
    }
    var usesImage: Bool { self != .solid && preset?.swatch == nil }

    func file(in root: URL) -> URL? {
        switch self {
        case .solid: return nil
        case .preset(let preset): return preset.swatch == nil ? preset.url : nil
        case .custom(let id): return TerminalWallpaper.file(id, in: root)
        }
    }
}

extension Preferences {
    var wallpaperSource: WallpaperSource {
        let value = self["device.wallpaperSource"]
        if let preset = WallpaperPreset(rawValue: value) { return .preset(preset) }
        // Versions before the gallery stored only the ID of the imported image.
        if value.isEmpty, let wallpaperID { return .custom(wallpaperID) }
        return .solid
    }
    mutating func selectWallpaper(_ source: WallpaperSource) throws {
        switch source {
        case .solid:
            values["device.wallpaperSource"] = wallpaperID == nil ? nil : "solid"
        case .preset(let preset):
            self["device.wallpaperSource"] = preset.rawValue
        case .custom(let id):
            guard id == wallpaperID else { throw CancellationError() }
            values["device.wallpaperSource"] = nil
        }
    }
    mutating func removeWallpaper() {
        if wallpaperSource == .solid { values["device.wallpaperSource"] = nil }
        values["device.wallpaper"] = nil
    }
}

extension Catalog {
    @MainActor func selectWallpaper(_ source: WallpaperSource) async throws {
        guard canSave else { throw Failure(L("请先解锁", "Unlock first")) }
        let previous = prefs.wallpaperSource
        if source == previous && (!source.usesImage || wallpaper != nil) { return }
        var pixels: CGImage?
        if source.usesImage {
            guard let url = source.file(in: root),
                let image = try await offMain({ TerminalWallpaper.read(url) })
            else { throw Failure(L("无法读取这张背景图，请选择其他图片。", "Cannot open this background. Choose another image.")) }
            pixels = image
        }
        try Task.checkCancellation()
        guard prefs.wallpaperSource == previous else { throw CancellationError() }
        var next = data
        try next.preferences.selectWallpaper(source)
        try save(library: next, values: secrets, wallpaperImage: pixels)
    }
}

struct WallpaperGallery: View {
    let source: WallpaperSource
    let search: String
    let select: (WallpaperSource) -> Void
    @Local private var browsing: WallpaperTheme?

    private var category: WallpaperTheme { browsing ?? source.preset?.theme ?? .genshin }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(WallpaperTheme.allCases, id: \.self) { theme in
                    let selected = theme == category
                    Button {
                        browsing = theme
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: theme.symbol).font(.system(size: 12))
                            Text(theme.title).font(.system(size: 13, weight: .medium))
                            Text(String(theme.items.count)).font(.system(size: 11).monospacedDigit())
                                .opacity(0.8)
                        }
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .foregroundStyle(selected ? Color.ice : .muted)
                        .background(selected ? Color.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.title)
                    .accessibilityValue(L("\(theme.items.count) 张", "\(theme.items.count) wallpapers"))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("wallpaper.theme." + theme.rawValue)
                }
            }
            .padding(3).background(Color.canvas, in: RoundedRectangle(cornerRadius: 8))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(category.items, id: \.self) { item in
                    WallpaperTile(item: item, active: source == .preset(item)) { select(.preset(item)) }
                }
            }
        }
        .onChange(of: search, initial: true) { _, query in
            if let match = WallpaperTheme.matching(query) { browsing = match }
        }
    }
}

private struct WallpaperTile: View {
    let item: WallpaperPreset
    let active: Bool
    let select: () -> Void
    @Local private var image: CGImage?
    @Local private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: select) {
            Color.canvas
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .overlay {
                    if let swatch = item.swatch {
                        Color(swatch.rgb).overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).font(.system(size: 13, weight: .semibold))
                                Text(swatch.hex).font(.system(size: 11, design: .monospaced)).opacity(0.8)
                            }
                            .foregroundStyle(Color(swatch.light ? 0x192F44 : 0xDFEAF7))
                            .padding(10)
                        }
                    } else if let image {
                        Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if item.swatch == nil {
                        LinearGradient(colors: [.clear, .black.opacity(0.83)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 38)
                            .overlay(alignment: .bottomLeading) {
                                Text(item.character ?? item.title).font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.82)
                                    .padding(.horizontal, 9).padding(.bottom, 6)
                            }
                    }
                }
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(
                        active ? Color.ice : hovered ? .muted : .line, lineWidth: active ? 2.5 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    if active {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color(0x0B2945)).frame(width: 18, height: 18)
                            .background(Color(0x8AD8FF), in: Circle()).shadow(radius: 2).padding(7)
                    }
                }.contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .task(id: item) {
            guard item.swatch == nil, image == nil else { return }
            let preview = await WallpaperThumbnails.shared.image(for: item)
            if !Task.isCancelled { image = preview }
        }
        .help(item.detail)
        .accessibilityLabel(item.detail)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("wallpaper." + item.rawValue)
    }
}
