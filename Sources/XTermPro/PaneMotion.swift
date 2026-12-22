import AppKit
import SwiftUI

struct PaneSnapshot {
    let frames: [UUID: CGRect]
    let layers: [UUID]
    let selected: UUID?
    let ids: [UUID]
    let dock: DockTree?
    let style: SplitStyle
    let order: [UUID]
    let zoom: UUID?
}

struct PanePreview: Equatable {
    let frame: CGRect
    let label: String
    var divider = false
}

/// Only the terminal canvas observes pointer movement. A drag doesn't rewrite
/// the workspace, refresh the host list or open another terminal process.
final class PaneCanvas: ObservableObject {
    weak var surface: NSView?
    weak var tabStrip: NSView?
    let groupStrips = NSMapTable<NSUUID, NSView>.strongToWeakObjects()
    @Published var preview: PanePreview?

    func present(_ hint: PanePreview?) {
        if preview != hint { preview = hint }
    }

    func position(_ screen: CGPoint) -> CGPoint? {
        guard let surface, let window = surface.window, surface.bounds.width > 0, surface.bounds.height > 0 else {
            return nil
        }
        return surface.convert(window.convertPoint(fromScreen: screen), from: nil)
    }
}

struct PaneSurface: NSViewRepresentable {
    enum Region {
        case terminal, tabStrip
        case group(UUID)
    }
    let canvas: PaneCanvas
    var region: Region = .terminal
    final class Surface: NSView {
        weak var owner: PaneCanvas?
        var group: UUID?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.owner = canvas
        switch region {
        case .terminal: canvas.surface = view
        case .tabStrip: canvas.tabStrip = view
        case .group(let id):
            view.group = id
            canvas.groupStrips.setObject(view, forKey: id as NSUUID)
        }
    }
    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        guard let canvas = view.owner else { return }
        if canvas.tabStrip === view { canvas.tabStrip = nil }
        if canvas.surface === view {
            canvas.surface = nil
            canvas.present(nil)
        }
        if let id = view.group, canvas.groupStrips.object(forKey: id as NSUUID) === view {
            canvas.groupStrips.removeObject(forKey: id as NSUUID)
        }
    }
}

extension Desk {
    var panePlan: PaneLayout {
        panePlan(canvas.surface?.bounds.size ?? CGSize(width: 960, height: 600))
    }
    func panePlan(_ size: CGSize) -> PaneLayout {
        var custom = paneFrames
        if let dock, paneZoom == nil {
            let plan = DockLayout(dock, size: size)
            for item in plan.panes {
                let r = item.frame
                custom[item.group.active] = CGRect(
                    x: r.minX / plan.bounds.width, y: r.minY / plan.bounds.height,
                    width: r.width / plan.bounds.width, height: r.height / plan.bounds.height)
            }
        }
        return PaneLayout(
            size: size, ids: visible.map(\.id), style: layout, ratios: ratios,
            custom: custom, stack: paneLayers, selected: selected)
    }
    /// Dragging the active tab out of single view exposes its neighbor. A
    /// freshly duplicated tab therefore splits against its original in one drag.
    func dropPlan(for tab: Session) -> PaneLayout {
        let plan = panePlan
        guard plan.frames.count == 1, plan.frames[tab.id] != nil, paneZoom == nil,
            let index = tabs.firstIndex(where: { $0 === tab }),
            let neighbor = tabs[..<index].last(where: \.hasTerminal)
                ?? tabs.dropFirst(index + 1).first(where: \.hasTerminal)
        else { return plan }
        return PaneLayout(size: plan.size, ids: [neighbor.id], style: .single, ratios: [])
    }
    func resetPanePositions() {
        dock = nil
        freePanes = []
        paneFrames = [:]
        paneLayers = []
        paneHistory.removeAll()
        canvas.preview = nil
    }
    func addFloatingPane(_ id: UUID) {
        let plan = panePlan
        let base = selected.flatMap { plan.frames[$0] } ?? PaneLayout.quarters[0]
        let origin = plan.moved(base, to: base.origin, grip: .zero)
        let dx = 28 / plan.size.width
        let dy = 32 / plan.size.height
        let offset = origin.offsetBy(dx: origin.maxX + dx <= 1 ? dx : -dx, dy: origin.maxY + dy <= 1 ? dy : -dy)
        paneFrames[id] = plan.vacancies.first ?? PaneLayout.fit(offset, in: plan.size)
        freePanes.append(id)
    }
    func togglePaneZoom(_ tab: Session) {
        guard !store.isLocked, panes.contains(tab.id) else { return }
        select(tab)
        paneZoom = paneZoom == tab.id ? nil : tab.id
        checkSplitTargets()
    }
    func rememberPanePositions() {
        paneHistory.append(
            PaneSnapshot(
                frames: paneFrames, layers: paneLayers, selected: selected, ids: freePanes, dock: dock, style: layout,
                order: tabs.map(\.id), zoom: paneZoom))
        if paneHistory.count > 16 { paneHistory.removeFirst() }
    }
    func undoPaneChange() {
        guard !store.isLocked, let previous = paneHistory.popLast(),
            Set(previous.order) == Set(tabs.map(\.id))
        else { return }
        let lookup = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        tabs = previous.order.compactMap { lookup[$0] }
        dock = previous.dock
        layout = previous.style
        freePanes = previous.ids
        paneZoom = previous.zoom
        paneFrames = previous.frames
        paneLayers = previous.layers
        if let tab = tabs[id: previous.selected] { select(tab) }
    }
    func enableFreeLayout() {
        guard tabs.lazy.filter(\.hasTerminal).prefix(2).count == 2 else {
            message(L("先打开两个终端即可自由摆放。", "Open two terminals to arrange them freely."))
            return
        }
        if panes.count < 2 { setLayout(.tiled) }
        paneZoom = nil
        guard paneFrames.isEmpty else { return }
        let plan = panePlan
        rememberPanePositions()
        freePanes = panes
        dock = nil
        paneFrames = plan.frames
        paneLayers = plan.layers
    }
    func applyPaneDrop(_ drop: PaneLayout.Drop, from tab: Session) {
        guard !store.isLocked, !isClosing, tab.hasTerminal, tab.id == drop.id,
            let source = tab.desk, source.studio === studio, !source.isClosing,
            source.tabs[id: tab.id] === tab, !source.store.isLocked, section == .terminal,
            paneZoom == nil, PaneLayout.valid(drop.frame)
        else { return }
        let plan = dropPlan(for: tab)
        if let target = drop.target, plan.frames[target] == nil { return }
        let added = plan.frames[tab.id] == nil
        if !added && plan.frames.count < 2 { return }
        if added {
            if source !== self {
                source.detach(tab, stop: false)
                attach(tab, includeInDock: false)
            }
            paneHistory.removeAll()
            freePanes = (plan.frames.count == 1 ? plan.layers : visible.map(\.id)) + [tab.id]
            layout = .tiled
        } else {
            rememberPanePositions()
            freePanes = panes
        }
        dock = nil
        paneZoom = nil
        paneLayers = plan.layers.filter { $0 != tab.id } + [tab.id]
        paneFrames = plan.applying(drop)
        select(tab)
    }
}

