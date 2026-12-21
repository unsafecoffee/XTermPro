import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum WallpaperMode: String, CaseIterable {
    case fill, fit, stretch

    var title: String {
        switch self {
        case .fill: return L("填充", "Fill")
        case .fit: return L("适应", "Fit")
        case .stretch: return L("拉伸", "Stretch")
        }
    }

    func size(image: CGSize, in bounds: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        guard self != .stretch else { return bounds }
        let x = bounds.width / image.width
        let y = bounds.height / image.height
        let scale = self == .fill ? max(x, y) : min(x, y)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }
}

extension Preferences {
    var terminalIsLight: Bool { wallpaperSource.preset?.swatch?.light ?? (self["theme"] == "light") }
    var terminalBackground: NSColor {
        if let swatch = wallpaperSource.preset?.swatch { return NSColor(rgb: swatch.rgb) }
        let light = self["theme"] == "light"
        return .hex(self[light ? "lightBG" : "darkBG"], NSColor(rgb: light ? 0xFFFFFF : 0x0D1826))
    }
    var terminalForeground: NSColor {
        let light = terminalIsLight
        return .hex(self[light ? "lightFG" : "darkFG"], NSColor(rgb: light ? 0x192F44 : 0xDFEAF7))
    }
    var terminalCursor: NSColor {
        .hex(self["cursorColor"], NSColor(rgb: terminalIsLight ? 0x046C9B : 0x89D9FF))
    }
    var wallpaperID: UUID? { UUID(uuidString: self["device.wallpaper"]) }
    var wallpaperOpacity: Int { number("device.wallpaperOpacity", 0...100) }
    var wallpaperMode: WallpaperMode { WallpaperMode(rawValue: self["device.wallpaperMode"]) ?? .fill }
}

/// Imported originals and bundled resources are read-only. Only a local import gets a managed copy.
enum TerminalWallpaper {
    static let maxDimension = 3840

    static func file(_ id: UUID, in root: URL) -> URL {
        root.appendingPathComponent("Backgrounds", isDirectory: true).appendingPathComponent(id.uuidString + ".png")
    }

    static func read(_ source: URL, maxDimension: Int = TerminalWallpaper.maxDimension) -> CGImage? {
        guard source.isFileURL,
            (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            let input = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(input) > 0
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(input, 0, options as CFDictionary)
    }

    static func prepare(_ source: URL) throws -> (CGImage, Data) {
        guard let pixels = read(source) else {
            throw Failure(L("无法读取图片，请选择有效的本地图片。", "Choose a readable image on this Mac."))
        }
        let bytes = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure(L("无法生成背景图。", "Could not create the background image."))
        }
        CGImageDestinationAddImage(output, pixels, nil)
        guard CGImageDestinationFinalize(output) else {
            throw Failure(L("无法转换图片，请尝试其他图片。", "Could not convert this image. Try another one."))
        }
        return (pixels, bytes as Data)
    }
}

extension Catalog {
    @MainActor func chooseWallpaper(_ url: URL) async throws {
        guard canSave else { throw Failure(L("请先解锁", "Unlock first")) }
        let previous = prefs.wallpaperSource
        let id = UUID()
        let destination = TerminalWallpaper.file(id, in: root)
        let pixels = try await offMain {
            let (image, bytes) = try TerminalWallpaper.prepare(url)
            try Files.write(bytes, to: destination)
            return image
        }
        do {
            try Task.checkCancellation()
            guard prefs.wallpaperSource == previous else { throw CancellationError() }
            var next = data
            next.preferences.values["device.wallpaperSource"] = nil
            next.preferences["device.wallpaper"] = id.uuidString
            try save(library: next, values: secrets, wallpaperImage: pixels)
        } catch {
            try? Files.fm.removeItem(at: destination)
            throw error
        }
    }

    func removeWallpaper() {
        update { $0.preferences.removeWallpaper() }
    }
}

@MainActor protocol WallpaperProvider: ObservableObject {
    var prefs: Preferences { get }
    var wallpaper: CGImage? { get }
}
extension Catalog: WallpaperProvider {}
extension SettingsDraft: WallpaperProvider {}

struct TerminalBackdrop<Provider: WallpaperProvider>: View {
    @ObservedObject var store: Provider
    var previewOpacity: Double?

