import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Name the property wrapper explicitly so CLT-only builds don't require SwiftUI macro plugins.
typealias Local<Value> = SwiftUI.State<Value>

extension NSColor {
    convenience init(rgb: Int) {
        self.init(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    static func theme(_ dark: Int, _ light: Int) -> NSColor {
        NSColor(name: nil) { traits in
            NSColor(rgb: traits.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        }
    }
    var hex: String {
        let s = usingColorSpace(.sRGB) ?? .white
        return String(
            format: "%02X%02X%02X", Int(s.redComponent * 255), Int(s.greenComponent * 255), Int(s.blueComponent * 255))
    }
    static func hex(_ code: String, _ fallback: NSColor) -> NSColor {
        guard code.count == 6, let number = Int(code, radix: 16) else { return fallback }
        return NSColor(rgb: number)
    }
}
extension Color {
    init(_ code: Int) { self.init(nsColor: NSColor(rgb: code)) }
    static func pair(_ dark: Int, _ light: Int) -> Color { Color(nsColor: .theme(dark, light)) }
    static let ice = pair(0x87D8FF, 0x096CA4)
    static let muted = pair(0x9BAFC4, 0x546C81)
    static let ink = pair(0xE4EFFA, 0x172F46)
    static let panel = pair(0x152334, 0xEFF5FB)
    static let panel2 = pair(0x192B40, 0xE8F0F8)
    static let chip = pair(0x20354A, 0xE1EBF5)
    static let canvas = pair(0x0D1826, 0xFFFFFF)
    static let line = pair(0x293D52, 0xD1DFEA)
    static let selected = pair(0x214764, 0xD3ECFF)
    static let hot = pair(0xFFCA89, 0x8B4C0F)
    static let warm = pair(0x3D3024, 0xFFF1DB)
    static let bad = pair(0xFF9F9D, 0xBB3835)
    static let good = pair(0x7BD9BC, 0x007356)
    static func hex(_ code: String, _ fallback: Color = .ice) -> Color {
        guard code.count == 6, let v = Int(code, radix: 16) else { return fallback }
        return Color(v)
    }
}
enum Design {
    static let colors = ["", "6CCBFB", "F8B069", "E8797D", "A58BEC", "49C5AF", "F9D06A", "80A1F2", "CF85C9"]
    static let icons = [
        "chevron.right", "terminal", "doc.text", "cpu", "memorychip", "internaldrive", "network", "server.rack",
        "chart.bar", "shippingbox", "globe", "star", "clock", "gearshape", "checkmark", "bolt",
        "gauge.with.dots.needle.33percent", "list.number", "externaldrive", "arrow.up.arrow.down",
        "exclamationmark.triangle", "point.3.connected.trianglepath.dotted",
    ]
}
struct Mark: View {
    var size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.245, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color(0xD8F5FF), Color(0x8DDAFF), Color(0x50B4FA)], startPoint: .topLeading,
                    endPoint: .bottomTrailing)
            )
            .frame(width: size, height: size)
            .overlay {
                Path { path in
                    path.move(to: .init(x: size * 0.246, y: size * 0.303))
                    path.addLine(to: .init(x: size * 0.444, y: size * 0.5))
                    path.addLine(to: .init(x: size * 0.246, y: size * 0.697))
                    path.move(to: .init(x: size * 0.548, y: size * 0.703))
                    path.addLine(to: .init(x: size * 0.753, y: size * 0.703))
                }.stroke(
                    Color(0x0E2942), style: StrokeStyle(lineWidth: size * 0.087, lineCap: .round, lineJoin: .round))
            }.accessibilityHidden(true)
    }
}
struct IceButton: ButtonStyle {
    var primary = false
    var compact = false
    var destructive = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: compact ? 12 : 13, weight: primary ? .semibold : .medium))
            .padding(.horizontal, compact ? 9 : 14).frame(minHeight: compact ? 26 : 32)
            .background(primary ? Color(0x8AD8FF) : Color.chip, in: RoundedRectangle(cornerRadius: 7))
            .foregroundStyle(destructive ? Color.bad : (primary ? Color(0x0B2945) : Color.ink))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}
