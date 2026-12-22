import Foundation

/// Frames use fractions of the terminal canvas, with the origin at the top left.
/// Window chrome, the sidebar and inspectors are never part of this coordinate space.
struct PaneLayout {
    let size: CGSize
    let frames: [UUID: CGRect]
    let layers: [UUID]
    let columns: Int
    let rows: Int
    let floating: Bool
    let ratios: [Double]

    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let quarters = (0..<4).map {
        CGRect(x: CGFloat($0 % 2) / 2, y: CGFloat($0 / 2) / 2, width: 0.5, height: 0.5)
    }
    static func valid(_ frame: CGRect) -> Bool {
        let values = [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height]
        return values.allSatisfy(\.isFinite) && frame.size.width > 0 && frame.size.height > 0
            && frame.minX >= 0 && frame.minY >= 0 && frame.maxX <= 1.000001 && frame.maxY <= 1.000001
    }
    init(
        size: CGSize, ids: [UUID], style: SplitStyle, ratios: [Double],
        custom: [UUID: CGRect] = [:], stack: [UUID] = [], selected: UUID? = nil
    ) {
        let canvas = CGSize(width: max(1, size.width), height: max(1, size.height))
        self.size = canvas
        let values = ratios.count == 3 ? ratios.map { $0.clamped(0.15...0.85) } : [0.5, 0.5, 0.5]
        self.ratios = values
        let single = ids.count <= 1 || style == .single
        let cols: Int
        switch style {
        case .single, .vertical: cols = 1
        case .horizontal, .grid: cols = single ? 1 : 2
        case .tiled: cols = max(1, Int(ceil(sqrt(Double(ids.count)))))
        }
        let lines = style == .grid && !single ? 2 : max(1, (ids.count + cols - 1) / cols)
        columns = cols
        rows = lines
        let free = !single && !custom.isEmpty && ids.allSatisfy { custom[$0].map(Self.valid) == true }
        floating = free
        var placed = [UUID: CGRect]()
        for (index, id) in ids.enumerated() {
            if free, let frame = custom[id] {
                placed[id] = Self.fit(frame, in: canvas)
            } else {
                let r = index / cols
                let c = index % cols
                let cut = values[min(2, r + 1)]
                let x = cols == 2 ? (c == 0 ? 0 : cut) : Double(c) / Double(cols)
                let y = lines == 2 ? (r == 0 ? 0 : values[0]) : Double(r) / Double(lines)
                let w = cols == 2 ? (c == 0 ? cut : 1 - cut) : 1 / Double(cols)
                let h = lines == 2 ? (r == 0 ? values[0] : 1 - values[0]) : 1 / Double(lines)
                placed[id] = CGRect(x: x, y: y, width: w, height: h)
            }
        }
        frames = placed
        let stacked = Set(stack)
        var order = ids.filter { !stacked.contains($0) } + stack.filter { placed[$0] != nil }
        if let selected, placed[selected] != nil {
            order.removeAll { $0 == selected }
            order.append(selected)
        }
        layers = order
    }
    static func minimum(in size: CGSize) -> CGSize {
        CGSize(width: min(0.5, 160 / max(1, size.width)), height: min(0.5, 98 / max(1, size.height)))
    }
    static func fit(_ frame: CGRect, in size: CGSize) -> CGRect {
        let floor = minimum(in: size)
        let w = frame.width.clamped(floor.width...1)
        let h = frame.height.clamped(floor.height...1)
        return CGRect(
            x: frame.minX.clamped(0...(1 - w)), y: frame.minY.clamped(0...(1 - h)), width: w, height: h)
    }
    func points(_ frame: CGRect) -> CGRect {
        let x = (frame.minX * size.width).rounded()
        let y = (frame.minY * size.height).rounded()
        return CGRect(
            x: x, y: y, width: max(1, (frame.maxX * size.width).rounded() - x),
            height: max(1, (frame.maxY * size.height).rounded() - y))
    }
    func scaled(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x / size.width, y: point.y / size.height)
    }
    /// A full-height or full-width split needs space to move on both axes.
    /// Keep the grab point on the title bar and preserve smaller dimensions.
    func moved(_ frame: CGRect, to cursor: CGPoint, grip: CGPoint) -> CGRect {
        let width = frame.width >= 1 ? 0.64 : frame.width
        let height = frame.height >= 1 ? 0.64 : frame.height
        return Self.fit(
            CGRect(x: cursor.x - grip.x * width, y: cursor.y - grip.y / size.height, width: width, height: height),
            in: size)
    }
    var vacancies: [CGRect] {
        Self.quarters.filter { zone in
            !frames.values.contains { rect in
                let overlap = rect.intersection(zone)
                return overlap.width > 0.0001 && overlap.height > 0.0001
            }
        }
    }
    func resized(_ start: CGRect, delta: CGSize) -> CGRect {
        let floor = Self.minimum(in: size)
        let frame = Self.fit(start, in: size)
        return CGRect(
            x: frame.minX, y: frame.minY,
            width: (frame.width + delta.width / size.width).clamped(floor.width...max(floor.width, 1 - frame.minX)),
            height: (frame.height + delta.height / size.height).clamped(
                floor.height...max(floor.height, 1 - frame.minY)))
    }
    enum Action: Equatable {
        case move, resize, vacant, swap, left, right, above, below
        var label: String {
            switch self {
            case .move: return L("自由移动", "Move")
            case .resize: return L("调整大小", "Resize")
            case .vacant: return L("放入空位", "Place here")
            case .swap: return L("交换位置", "Swap")
            case .left: return L("左侧分屏", "Split left")
            case .right: return L("右侧分屏", "Split right")
            case .above: return L("上方分屏", "Split above")
            case .below: return L("下方分屏", "Split below")
            }
        }
    }
    struct Drop: Equatable {
        var id: UUID
        var frame: CGRect
        var action: Action
        var target: UUID?
        var remainder: CGRect?
    }
    /// Hit-test the original frames. Moving the source or changing the preview
    /// must never move the next target out from under the pointer.
    func drop(_ id: UUID, at point: CGPoint, proposed: CGRect, dock: Bool) -> Drop {
        let free = Drop(id: id, frame: Self.fit(proposed, in: size), action: .move)
        guard dock, Self.full.contains(point) else { return free }
        guard let other = layers.reversed().first(where: { $0 != id && frames[$0]?.contains(point) == true }),
            let target = frames[other]
        else {
            if let empty = vacancies.first(where: { $0.contains(point) }) {
                return Drop(id: id, frame: empty, action: .vacant)
            }
            return free
        }
        let x = (point.x - target.minX) / target.width
        let y = (point.y - target.minY) / target.height
        let floor = Self.minimum(in: size)
        var edges: [(CGFloat, Action, CGRectEdge)] = []
        if target.width / 2 >= floor.width {
            edges += [(x, .left, .minXEdge), (1 - x, .right, .maxXEdge)]
        }
        if target.height / 2 >= floor.height {
            edges += [(y, .above, .minYEdge), (1 - y, .below, .maxYEdge)]
        }
        let existing = frames[id]
        if let (distance, action, edge) = edges.min(by: { $0.0 < $1.0 }), distance < 0.24 || existing == nil {
            let width = action == .left || action == .right
            let half = target.divided(atDistance: (width ? target.width : target.height) / 2, from: edge)
            return Drop(id: id, frame: half.slice, action: action, target: other, remainder: half.remainder)
        }
        if let existing, abs(x - 0.5) <= 0.24, abs(y - 0.5) <= 0.24 {
            return Drop(id: id, frame: target, action: .swap, target: other, remainder: existing)
        }
        return free
    }
    func applying(_ drop: Drop) -> [UUID: CGRect] {
        var result = frames
        result[drop.id] = drop.frame
        if let target = drop.target, let rect = drop.remainder { result[target] = rect }
        return result
    }
}
