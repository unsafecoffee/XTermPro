import AppKit
import SwiftUI

final class CaptureView: NSView {
    var onKey: ((String) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self {
            keyDown(with: event)
            return true
        }
        return false
    }
    override func keyDown(with event: NSEvent) {
        guard !event.isARepeat else { return }
        let labels: [UInt16: String] = [
            36: "enter", 76: "enter", 53: "escape", 49: "space", 126: "up", 125: "down", 30: "]", 33: "[", 24: "=",
            27: "-",
        ]
        guard let key = labels[event.keyCode] ?? event.characters(byApplyingModifiers: [])?.lowercased(), !key.isEmpty
        else { return }
        let flags = event.modifierFlags
        let signature = [
            flags.contains(.command) ? "cmd" : nil, flags.contains(.control) ? "ctrl" : nil,
            flags.contains(.option) ? "opt" : nil, flags.contains(.shift) ? "shift" : nil, key,
        ].compactMap { $0 }.joined(separator: "+")
        onKey?(signature)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self) }
    }
}
struct CaptureBox: NSViewRepresentable {
    @Binding var value: String
    func makeNSView(context: Context) -> CaptureView {
        let v = CaptureView()
        v.onKey = { value = $0 }
        return v
    }
    func updateNSView(_ view: CaptureView, context: Context) {}
}
struct ShortcutSheet: View {
    @ObservedObject var draft: SettingsDraft
    var id: String
    var title: String
    @Local var signature = ""
    @Local var message = ""
    @Environment(\.dismiss) var dismiss
    var body: some View {
        SheetShell(title, "keyboard", width: 456) {
            Text(L("按下新的快捷键", "Press the new shortcut")).foregroundStyle(Color.muted)
            Text(signature.isEmpty ? draft.prefs.combo(id).display : KeyCombo(signature).display)
                .font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(Color.ice)
                .frame(maxWidth: .infinity, minHeight: 70).background(
                    Color.panel, in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay(CaptureBox(value: $signature))
            if !message.isEmpty { Text(message).foregroundStyle(Color.bad) }
        } actions: {
            Button(L("默认值", "Default")) { signature = KeyMap.defaults[id] ?? "" }.buttonStyle(.plain).foregroundStyle(
                Color.ice)
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button(L("确定", "OK")) { save() }.buttonStyle(IceButton(primary: true)).disabled(signature.isEmpty)
        }
    }
    func save() {
        let composer = ["send", "newline", "sendAll", "previousItem", "nextItem", "returnFocus"].contains(id)
        let combo = KeyCombo(signature)
        guard KeyCombo.valid(signature, modified: !composer),
            !["cmd+q", "cmd+v", "cmd+x", "cmd+a", "cmd+c", "cmd+z", "cmd+,", "cmd+m", "cmd+h"].contains(signature),
            !KeyMap.defaults.keys.contains(where: { $0 != id && draft.prefs.combo($0).display == combo.display }),
            !draft.store.data.snippets.contains(where: { KeyCombo($0.shortcut).display == combo.display })
        else {
            message = L("此组合无效或已被占用，请更换。", "Invalid or conflicting shortcut. Try another.")
            return
        }
        draft.set("key." + id, signature)
        dismiss()
    }
}
