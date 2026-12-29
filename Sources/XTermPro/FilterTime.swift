import Foundation

enum FileTimeMode: String, CaseIterable, Codable {
    case none, auto, name, modified, content
    var title: String {
        switch self {
        case .none: return L("不限时间", "Any time")
        case .auto: return L("智能时间", "Automatic")
        case .name: return L("文件名时间", "Filename")
        case .modified: return L("修改时间", "Modified")
        case .content: return L("文件内容时间", "File contents")
        }
    }
}

struct FileCriteria: Equatable, Codable {
    var name = ""
    var regex = false
    var recursive = false
    var mode: FileTimeMode = .none
    var probe = false
    var ordered = false
    var zone = ""
    var format = ""
    var center = Date()
    var before = 5
    var after = 5
    var range = false
    var start = Date().addingTimeInterval(-300)
    var end = Date().addingTimeInterval(300)
    var samples: Bool { mode == .content || (mode == .auto && probe) }
}

struct FileSpan: Equatable {
    let start: Int64
    let end: Int64
    init(_ first: Int64, _ last: Int64? = nil) {
        start = first
        end = last ?? first
    }
    func overlaps(_ other: FileSpan) -> Bool { start <= other.end && end >= other.start }
}

/// One instance per operation. Dates in a log usually share a day. Cache
/// that day's boundaries, using Calendar for DST changes and validation
/// rather than constructing a formatter for every record.
final class FileStampReader {
    private enum Part {
        case number(Int, Int)
        case literal(UInt8)
    }
    private var parts = [Part]()
    private var customDay = false
    private var calendar: Calendar
    private var lastDay: (key: Int, start: Int64, end: Int64)?
    let window: FileSpan

