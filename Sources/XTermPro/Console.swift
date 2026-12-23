import AppKit
import SwiftTerm
import SwiftUI
import UniformTypeIdentifiers

/// Mouse notches are discrete. Trackpad deltas are pixels and arrive in bursts.
struct WheelZoom {
    private var accumulated: CGFloat = 0
    private var lastTime: TimeInterval = 0

    mutating func steps(_ y: CGFloat, precise: Bool, inverted: Bool, time: TimeInterval, began: Bool) -> Int {
        guard y.isFinite, y != 0 else { return 0 }
        let delta = inverted ? -y : y
        if !precise {
            accumulated = 0
            return delta > 0 ? 1 : -1
        }
        if began || time - lastTime > 0.3 || delta * accumulated < 0 { accumulated = 0 }
        lastTime = time
        accumulated += delta
        let threshold: CGFloat = 32
        let steps = Int((accumulated / threshold).clamped(-2...2))
        accumulated = accumulated.truncatingRemainder(dividingBy: threshold)
        return steps
    }
}

// The view owns one PTY. Out-of-band terminal replies (DA, DSR, mouse reports)
// must never be broadcast to another session.
final class ConsoleView: LocalProcessTerminalView {
    weak var session: Session?
    var incoming: ((ArraySlice<UInt8>) -> Bool)?
    var gbk = false
    private var rest = Data()
    private let gbEncoding = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    private var keywordSignature = ""
    private var wordPattern: String?
    private var wheel = WheelZoom()
    private var configuredSize = 14
    private(set) var zoomSize: Int?

    func zoomWheel(_ event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        let steps = wheel.steps(
            event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
            inverted: event.isDirectionInvertedFromDevice, time: event.timestamp, began: event.phase.contains(.began))
        if steps != 0 { zoomText(steps) }
    }
    func zoomText(_ steps: Int) {
        let size = steps == 0 ? configuredSize : ((zoomSize ?? configuredSize) + steps).clamped(9...44)
        zoomSize = steps == 0 ? nil : size
        if font.pointSize != CGFloat(size) { font = NSFontManager.shared.convert(font, toSize: CGFloat(size)) }
    }

