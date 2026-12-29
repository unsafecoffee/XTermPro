import Foundation
import SwiftTerm

/// A double-click selects the nonempty regex match covering the clicked terminal cell.
struct WordSelection {
    static let defaultPattern = #"[\w./\\:@~%+：-]+"#
    private static let maxUnits = 16_384
    private let expression: NSRegularExpression

    init(_ pattern: String) throws {
        guard !pattern.clean.isEmpty, pattern.utf16.count <= 512, !pattern.contains(where: \.isNewline) else {
            throw Failure(
                L("请输入一行不超过 512 个字符的选词正则表达式。", "Enter a single-line selection pattern of up to 512 characters."))
        }
        do {
            expression = try NSRegularExpression(pattern: pattern)
        } catch {
            throw Failure(L("选词正则表达式无效，请检查括号和转义符。", "Invalid selection pattern. Check brackets and escapes."))
        }
    }

    /// The preview asks for all matches. A terminal click stops at the first relevant match.
    func matches(in text: String, covering hit: NSRange? = nil) -> [NSRange] {
        let deadline = DispatchTime.now().uptimeNanoseconds + 16_000_000
        var ranges = [NSRange]()
        expression.enumerateMatches(
            in: text, options: .reportProgress, range: NSRange(location: 0, length: text.utf16.count)
        ) { match, _, stop in
            if DispatchTime.now().uptimeNanoseconds > deadline {
                stop.pointee = true
                return
            }
            guard let range = match?.range, range.length > 0 else { return }
            if let hit {
                if NSMaxRange(range) <= hit.location { return }
                stop.pointee = true
                if range.location >= NSMaxRange(hit) { return }
            }
            ranges.append(range)
        }
        return ranges
    }

    /// Join only soft wraps. Map UTF-16 offsets back to cells, including the second
    /// column of wide glyphs and every code unit of a composed character.
    func range(
        at position: Position, in terminal: Terminal, lineAt: (Int) -> BufferLine?
    ) -> (start: Position, end: Position)? {
        let maxRows = Self.maxUnits / max(1, terminal.cols)
        var first = position.row
        while first > 0 && lineAt(first)?.isWrapped == true {
            first -= 1
            guard position.row - first < maxRows else { return nil }
        }
        var text = ""
        var cells: [(start: Position, end: Position)] = []
        var hit: NSRange?
        var row = first
        while let line = lineAt(row), row == first || line.isWrapped {
            guard row - first < maxRows else { return nil }
            let limit = min(terminal.cols, line.getTrimmedLength())
            var col = 0
            while col < limit {
                let cell = line[col]
                let next = min(limit, col + max(1, Int(cell.width)))
                let character = terminal.getCharacter(for: cell)
                let length = character.utf16.count
                guard length <= Self.maxUnits - cells.count else { return nil }
                if row == position.row && col <= position.col && position.col < next {
                    hit = NSRange(location: cells.count, length: length)
                }
                text.append(character == "\u{0}" ? " " : character)
                let span = (start: Position(col: col, row: row), end: Position(col: next, row: row))
                cells.append(contentsOf: repeatElement(span, count: length))
                col = next
            }
            row += 1
        }
        guard let hit, let range = matches(in: text, covering: hit).first else { return nil }
        return (cells[range.location].start, cells[NSMaxRange(range) - 1].end)
    }
}