/// Coordinates are tracked in screen points so the source view can move under
/// the pointer, even when the destination is on a different display.
final class PaneDrag {
    enum Kind { case title, corner, tab, strip }
    private weak var tab: Session?
    private weak var source: Desk?
    private weak var destination: Desk?
    private let kind: Kind
    private let start: CGPoint
    private let original: CGRect
    private let offset: CGPoint
    private let tabMotion: TabMotion?
    private var current: CGPoint
    private var pending: PaneLayout.Drop?
    private var dockPlan: DockLayout?
    private var intent: DockIntent?
    private var dockDrop: DockLayout.Proposal?
    private var ended = false

    init?(tab: Session, kind: Kind, screen: CGPoint) {
        guard let desk = tab.desk, tab.hasTerminal || kind == .tab, !desk.store.isLocked else { return nil }
        let plan = desk.panePlan
        if kind != .tab && (desk.paneZoom != nil || plan.frames[tab.id] == nil || plan.frames.count < 2) { return nil }
        self.tab = tab
        self.source = desk
        self.kind = kind
        tabMotion = kind == .tab ? TabMotion(tab) : nil
        start = screen
        current = screen
        let frame = plan.frames[tab.id] ?? PaneLayout.quarters[0]
        original = frame
        let box = plan.points(frame)
        if kind == .tab || desk.canvas.position(screen) == nil {
            offset = CGPoint(x: 0.5, y: 14)
        } else {
            let point = desk.canvas.position(screen) ?? .zero
            offset = CGPoint(x: ((point.x - box.minX) / box.width).clamped(0...1), y: point.y - box.minY)
        }
    }
    private func deskAt(_ point: CGPoint) -> Desk? {
        guard let source else { return nil }
        for window in NSApp.orderedWindows
        where window.isVisible && !window.ignoresMouseEvents && !window.isMiniaturized && window.frame.contains(point) {
            guard let desk = source.studio.windows.first(where: { $0.window === window }) else {
                if window.canBecomeKey { return nil }
                continue
            }
            guard !desk.isClosing, !desk.store.isLocked, desk.modal == nil, window.attachedSheet == nil
            else { return nil }
            return desk
        }
        return nil
    }
    private func target(_ point: CGPoint, tab: Session) -> Desk? {
        if kind == .corner { return source }
        let desk = deskAt(point)
        tabMotion?.move(to: point, in: desk, from: tab)
        guard let desk, tabMotion?.target == nil, tab.hasTerminal, desk.section == .terminal,
            !desk.showResults || desk.results.isEmpty, desk.paneZoom == nil
        else { return nil }
        if desk.active == nil && source !== desk { return desk }
        guard let local = desk.canvas.position(point), desk.canvas.surface?.bounds.contains(local) == true else {
            return nil
        }
        return desk
    }
    func update(_ screen: CGPoint, option: Bool) {
        guard !ended, let tab, let source, source === tab.desk, !source.store.isLocked else {
            cancel()
            return
        }
        current = screen
        let dest = target(screen, tab: tab)
        if dest !== destination {
            destination?.canvas.present(nil)
            destination = dest
            dockPlan = nil
            dockDrop = nil
            intent = nil
        }
        pending = nil
        guard let dest, let point = dest.canvas.position(screen) else { return }
        if kind != .corner, dest.paneFrames.isEmpty, let tree = dest.dockSource,
            let size = dest.canvas.surface?.bounds.size
        {
            if dockPlan?.tree != tree || dockPlan?.bounds.size != size {
                dockPlan = DockLayout(tree, size: size)
                intent = nil
                dockDrop = nil
            }
            let next = dockPlan?.intent(at: point, from: tab.id)
            // A split that cannot fit falls back to joining the pane under
            // the pointer. At the workspace edge this may change as we move.
            if next != intent || (next != nil && dockDrop?.intent != next) {
                intent = next
                dockDrop = dockPlan?.proposal(at: point, from: tab.id)
            }
            dest.canvas.present(dockDrop.map { PanePreview(frame: $0.frame, label: $0.label) })
            return
        }
        dockDrop = nil
        dockPlan = nil
        intent = nil
        let plan = dest.dropPlan(for: tab)
        let drop: PaneLayout.Drop
        if kind == .corner {
            let delta = CGSize(width: screen.x - start.x, height: start.y - screen.y)
            drop = PaneLayout.Drop(id: tab.id, frame: plan.resized(original, delta: delta), action: .resize)
        } else {
            let incoming = plan.frames[tab.id] == nil
            guard incoming || plan.frames.count > 1 else { return }
            let cursor = plan.scaled(point)
            let proposed = plan.moved(incoming ? PaneLayout.quarters[0] : original, to: cursor, grip: offset)
            let dock = !option && (dest.paneDocking || (incoming && plan.frames.count == 1))
            drop = plan.drop(tab.id, at: cursor, proposed: proposed, dock: dock)
        }
        pending = drop
        dest.canvas.present(PanePreview(frame: plan.points(drop.frame), label: drop.action.label))
    }
    func optionChanged(_ pressed: Bool) { update(current, option: pressed) }
    func cancel() {
        guard !ended else { return }
        tabMotion?.cancel()
        destination?.canvas.present(nil)
        ended = true
    }
    @discardableResult func finish(_ screen: CGPoint, option: Bool) -> Bool {
        guard !ended, let source, let tab, source === tab.desk, !source.isClosing, !source.store.isLocked else {
            cancel()
            return false
        }
        update(screen, option: option)
        defer { cancel() }
        if let tabMotion, let target = tabMotion.target, let desk = target.desk {
            desk.moveTab(tab, relativeTo: target, after: tabMotion.after)
            if desk !== source { desk.window?.makeKeyAndOrderFront(nil) }
            return true
        }
        if let destination, let dockDrop {
            destination.commitDock(dockDrop.tree, from: tab)
            if destination !== source { destination.window?.makeKeyAndOrderFront(nil) }
            return true
        }
        if let destination, let pending {
            destination.applyPaneDrop(pending, from: tab)
            if destination !== source { destination.window?.makeKeyAndOrderFront(nil) }
            return true
        }
        if let destination, destination !== source, destination.active == nil {
            source.detach(tab, stop: false)
            destination.attach(tab)
            destination.select(tab)
            destination.window?.makeKeyAndOrderFront(nil)
            return true
        }
        if kind != .corner
            && !source.studio.windows.contains(where: {
                $0.window?.isVisible == true && $0.window?.frame.contains(screen) == true
            })
        {
            source.pop(tab, at: screen)
            return true
        }
        return false
    }
}

