import AppKit

// Keep a tab drag local to XTerm Pro. The same screen point drives the
// insertion marker, pane preview and drop, including over a live terminal.
final class TabMotion {
    private let panel: NSPanel
    private weak var marker: PaneHandle?
    private weak var revealTarget: PaneHandle?
    private var revealTimer: Timer?
    private var pointer = CGPoint.zero
    var target: Session? { marker?.tab }
    var after: Bool { marker?.insertAfter == true }

    init(_ tab: Session) {
        let label = NSTextField(labelWithString: String(tab.label.prefix(42)))
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = NSColor(rgb: 0xE4EFFA)
        label.lineBreakMode = .byTruncatingMiddle
        let size = CGSize(width: min(220, max(108, label.intrinsicContentSize.width + 36)), height: 32)
        panel = NSPanel(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let background = NSView(frame: CGRect(origin: .zero, size: size))
        background.wantsLayer = true
        background.layer?.cornerRadius = 7
        background.layer?.backgroundColor = NSColor(rgb: 0x214764).withAlphaComponent(0.96).cgColor
        let dot = NSView(frame: CGRect(x: 10, y: 12, width: 8, height: 8))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = NSColor.hex(tab.color, NSColor(rgb: 0x87D8FF)).cgColor
        background.addSubview(dot)
        label.frame = CGRect(x: 23, y: 7, width: size.width - 32, height: 18)
        background.addSubview(label)
        panel.contentView = background
    }

    // SwiftUI can report the whole scroll viewport as each handle's visibleRect.
    // Convert the full bounds of each label into the strip's coordinate space.
    static func insertion(at point: CGPoint, in strip: NSView, tabs: [Session], from tab: Session)
        -> (handle: PaneHandle, after: Bool)?
    {
        guard strip.bounds.contains(point), !strip.isHiddenOrHasHiddenAncestor else { return nil }
        let source = tabs.firstIndex { $0 === tab }
        for (index, item) in tabs.enumerated() where item !== tab {
            guard let view = item.tabHandle, view.tab === item, view.window === strip.window,
                !view.isHiddenOrHasHiddenAncestor
            else {
                continue
            }
            let frame = strip.convert(view.bounds, from: view)
            guard !frame.isEmpty, frame.intersects(strip.bounds) else { continue }
            guard
                frame.contains(point) || (item === tabs.last && point.x >= frame.maxX)
                    || (item === tabs.first && point.x < frame.minX)
            else { continue }
            // On a neighbor, the near edge is already the original slot.
            // Keep that dead zone inside the icon/padding, even on long titles.
            var after = point.x >= frame.midX
            if let source {
                let inset = abs(index - source) == 1 ? min(24, frame.width / 4) : frame.width / 3
                if point.x >= frame.minX + inset && point.x <= frame.maxX - inset { after = source < index }
                let offset = index + (after ? 1 : 0)
                if offset == source || offset == source + 1 { return nil }
            }
            return (view, after)
        }
        return nil
    }

    // When the row overflows, dwell at an edge to reveal one more label.
    static func nextHiddenTab(at point: CGPoint, in strip: NSView, tabs: [Session]) -> PaneHandle? {
        let bounds = strip.bounds
        guard bounds.contains(point), !strip.isHiddenOrHasHiddenAncestor else { return nil }
        let edge = min(24, bounds.width / 4)
        let left = point.x < bounds.minX + edge
        guard left || point.x >= bounds.maxX - edge else { return nil }
        for i in tabs.indices {
            let item = tabs[left ? tabs.count - 1 - i : i]
            guard let view = item.tabHandle, view.tab === item, view.window === strip.window,
                !view.isHiddenOrHasHiddenAncestor
            else { continue }
            let frame = strip.convert(view.bounds, from: view)
            guard !frame.isEmpty else { continue }
            if left ? frame.minX < bounds.minX - 0.5 : frame.maxX > bounds.maxX + 0.5 { return view }
        }
        return nil
    }

    private func scheduleReveal(_ next: PaneHandle?, in desk: Desk?, from tab: Session) {
        if let next, next === revealTarget, revealTimer != nil { return }
        revealTimer?.invalidate()
        revealTimer = nil
        revealTarget = next
        guard let next, let desk else { return }
        let timer = Timer(timeInterval: 0.28, repeats: false) { [weak self, weak desk, weak tab, weak next] _ in
            guard let self, let desk, let tab, let next else { return }
            self.revealTimer = nil
            guard !desk.store.isLocked, !desk.isClosing, desk.modal == nil, next.window === desk.window,
                next.scrollToVisible(next.bounds)
            else { return }
            self.track(self.pointer, in: desk, from: tab)
        }
        revealTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func move(to point: CGPoint, in desk: Desk?, from tab: Session) {
        panel.setFrameTopLeftPoint(CGPoint(x: point.x + 10, y: point.y - 13))
        if !panel.isVisible { panel.orderFront(nil) }
        track(point, in: desk, from: tab)
    }

    func track(_ point: CGPoint, in desk: Desk?, from tab: Session) {
        pointer = point
        var insertion: (handle: PaneHandle, after: Bool)?
        var next: PaneHandle?
        if let desk, let window = desk.window {
            let windowPoint = window.convertPoint(fromScreen: point)
            func check(_ strip: NSView?, _ members: @autoclosure () -> [Session]) -> Bool {
                guard let strip, strip.window === window else { return false }
                let local = strip.convert(windowPoint, from: nil)
                guard strip.bounds.contains(local), !strip.isHiddenOrHasHiddenAncestor else { return false }
                let tabs = members()
                insertion = Self.insertion(at: local, in: strip, tabs: tabs, from: tab)
                next = Self.nextHiddenTab(at: local, in: strip, tabs: tabs)
                return true
            }
            if desk.showingDock, let dock = desk.dock {
                for group in dock.groups {
                    let strip = desk.canvas.groupStrips.object(forKey: group.id as NSUUID)
                    if check(strip, group.tabs.compactMap { desk.tabs[id: $0] }) { break }
                }
            } else {
                _ = check(desk.canvas.tabStrip, desk.tabs)
            }
        }
        scheduleReveal(next, in: desk, from: tab)
        let hit = insertion?.handle
        if marker !== hit {
            marker?.insertAfter = nil
            marker = hit
        }
        if marker?.insertAfter != insertion?.after { marker?.insertAfter = insertion?.after }
    }
    func cancel() {
        revealTimer?.invalidate()
        revealTimer = nil
        revealTarget = nil
        marker?.insertAfter = nil
        marker = nil
        panel.orderOut(nil)
    }
    deinit {
        revealTimer?.invalidate()
        panel.orderOut(nil)
    }
}
