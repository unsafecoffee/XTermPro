import AppKit
import SwiftUI

// SwiftUI's onDrag doesn't tell us where an unhandled drag ended. A small
// native tracking view provides that callback, leaving secondary clicks to
// the SwiftUI context menu and the close button to its own hit target.
struct TabMotion: NSViewRepresentable {
    let tab: Session
    var rename: () -> Void
    func makeNSView(context: Context) -> TabHandle {
        let view = TabHandle()
        view.registerForDraggedTypes([TabHandle.type])
        return view
    }
    func updateNSView(_ view: TabHandle, context: Context) {
        view.tab = tab
        view.rename = rename
    }
    static func dismantleNSView(_ view: TabHandle, coordinator: ()) { view.rename = nil }
}

final class TabHandle: NSView, NSDraggingSource {
    static let type = NSPasteboard.PasteboardType("org.xtermpro.tab")
    weak var tab: Session?
    var rename: (() -> Void)?
    var origin: NSPoint?
    var tracking = false
    private var cancelled = false
    private var monitor: Any?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let event = NSApp.currentEvent,
            event.type == .rightMouseDown || event.type == .rightMouseUp || event.modifierFlags.contains(.control)
        {
            return nil
        }
        return super.hitTest(point)
    }
    override func mouseDown(with event: NSEvent) {
        guard tab?.desk?.store.isLocked == false else { return }
        tracking = false
        origin = event.locationInWindow
        if event.clickCount == 2 {
            origin = nil
            rename?()
        }
    }
    override func mouseUp(with event: NSEvent) {
        defer { origin = nil }
        guard origin != nil, !tracking, let tab, tab.desk?.store.isLocked == false else { return }
        tab.desk?.select(tab)
    }
    override func mouseDragged(with event: NSEvent) {
        guard !tracking, let tab, let origin,
            hypot(event.locationInWindow.x - origin.x, event.locationInWindow.y - origin.y) >= 4
        else { return }
        let paste = NSPasteboardItem()
        paste.setString(tab.id.uuidString, forType: Self.type)
        let item = NSDraggingItem(pasteboardWriter: paste)
        let label = String(tab.label.prefix(22))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white,
        ]
        let size = NSSize(width: max(110, label.size(withAttributes: attrs).width + 32), height: 34)
        let image = NSImage(size: size, flipped: false) { bounds in
            NSColor(rgb: 0x245574).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
            label.draw(at: NSPoint(x: 16, y: 9), withAttributes: attrs)
            return true
        }
        let p = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(
            NSRect(x: p.x - 22, y: p.y - size.height / 2, width: size.width, height: size.height), contents: image)
        tracking = true
        cancelled = false
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.cancelled = true }
            return event
        }
        let operation = beginDraggingSession(with: [item], event: event, source: self)
        operation.animatesToStartingPositionsOnCancelOrFail = false
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation
    {
        context == .withinApplication ? .move : []
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        tracking = false
        origin = nil
        guard operation.isEmpty, !cancelled, NSEvent.pressedMouseButtons & 1 == 0,
            let tab, let desk = tab.desk, !desk.isClosing, !desk.store.isLocked,
            !desk.studio.windows.contains(where: {
                $0.window?.isVisible == true && $0.window?.frame.contains(point) == true
            })
        else { return }
        DispatchQueue.main.async { [weak desk, weak tab] in
            if let tab, tab.desk === desk { desk?.pop(tab, at: point) }
        }
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let other = (sender.draggingSource as? TabHandle)?.tab, other !== tab, tab?.desk?.store.isLocked == false
        else { return [] }
        return .move
    }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let target = tab, let desk = target.desk, let other = (sender.draggingSource as? TabHandle)?.tab,
            other !== tab, !desk.store.isLocked
        else { return false }
        desk.moveTab(other.id, before: target.id)
        return true
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}
