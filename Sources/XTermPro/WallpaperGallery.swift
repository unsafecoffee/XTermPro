import AppKit
import SwiftUI

enum WallpaperPreset: String, CaseIterable {
    case liyue, inazuma, aurora, mist, cape, forest, dunes

    var title: String {
        switch self {
        case .liyue: return L("璃月灯海", "Liyue Lanterns")
        case .inazuma: return L("稻妻月夜", "Inazuma Moon")
        case .aurora: return L("极光雪湾", "Aurora Bay")
        case .mist: return L("云海松风", "Misty Pines")
        case .cape: return L("晚霞灯塔", "Sunset Beacon")
        case .forest: return L("幽谷飞瀑", "Forest Falls")
        case .dunes: return L("星河沙丘", "Starlit Dunes")
        }
    }

    var detail: String {
        switch self {
        case .liyue: return title + L(" · 钟离", " · Zhongli")
        case .inazuma: return title + L(" · 雷电将军", " · Raiden Shogun")
        default: return title
        }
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

    // Decode small previews once, on demand. Keep the full-resolution image only for the active choice.
    static let thumbnails: [Self: CGImage] = {
        var result = [Self: CGImage]()
        for item in allCases {
            if let url = item.url { result[item] = TerminalWallpaper.read(url, maxDimension: 480) }
        }
        return result
    }()
}

enum WallpaperSource: Equatable {
    case solid
    case preset(WallpaperPreset)
    case custom(UUID)

    func file(in root: URL) -> URL? {
        switch self {
        case .solid: return nil
        case .preset(let preset): return preset.url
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
        if source == previous && (source == .solid || wallpaper != nil) { return }
        var pixels: CGImage?
        if source != .solid {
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
    let prefs: Preferences
    let select: (WallpaperSource) -> Void
    @Local private var images = [WallpaperPreset: CGImage]()
    @Local private var hovered: WallpaperSource?

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            tile(nil)
            ForEach(WallpaperPreset.allCases, id: \.self) { item in tile(item) }
        }
        .task {
            guard images.isEmpty, let loaded = try? await offMain({ WallpaperPreset.thumbnails }),
                !Task.isCancelled
            else { return }
            images = loaded
        }
    }

    private func tile(_ item: WallpaperPreset?) -> some View {
        let source = item.map(WallpaperSource.preset) ?? .solid
        let active = prefs.wallpaperSource == source
        let title = item?.title ?? L("纯色", "Solid color")
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button {
            select(source)
        } label: {
            Color(nsColor: prefs.terminalBackground)
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .overlay {
                    if let item, let image = images[item] {
                        Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
                    } else if item == nil {
                        Image(systemName: "terminal").font(.system(size: 21))
                            .foregroundStyle(Color(nsColor: prefs.terminalForeground)).padding(.bottom, 12)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if item != nil {
                        LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 36)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    Text(title).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(item == nil ? Color(nsColor: prefs.terminalForeground) : .white)
                        .lineLimit(1).minimumScaleFactor(0.82)
                        .padding(.horizontal, 9).padding(.bottom, 6)
                }
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(
                        active ? Color.ice : hovered == source ? .muted : .line, lineWidth: active ? 2.5 : 1)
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
        .onHover { inside in hovered = inside ? source : nil }
        .help(item?.detail ?? title)
        .accessibilityLabel(item?.detail ?? title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("wallpaper." + (item?.rawValue ?? "solid"))
    }
}
