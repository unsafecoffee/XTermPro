import AppKit
import SwiftUI
import Testing

@testable import XTermPro

@Test(.enabled(if: Lab.enabled))
@MainActor func dockLiveSSHDropTransfersSameProcessScrollbackAndDirectory() async throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let source = Desk(studio)
    let destination = Desk(studio)
    studio.windows = [source, destination]
    defer {
        for session in studio.allSessions { session.shutdown() }
        studio.windows.removeAll()
        studio.journal.queue.sync {}
        try? Files.fm.removeItem(at: root)
    }
    @MainActor func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<300 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(predicate())
    }
    let master = try Lab().master()
    let remote = source.open(master.host, start: false)
    remote.start(makeMaster: { _, _ in master })
    try await wait { remote.live && remote.directory == "/" }
    remote.enter("cd /var/log/probe")
    try await wait { remote.directory == "/var/log/probe" }
    remote.enter("before-move")
    try await wait { remote.lastScreen.contains("reply: before-move") }
    let view = remote.view
    let token = remote.serial
    let pid = view.process.shellPid
    let left = source.open(start: false)
    let right = destination.open(start: false)
    source.setLayout(.horizontal)
    let split = try #require(destination.dockSource?.moving(remote.id, to: .split(nil, .below)))
    destination.commitDock(split, from: remote)
    #expect(source.visible.map(\.id) == [left.id] && destination.visible.map(\.id) == [right.id, remote.id])
    let dock = try #require(destination.dock)
    let joined = try #require(dock.moving(remote.id, to: .join(dock.first.id)))
    destination.commitDock(joined, from: remote)
    #expect(destination.active === remote && destination.dock == nil)
    #expect(remote.desk === destination && remote.master === master && remote.serial == token)
    #expect(remote.view === view && view.process.shellPid == pid && view.process.running)
    #expect(remote.directory == "/var/log/probe" && remote.lastScreen.contains("reply: before-move"))
    remote.enter("after-move")
    try await wait { remote.lastScreen.contains("reply: after-move") }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["XTP_UI_PREPARE"] == "1"))
