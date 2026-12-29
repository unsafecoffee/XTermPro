import Foundation

extension FileStampReader {
    static let orderedLogMin: Int64 = 8 << 20

    /// Only for a user-confirmed chronological log. Keep a whole earlier record
    /// on the left and cut at a strictly later record on the right. Equal
    /// timestamps and multiline continuations are then handled by RecordExtractor.
    func orderedRange(
        size: Int64, read: (Int64, Int) throws -> Data
    ) throws -> (range: Range<Int64>, probed: Int64) {
        guard size >= Self.orderedLogMin else { return (0..<size, 0) }
        typealias Anchor = (offset: Int64, stamp: FileSpan)
        var samples = [Anchor]()
        var probed: Int64 = 0
        let chunk = FileScanner.sampleSize
        func probe(_ at: Int64) throws -> Anchor? {
            let data = try read(at, chunk)
            guard data.count == chunk else { throw Failure(L("读取时文件发生变化", "File changed during read")) }
            probed += Int64(chunk)
            if (at == 0 && RecordExtractor.binary(data)) || data.contains(0) { throw RecordExtractor.BinaryInput() }
            return data.withUnsafeBytes { raw -> Anchor? in
                let bytes = raw.bindMemory(to: UInt8.self)
                var start = 0
                if at != 0 {
                    guard let cut = bytes.firstIndex(of: 10) else { return nil }
                    start = cut + 1
                }
                var first: Anchor?, last: Anchor?
                while start < bytes.count, let end = bytes[start...].firstIndex(of: 10) {
                    if let stamp = record(UnsafeBufferPointer(rebasing: bytes[start...end])) {
                        guard stamp.end - stamp.start < 1000 else { return nil }
                        if let last, stamp.start < last.stamp.start || stamp.end < last.stamp.end { return nil }
                        last = (at + Int64(start), stamp)
                        if first == nil { first = last }
                    }
                    start = end + 1
                }
                guard let first, let last else { return nil }
                for prev in samples {
                    if prev.offset < first.offset,
                       prev.stamp.start > first.stamp.start || prev.stamp.end > first.stamp.end { return nil }
                    if prev.offset > last.offset,
                       prev.stamp.start < last.stamp.start || prev.stamp.end < last.stamp.end { return nil }
                }
                samples.append(first)
                samples.append(last)
                return first
            }
        }
        guard try probe(0) != nil, try probe(size - Int64(chunk)) != nil else { return (0..<size, probed) }
        var low: Int64 = 0, high = size, first = size, last: Int64 = 0
        for _ in 0..<40 {
            let left = min(first, high) - low, right = high - max(last, low)
            guard max(left, right) > 512 << 10 else { break }
            let at = right > left ? high - right / 2 : low + left / 2
            guard let pivot = try probe(at) else { return (0..<size, probed) }
            if pivot.stamp.end < window.start {
                low = pivot.offset
            } else if pivot.stamp.start > window.end {
                high = pivot.offset
            } else {
                first = min(first, pivot.offset)
                last = max(last, pivot.offset)
            }
        }
        return (low..<high, probed)
    }
}
