import Foundation
import Testing

@testable import XTermPro

@Test func paneCanMoveInBothDirectionsStraightFromASplit() throws {
    let ids = [UUID(), UUID()]
    let size = CGSize(width: 1200, height: 700)
    let grip = CGPoint(x: 0.25, y: 14)
    let cursor = CGPoint(x: 0.4, y: 0.3)
    for style: SplitStyle in [.horizontal, .vertical, .grid] {
        let layout = PaneLayout(size: size, ids: ids, style: style, ratios: [])
        let start = try #require(layout.frames[ids[0]])
        let moved = layout.moved(start, to: cursor, grip: grip)
        #expect(moved.width < 1 && moved.height < 1)
        #expect(moved.minX > 0 && moved.minY > 0)
        #expect(abs(moved.minX + moved.width * grip.x - cursor.x) < 0.00001)
        #expect(abs(moved.minY + grip.y / size.height - cursor.y) < 0.00001)
        #expect(layout.moved(moved, to: .zero, grip: grip).size == moved.size)
        #expect(layout.moved(moved, to: .zero, grip: grip).origin == .zero)
    }
}

@Test func paneDragLeavesOtherTerminalsUntouched() throws {
    let ids = [UUID(), UUID(), UUID()]
    let layout = PaneLayout(size: CGSize(width: 1000, height: 600), ids: ids, style: .grid, ratios: [])
    #expect(layout.vacancies == [PaneLayout.quarters[3]])
    let proposed = CGRect(x: 0.21, y: 0.25, width: 0.5, height: 0.5)
    let free = layout.drop(ids[1], at: CGPoint(x: 0.25, y: 0.25), proposed: proposed, dock: false)
    let result = layout.applying(free)
    #expect(free.action == .move)
    #expect(result[ids[1]] == proposed)
    #expect(result[ids[0]] == layout.frames[ids[0]])
    #expect(result[ids[2]] == layout.frames[ids[2]])
    let scaled = PaneLayout(size: CGSize(width: 800, height: 500), ids: ids, style: .tiled, ratios: [], custom: result)
    #expect(scaled.points(try #require(scaled.frames[ids[1]])) == CGRect(x: 168, y: 125, width: 400, height: 250))
    let swap = layout.drop(ids[1], at: CGPoint(x: 0.25, y: 0.25), proposed: proposed, dock: true)
    #expect(swap.action == .swap)
    #expect(layout.applying(swap)[ids[0]] == PaneLayout.quarters[1])
    #expect(layout.applying(swap)[ids[1]] == PaneLayout.quarters[0])
    let fill = layout.drop(ids[1], at: CGPoint(x: 0.9, y: 0.7), proposed: proposed, dock: true)
    #expect(fill.action == .vacant)
    #expect(layout.applying(fill)[ids[1]] == PaneLayout.quarters[3])
}

@Test func paneDockingUsesFrontmostPaneAndEachEdge() throws {
    let ids = [UUID(), UUID(), UUID()]
    let rect = CGRect(x: 0, y: 0, width: 0.6, height: 0.6)
    let model = PaneLayout(
        size: CGSize(width: 960, height: 640), ids: ids, style: .tiled, ratios: [],
        custom: [ids[0]: rect, ids[1]: rect, ids[2]: PaneLayout.quarters[3]], stack: [ids[1], ids[0], ids[2]])
    for (x, y, side) in [
        (0.01, 0.3, PaneLayout.Action.left), (0.59, 0.3, .right),
        (0.3, 0.01, .above), (0.3, 0.59, .below),
    ] {
        let drop = model.drop(ids[2], at: CGPoint(x: x, y: y), proposed: rect, dock: true)
        #expect(drop.action == side)
        #expect(drop.target == ids[0])
        let other = try #require(drop.remainder)
        #expect(drop.frame.union(other) == rect)
        #expect(drop.frame.intersection(other).isEmpty)
        #expect(model.applying(drop)[ids[1]] == rect)
    }
    let extra = UUID()
    let drop = model.drop(extra, at: CGPoint(x: 0.45, y: 0.45), proposed: rect, dock: true)
    #expect(drop.action != .swap)
    #expect(model.applying(drop).count == 4)
}

@Test func paneResizeClampsAndPreservesOriginalRatios() throws {
    let ids = [UUID(), UUID(), UUID(), UUID()]
    let plan = PaneLayout(size: CGSize(width: 920, height: 500), ids: ids, style: .grid, ratios: [0.4, 0.33, 0.75])
    #expect(plan.frames[ids[0]] == CGRect(x: 0, y: 0, width: 0.33, height: 0.4))
    #expect(plan.frames[ids[3]] == CGRect(x: 0.75, y: 0.4, width: 0.25, height: 0.6))
    for width in [280, 640, 1440, 2600] {
        for height in [120, 360, 810] {
            let size = CGSize(width: width, height: height)
            let resized = PaneLayout(size: size, ids: ids, style: .tiled, ratios: [], custom: plan.frames)
            for rect in resized.frames.values {
                for delta in [-5000, -131, 0, 155, 5000] {
                    let final = resized.resized(rect, delta: CGSize(width: delta, height: -delta))
                    #expect(PaneLayout.valid(final))
                    #expect(final.origin == rect.origin)
                }
            }
        }
    }
}