    var body: some View {
        let prefs = store.prefs
        Color(nsColor: prefs.terminalBackground)
            .overlay {
                if let image = store.wallpaper {
                    GeometryReader { area in
                        let original = CGSize(width: image.width, height: image.height)
                        let size = prefs.wallpaperMode.size(image: original, in: area.size)
                        Image(decorative: image, scale: 1)
                            .resizable().interpolation(.high)
                            .frame(width: size.width, height: size.height)
                            .position(x: area.size.width / 2, y: area.size.height / 2)
                            .opacity((previewOpacity ?? Double(prefs.wallpaperOpacity)) / 100)
                    }
                }
            }.clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct WallpaperSettings: View {
    @ObservedObject var store: SettingsDraft
    let search: String
    @Local private var adjusting = false
    @Local private var draft: Double?
    private var loading: Bool { store.loading }
    @Local private var failure = ""
    @Local private var targeted = false
    private var opacity: Double { draft ?? Double(store.prefs.wallpaperOpacity) }

    var body: some View {
        let source = store.prefs.wallpaperSource
        Card {
            HStack(spacing: 10) {
                Image(systemName: "photo").foregroundStyle(Color.ice)
                Text(L("背景图片", "Background image")).font(.system(size: 15, weight: .semibold))
                if let preset = source.preset {
                    Text(preset.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.muted)
                        .lineLimit(1).layoutPriority(-1)
                        .help(preset.detail)
                }
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button {
                    select(.solid)
                } label: {
                    HStack(spacing: 5) {
                        if source == .solid { Image(systemName: "checkmark").accessibilityHidden(true) }
                        Text(L("默认背景", "Default"))
                    }
                }
                .buttonStyle(IceButton(compact: true))
                .help(L("使用「文字与色彩」里的背景色", "Use the background from Text & colors"))
                .accessibilityAddTraits(source == .solid ? .isSelected : [])
                .accessibilityIdentifier("wallpaper.solid")
                if let id = store.prefs.wallpaperID {
                    if source == .custom(id) {
                        Button(L("移除我的图片", "Remove my image")) {
                            failure = ""
                            store.removeWallpaper()
                        }.buttonStyle(.plain).foregroundStyle(Color.muted)
                            .help(L("仅移除应用内的副本，原图会保留。", "Keep the original file and remove the local copy."))
                    } else {
                        Button {
                            select(.custom(id))
                        } label: {
                            Label(L("我的图片", "My image"), systemImage: "photo")
                        }.buttonStyle(IceButton(compact: true))
                    }
                }
                Button(store.prefs.wallpaperID == nil ? L("选择本地图片…", "Choose image…") : L("更换图片…", "Change image…")) {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.image]
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let url = panel.url { load(url) }
                }.buttonStyle(IceButton(compact: true))
            }.disabled(loading)
            WallpaperGallery(source: source, search: search, select: select).disabled(loading)
            if let preset = source.preset, let swatch = preset.swatch {
                HStack(spacing: 20) {
                    preview.frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("纯色背景", "Solid background")).font(.system(size: 14, weight: .medium))
                        Text(
                            swatch.light
                                ? L(
                                    "文字和光标使用浅色终端配色，界面主题保持不变。",
                                    "Text and cursor use the light terminal palette. The app theme stays the same.")
                                : L(
                                    "文字和光标使用深色终端配色，界面主题保持不变。",
                                    "Text and cursor use the dark terminal palette. The app theme stays the same.")
                        )
                        .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if store.wallpaper != nil {
                HStack(spacing: 20) {
                    preview.frame(maxWidth: .infinity)
                    displayOptions.frame(maxWidth: .infinity)
                }
            } else if source.usesImage && failure.isEmpty {
                Hint(
                    L("背景图不可用，已显示纯色。请重新选择图片。", "Image unavailable. Choose a new image to restore the background."),
                    warning: true)
            }
            if !failure.isEmpty { Hint(failure, warning: true) }
            Text(
                L(
                    "点选或拖入图片预览，点「完成」后应用到终端和起始页。切换内置背景会保留本地图片。",
                    "Select or drop an image to preview it. Click Done to apply it to terminals and the start page. Switching presets keeps your local copy."
                )
            )
            .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }
        .overlay { if targeted { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.ice, lineWidth: 2) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard !loading, urls.count == 1, let url = urls.first, url.isFileURL else { return false }
            load(url)
            return true
        } isTargeted: {
            targeted = $0
        }
    }

    private var preview: some View {
        TerminalBackdrop(store: store, previewOpacity: opacity)
            .aspectRatio(2, contentMode: .fit)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("dev@mac ~ % echo ready")
                    Text("ready")
                    HStack(spacing: 6) {
                        Text("dev@mac ~ %")
                        Rectangle().fill(Color(nsColor: store.prefs.terminalCursor)).frame(width: 7, height: 14)
                    }
                }.font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(nsColor: store.prefs.terminalForeground)).padding(12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.line))
            .accessibilityElement(children: .ignore).accessibilityLabel(L("终端背景预览", "Terminal preview"))
    }

    private var displayOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text(L("显示方式", "Layout"))
                Picker(L("显示方式", "Layout"), selection: store.choice("device.wallpaperMode")) {
                    ForEach(WallpaperMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode.rawValue) }
                }.labelsHidden().pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(L("图片不透明度", "Image opacity"))
                    Spacer()
                    Text("\(Int(opacity))%").monospacedDigit()
                    Tool("arrow.counterclockwise", L("恢复默认不透明度", "Reset opacity"), size: 21) {
                        store.reset(["device.wallpaperOpacity"])
                    }
                }
                Slider(
                    value: Binding(
                        get: { opacity },
                        set: { value in
                            if adjusting { draft = value.rounded() } else { saveOpacity(value) }
                        }), in: 0...100,
                    onEditingChanged: { editing in
                        adjusting = editing
                        if !editing, let value = draft {
                            saveOpacity(value)
                            draft = nil
                        }
                    }
                ).accessibilityLabel(L("图片不透明度", "Image opacity"))
            }
        }
    }

    private func saveOpacity(_ value: Double) {
        store.set("device.wallpaperOpacity", String(Int(value.rounded())))
    }

    private func load(_ url: URL) {
        apply { try await store.chooseWallpaper(url) }
    }

    private func select(_ source: WallpaperSource) {
        apply { try await store.selectWallpaper(source) }
    }

    private func apply(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !loading else { return }
        failure = ""
        Task { @MainActor in
            do {
                try await operation()
            } catch is CancellationError {
                return
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
