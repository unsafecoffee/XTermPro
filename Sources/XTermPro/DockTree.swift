import Foundation

/// A group owns one tab strip, with only its selected session mounted.
/// Its ID stays stable when tabs are switched, moved, or closed.
struct DockGroup: Equatable, Identifiable {
    var id = UUID()
    var tabs: [UUID]
    var active: UUID

    init(_ active: UUID, tabs: [UUID]? = nil, id: UUID = UUID()) {
        self.id = id
        self.active = active
        self.tabs = tabs ?? [active]
    }
}

enum DockAxis: String, Codable { case columns, rows }

struct DockSplit: Equatable, Identifiable {
    let id = UUID()
    var axis: DockAxis
    var ratio: CGFloat = 0.5
}

enum DockSide: CaseIterable {
    case left, right, above, below

    var axis: DockAxis { self == .left || self == .right ? .columns : .rows }
    var first: Bool { self == .left || self == .above }
    var label: String {
        switch self {
        case .left: return L("左侧分屏", "Split left")
        case .right: return L("右侧分屏", "Split right")
        case .above: return L("上方分屏", "Split above")
        case .below: return L("下方分屏", "Split below")
        }
    }
}

enum DockIntent: Equatable {
    /// nil group splits the entire workspace. Slot numbers are before the move.
    case split(UUID?, DockSide)
    case join(UUID, slot: Int? = nil)
}

/// Each branch partitions all the space it receives. Dropping the last tab
/// from a leaf promotes its sibling, including any nested splits, in place.
indirect enum DockTree: Equatable {
    case group(DockGroup)
    case split(DockSplit, DockTree, DockTree)

    static let maxDepth = 48

    var groups: [DockGroup] {
        var result: [DockGroup] = []
        func visit(_ node: Self) {
            switch node {
            case .group(let group): result.append(group)
            case .split(_, let a, let b):
                visit(a)
                visit(b)
            }
        }
        visit(self)
        return result
    }
    var visible: [UUID] { groups.map(\.active) }

    func containing(_ tab: UUID) -> DockGroup? {
        switch self {
        case .group(let g): return g.tabs.contains(tab) ? g : nil
        case .split(_, let a, let b): return a.containing(tab) ?? b.containing(tab)
        }
    }

    var first: DockGroup {
        switch self {
        case .group(let g): return g
        case .split(_, let a, _): return a.first
        }
    }

    // Prefer the pane that expands into the closing group's space. The
    // next item in tab order can belong to a completely different row.
    func neighbor(of id: UUID) -> UUID? {
        guard case .split(_, let a, let b) = self else { return nil }
        if case .group(let left) = a, left.id == id { return b.first.active }
        if case .group(let right) = b, right.id == id { return a.first.active }
        return a.neighbor(of: id) ?? b.neighbor(of: id)
    }

    var depth: Int {
        switch self {
        case .group: return 0
        case .split(_, let a, let b): return 1 + max(a.depth, b.depth)
        }
    }

    /// Keep the rest of the tree intact, including independent divider ratios.
    private func editing(_ id: UUID, _ transform: (DockGroup) -> Self) -> Self? {
        switch self {
        case .group(let g): return g.id == id ? transform(g) : nil
        case .split(let divider, let a, let b):
            if let child = a.editing(id, transform) { return .split(divider, child, b) }
            if let child = b.editing(id, transform) { return .split(divider, a, child) }
            return nil
        }
    }

    func selecting(_ tab: UUID) -> Self {
        guard let g = containing(tab), g.active != tab else { return self }
        return editing(g.id) { group in
            var next = group
            next.active = tab
            return .group(next)
        } ?? self
    }

    func adding(_ tab: UUID, beside neighbor: UUID?, after: Bool = false) -> Self {
        guard containing(tab) == nil else { return self }
        let g = neighbor.flatMap(containing) ?? first
        return editing(g.id) { group in
            var next = group
            if after, let neighbor, let i = next.tabs.firstIndex(of: neighbor) {
                next.tabs.insert(tab, at: i + 1)
            } else {
                next.tabs.append(tab)
            }
            return .group(next)
        } ?? self
    }

    func removing(_ tab: UUID, preferPrevious: Bool = false) -> Self? {
        switch self {
        case .group(var group):
            guard let index = group.tabs.firstIndex(of: tab) else { return self }
            group.tabs.remove(at: index)
            guard !group.tabs.isEmpty else { return nil }
            if group.active == tab {
                let next = preferPrevious ? max(0, index - 1) : min(index, group.tabs.count - 1)
                group.active = group.tabs[next]
            }
            return .group(group)
        case .split(let divider, let a, let b):
            if a.containing(tab) != nil {
                guard let left = a.removing(tab, preferPrevious: preferPrevious) else { return b }
                return .split(divider, left, b)
            }
            guard let right = b.removing(tab, preferPrevious: preferPrevious) else { return a }
            return .split(divider, a, right)
        }
    }

    /// Always remove first. Otherwise the new split is calculated inside the
    /// old target rectangle and the space previously occupied by the source leaks.
    func moving(_ tab: UUID, to intent: DockIntent) -> Self? {
        let source = containing(tab)
        // A duplicate opens immediately after the original. Dragging it away
        // should reveal that original even when other tabs follow the pair.
        guard let base = removing(tab, preferPrevious: true) else { return nil }
        switch intent {
        case .join(let id, let slot):
            if id == source?.id, slot == nil { return nil }
            return base.editing(id) { group in
                var next = group
                var offset = slot ?? group.tabs.count
                if let source, source.id == id, let old = source.tabs.firstIndex(of: tab), old < offset {
                    offset -= 1
                }
                next.tabs.insert(tab, at: offset.clamped(0...group.tabs.count))
                next.active = tab
                return .group(next)
            }
        case .split(let target, let side):
            let pane = Self.group(DockGroup(tab))
            let divider = DockSplit(axis: side.axis)
            func insert(_ other: Self) -> Self {
                side.first ? .split(divider, pane, other) : .split(divider, other, pane)
            }
            let result: Self?
            if let target { result = base.editing(target) { insert(.group($0)) } } else { result = insert(base) }
            guard let result, result.depth <= Self.maxDepth else { return nil }
            return result
        }
    }

    func resizing(_ id: UUID, ratio: CGFloat) -> Self? {
        guard ratio.isFinite, ratio > 0, ratio < 1,
            case .split(var divider, let a, let b) = self
        else { return nil }
        if divider.id == id {
            divider.ratio = ratio
            return .split(divider, a, b)
        }
        if let child = a.resizing(id, ratio: ratio) { return .split(divider, child, b) }
        if let child = b.resizing(id, ratio: ratio) { return .split(divider, a, child) }
        return nil
    }

    /// Fill ragged rows, e.g. three terminals make one above two.
    /// Unshown tabs remain reachable from the active group's tab strip.
    static func arranged(
        ids: [UUID], visible: [UUID], selected: UUID?, style: SplitStyle, ratios: [Double] = []
    ) -> Self? {
        let shown = Set(visible)
        guard style != .single, visible.count > 1, shown.count == visible.count, shown.isSubset(of: Set(ids))
        else { return nil }
        let principal = selected.flatMap { shown.contains($0) ? $0 : nil } ?? visible[0]
        let members = ids.filter { !shown.contains($0) || $0 == principal }
        let nodes = visible.map { Self.group(DockGroup($0, tabs: $0 == principal ? members : nil)) }
        func fraction(_ index: Int) -> CGFloat {
            guard ratios.count == 3, ratios[index].isFinite else { return 0.5 }
            return ratios[index].clamped(0.15...0.85)
        }
        func distribute(_ items: ArraySlice<Self>, _ axis: DockAxis, _ ratio: CGFloat = 0.5) -> Self {
            if items.count == 1 { return items[items.startIndex] }
            let half = items.count / 2
            let share = items.count == 2 ? ratio : CGFloat(half) / CGFloat(items.count)
            return .split(
                DockSplit(axis: axis, ratio: share), distribute(items.prefix(half), axis),
                distribute(items.dropFirst(half), axis))
        }
        if style == .vertical { return distribute(nodes[...], .rows, fraction(0)) }
        if style == .horizontal || nodes.count == 2 { return distribute(nodes[...], .columns, fraction(1)) }
        let columns = max(2, Int(ceil(sqrt(Double(nodes.count)))))
        let rows = (nodes.count + columns - 1) / columns
        var bands: [Self] = []
        for row in 0..<rows {
            let first = row * nodes.count / rows
            let end = (row + 1) * nodes.count / rows
            bands.append(distribute(nodes[first..<end], .columns, fraction(min(row + 1, 2))))
        }
        return distribute(bands[...], .rows, fraction(0))
    }
}

