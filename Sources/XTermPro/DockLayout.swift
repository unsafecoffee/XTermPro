import Foundation

/// All coordinates are in points, relative to the top left of the terminal
/// surface. The same rectangles drive display, hit testing and drop previews.
struct DockLayout {
    static let stripHeight: CGFloat = 34
    static let gap: CGFloat = 4
    static let minPane = CGSize(width: 156, height: 100)

    struct Pane: Identifiable {
        let group: DockGroup
        let frame: CGRect
        var id: UUID { group.id }
    }

    struct Divider: Identifiable {
        let split: DockSplit
        let parent: CGRect
        let frame: CGRect
        let lower, upper: CGFloat
        var id: UUID { split.id }
        var vertical: Bool { split.axis == .columns }
        var available: CGFloat { vertical ? parent.width - frame.width : parent.height - frame.height }
        var position: CGFloat { vertical ? frame.minX - parent.minX : frame.minY - parent.minY }
        var canDrag: Bool { lower < upper }

        func offset(_ delta: CGFloat) -> CGFloat {
            guard canDrag, delta.isFinite, available > 0 else { return position }
            return (position + delta).rounded().clamped(lower...upper)
        }
        func preview(_ delta: CGFloat) -> CGRect {
            let difference = offset(delta) - position
            return frame.offsetBy(dx: vertical ? difference : 0, dy: vertical ? 0 : difference)
        }
        func ratio(_ delta: CGFloat) -> CGFloat {
            guard available > 0, offset(delta) != position else { return split.ratio }
            return offset(delta) / available
        }
    }

    let tree: DockTree
    let bounds: CGRect
    let minimum: CGSize
    let panes: [Pane]
    let dividers: [Divider]

    init(_ tree: DockTree, size: CGSize) {
        self.tree = tree
        let canvas = CGRect(x: 0, y: 0, width: max(1, size.width), height: max(1, size.height))
        bounds = canvas
        var constraints = [UUID: (CGSize, CGSize)]()
        func measure(_ node: DockTree) -> CGSize {
            guard case .split(let divider, let a, let b) = node else { return Self.minPane }
            let left = measure(a)
            let right = measure(b)
            constraints[divider.id] = (left, right)
            if divider.axis == .columns {
                return CGSize(width: left.width + Self.gap + right.width, height: max(left.height, right.height))
            }
            return CGSize(width: max(left.width, right.width), height: left.height + Self.gap + right.height)
        }
        minimum = measure(tree)
        var slots: [Pane] = []
        var bars: [Divider] = []
        func place(_ node: DockTree, _ rect: CGRect) {
            switch node {
            case .group(let group):
                slots.append(Pane(group: group, frame: rect))
            case .split(let cut, let a, let b):
                guard let (left, right) = constraints[cut.id] else { return }
                let vertical = cut.axis == .columns
                let edge: CGRectEdge = vertical ? .minXEdge : .minYEdge
                let first = vertical ? left.width : left.height
                let last = vertical ? right.width : right.height
                let extent = vertical ? rect.width : rect.height
                let width = min(Self.gap, max(0, extent - 2))
                let span = extent - width
                // In a shrinking window compress siblings together, never
                // independently expand them over one another.
                let split: CGFloat
                if first + last > span {
                    split = (span * first / (first + last)).rounded().clamped(0...span)
                } else {
                    split = (span * cut.ratio).rounded().clamped(first...(span - last))
                }
                let (one, rest) = rect.divided(atDistance: split, from: edge)
                let (bar, two) = rest.divided(atDistance: width, from: edge)
                bars.append(Divider(split: cut, parent: rect, frame: bar, lower: first, upper: span - last))
                place(a, one)
                place(b, two)
            }
        }
        place(tree, canvas)
        panes = slots
        dividers = bars
    }

    func pane(at point: CGPoint) -> Pane? {
        guard bounds.contains(point) else { return nil }
        return panes.first { $0.frame.insetBy(dx: -Self.gap / 2, dy: -Self.gap / 2).contains(point) }
    }

    func intent(at point: CGPoint, from tab: UUID) -> DockIntent? {
        guard let pane = pane(at: point) else { return nil }
        let box = pane.frame
        let group = pane.group
        let header: CGFloat = panes.count > 1 ? min(Self.stripHeight, box.height) : 0
        if point.y < box.minY + header {
            return group.tabs.contains(tab) ? nil : .join(group.id)
        }
        if panes.count > 1 {
            // A narrow outside band permits splitting the whole workspace,
            // for example placing a full-width pane below two columns.
            let outer: [(CGFloat, DockSide)] = [
                (point.x, .left), (bounds.maxX - point.x, .right),
                (point.y - header, .above), (bounds.maxY - point.y, .below),
            ]
            if let (distance, edge) = outer.min(by: { $0.0 < $1.0 }), distance < 10 {
                return .split(nil, edge)
            }
        }
        if group.tabs == [tab] { return nil }
        let x = (point.x - box.minX) / max(1, box.width)
        let y = (point.y - box.minY - header) / max(1, box.height - header)
        let sides: [(CGFloat, DockSide)] = [(x, .left), (1 - x, .right), (y, .above), (1 - y, .below)]
        if let (distance, edge) = sides.min(by: { $0.0 < $1.0 }), distance < 0.27 {
            return .split(group.id, edge)
        }
        return group.tabs.contains(tab) ? nil : .join(group.id)
    }

    struct Proposal {
        let intent: DockIntent
        let tree: DockTree
        let frame: CGRect
        var label: String {
            switch intent {
            case .join: return L("合并为标签", "Join tabs")
            case .split(let target, let side):
                return target == nil ? L("整区", "Workspace · ") + side.label : side.label
            }
        }
    }

    func proposal(_ intent: DockIntent, from tab: UUID) -> Proposal? {
        guard let next = tree.moving(tab, to: intent) else { return nil }
        let final = Self(next, size: bounds.size)
        if case .split = intent,
            final.minimum.width > max(minimum.width, bounds.width)
                || final.minimum.height > max(minimum.height, bounds.height)
        {
            return nil
        }
        guard let pane = final.panes.first(where: { $0.group.active == tab }) else { return nil }
        return Proposal(intent: intent, tree: next, frame: pane.frame)
    }

    func proposal(at point: CGPoint, from tab: UUID) -> Proposal? {
        guard let intent = intent(at: point, from: tab) else { return nil }
        if let drop = proposal(intent, from: tab) { return drop }
        // A tiny target should still accept a tab without creating a sliver.
        guard let pane = pane(at: point), !pane.group.tabs.contains(tab) else { return nil }
        return proposal(.join(pane.id), from: tab)
    }
}
