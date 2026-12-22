import AppKit
import SwiftUI

struct DockDivider: NSViewRepresentable {
    let desk: Desk
    let divider: DockLayout.Divider

    func makeNSView(context: Context) -> DockGrip { DockGrip() }
    func updateNSView(_ view: DockGrip, context: Context) {
        view.desk = desk
        view.divider = divider
    }
    static func dismantleNSView(_ view: DockGrip, coordinator: ()) {
        view.endTracking()
    }
}

/// A wider hit area than the visible line keeps thin dividers easy to grab.
/// Only the guide moves until release, so a busy pty receives one resize.
final class DockGrip: NSView {
    weak var desk: Desk?
    var divider: DockLayout.Divider? {
        didSet {
            if oldValue?.vertical != divider?.vertical || oldValue?.canDrag != divider?.canDrag {
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    private var gesture: (origin: CGPoint, cut: DockLayout.Divider, tree: DockTree, size: CGSize)?
    private var monitor: DragMonitor?
    private var hover = false { didSet { needsDisplay = true } }
    private var area: NSTrackingArea?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        guard let divider, divider.canDrag else { return }
        addCursorRect(bounds, cursor: divider.vertical ? .resizeLeftRight : .resizeUpDown)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
            owner: self, userInfo: nil)
        area = next
        addTrackingArea(next)
    }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func draw(_ dirtyRect: NSRect) {
        guard let divider, divider.canDrag, hover else { return }
        NSColor(rgb: 0x63C8FA).withAlphaComponent(0.88).setFill()
        (divider.vertical
            ? bounds.insetBy(dx: (bounds.width - divider.frame.width) / 2, dy: 0)
            : bounds.insetBy(dx: 0, dy: (bounds.height - divider.frame.height) / 2)).fill()
    }
    override func mouseDown(with event: NSEvent) {
        endTracking()
        guard let desk, !desk.store.isLocked, let tree = desk.dock, let window,
            let divider, divider.canDrag, let size = desk.canvas.surface?.bounds.size
        else { return }
        if event.clickCount == 2 {
            desk.adjustDock(divider, by: divider.available / 2 - divider.position)
            return
        }
        gesture = (window.convertPoint(toScreen: event.locationInWindow), divider, tree, size)
        monitor = DragMonitor(
            cancel: { [weak self] in self?.endTracking() },
            release: { [weak self] point, _ in self?.track(point, commit: true) })
    }
    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        track(window.convertPoint(toScreen: event.locationInWindow), commit: false)
    }
    override func mouseUp(with event: NSEvent) {
        guard let window else {
            endTracking()
            return
        }
        track(window.convertPoint(toScreen: event.locationInWindow), commit: true)
    }
    private func track(_ point: CGPoint, commit: Bool) {
        guard let desk, let gesture, !desk.store.isLocked, desk.paneZoom == nil, desk.dock == gesture.tree,
            desk.canvas.surface?.bounds.size == gesture.size
        else {
            endTracking()
            return
        }
        let delta = gesture.cut.vertical ? point.x - gesture.origin.x : gesture.origin.y - point.y
        if commit {
            endTracking()
            desk.adjustDock(gesture.cut, by: delta)
        } else {
            desk.canvas.present(PanePreview(frame: gesture.cut.preview(delta), label: "", divider: true))
        }
    }
    func endTracking() {
        if gesture != nil { desk?.canvas.present(nil) }
        gesture = nil
        monitor = nil
    }
}