    func apply(_ prefs: Preferences) {
        let light = prefs.terminalIsLight
        let size = prefs.number("fontSize", 9...44)
        if size != configuredSize { zoomSize = nil }
        configuredSize = size
        let pointSize = CGFloat(zoomSize ?? size)
        let base =
            NSFont(name: prefs["font"], size: pointSize) ?? .monospacedSystemFont(ofSize: pointSize, weight: .regular)
        if font != base { font = base }
        let gap = CGFloat(prefs.number("spacing", 100...180)) / 100
        if lineSpacing != gap { lineSpacing = gap }
        nativeForegroundColor = prefs.terminalForeground
        let illustrated = session?.desk?.store.wallpaper != nil
        nativeBackgroundColor = prefs.terminalBackground
        backgroundOpacity = illustrated ? 0 : 1
        caretTextColor = illustrated ? prefs.terminalBackground : nil
        caretColor = prefs.terminalCursor
        selectedTextBackgroundColor = NSColor(rgb: light ? 0xC8E9FE : 0x285579)
        selectedTextForegroundColor = nativeForegroundColor
        let blink = prefs.enabled("blink")
        let cursor: CursorStyle
        switch prefs["cursor"] {
        case "bar": cursor = blink ? .blinkBar : .steadyBar
        case "underline": cursor = blink ? .blinkUnderline : .steadyUnderline
        default: cursor = blink ? .blinkBlock : .steadyBlock
        }
        terminal.setCursorStyle(cursor)
        gbk = prefs["encoding"] == "GBK"
        changeScrollback(prefs.number("scroll", 100...200000))
        let pattern = prefs.enabled("regexSelection") ? prefs["wordPattern"] : nil
        if pattern != wordPattern {
            wordPattern = pattern
            selection.wordRangeProvider = nil
            if let pattern, let rule = try? WordSelection(pattern) {
                selection.wordRangeProvider = { [weak terminal] position, lineAt in
                    guard let terminal else { return nil }
                    return rule.range(at: position, in: terminal, lineAt: lineAt)
                }
            }
        }
        markedForeground = NSColor(rgb: light ? 0xB04316 : 0xFFC47D)
        let keywords = prefs["keywords"]
        if keywordSignature != keywords {
            keywordSignature = keywords
            let pattern = keywords.parts.prefix(40).map { NSRegularExpression.escapedPattern(for: $0) }.joined(
                separator: "|")
            markedColumns = nil
            if !pattern.isEmpty, let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                markedColumns = { [weak self] line, count in
                    guard let self else { return [] }
                    var text = ""
                    var positions = [Int]()
                    var end = 0
                    while end < count {
                        let cell = line[end]
                        let ch: Character = self.terminal.getCharacter(for: cell)
                        text.append(ch)
                        positions.append(contentsOf: repeatElement(end, count: ch.utf16.count))
                        end += max(1, Int(cell.width))
                    }
                    positions.append(end)
                    var marked = IndexSet()
                    for match in re.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)) {
                        let lo = positions[match.range.location]
                        let hi = positions[NSMaxRange(match.range)]
                        if hi > lo { marked.insert(integersIn: lo..<hi) }
                    }
                    return marked
                }
            }
        }
        needsDisplay = true
        registerForDraggedTypes([.fileURL])
    }
    func write(_ data: Data) {
        guard process.running else { return }
        if session?.freshDirectory == true, data.contains(13) || data.contains(10) {
            session?.freshDirectory = false
        }
        let bytes: [UInt8]
        if gbk, let encoded = String(data: data, encoding: .utf8)?.data(using: gbEncoding, allowLossyConversion: true) {
            bytes = Array(encoded)
        } else {
            bytes = Array(data)
        }
        process.send(data: bytes[...])
    }
    override func send(source: Terminal, data: ArraySlice<UInt8>) {
        process.send(data: data)
    }
    override func dataReceived(slice: ArraySlice<UInt8>) {
        if incoming?(slice) == true { return }
        if gbk {
            var buffer = rest
            buffer.append(contentsOf: slice)
            rest = Data()
            if let str = String(data: buffer, encoding: gbEncoding) {
                feed(text: str)
                session?.displayed(str)
                return
            }
            if buffer.count > 0, let str = String(data: buffer.dropLast(), encoding: gbEncoding) {
                rest = Data(buffer.suffix(1))
                feed(text: str)
                session?.displayed(str)
                return
            }
        }
        feed(byteArray: slice)
        var logBytes = rest
        logBytes.append(contentsOf: slice)
        rest = Data()
        if let lead = logBytes.suffix(4).lastIndex(where: { $0 & 0xC0 != 0x80 }), logBytes[lead] >= 0xC2 {
            let n = logBytes[lead] < 0xE0 ? 2 : logBytes[lead] < 0xF0 ? 3 : 4
            if logBytes.endIndex - lead < n {
                rest = Data(logBytes[lead...])
                logBytes.removeSubrange(lead...)
            }
        }
        session?.displayed(logBytes.string)
    }
    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.session?.view === self else { return }
            self.session?.didEnd(exitCode)
        }
    }
    override func keyDown(with event: NSEvent) {
        // Let the shell's own line editor search history. Fn+arrows arrive as
        // Page keys, sometimes also carrying the numeric-pad modifier.
        guard let key = event.specialKey, key == .pageUp || key == .pageDown,
            !terminal.isCurrentBufferAlternate, terminal.keyboardEnhancementFlags.isEmpty, !hasMarkedText(),
            event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        else {
            super.keyDown(with: event)
            return
        }
        selection.active = false
        if event.modifierFlags.contains(.shift) {
            if key == .pageUp { scrollUp(lines: terminal.rows) } else { scrollDown(lines: terminal.rows) }
        } else {
            send(key == .pageUp ? EscapeSequences.cmdPageUp : EscapeSequences.cmdPageDown)
        }
    }
    override func mouseDown(with event: NSEvent) {
        session?.activate(focus: false)
        if let window, window.firstResponder !== self { window.makeFirstResponder(self) }
        super.mouseDown(with: event)
    }
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if session?.prefs["mouse"] != "standard", selectionActive, let s = getSelection(), !s.isEmpty { Dialog.copy(s) }
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let session else { return }
        session.activate()
        if session.prefs["mouse"] == "paste" && !event.modifierFlags.contains(.shift) {
            paste(nil)
        } else {
            NSMenu.popUpContextMenu(session.consoleMenu(), with: event, for: self)
        }
    }
    override func paste(_ sender: Any?) {
        guard let session else { return }
        let pb = NSPasteboard.general
        if let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !files.isEmpty
        {
            session.accept(files)
            return
        }
        let clipboardVersion = pb.changeCount
        let connection = session.serial
        let syncing = session.desk?.sync == true
        guard let value = pb.string(forType: .string), !value.isEmpty, session.live else { return }
        if !CommandCheck.validText(value) {
            Dialog.warn(L("剪贴板含有控制字符，已取消粘贴", "Control characters in clipboard. Paste cancelled."))
            return
        }
        // Check the entire input before SwiftTerm sends the opening
        // bracketed paste marker to the other terminals.
        if syncing {
            if value.contains(where: \.isNewline) || session.authPrompt || CommandCheck.sensitive(value, session.prefs)
                || CommandCheck.isNestedLogin(value.clean)
            {
                session.desk?.pauseSync(
                    L(
                        "已停止同步且未粘贴。请在单个终端操作，或用撰写栏发送多行。",
                        "Sync stopped. Paste into one terminal or use the composer for multiple lines."))
                return
            }
            guard let desk = session.desk, let targets = desk.validated(interactive: true),
                targets.contains(where: { $0 === session }),
                targets.allSatisfy({ $0.view.terminal.bracketedPasteMode == terminal.bracketedPasteMode })
            else {
                session.desk?.pauseSync(L("粘贴模式不同，已停止同步且未发送。", "Paste modes differ. Sync stopped before sending."))
                return
            }
        }
        if (session.prefs.enabled("confirmPaste") && value.contains(where: \.isNewline))
            || CommandCheck.hit(value, prefs: session.prefs) != nil
        {
            guard
                Dialog.confirm(
                    L("确认粘贴到终端？", "Paste into terminal?"), session.title + "\n\n" + value.cut(1200), L("粘贴", "Paste"))
            else { return }
        }
        guard self.session === session, connection == session.serial, session.active, session.live,
            session.desk?.store.isLocked == false, session.desk?.sync == syncing, pb.changeCount == clipboardVersion
        else {
            session.desk?.message(L("剪贴板或连接已变化，未粘贴。", "Clipboard or connection changed. Paste cancelled."))
            return
        }
        if CommandCheck.isNestedLogin(value.clean) { session.directoryUnknown() }
        pasteValidatedText(value)
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard
            sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        else { return [] }
        if let session {
            session.desk?.dropHint =
                session.host == nil
                ? L("插入本地文件路径", "Insert local paths")
                : session.title + "   →   " + (session.uploadFolder ?? L("选择远程目录…", "Choose remote folder…"))
        }
        return .copy
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { session?.desk?.dropHint = nil }
    override func draggingEnded(_ sender: any NSDraggingInfo) { session?.desk?.dropHint = nil }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let session else { return false }
        session.desk?.dropHint = nil
        guard
            let urls = sender.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
        else { return false }
        DispatchQueue.main.async { [weak session] in session?.accept(urls) }
        return true
    }
    var currentLine: String {
        let pos = terminal.getCursorLocation()
        return terminal.getLine(row: pos.y)?.translateToString(
            trimRight: true, endCol: min(pos.x, terminal.cols), skipNullCellsFollowingWide: true,
            characterProvider: { [weak self] ch in self?.terminal.getCharacter(for: ch) ?? " " }) ?? ""
    }
    func focus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let session = self.session, session.active, session.view === self,
                let desk = session.desk, desk.section == .terminal, !desk.store.isLocked, desk.modal == nil,
                let win = self.window, win.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor,
                win.firstResponder !== self
            else {
                return
            }
            win.makeFirstResponder(self)
        }
    }
    func find() {
        let item = NSMenuItem()
        item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        performFindPanelAction(item)
    }
}

