import Foundation
import SwiftTerm

/// Reconstruct a single display row after shell redraws, progress updates and
/// backspaces. A journal never interprets an OSC, or stores a cursor program.
enum OutputLine {
    private static let redraw = try! NSRegularExpression(pattern: #"\r|\x08|\x1b\[[\d;]*[CDGKP]"#)

    static func render(_ original: String) -> String? {
        let input = original.hasSuffix("\r") ? String(original.dropLast()) : original
        let range = NSRange(location: 0, length: input.utf16.count)
        guard redraw.firstMatch(in: input, range: range) != nil else { return nil }
        let data = input as NSString
        let operations = Sanitize.controls.matches(in: input, range: range)
        guard operations.count <= 4096 else { return "[…]" }
        var cells = [Character?]()
        var cursor = 0
        var start = 0
        var work = 0
        func erase(_ index: Int) {
            if index < cells.count {
                if cells[index] == nil && index > 0 { cells[index - 1] = " " }
                if index + 1 < cells.count && cells[index + 1] == nil { cells[index + 1] = " " }
                cells[index] = " "
            }
        }
        func put(_ ch: Character) {
            let width = TerminalColumns.width(of: ch)
            if cursor > cells.count {
                cells.append(contentsOf: repeatElement(" " as Character?, count: cursor - cells.count))
            }
            for x in cursor..<(cursor + width) {
                if x == cells.count { cells.append(" ") } else { erase(x) }
                cells[x] = x == cursor ? ch : nil
            }
            cursor += width
        }
        func append(_ end: Int) {
            guard end > start else { return }
            for ch in data.substring(with: NSRange(location: start, length: end - start)) {
                if ch == "\t" { cursor = (cursor / 8 + 1) * 8 } else { put(ch) }
            }
        }
        for op in operations {
            append(op.range.location)
            let code = data.substring(with: op.range)
            start = NSMaxRange(op.range)
            if code == "\r" {
                cursor = 0
                continue
            }
            if code == "\u{08}" {
                cursor = max(0, cursor - 1)
                continue
            }
            guard code.hasPrefix("\u{1b}["), let command = code.last else { continue }
            let arg = Int(code.dropFirst(2).dropLast()) ?? 0
            let n = arg.clamped(1...8192)
            switch command {
            case "D": cursor = max(0, cursor - n)
            case "C": cursor = min(max(8192, cells.count + 8), cursor + n)
            case "G": cursor = n - 1
            case "K":
                if arg == 2 {
                    cells.removeAll(keepingCapacity: true)
                } else if arg == 1 {
                    let length = min(cells.count, cursor + 1)
                    work += length
                    guard work < 524288 else { return "[…]" }
                    for i in 0..<length { erase(i) }
                } else if cursor < cells.count {
                    cells.removeLast(cells.count - cursor)
                }
            case "P":
                if cursor < cells.count {
                    work += cells.count - cursor
                    guard work < 524288 else { return "[…]" }
                    cells.removeSubrange(cursor..<min(cells.count, cursor + n))
                }
            default: break
            }
        }
        append(data.length)
        while let last = cells.last, last == " " { cells.removeLast() }
        return String(cells.compactMap { $0 })
    }
}
