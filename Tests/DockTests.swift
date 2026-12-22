import AppKit
import SwiftUI
import Testing

@testable import XTermPro

private let canvasSize = CGSize(width: 1200, height: 720)

private func tilesExactly(_ plan: DockLayout) -> Bool {
    let frames = plan.panes.map(\.frame) + plan.dividers.map(\.frame)
    var area: CGFloat = 0
    for (i, rect) in frames.enumerated() {
        if rect.isEmpty || !plan.bounds.contains(rect) { return false }
        if frames[..<i].contains(where: { !$0.intersection(rect).isEmpty }) { return false }
        area += rect.width * rect.height
    }
    return abs(area - plan.bounds.width * plan.bounds.height) < 0.0001
}

@Test func dockPreviewUsesActualResultAfterRemovingSource() throws {
    let a = UUID()
    let b = UUID()
    let group = DockGroup(a, tabs: [a, b])
    let plan = DockLayout(.group(group), size: canvasSize)
    let down = try #require(plan.proposal(at: CGPoint(x: 600, y: 673), from: b))
    #expect(down.intent == .split(group.id, .below))
    #expect(down.frame == CGRect(x: 0, y: 362, width: 1200, height: 358))
    let withTrailingTab = plan.tree.adding(UUID(), beside: a).selecting(b)
    let duplicate = try #require(withTrailingTab.moving(b, to: .split(group.id, .right)))
    #expect(duplicate.visible == [a, b])
    let stacked = DockLayout(down.tree, size: canvasSize)
    let right = try #require(stacked.proposal(at: CGPoint(x: 1160, y: 538), from: a))
    let columns = DockLayout(right.tree, size: canvasSize)
    #expect(columns.tree.visible == [b, a])
    #expect(right.frame == CGRect(x: 602, y: 0, width: 598, height: 720))
    #expect(tilesExactly(columns))
    let merged = try #require(columns.proposal(at: CGPoint(x: 270, y: 390), from: a))
    #expect(merged.tree.first.tabs == [b, a])
    #expect(merged.tree.visible == [a])
    #expect(merged.frame == columns.bounds)
    #expect(columns.proposal(at: CGPoint(x: 950, y: 435), from: a) == nil)
    #expect(columns.proposal(at: CGPoint(x: -1, y: 0), from: a) == nil)
    let small = DockLayout(.group(group), size: CGSize(width: 220, height: 160))
    #expect(small.proposal(at: CGPoint(x: 12, y: 80), from: b) == nil)
    #expect(small.proposal(at: CGPoint(x: 12, y: 80), from: UUID())?.intent == .join(group.id))
}

@Test func dockNestedDividersAndOuterBandsPreserveSiblings() throws {
    let ids = (0..<4).map { _ in UUID() }
    let base = try #require(DockTree.arranged(ids: ids, visible: Array(ids.prefix(3)), selected: ids[1], style: .grid))
    let plan = DockLayout(base, size: canvasSize)
    #expect(tilesExactly(plan))
    #expect(plan.panes[0].frame.width == 1200 && plan.panes[1].frame.width == 598)
    #expect(plan.panes[1].group.tabs == [ids[1], ids[3]])
    let bar = plan.dividers[1]
    #expect(bar.vertical && bar.canDrag)
    #expect(bar.offset(-10000) == 156 && bar.offset(10000) == 1040)
    #expect(bar.offset(.nan) == bar.position)
    let adjusted = try #require(base.resizing(bar.id, ratio: bar.ratio(90)))
    let resized = DockLayout(adjusted, size: canvasSize)
    #expect(resized.panes[0].frame == plan.panes[0].frame)
    #expect(resized.dividers[1].frame == bar.preview(90))
    #expect(tilesExactly(resized))
    let drop = try #require(resized.proposal(at: CGPoint(x: 6, y: 548), from: ids[3]))
    #expect(drop.intent == .split(nil, .left))
    #expect(drop.frame.height == canvasSize.height)
    #expect(drop.tree.removing(ids[3]) == adjusted.removing(ids[3]))
    let small = DockLayout(drop.tree, size: CGSize(width: 350, height: 178))
    #expect(tilesExactly(small))
    #expect(!small.dividers[0].canDrag)
}

@Test func dockLongSequencesKeepEveryTabAndUseAllSpace() throws {
    let ids = (0..<12).map { _ in UUID() }
    var tree = try #require(DockTree.arranged(ids: ids, visible: ids, selected: ids[2], style: .tiled))
    var seed: UInt64 = 23571
    func random(_ bound: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int(seed >> 32) % bound
    }
    for _ in 0..<2000 {
        let size = CGSize(width: 470 + random(1500), height: 280 + random(780))
        let plan = DockLayout(tree, size: size)
        let tab = ids[random(ids.count)]
        let point = CGPoint(x: random(Int(size.width)), y: random(Int(size.height)))
        if random(4) == 0 && !plan.dividers.isEmpty {
            let bar = plan.dividers[random(plan.dividers.count)]
            tree = try #require(tree.resizing(bar.id, ratio: bar.ratio(CGFloat(random(600) - 300))))
        } else if let move = plan.proposal(at: point, from: tab) {
            tree = move.tree
        } else {
            tree = tree.selecting(tab)
        }
        let groups = tree.groups
        let actual = groups.flatMap(\.tabs)
        try #require(Set(actual) == Set(ids) && actual.count == ids.count)
        try #require(groups.allSatisfy { $0.tabs.contains($0.active) })
        try #require(tilesExactly(DockLayout(tree, size: size)))
    }
}