struct ConsoleMount: NSViewRepresentable {
    let session: Session
    let desk: Desk
    let groupID: UUID?
    let split: Bool

    // SwiftUI can update an outgoing pane after updating the destination.
    // Only the current owner may reparent a running terminal's native view.
    private var ownsSession: Bool {
        guard session.desk === desk, desk.section == .terminal, desk.tabs[id: session.id] === session,
            desk.paneZoom == nil || desk.paneZoom == session.id
        else { return false }
        if let tree = desk.dock {
            guard let live = tree.containing(session.id) else { return false }
            return live.id == groupID && live.active == session.id
        }
        guard groupID == nil else { return false }
        if split { return desk.freePanes.contains(session.id) }
        return desk.freePanes.isEmpty && desk.selected == session.id
    }

    func makeNSView(context: Context) -> NSView {
        let box = NSView(frame: session.view.frame)
        updateNSView(box, context: context)
        return box
    }
    func updateNSView(_ container: NSView, context: Context) {
        guard ownsSession else { return }
        let view = session.view
        if view.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            view.removeFromSuperview()
            view.autoresizingMask = [.width, .height]
            if container.bounds.width > 30 && container.bounds.height > 30 { view.frame = container.bounds }
            container.addSubview(view)
            if session.desk?.selected == session.id { view.focus() }
        }
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        nsView.subviews.forEach { $0.removeFromSuperview() }
    }
}

final class MenuAction: NSMenuItem {
    private var run: (() -> Void)?
    init(
        _ title: String, key: String = "", mods: NSEvent.ModifierFlags = .command, enabled: Bool = true,
        _ handler: @escaping () -> Void
    ) {
        super.init(title: title, action: #selector(invokeAction), keyEquivalent: key)
        self.run = handler
        target = self
        keyEquivalentModifierMask = mods
        isEnabled = enabled
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func invokeAction() { run?() }
}