@Test @MainActor func freeLayoutRoundTripsUndoMovesAndSurvivesClose() throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    let other = Desk(studio)
    studio.windows = [desk, other]
    defer {
        studio.windows.removeAll()
        try? Files.fm.removeItem(at: root)
    }
    let a = desk.open(start: false)
    let b = desk.open(start: false)
    let c = desk.open(start: false)
    desk.setLayout(.grid)
    let frame = CGRect(x: 0.24, y: 0.12, width: 0.43, height: 0.65)
    let drop = PaneLayout.Drop(id: b.id, frame: frame, action: .move)
    let view = b.view
    let generation = b.generation
    desk.applyPaneDrop(drop, from: b)
    #expect(desk.paneFrames[b.id] == frame && desk.active === b)
    desk.togglePaneZoom(b)
    #expect(desk.visible.map(\.id) == [b.id])
    desk.togglePaneZoom(b)
    #expect(desk.visible.count == 3 && desk.paneFrames[b.id] == frame)
    desk.undoPaneChange()
    #expect(desk.paneFrames.isEmpty && desk.layout == .grid)
    desk.applyPaneDrop(drop, from: b)
    desk.paneDocking = true
    let saved = desk.saveLayout("A")
    let archive = try Files.encoded(saved)
    let restored = try JSONDecoder().decode(Layout.self, from: archive)
    other.restore(restored, connect: false)
    #expect(other.panes.count == 3 && other.paneDocking)
    #expect(other.paneFrames[other.tabs[1].id] == frame && other.active === other.tabs[1])
    #expect(other.saveLayout("B").paneFrames == saved.paneFrames)
    let target = other.panePlan.drop(b.id, at: CGPoint(x: 0.7, y: 0.12), proposed: frame, dock: false)
    other.applyPaneDrop(target, from: b)
    #expect(b.desk === other && b.view === view && b.generation == generation)
    #expect(desk.paneFrames.count == 2 && desk.panes == [a.id, c.id])
    #expect(other.active === b && other.panes.count == 4)
    desk.togglePaneZoom(a)
    desk.detach(c, stop: false)
    #expect(desk.layout == .single && desk.paneFrames.isEmpty && desk.active === a && desk.paneZoom == nil)
    other.setLayout(.single)
    #expect(other.paneFrames.isEmpty && other.paneHistory.isEmpty)
}

@Test @MainActor func reorderEitherSideOfTabAndMoveBetweenWindows() throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let source = Desk(studio)
    let target = Desk(studio)
    studio.windows = [source, target]
    defer {
        studio.windows.removeAll()
        try? Files.fm.removeItem(at: root)
    }
    let a = source.open(start: false)
    let b = source.open(start: false)
    let c = source.open(start: false)
    let d = target.open(start: false)
    let view = c.view
    source.moveTab(c, relativeTo: a, after: false)
    #expect(source.tabs.map(\.id) == [c.id, a.id, b.id])
    source.moveTab(c, relativeTo: a, after: true)
    #expect(source.tabs.map(\.id) == [a.id, c.id, b.id])
    source.setLayout(.tiled)
    target.moveTab(c, relativeTo: d, after: false)
    #expect(source.panes == [a.id, b.id] && source.active === a)
    #expect(target.tabs.map(\.id) == [c.id, d.id])
    #expect(target.active === c && c.view === view && c.desk === target)
    source.moveTab(c, relativeTo: d, after: true)
    #expect(target.tabs.map(\.id) == [c.id, d.id])
}

@Test @MainActor func activeDuplicateCanSplitDirectlyAgainstPreviousTab() throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    defer {
        studio.windows.removeAll()
        try? Files.fm.removeItem(at: root)
    }
    let unrelated = desk.open(start: false)
    #expect(desk.dropPlan(for: unrelated).layers == [unrelated.id])
    let original = desk.open(start: false)
    let copy = desk.open(start: false)
    let plan = desk.dropPlan(for: copy)
    let drop = plan.drop(copy.id, at: CGPoint(x: 0.92, y: 0.5), proposed: PaneLayout.full, dock: true)
    #expect(drop.target == original.id && drop.action == .right)
    desk.applyPaneDrop(drop, from: copy)
    #expect(desk.panes == [original.id, copy.id] && desk.active === copy)
    #expect(desk.paneFrames[copy.id]?.minX == 0.5 && desk.paneFrames[original.id]?.maxX == 0.5)
    let extra = desk.open(start: false)
    let placed = try #require(desk.paneFrames[extra.id])
    #expect(placed.height < 1 && placed.minY > 0 && PaneLayout.valid(placed))
    #expect(desk.paneLayers == [original.id, copy.id, extra.id])
}

@Test func rejectDamagedFreeLayoutsAndAcceptOlderWorkspaces() throws {
    let tab = SavedTab(customName: "Local", pinned: false, color: "")
    let old = Layout(name: "Legacy", tabs: [tab, tab], style: .horizontal, panes: [0, 1])
    let decoded = try JSONDecoder().decode(Layout.self, from: Files.encoded(old))
    #expect(decoded.paneFrames == nil && decoded.paneDocking == nil)
    var library = Library()
    library.workspaces = [decoded]
    try library.validate()
    for invalid in [
        [PaneLayout.full], [.zero, PaneLayout.full],
        [CGRect(x: -0.2, y: 0, width: 0.1, height: 0.8), PaneLayout.full],
        [CGRect(x: 0.6, y: 0, width: 0.7, height: 0.8), PaneLayout.full],
    ] {
        library.workspaces[0].paneFrames = invalid
        #expect(throws: Failure.self) { try library.validate() }
    }
}