struct Tool: View {
    let icon: String
    let help: String
    var selected: Bool = false
    var size: CGFloat = 28
    var tint: Color = .muted
    var action: () -> Void
    @Local private var hovered = false
    @Environment(\.isEnabled) private var enabled
    init(
        _ icon: String, _ help: String, selected: Bool = false, size: CGFloat = 28, tint: Color = .muted,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.help = help
        self.selected = selected
        self.size = size
        self.tint = tint
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size > 28 ? 15 : 13, weight: .medium)).frame(
                width: size, height: size
            )
            .contentShape(Rectangle()).background(
                selected ? Color.selected : hovered ? .chip : .clear, in: RoundedRectangle(cornerRadius: 6)
            )
            .foregroundStyle(selected ? Color.ice : hovered ? .ink : tint)
        }.buttonStyle(.plain).onHover { hovered = $0 }.help(help).accessibilityLabel(help).opacity(enabled ? 1 : 0.45)
    }
}
struct Hairline: View {
    var vertical = false
    var body: some View { Color.line.frame(width: vertical ? 1 : nil, height: vertical ? nil : 1) }
}
struct Card<Content: View>: View {
    var title: String
    let content: Content
    init(_ title: String = "", @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !title.isEmpty { Text(title).font(.system(size: 15, weight: .semibold)) }
            content
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.line))
    }
}
struct Hint: View {
    let text: String
    var warning: Bool
    init(_ text: String, warning: Bool = false) {
        self.text = text
        self.warning = warning
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: warning ? "exclamationmark.triangle" : "info.circle")
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
        }.font(.system(size: 12)).foregroundStyle(warning ? Color.hot : Color.muted)
            .padding(10).background(
                warning ? Color.warm : Color.chip.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
    }
}
struct FieldBox<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.muted)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
struct EditField: View {
    var title: String
    var placeholder: String
    @Binding var value: String
    var password: Bool
    init(_ title: String, _ value: Binding<String>, _ placeholder: String = "", password: Bool = false) {
        self.title = title
        self._value = value
        self.placeholder = placeholder
        self.password = password
    }
    var body: some View {
        FieldBox(title) {
            if password {
                SecureField(placeholder, text: $value).textFieldStyle(.roundedBorder)
            } else {
                TextField(placeholder, text: $value).textFieldStyle(.roundedBorder)
            }
        }
    }
}
struct SearchBar: View {
    let placeholder: String
    @Binding var query: String
    var onSearch: (() -> Void)?
    init(_ placeholder: String, text: Binding<String>, onSearch: (() -> Void)? = nil) {
        self.placeholder = placeholder
        _query = text
        self.onSearch = onSearch
    }
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Color.muted)
            TextField(placeholder, text: $query).textFieldStyle(.plain).onSubmit { onSearch?() }
            if !query.isEmpty { Tool("xmark.circle.fill", L("清除", "Clear"), size: 17) { query = "" } }
        }.padding(.horizontal, 10).frame(height: 33)
            .background(Color.canvas, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.line))
    }
}
struct ColorStrip: View {
    @Binding var choice: String
    var body: some View {
        HStack(spacing: 9) {
            ForEach(Design.colors, id: \.self) { c in
                Button {
                    choice = c
                } label: {
                    Circle().fill(Color.hex(c, .muted.opacity(0.28))).frame(width: 19, height: 19)
                        .overlay {
                            if choice == c {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(
                                    Color(0x0E243A))
                            } else if c.isEmpty {
                                Image(systemName: "minus").font(.caption2)
                            }
                        }
                }.help(c.nilIfEmpty ?? L("无标记", "None")).buttonStyle(.plain)
            }
        }
    }
}
struct SheetShell<Content: View, Actions: View>: View {
    let title: String
    var icon: String
    let width: CGFloat
    var content: Content
    var actions: Actions
    @Environment(\.dismiss) var dismiss
    init(
        _ title: String, _ icon: String, width: CGFloat = 540, @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.icon = icon
        self.width = width
        self.content = content()
        self.actions = actions()
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Color.ice)
                Text(title).font(.system(size: 18, weight: .semibold)).lineLimit(1)
                Spacer()
                Tool("xmark", L("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 21).frame(height: 58).background(Color.panel)
            Hairline()
            VStack(alignment: .leading, spacing: 15) { content }.padding(22).frame(
                maxWidth: .infinity, alignment: .leading)
            Hairline()
            HStack(spacing: 10) { actions }.padding(.horizontal, 20).padding(.vertical, 14).background(Color.panel)
        }.frame(width: min(width, (NSScreen.main?.visibleFrame.width ?? 1350) - 50)).foregroundStyle(Color.ink)
            .background(Color.canvas).tint(.ice).controlSize(.large)
    }
}
enum Dialog {
    static func alert(_ title: String, _ detail: String, icon: Bool = true) -> NSAlert {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.alertStyle = icon ? .warning : .informational
        return a
    }
    static func warn(_ title: String, _ detail: String = "") {
        let a = alert(title, detail)
        a.addButton(withTitle: L("好", "OK"))
        a.runModal()
    }
    static func confirm(_ title: String, _ detail: String, _ yes: String, destructive: Bool = true) -> Bool {
        confirmation(title, detail, yes, destructive: destructive).runModal() == .alertSecondButtonReturn
    }
    static func confirmation(_ title: String, _ detail: String, _ yes: String, destructive: Bool = true) -> NSAlert {
        let a = alert(title, detail)
        a.addButton(withTitle: L("取消", "Cancel")).keyEquivalent = "\r"
        let ok = a.addButton(withTitle: yes)
        ok.keyEquivalent = ""
        ok.hasDestructiveAction = destructive
        return a
    }
    static func runCloseConfirmation(_ alert: NSAlert) -> NSApplication.ModalResponse {
        guard alert.showsSuppressionButton else { return alert.runModal() }
        // Cancel already owns Return. Accept Escape as well, only while this alert is frontmost.
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.window === alert.window, NSApp.modalWindow === alert.window,
                event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            else { return event }
            alert.buttons.first?.performClick(nil)
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        return alert.runModal()
    }
    static func pick(_ title: String, _ detail: String, _ options: [String]) -> Int {
        let a = alert(title, detail)
        for option in options { a.addButton(withTitle: option) }
        return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
    static func input(
        _ title: String, _ value: String = "", hint: String = "", detail: String = "", secret: Bool = false
    ) -> String? {
        let (a, input) = inputPanel(title, detail: detail, secret: secret)
        input.stringValue = value
        input.placeholderString = hint
        return a.runModal() == .alertFirstButtonReturn ? input.stringValue : nil
    }
    private static func inputPanel(_ title: String, detail: String, secret: Bool) -> (NSAlert, NSTextField) {
        let a = alert(title, detail, icon: false)
        let frame = NSRect(x: 0, y: 0, width: 358, height: 27)
        let input: NSTextField = secret ? NSSecureTextField(frame: frame) : NSTextField(frame: frame)
        a.accessoryView = input
        a.window.initialFirstResponder = input
        a.addButton(withTitle: L("确定", "OK"))
        a.addButton(withTitle: L("取消", "Cancel"))
        return (a, input)
    }
    static func prompt(
        _ request: LoginPrompt, target: LoginPasswordTarget?, store: Catalog, allowSwitch: Bool
    ) -> PasswordAction? {
        if request.confirmation {
            return confirm(
                L("核对主机指纹", "Verify host fingerprint") + " · " + request.host.title, request.message,
                L("信任并继续", "Trust & connect"), destructive: false) ? .reply(LoginReply(value: "yes")) : nil
        }
        let (alert, field) = inputPanel(
            L("身份验证", "Authentication") + " · " + request.host.address, detail: request.message, secret: true)
        if request.isPassword, let target {
            alert.showsSuppressionButton = true
            let checkbox = alert.suppressionButton
            if target.host.credential != nil {
                checkbox?.title = L("记住密码，供所有关联会话使用", "Remember password for all linked sessions")
            } else if !target.savedSession {
                checkbox?.title = L("保存会话并记住密码", "Save session and remember password")
            } else {
                checkbox?.title = L("记住密码", "Remember password")
            }
            checkbox?.state = target.checkedByDefault(store.prefs) ? .on : .off
        }
        return runPasswordPanel(alert, field, store: store, user: request.passwordUser,
                                linked: request.host.credential, allowSwitch: allowSwitch)
    }

    static func ftpPassword(_ host: Host, store: Catalog) -> String? {
        let (alert, field) = inputPanel(
            "FTP · " + host.address, detail: L("请输入密码", "Enter password"), secret: true)
        guard case .reply(let reply) = runPasswordPanel(
            alert, field, store: store, user: host.login.user, linked: host.credential, allowSwitch: false)
        else { return nil }
        return reply.value
    }

    private static func runPasswordPanel(
        _ alert: NSAlert, _ field: NSTextField, store: Catalog, user: String?, linked: UUID?, allowSwitch: Bool
    ) -> PasswordAction? {
        if let user {
            let choices = store.passwordChoices(user: user, linked: linked, allowSwitch: allowSwitch)
            if !choices.isEmpty {
                alert.accessoryView = nil
                alert.accessoryView = PasswordChoiceView(alert: alert, field: field, user: user, choices: choices)
                alert.window.initialFirstResponder = field
            }
        }
        defer { field.stringValue = "" }
        guard alert.runModal() == .alertFirstButtonReturn, !store.isLocked else { return nil }
        if let choice = (alert.accessoryView as? PasswordChoiceView)?.selected, let user {
            return store.passwordAction(choice, user: user, linked: linked, allowSwitch: allowSwitch)
        }
        return .reply(LoginReply(
            value: field.stringValue, remember: alert.showsSuppressionButton && alert.suppressionButton?.state == .on))
    }
    static func files(folders: Bool = false, multiple: Bool = false, either: Bool = false, at: URL? = nil) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folders || either
        panel.canChooseFiles = !folders || either
        panel.allowsMultipleSelection = multiple
        panel.directoryURL = at
        return panel.runModal() == .OK ? panel.urls : []
    }
    static func destination(_ name: String, at: URL? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = at
        return panel.runModal() == .OK ? panel.url : nil
    }
    static func copy(_ value: String) {
        let p = NSPasteboard.general
        p.clearContents()
        p.setString(value, forType: .string)
    }
}
struct Modal: Identifiable {
    let id = UUID()
    let body: AnyView
    init<V: View>(_ view: V) { body = AnyView(view) }
}
extension Binding where Value == String {
    static func field(_ dictionary: Binding<[String: String]>, _ key: String) -> Binding<String> {
        .init(get: { dictionary.wrappedValue[key] ?? "" }, set: { dictionary.wrappedValue[key] = $0 })
    }
}
