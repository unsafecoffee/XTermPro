import AppKit
import SwiftUI

final class CodeInput: NSTextView {
    var keyAction: ((CodeInput, NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), keyAction?(self, event) == true { return }
        super.keyDown(with: event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, !hasMarkedText(), keyAction?(self, event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    func selectMatch(_ term: String) {
        guard !term.isEmpty else { return }
        let text = string as NSString
        let start = min(text.length, NSMaxRange(selectedRange()))
        var range = text.range(
            of: term, options: .caseInsensitive, range: NSRange(location: start, length: text.length - start))
        if range.location == NSNotFound { range = text.range(of: term, options: .caseInsensitive) }
        guard range.location != NSNotFound else {
            NSSound.beep()
            return
        }
        setSelectedRange(range)
        scrollRangeToVisible(range)
        showFindIndicator(for: range)
    }
    func substitute(_ term: String, _ replacement: String, all: Bool) {
        guard !term.isEmpty, isEditable else { return }
        let text = string as NSString
        let range = selectedRange()
        if all {
            let full = NSRange(location: 0, length: text.length)
            let updated = string.replacingOccurrences(of: term, with: replacement, options: .caseInsensitive)
            if updated != string { insertText(updated, replacementRange: full) }
        } else {
            if text.substring(with: range).caseInsensitiveCompare(term) != .orderedSame {
                selectMatch(term)
                return
            }
            insertText(replacement, replacementRange: range)
            selectMatch(term)
        }
    }
    func recolor() {
        guard let layout = layoutManager, let length = textStorage?.length else { return }
        let full = NSRange(location: 0, length: length)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
        guard length > 0, length <= 512000 else { return }
        let source = string
        for (expr, color) in CodeInput.patterns {
            expr.enumerateMatches(in: source, range: full) { match, _, _ in
                if let match {
                    layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: match.range)
                }
            }
        }
    }
    private static let patterns: [(NSRegularExpression, NSColor)] = [
        (
            #"\b(if|else|elif|fi|then|case|esac|for|until|in|do|done|while|break|continue|function|return|exit|export|import|from|let|const|def|class|true|false|null|sudo|echo|printf|awk|sed|grep|cat|cd|ls|docker|apt|systemctl)\b"#,
            NSColor.theme(0x90D7FF, 0x076AAD)
        ),
        (#"\b\d+(\.\d+)?\b|\$[a-zA-Z0-9_]+|\$\{[^}\n]+\}"#, NSColor.theme(0xF5BD87, 0x975413)),
        (#""([^"\\\n]|\\.)*"|'[^'\n]*'"#, NSColor.theme(0x82D6BB, 0x0C7757)),
        (#"(?m)(^|\s)(#|//).*?$"#, NSColor.theme(0x8DA2BD, 0x697C90)),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
}
final class LineRuler: NSRulerView {
    weak var input: CodeInput?
    init(_ scroll: NSScrollView, text: CodeInput) {
        input = text
        super.init(scrollView: scroll, orientation: .verticalRuler)
        clientView = text
        ruleThickness = 45
    }
    required init(coder: NSCoder) { fatalError() }
    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSColor.theme(0x152334, 0xEFF5FB).setFill()
        bounds.fill()
        guard let text = input, let layout = text.layoutManager, let tc = text.textContainer else { return }
        let target = text.visibleRect
        let visible = layout.glyphRange(forBoundingRect: target, in: tc)
        let source = text.string as NSString
        let offset = convert(NSPoint.zero, from: text).y + text.textContainerInset.height
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let attr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        var i = visible.location
        var line = 1
        if i > 0 && i < layout.numberOfGlyphs {
            let j = layout.characterIndexForGlyph(at: i)
            line = source.substring(to: min(source.length, j)).utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
        }
        if source.length == 0 {
            ("1" as NSString).draw(at: .init(x: 29, y: offset + 1), withAttributes: attr)
            return
        }
        while i < min(NSMaxRange(visible), layout.numberOfGlyphs) {
            var range = NSRange()
            let lineRect = layout.lineFragmentRect(forGlyphAt: i, effectiveRange: &range)
            let ci = layout.characterIndexForGlyph(at: range.location)
            if ci == 0 || ci <= source.length && source.character(at: ci - 1) == 10 {
                let label = String(line) as NSString
                label.draw(
                    at: .init(
                        x: ruleThickness - label.size(withAttributes: attr).width - 8, y: lineRect.minY + offset + 1),
                    withAttributes: attr)
                line += 1
            }
            if NSMaxRange(range) <= i { break }
            i = NSMaxRange(range)
        }
    }
}
struct CodePad: NSViewRepresentable {
    @Binding var text: String
    var code = true
    var editable = true
    var point: CGFloat = 13
    var focus: UUID?
    var keys: ((CodeInput, NSEvent) -> Bool)?
    var ready: ((CodeInput) -> Void)?
    var changed: ((String) -> Void)?
    class Delegate: NSObject, NSTextViewDelegate {
        var parent: CodePad
        var last: UUID?
        weak var input: CodeInput?
        var updating = false
        var repaint: DispatchWorkItem?
        init(_ v: CodePad) {
            parent = v
            last = v.focus
        }
        func textDidChange(_ notification: Notification) {
            guard !updating, let input else { return }
            let value = input.string
            if parent.text != value {
                parent.text = value
                parent.changed?(value)
            }
            if parent.code {
                input.enclosingScrollView?.verticalRulerView?.needsDisplay = true
                repaint?.cancel()
                let item = DispatchWorkItem { [weak input] in input?.recolor() }
                repaint = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: item)
            }
        }
    }
    func makeCoordinator() -> Delegate { Delegate(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 60))
        let input = CodeInput(frame: scroll.bounds)
        input.isRichText = false
        input.importsGraphics = false
        input.allowsUndo = true
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.isAutomaticSpellingCorrectionEnabled = false
        input.isAutomaticLinkDetectionEnabled = false
        input.isContinuousSpellCheckingEnabled = false
        input.usesFindBar = true
        input.drawsBackground = false
        input.backgroundColor = .clear
        input.font = .monospacedSystemFont(ofSize: point, weight: .regular)
        input.textColor = NSColor(Color.ink)
        input.insertionPointColor = NSColor(Color.ice)
        input.textContainerInset = NSSize(width: 5, height: code ? 10 : 8)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.minSize = .zero
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.textContainer?.widthTracksTextView = true
        input.textContainer?.containerSize = NSSize(
            width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        input.delegate = context.coordinator
        context.coordinator.input = input
        scroll.documentView = input
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        if code {
            scroll.verticalRulerView = LineRuler(scroll, text: input)
            scroll.hasVerticalRuler = true
            scroll.rulersVisible = true
        }
        if let ready { DispatchQueue.main.async { [weak input] in if let input { ready(input) } } }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let delegate = context.coordinator
        guard let input = delegate.input else { return }
        delegate.parent = self
        input.keyAction = keys
        input.isEditable = editable
        if input.string != text && !input.hasMarkedText() {
            delegate.updating = true
            input.string = text
            input.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            if !code { input.scrollRangeToVisible(input.selectedRange()) }
            if code {
                input.recolor()
                scroll.verticalRulerView?.needsDisplay = true
            }
            delegate.updating = false
        }
        if delegate.last != focus {
            delegate.last = focus
            DispatchQueue.main.async { [weak input] in if let input { input.window?.makeFirstResponder(input) } }
        }
    }
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Delegate) {
        coordinator.repaint?.cancel()
        coordinator.input?.keyAction = nil
        coordinator.input?.delegate = nil
    }
}
struct ScriptField: View {
    @Binding var source: String
    @Local var term = ""
    @Local var replace = ""
    @Local private var handle: CodeInput?
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField(L("查找", "Find"), text: $term).onSubmit { handle?.selectMatch(term) }
                Tool("chevron.down", L("下一个", "Find next"), size: 22) { handle?.selectMatch(term) }
                TextField(L("替换为", "Replace with"), text: $replace)
                Button(L("替换", "Replace")) { handle?.substitute(term, replace, all: false) }.buttonStyle(.plain)
                Button(L("全部", "All")) { handle?.substitute(term, replace, all: true) }.buttonStyle(.plain)
            }.controlSize(.small).padding(7).background(Color.panel)
            Hairline()
            CodePad(text: $source, ready: { handle = $0 })
        }.background(Color.canvas).clipShape(RoundedRectangle(cornerRadius: 7)).overlay(
            RoundedRectangle(cornerRadius: 7).stroke(Color.line))
    }
}
