import AppKit
import SwiftUI
import Testing

@testable import XTermPro

@MainActor
private func withTabStrip(_ test: (Desk, NSView, Session, Session, Session) throws -> Void) throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    defer {
        studio.windows.removeAll()
        try? Files.fm.removeItem(at: root)
    }
    let strip = NSView(frame: CGRect(x: 0, y: 0, width: 760, height: 41))
    var x: CGFloat = 0
    for width: CGFloat in [110, 150, 180] {
        let tab = desk.open(start: false)
        let handle = PaneHandle(frame: CGRect(x: x, y: 0, width: width, height: 41))
        handle.kind = .tab
        handle.tab = tab
        tab.tabHandle = handle
        strip.addSubview(handle)
        x += width
    }
    try test(desk, strip, desk.tabs[0], desk.tabs[1], desk.tabs[2])
}

@Test @MainActor func tabDropIntoBlankSpaceMovesToEndAndKeepsOriginalSession() throws {
    try withTabStrip { desk, strip, a, b, c in
        desk.select(b)
        let view = b.view
        let generation = b.generation
        @MainActor func drag(_ tab: Session, to x: CGFloat) throws {
            let hit = try #require(TabMotion.insertion(at: CGPoint(x: x, y: 37), in: strip, tabs: desk.tabs, from: tab))
            desk.moveTab(tab, relativeTo: try #require(hit.handle.tab), after: hit.after)
            var origin: CGFloat = 0
            for item in desk.tabs {
                let handle = try #require(item.tabHandle)
                handle.setFrameOrigin(CGPoint(x: origin, y: 0))
                origin += handle.bounds.width
            }
        }
        try drag(b, to: 470)
        #expect(desk.tabs.map(\.id) == [a.id, c.id, b.id])
        try drag(a, to: 759)
        #expect(desk.tabs.map(\.id) == [c.id, b.id, a.id])
        try drag(a, to: 5)
        #expect(desk.tabs.map(\.id) == [a.id, c.id, b.id])
        try drag(b, to: 208)
        #expect(desk.tabs.map(\.id) == [a.id, b.id, c.id])
        #expect(desk.active === b && b.view === view && b.generation == generation)
        #expect(desk.panes.isEmpty && desk.layout == .single)
    }
}

@Test @MainActor func tabDropUsesIndividualBoundsInBothDirections() throws {
    try withTabStrip { desk, strip, a, b, c in
        @MainActor func offset(_ tab: Session, _ x: CGFloat, _ y: CGFloat = 20) -> Int? {
            guard let hit = TabMotion.insertion(at: CGPoint(x: x, y: y), in: strip, tabs: desk.tabs, from: tab),
                let index = desk.tabs.firstIndex(where: { $0 === hit.handle.tab })
            else { return nil }
            return index + (hit.after ? 1 : 0)
        }
        #expect(offset(b, 286) == 3)
        #expect(offset(b, 330) == 3)
        #expect(offset(b, 425) == 3)
        #expect(offset(a, 265) == 2)
        #expect(offset(a, 435) == 3)
        #expect(offset(a, 440) == 3)
        #expect(offset(c, 190) == 1)
        #expect(offset(c, 100) == 1)
        #expect(offset(c, 45) == 0)
        #expect(offset(b, 82) == 0)
        #expect(offset(a, 55) == nil)
        #expect(offset(a, 112) == nil)
        #expect(offset(b, 268) == nil)
        #expect(offset(b, 106) == nil)
        #expect(offset(c, 720) == nil)
        #expect(offset(a, 760) == nil)
        #expect(offset(b, 500, -1) == nil)
        #expect(offset(b, 500, 42) == nil)
        #expect(offset(c, -1) == nil)
        strip.isHidden = true
        #expect(offset(b, 500) == nil)
    }
}

@Test @MainActor func tabDropAccountsForScrollingAndClippedTabs() throws {
    try withTabStrip { desk, strip, a, b, c in
        strip.bounds = CGRect(x: 80, y: 0, width: 220, height: 41)
        let right = try #require(TabMotion.insertion(at: CGPoint(x: 292, y: 20), in: strip, tabs: desk.tabs, from: a))
        #expect(right.handle.tab === c && !right.after)
        let left = try #require(TabMotion.insertion(at: CGPoint(x: 83, y: 20), in: strip, tabs: desk.tabs, from: c))
        #expect(left.handle.tab === a && left.after)
        #expect(TabMotion.insertion(at: CGPoint(x: 301, y: 20), in: strip, tabs: desk.tabs, from: a) == nil)
        #expect(TabMotion.insertion(at: CGPoint(x: 50, y: 20), in: strip, tabs: desk.tabs, from: b) == nil)
        c.tabHandle?.isHidden = true
        #expect(TabMotion.insertion(at: CGPoint(x: 295, y: 20), in: strip, tabs: desk.tabs, from: a) == nil)
    }
}

@Test @MainActor func tabDropPreservesSplitFocusAndDoesNotAddAPane() throws {
    try withTabStrip { desk, strip, a, b, c in
        desk.select(a)
        desk.setLayout(.horizontal)
        desk.enableFreeLayout()
        desk.togglePaneZoom(a)
        let frames = desk.paneFrames
        let layers = desk.paneLayers
        let hit = try #require(TabMotion.insertion(at: CGPoint(x: 10, y: 20), in: strip, tabs: desk.tabs, from: c))
        desk.moveTab(c, relativeTo: try #require(hit.handle.tab), after: hit.after)
        #expect(desk.tabs.map(\.id) == [c.id, a.id, b.id])
        #expect(desk.panes == [a.id, b.id] && desk.paneZoom == a.id && desk.active === a)
        #expect(desk.paneFrames == frames && desk.paneLayers == layers)
        let saved = desk.saveLayout("Reordered")
        #expect(saved.active == 1)
        #expect(saved.panes.map { desk.tabs[$0].id } == layers)
    }
}

@Test @MainActor func tabDropAtAnEdgeRevealsOnlyTheNextClippedTab() throws {
    try withTabStrip { desk, document, a, b, c in
        let area = NSScrollView(frame: CGRect(x: 0, y: 0, width: 230, height: 41))
        document.setFrameSize(CGSize(width: 440, height: 41))
        area.documentView = document
        let clip = area.contentView
        @MainActor func next(_ x: CGFloat) -> PaneHandle? {
            TabMotion.nextHiddenTab(at: CGPoint(x: clip.bounds.minX + x, y: 20), in: clip, tabs: desk.tabs)
        }
        #expect(next(8) == nil && next(110) == nil && next(236) == nil)
        let right = try #require(next(225))
        #expect(right.tab === b)
        #expect(right.scrollToVisible(right.bounds))
        #expect(clip.bounds.maxX == 260)
        let last = try #require(next(225))
        #expect(last.tab === c)
        #expect(last.scrollToVisible(last.bounds))
        #expect(clip.bounds.maxX == 440 && next(225) == nil)
        let left = try #require(next(8))
        #expect(left.tab === b)
        #expect(left.scrollToVisible(left.bounds))
        #expect(clip.bounds.minX == 110 && next(8)?.tab === a)
        #expect(desk.tabs.map(\.id) == [a.id, b.id, c.id])
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["XTP_UI_PREPARE"] == "1"))
@MainActor func tabDropInHostedBarReachesBothEndsAndStopsOnCancel() async throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    let tabs = (1...8).map { _ in desk.open(start: false, selectNow: false) }
    let frame = CGRect(x: 0, y: 0, width: 660, height: 41)
    // Render only the actual SwiftUI tab bar in an offscreen window. No shell is started.
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    desk.window = window
    let host = NSHostingView(rootView: TabBar(desk: desk))
    host.sizingOptions = []
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    defer {
        window.contentView = nil
        window.close()
        try? Files.fm.removeItem(at: root)
    }
    let strip = try #require(desk.canvas.tabStrip)
    let scroll = try #require(tabs[0].tabHandle?.enclosingScrollView)
    let clip = scroll.contentView
    let width = try #require(scroll.documentView?.bounds.width)
    try #require(width > clip.bounds.width)
    @MainActor func screen(_ x: CGFloat) -> CGPoint {
        window.convertPoint(toScreen: strip.convert(CGPoint(x: x, y: strip.bounds.midY), to: nil))
    }
    let right = screen(strip.bounds.maxX - 5)
    let left = screen(strip.bounds.minX + 5)
    let motion = TabMotion(tabs[0])
    defer { motion.cancel() }
    let start = clip.bounds
    motion.track(right, in: desk, from: tabs[0])
    motion.cancel()
    try await Task.sleep(for: .milliseconds(380))
    #expect(clip.bounds == start && motion.target == nil)
    motion.track(right, in: desk, from: tabs[0])
    let deadline = Date().addingTimeInterval(4)
    while clip.bounds.maxX < width - 0.5 && Date() < deadline { try await Task.sleep(for: .milliseconds(40)) }
    #expect(abs(clip.bounds.maxX - width) <= 0.5)
    #expect(motion.target === tabs.last && motion.after)
    motion.track(left, in: desk, from: tabs[0])
    let back = Date().addingTimeInterval(4)
    while clip.bounds.minX > 0.5 && Date() < back { try await Task.sleep(for: .milliseconds(40)) }
    #expect(clip.bounds.minX <= 0.5 && motion.target == nil)
    #expect(desk.tabs.map(\.id) == tabs.map(\.id))
}