@Test func dockRecordsRejectBrokenTreesAndPruneMissingSessions() throws {
    let ids = (0..<4).map { _ in UUID() }
    let index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
    let tree = try #require(
        DockTree.arranged(
            ids: ids, visible: Array(ids.prefix(3)), selected: ids[0], style: .tiled))
    let records = try #require(tree.saved(index: index))
    let pruned = try #require(SavedDock.restore(records, count: 4, map: [3: ids[3], 2: ids[2]]))
    #expect(pruned.visible == [ids[3], ids[2]])
    #expect(SavedDock.restore(records, count: 4, map: [:]) == nil)
    #expect(!SavedDock.valid(records + records, count: 8))
    let a = SavedDock(tabs: [1], active: 1)
    let b = SavedDock(tabs: [2], active: 2)
    let join = SavedDock(axis: .rows, ratio: 0.5)
    #expect(!SavedDock.valid([a, b], count: 3))
    #expect(!SavedDock.valid([a, a, join], count: 3))
    #expect(!SavedDock.valid([a, join, b], count: 3))
    #expect(!SavedDock.valid([a, b, .init(axis: .rows, ratio: .nan)], count: 3))
    #expect(!SavedDock.valid([.init(tabs: [0], active: 1)], count: 2))
    #expect(!SavedDock.valid([.init(tabs: [3], active: 3)], count: 2))
    var deep = [SavedDock(tabs: [0], active: 0)]
    for i in 1...DockTree.maxDepth + 1 {
        deep += [.init(tabs: [i], active: i), join]
    }
    #expect(!SavedDock.valid(deep, count: 64))
}

@Test @MainActor func dockIndependentSelectionsClosuresAndWorkspace() throws {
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
    desk.setLayout(.tiled)
    desk.select(b)
    let d = desk.open(start: false)
    #expect(desk.visible.map(\.id) == [a.id, d.id, c.id])
    desk.select(a)
    desk.moveTab(d, relativeTo: b, after: false)
    #expect(desk.active === a && desk.dock?.containing(b.id)?.tabs == [d.id, b.id])
    desk.select(b)
    #expect(desk.visible.map(\.id) == [a.id, b.id, c.id])
    let tree = try #require(desk.dock)
    let bar = DockLayout(tree, size: canvasSize).dividers[1]
    desk.adjustDock(bar, by: 133)
    let layout = desk.saveLayout("three")
    let decoded = try JSONDecoder().decode(Layout.self, from: Files.encoded(layout))
    other.restore(decoded, connect: false)
    #expect(other.saveLayout("restored").dock == layout.dock)
    #expect(other.panes.count == 3 && other.active === other.tabs[layout.active])
    #expect(other.active?.customName == b.customName && other.visible[1] === other.active)
    desk.togglePaneZoom(b)
    desk.select(d)
    #expect(desk.paneZoom == d.id && desk.visible.count == 1)
    desk.togglePaneZoom(d)
    #expect(desk.paneZoom == nil && desk.visible.count == 3)
    desk.close(d)
    #expect(desk.active === b && desk.panes == [a.id, b.id, c.id])
    desk.close(c)
    let two = try #require(desk.dock)
    let bottom = DockLayout(two, size: canvasSize).panes[1].frame
    #expect(bottom.width == canvasSize.width && desk.active === b)
    desk.close(b)
    #expect(desk.active === a && desk.dock == nil && desk.layout == .single && desk.panes.isEmpty)
    #expect(desk.visible.map(\.id) == [a.id])
    let topRight = desk.open(start: false)
    let bottomLeft = desk.open(start: false)
    let bottomRight = desk.open(start: false)
    desk.setLayout(.grid)
    desk.select(topRight)
    desk.close(topRight)
    #expect(desk.active === a && desk.panes == [a.id, bottomLeft.id, bottomRight.id])
}

@Test @MainActor func dockTransfersUndoAndBroadcastFollowVisibleTargets() throws {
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
    let view = c.view
    let generation = c.generation
    desk.setLayout(.horizontal)
    let start = try #require(desk.dock)
    let group = try #require(start.containing(a.id))
    desk.scope = .split
    desk.snapshot = TargetSnapshot(desk.visible.map(\.serial))
    desk.sync = true
    let merge = try #require(start.moving(c.id, to: .join(group.id)))
    desk.commitDock(merge, from: c)
    #expect(!desk.sync && desk.active === c && c.view === view)
    desk.undoPaneChange()
    #expect(desk.dock == start)
    desk.enableFreeLayout()
    #expect(desk.dock == nil && !desk.paneFrames.isEmpty)
    desk.enableDocking()
    #expect(desk.dock != nil && desk.paneFrames.isEmpty)
    desk.undoPaneChange()
    #expect(desk.dock == nil && !desk.paneFrames.isEmpty)
    desk.undoPaneChange()
    #expect(desk.dock == start)
    let foreign = other.open(start: false)
    let next = try #require(other.dockSource?.moving(c.id, to: .split(nil, .right)))
    other.commitDock(next, from: c)
    #expect(c.desk === other && c.generation == generation && c.view === view)
    #expect(other.panes == [foreign.id, c.id] && other.active === c)
    #expect(desk.visible.map(\.id) == [a.id, b.id])
    desk.commitDock(start, from: a)
    #expect(desk.terminalIDs == [a.id, b.id])
}