    static func zone(_ text: String) -> TimeZone? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || value.lowercased() == "local" { return .current }
        if value == "UTC" || value == "Z" { return TimeZone(secondsFromGMT: 0) }
        let body = value.hasPrefix("UTC") ? String(value.dropFirst(3)) : value
        if body.hasPrefix("-") || body.hasPrefix("+") {
            let chars = body.dropFirst().replacingOccurrences(of: ":", with: "")
            guard chars.count == 4, chars.utf8.allSatisfy({ (48...57).contains($0) }),
                body.count == 5 || (body.count == 6 && body.dropFirst(3).first == ":"),
                let h = Int(chars.prefix(2)), let m = Int(chars.suffix(2)),
                h <= 14, m < 60, h < 14 || m == 0
            else { return nil }
            return TimeZone(secondsFromGMT: (body.hasPrefix("-") ? -60 : 60) * (60 * h + m))
        }
        return value.utf8.count <= 80 ? TimeZone(identifier: value) : nil
    }

    init(_ spec: FileCriteria) throws {
        guard let zone = Self.zone(spec.mode == .none ? "" : spec.zone) else {
            throw Failure(L("时区无效，请使用 UTC、+08:00 或 Asia/Shanghai", "Use UTC, +08:00 or Asia/Shanghai"))
        }
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let point = Int64(floor(spec.center.timeIntervalSince1970)) * 1000
        if spec.range && spec.mode != .none {
            let first = Int64(floor(spec.start.timeIntervalSince1970)) * 1000
            let last = Int64(floor(spec.end.timeIntervalSince1970)) * 1000
            guard last >= first else { throw Failure(L("结束时间不能早于开始时间", "The end must not precede the start")) }
            window = FileSpan(first, last + 999)
        } else {
            guard (0...525600).contains(spec.before), (0...525600).contains(spec.after) else {
                throw Failure(L("前后分钟数须为 0 至 525600", "Enter a value from 0 to 525600 minutes"))
            }
            window = FileSpan(point - Int64(spec.before) * 60000, point + Int64(spec.after) * 60000 + 999)
        }
        if !spec.format.isEmpty && spec.mode != .none && spec.mode != .modified {
            try compile(spec.format)
        }
    }

    private func compile(_ format: String) throws {
        let invalid = Failure(
            L(
                "格式需有 yyyy、MM、dd，可选 HH、mm、ss、SSS，每项只写一次",
                "Use yyyy, MM, dd and optional HH, mm, ss and SSS once each"))
        guard format.utf8.count <= 96 else { throw invalid }
        let tokens = ["yyyy", "MM", "dd", "HH", "mm", "ss", "SSS"]
        var rest = format[...]
        var seen = Set<Int>()
        while let c = rest.first {
            if let index = tokens.firstIndex(where: { rest.hasPrefix($0) }) {
                guard seen.insert(index).inserted else { throw invalid }
                let length = tokens[index].count
                parts.append(.number(index, length))
                rest.removeFirst(length)
            } else {
                guard let v = c.asciiValue, (32...126).contains(v), !c.isLetter || c == "T" else { throw invalid }
                parts.append(.literal(v))
                rest.removeFirst()
            }
        }
        guard seen.isSuperset(of: [0, 1, 2]), seen.contains(3) == seen.contains(4),
            !seen.contains(5) || seen.contains(4), !seen.contains(6) || seen.contains(5)
        else { throw invalid }
        customDay = !seen.contains(3)
    }

    private func span(
        _ y: Int, _ month: Int, _ d: Int, _ h: Int, _ m: Int, _ s: Int, _ ms: Int, dayOnly: Bool, offset: Int? = nil
    ) -> FileSpan? {
        guard y > 0, (1...12).contains(month), (1...31).contains(d), h < 24, m < 60, s < 60 else { return nil }
        let key = (y * 10000 + month * 100 + d) * 2 + (offset == nil ? 0 : 1)
        if lastDay?.key != key {
            var cal = calendar
            if offset != nil { cal.timeZone = TimeZone(secondsFromGMT: 0)! }
            guard let date = cal.date(from: DateComponents(year: y, month: month, day: d)),
                cal.component(.day, from: date) == d, let interval = cal.dateInterval(of: .day, for: date)
            else { return nil }
            lastDay = (
                key, Int64(interval.start.timeIntervalSince1970.rounded()) * 1000,
                Int64(interval.end.timeIntervalSince1970.rounded()) * 1000
            )
        }
        guard let day = lastDay else { return nil }
        if dayOnly { return FileSpan(day.start, day.end - 1) }
        if day.end - day.start != 86_400_000 {
            let c = DateComponents(year: y, month: month, day: d, hour: h, minute: m, second: s)
            guard let date = calendar.date(from: c), calendar.component(.hour, from: date) == h,
                calendar.component(.minute, from: date) == m
            else { return nil }
            return FileSpan(Int64(date.timeIntervalSince1970.rounded()) * 1000 + Int64(ms))
        }
        return FileSpan(day.start + Int64((h * 3600 + m * 60 + s - (offset ?? 0)) * 1000 + ms))
    }

    private typealias Buffer = UnsafeBufferPointer<UInt8>
    @inline(__always) private func digit(_ v: UInt8) -> Bool { v >= 48 && v <= 57 }
    @inline(__always) private func number(_ b: Buffer, _ start: Int, _ count: Int) -> Int? {
        guard start + count <= b.count else { return nil }
        var value = 0
        for i in start..<(start + count) {
            guard digit(b[i]) else { return nil }
            value = value * 10 + Int(b[i]) - 48
        }
        return value
    }
    private func custom(_ b: Buffer, _ start: Int) -> (FileSpan, Int)? {
        var i = start
        var v = [Int](repeating: 0, count: 7)
        for part in parts {
            switch part {
            case .literal(let byte):
                guard i < b.count, b[i] == byte else { return nil }
                i += 1
            case .number(let index, let count):
                guard let n = number(b, i, count) else { return nil }
                v[index] = n
                i += count
            }
        }
        guard i == b.count || !digit(b[i]),
            let date = span(v[0], v[1], v[2], v[3], v[4], v[5], v[6], dayOnly: customDay)
        else { return nil }
        return (date, i)
    }
    @inline(__always) private func dateSeparator(_ c: UInt8) -> Bool { c == 45 || c == 47 || c == 46 }
    @inline(__always) private func timeSeparator(_ c: UInt8) -> Bool { c == 45 || c == 58 || c == 46 }

    private func automatic(_ b: Buffer, _ start: Int, _ n: Int) -> (FileSpan, Int)? {
        if n == 10 || n == 13, let unix = number(b, start, n) {
            return (FileSpan(Int64(unix) * (n == 10 ? 1000 : 1)), start + n)
        }
        guard n == 4 || n == 8 || n == 14, let year = number(b, start, 4), (1000...2999).contains(year) else {
            return nil
        }
        let sep = n == 4 ? 1 : 0
        if sep == 1 {
            guard b.count - start >= 10, dateSeparator(b[start + 4]), dateSeparator(b[start + 7]) else { return nil }
        }
        guard let mo = number(b, start + 4 + sep, 2), let day = number(b, start + 6 + 2 * sep, 2) else { return nil }
        let dateEnd = start + 8 + 2 * sep
        var i = dateEnd
        if i < b.count && (b[i] == 84 || b[i] == 95 || b[i] == 32 || b[i] == 45 || b[i] == 46) { i += 1 }
        let hPos = i
        i += 2
        if i < b.count && timeSeparator(b[i]) { i += 1 }
        let mPos = i
        i += 2
        if i < b.count && timeSeparator(b[i]) { i += 1 }
        let sPos = i
        i += 2
        guard let h = number(b, hPos, 2), let m = number(b, mPos, 2), let s = number(b, sPos, 2),
            i == b.count || !digit(b[i])
        else {
            guard dateEnd == b.count || !digit(b[dateEnd]), let v = span(year, mo, day, 0, 0, 0, 0, dayOnly: true)
            else { return nil }
            return (v, dateEnd)
        }
        var ms = 0
        if i + 1 < b.count && (b[i] == 46 || b[i] == 44) && digit(b[i + 1]) {
            i += 1
            var mult = 100
            while i < b.count && digit(b[i]) {
                ms += (Int(b[i]) - 48) * mult
                mult /= 10
                i += 1
            }
        }
        var zone: Int?
        if i < b.count && b[i] == 90 {
            zone = 0
            i += 1
        } else if i + 5 <= b.count && (b[i] == 43 || b[i] == 45) {
            let minPos = b[i + 3] == 58 ? i + 4 : i + 3
            if let zh = number(b, i + 1, 2), let zm = number(b, minPos, 2),
                minPos + 2 == b.count || !digit(b[minPos + 2]), zh <= 14, zm < 60, zh < 14 || zm == 0
            {
                zone = (b[i] == 45 ? -60 : 60) * (zh * 60 + zm)
                i = minPos + 2
            }
        }
        guard let value = span(year, mo, day, h, m, s, ms, dayOnly: false, offset: zone) else { return nil }
        return (value, i)
    }
    private func first(_ b: Buffer, from: Int = 0) -> (FileSpan, Int)? {
        var i = from
        while i < b.count {
            if !parts.isEmpty {
                let candidate: Bool
                switch parts[0] {
                case .number: candidate = digit(b[i])
                case .literal(let c): candidate = b[i] == c
                }
                if candidate && (i == 0 || !digit(b[i - 1])), let v = custom(b, i) { return v }
                i += 1
                continue
            }
            if !digit(b[i]) {
                i += 1
                continue
            }
            let start = i
            repeat { i += 1 } while i < b.count && digit(b[i])
            if let v = automatic(b, start, i - start) { return v }
        }
        return nil
    }
    func filename(_ name: String) -> FileSpan? {
        var text = name
        return text.withUTF8 { b in
            guard let (a, end) = first(b) else { return nil }
            guard let (z, _) = first(b, from: end) else { return a }
            return z.end >= a.start ? FileSpan(a.start, z.end) : nil
        }
    }
    func record(_ b: UnsafeBufferPointer<UInt8>) -> FileSpan? {
        first(UnsafeBufferPointer(rebasing: b.prefix(512)))?.0
    }
}