// A flat postfix representation keeps the Codable input depth bounded. The
// existing panes and ratios remain usable by older builds that ignore dock.
struct SavedDock: Codable, Equatable {
    var tabs: [Int]?
    var active: Int?
    var axis: DockAxis?
    var ratio: CGFloat?

    static func valid(_ records: [Self], count: Int) -> Bool {
        guard count > 0, !records.isEmpty, records.count < 2 * count else { return false }
        var stack: [Int] = []
        var seen = Set<Int>()
        for record in records {
            if let tabs = record.tabs {
                guard record.axis == nil, record.ratio == nil, let selected = record.active,
                    tabs.count <= count, tabs.contains(selected),
                    tabs.allSatisfy({ (0..<count).contains($0) && seen.insert($0).inserted })
                else { return false }
                stack.append(0)
            } else {
                guard record.active == nil, record.axis != nil, let ratio = record.ratio,
                    ratio.isFinite, ratio > 0, ratio < 1,
                    let b = stack.popLast(), let a = stack.popLast(), max(a, b) < DockTree.maxDepth
                else { return false }
                stack.append(1 + max(a, b))
            }
        }
        return stack.count == 1
    }

    static func restore(_ records: [Self], count: Int, map: [Int: UUID]) -> DockTree? {
        guard valid(records, count: count) else { return nil }
        var stack: [DockTree?] = []
        for record in records {
            if let tabs = record.tabs, let selected = record.active {
                let ids = tabs.compactMap { map[$0] }
                if let first = ids.first {
                    stack.append(.group(DockGroup(map[selected] ?? first, tabs: ids)))
                } else {
                    stack.append(nil)
                }
            } else if let axis = record.axis, let ratio = record.ratio {
                let b = stack.removeLast()
                let a = stack.removeLast()
                if let a, let b {
                    stack.append(.split(DockSplit(axis: axis, ratio: ratio), a, b))
                } else {
                    stack.append(a ?? b)
                }
            }
        }
        return stack[0]
    }
}

extension DockTree {
    func saved(index: [UUID: Int]) -> [SavedDock]? {
        var records: [SavedDock] = []
        func append(_ node: Self) -> Bool {
            switch node {
            case .group(let group):
                let tabs = group.tabs.compactMap { index[$0] }
                guard let first = tabs.first else { return false }
                records.append(SavedDock(tabs: tabs, active: index[group.active] ?? first))
                return true
            case .split(let divider, let a, let b):
                let left = append(a)
                let right = append(b)
                if left && right { records.append(SavedDock(axis: divider.axis, ratio: divider.ratio)) }
                return left || right
            }
        }
        _ = append(self)
        return records.count > 1 ? records : nil
    }
}