@MainActor func dockHostedStripsAndDividersKeepNativeFocus() async throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    let a = desk.open(start: false)
    let b = desk.open(start: false)
    let c = desk.open(start: false)
    desk.select(a)
    let page = NSHostingView(rootView: PaneGrid(desk: desk))
    page.sizingOptions = []
    let size = CGSize(width: 1070, height: 631)
    let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    desk.window = window
    window.contentView = page
    defer {
        window.contentView = nil
        window.close()
        studio.windows.removeAll()
        try? Files.fm.removeItem(at: root)
    }
    @MainActor func refresh() async throws {
        page.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(35))
        page.layoutSubtreeIfNeeded()
    }
    @MainActor func event(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
    }
    try await refresh()
    let singleSize = a.view.bounds.size
    try #require(singleSize.height > size.height * 0.8 && singleSize.width > size.width * 0.9)
    desk.setLayout(.tiled)
    desk.select(b)
    let d = desk.open(start: false)
    try await refresh()
    #expect(b.view.window == nil && [a, c, d].allSatisfy { $0.view.window === window })
    let tree = try #require(desk.dock)
    let plan = DockLayout(tree, size: size)
    let canvas = try #require(desk.canvas.surface)
    #expect(canvas.bounds.size == size)
    let strip = try #require(desk.canvas.groupStrips.object(forKey: tree.first.id as NSUUID))
    let location = CGPoint(x: strip.bounds.maxX - 15, y: strip.bounds.midY)
    let blankPoint = strip.convert(location, to: page.superview)
    let tail = try #require(page.hitTest(blankPoint) as? PaneHandle)
    #expect(tail.kind == .strip && tail.tab === a)
    let header = strip.convert(location, to: nil)
    tail.mouseDown(with: try event(.leftMouseDown, header))
    tail.mouseUp(with: try event(.leftMouseUp, header))
    try await refresh()
    #expect(desk.active === a && window.firstResponder === a.view)
    tail.mouseDown(with: try event(.leftMouseDown, header, clicks: 2))
    try await refresh()
    #expect(desk.paneZoom == a.id && c.view.window == nil && d.view.window == nil)
    tail.mouseDown(with: try event(.leftMouseDown, header, clicks: 2))
    try await refresh()
    #expect(desk.paneZoom == nil && c.view.window === window && d.view.window === window)
    let motion = TabMotion(d)
    motion.track(window.convertPoint(toScreen: strip.convert(location, to: nil)), in: desk, from: d)
    #expect(motion.target === a && motion.after)
    motion.cancel()
    #expect(a.tabHandle?.insertAfter == nil)
    let hidden = try #require(b.tabHandle)
    let tap = hidden.convert(CGPoint(x: 15, y: 12), to: nil)
    hidden.mouseDown(with: try event(.leftMouseDown, tap))
    hidden.mouseUp(with: try event(.leftMouseUp, tap))
    try await refresh()
    #expect(b.view.window === window && d.view.window == nil && desk.active === b)
    #expect(window.firstResponder === b.view)
    // Rapidly switch before the deferred focus callbacks are processed.
    for item in [c, a, c, b, a, b] { desk.select(item) }
    try await refresh()
    #expect(window.firstResponder === b.view)
    let line = plan.dividers[1].frame
    let start = canvas.convert(CGPoint(x: line.midX, y: line.midY), to: nil)
    let end = CGPoint(x: start.x + 80, y: start.y)
    // NSView.hitTest takes its superview's coordinates. The host itself is flipped.
    let point = page.superview?.convert(start, from: nil) ?? start
    let hit = page.hitTest(point) as? DockGrip
    let handle = try #require(hit)
    let before = b.view.bounds.size
    handle.mouseDown(with: try event(.leftMouseDown, start))
    handle.mouseDragged(with: try event(.leftMouseDragged, end))
    try await refresh()
    #expect(desk.canvas.preview?.divider == true && b.view.bounds.size == before)
    handle.endTracking()
    #expect(desk.canvas.preview == nil && b.view.bounds.size == before)
    handle.mouseDown(with: try event(.leftMouseDown, start))
    handle.mouseDragged(with: try event(.leftMouseDragged, end))
    handle.mouseUp(with: try event(.leftMouseUp, end))
    try await refresh()
    #expect(desk.canvas.preview == nil && b.view.bounds.width == before.width + 80)
    // The source group disappears entirely when we merge its only tab.
    // SwiftUI can update that outgoing mount once after creating the new one.
    let owner = try #require(desk.dock?.containing(b.id)?.id)
    for i in 0..<8 {
        let intent: DockIntent = i.isMultiple(of: 2) ? .join(owner) : .split(owner, .right)
        let moved = try #require(desk.dock?.moving(c.id, to: intent))
        desk.commitDock(moved, from: c)
        try await refresh()
        let attached = desk.visible.filter { $0.view.window === window && $0.tabHandle?.window === window }
        try #require(attached.map(\.id) == desk.visible.map(\.id))
        try #require(window.firstResponder === c.view)
    }
    let old = b.view
    let next = try #require(desk.dock?.moving(b.id, to: .join(tree.first.id)))
    desk.commitDock(next, from: b)
    try await refresh()
    #expect(b.view === old && old.window === window && a.view.window == nil && d.view.window === window)
    #expect(window.firstResponder === old)
    desk.close(b)
    try await refresh()
    #expect(window.firstResponder === a.view && a.view.window === window)
    desk.close(c)
    try await refresh()
    #expect(d.view.bounds.width == a.view.bounds.width && d.view.window === window)
    desk.close(d)
    try await refresh()
    #expect(a.view.window === window && desk.dock == nil && a.view.bounds.size == singleSize)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["XTP_UI_PREPARE"] == "1"))
@MainActor func dockCrossWindowUpdatesCannotReclaimMovedConsole() async throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let source = Desk(studio)
    let target = Desk(studio)
    studio.windows = [source, target]
    let left = source.open(start: false)
    let moved = source.open(start: false)
    let right = target.open(start: false)
    source.setLayout(.horizontal)
    @MainActor func hosted(_ desk: Desk) -> NSWindow {
        let page = NSHostingView(
            rootView: VStack(spacing: 0) {
                TabBar(desk: desk)
                PaneGrid(desk: desk)
            })
        page.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1024, height: 620), styleMask: .borderless, backing: .buffered,
            defer: false)
        desk.window = window
        window.isReleasedWhenClosed = false
        window.contentView = page
        page.layoutSubtreeIfNeeded()
        return window
    }
    let one = hosted(source)
    let two = hosted(target)
    defer {
        for window in [one, two] {
            window.contentView = nil
            window.close()
        }
        studio.windows.removeAll()
        try? Files.fm.removeItem(at: root)
    }
    let terminal = moved.view
    for i in 0..<8 {
        let destination = i.isMultiple(of: 2) ? target : source
        let window = i.isMultiple(of: 2) ? two : one
        let updated = try #require(destination.dockSource?.moving(moved.id, to: .split(nil, .right)))
        destination.commitDock(updated, from: moved)
        // Deliberately let the destination render first.
        window.contentView?.layoutSubtreeIfNeeded()
        (window === two ? one : two).contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
        let matches = terminal === moved.view && terminal.window === window && moved.tabHandle?.window === window
        try #require(matches)
        #expect(window.firstResponder === terminal)
        #expect(left.view.window === one && right.view.window === two)
    }
}