struct PaneMotion: NSViewRepresentable {
    let tab: Session
    var kind = PaneDrag.Kind.title
    var owner: Desk?
    var groupID: UUID?
    func makeNSView(context: Context) -> PaneHandle {
        let handle = PaneHandle()
        handle.kind = kind
        return handle
    }
    func updateNSView(_ view: PaneHandle, context: Context) {
        view.tab = tab
        guard kind == .tab, let owner, tab.desk === owner else { return }
        // An outgoing group must not overwrite the new strip's insertion handle.
        if let groupID {
            guard owner.showingDock, let group = owner.dock?.containing(tab.id), group.id == groupID,
                owner.paneZoom == nil || owner.paneZoom == group.active
            else { return }
        } else if owner.showingDock {
            return
        }
        tab.tabHandle = view
    }
    static func dismantleNSView(_ view: PaneHandle, coordinator: ()) {
        view.endTracking()
        if view.tab?.tabHandle === view { view.tab?.tabHandle = nil }
        view.tab = nil
    }
}

final class PaneHandle: NSView {
    weak var tab: Session?
    var kind = PaneDrag.Kind.title
    var insertAfter: Bool? { didSet { needsDisplay = true } }
    private var origin: CGPoint?
    private var drag: PaneDrag?
    private var monitor: DragMonitor?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let insertAfter else { return }
        NSColor(rgb: 0x63C8FA).setFill()
        NSRect(x: insertAfter ? bounds.maxX - 3 : 0, y: 3, width: 3, height: max(0, bounds.height - 6)).fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if kind == .tab {
            // Let SwiftUI handle the close button and the native context menu.
            if let event = NSApp.currentEvent,
                event.type == .rightMouseDown || event.type == .rightMouseUp
                    || event.modifierFlags.contains(.control)
            {
                return nil
            }
            if tab?.pinned != true && convert(point, from: superview).x >= bounds.maxX - 31 { return nil }
        }
        return super.hitTest(point)
    }
    override func resetCursorRects() {
        if kind == .corner {
            if #available(macOS 15.0, *) {
                addCursorRect(bounds, cursor: .frameResize(position: .bottomRight, directions: .all))
            } else {
                addCursorRect(bounds, cursor: .crosshair)
            }
        } else if kind == .title || kind == .strip {
            addCursorRect(bounds, cursor: tab?.desk?.paneZoom == nil ? .openHand : .arrow)
        }
    }
    override func mouseDown(with event: NSEvent) {
        endTracking()
        guard let tab, let desk = tab.desk, !desk.store.isLocked, let window else { return }
        if kind != .corner && event.clickCount == 2 {
            if kind == .tab { desk.duplicate(tab) } else { desk.togglePaneZoom(tab) }
            return
        }
        if kind == .title || kind == .corner { desk.select(tab) }
        origin = window.convertPoint(toScreen: event.locationInWindow)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let tab, let origin, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        if drag == nil {
            guard hypot(point.x - origin.x, point.y - origin.y) >= 4,
                let drag = PaneDrag(tab: tab, kind: kind == .strip ? .tab : kind, screen: origin)
            else { return }
            self.drag = drag
            if kind != .corner { NSCursor.closedHand.set() }
            monitor = DragMonitor(
                cancel: { [weak self] in self?.endTracking() },
                release: { [weak self] point, option in
                    self?.drag?.finish(point, option: option)
                    self?.endTracking()
                },
                option: { [weak self] in self?.drag?.optionChanged($0) })
        }
        drag?.update(point, option: event.modifierFlags.contains(.option))
    }
    override func mouseUp(with event: NSEvent) {
        defer { endTracking() }
        if let drag, let window {
            drag.finish(
                window.convertPoint(toScreen: event.locationInWindow), option: event.modifierFlags.contains(.option))
        } else if (kind == .tab || kind == .strip) && origin != nil, let tab, let desk = tab.desk, !desk.store.isLocked
        {
            desk.select(tab)
        }
    }
    func endTracking() {
        monitor = nil
        if let drag {
            drag.cancel()
            NSCursor.arrow.set()
        }
        origin = nil
        drag = nil
    }
}

/// AppKit normally sends mouseUp to the initiating view. A disappearing view
/// or a change of window may interrupt that path. The fallback runs after
/// normal event dispatch, only if the exact same drag is still active.
final class DragMonitor {
    private var events: Any?
    private var observer: NSObjectProtocol?

    init(
        cancel: @escaping () -> Void, release: @escaping (CGPoint, Bool) -> Void,
        option: @escaping (Bool) -> Void = { _ in }
    ) {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in cancel() }
        events = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseUp, .leftMouseDown]
        ) { [weak self] event in
            switch event.type {
            case .keyDown where event.keyCode == 53:
                cancel()
                return nil
            case .leftMouseDown:
                cancel()
            case .leftMouseUp:
                let end = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
                let pressed = event.modifierFlags.contains(.option)
                DispatchQueue.main.async { [weak self] in
                    if self != nil { release(end, pressed) }
                }
            case .flagsChanged:
                option(event.modifierFlags.contains(.option))
            default: break
            }
            return event
        }
    }
    deinit {
        if let events { NSEvent.removeMonitor(events) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}
