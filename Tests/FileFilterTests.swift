import AppKit
import Foundation
import SwiftUI
import Testing

@testable import XTermPro

private let filterToken = EndpointToken(id: UUID(), generation: UUID())

private func filterCase(_ time: String = "2026-12-25T20:55:40", zone: String = "UTC") throws -> FileCriteria {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    let location: TimeZone = try #require(FileStampReader.zone(zone))
    formatter.timeZone = location
    let date = try #require(formatter.date(from: time))
    return FileCriteria(mode: .auto, zone: zone, center: date, before: 1, after: 1)
}

@Test func fileFilterCalendar() throws {
    struct Example: Decodable {
        let file, at, result: String
        let zone, format: String?
        let before, after: Int?
    }
    let input = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
        "Lab/time-windows.json")
    let cases = try JSONDecoder().decode([Example].self, from: Data(contentsOf: input))
    for example in cases {
        var spec = try filterCase(example.at, zone: example.zone ?? "UTC")
        spec.format = example.format ?? ""
        spec.before = example.before ?? 0
        spec.after = example.after ?? 0
        let reader = try FileStampReader(spec)
        let actual = reader.filename(example.file).map { $0.overlaps(reader.window) ? "match" : "miss" } ?? "unknown"
        #expect(actual == example.result, "\(example.file)")
    }
    #expect(throws: Failure.self) { try FileStampReader(FileCriteria(mode: .auto, zone: "+22:33")) }
    #expect(throws: Failure.self) { try FileStampReader(FileCriteria(mode: .auto, format: "yyyy:dd")) }
    #expect(throws: Failure.self) { try FileScanner(FileCriteria(name: "[", regex: true), control: TransferControl()) }
    var reversed = try filterCase()
    reversed.range = true
    reversed.start = reversed.end.addingTimeInterval(100)
    #expect(throws: Failure.self) { try FileStampReader(reversed) }
}

private let extractSample =
    "2026-12-25 20:54:40.001 start\r\n  at A(B:2)\r\n\r\n[2026/12/25 20:56:40.999] last\n    note\n"
private let wholeLog = "header\n2026-12-25 20:54:39 old\r\n at 1\n" + extractSample + "2026-12-25T20:56:41Z next\n no\n"

@Test func fileFilterRangeBoundaries() throws {
    let times = try FileStampReader(filterCase())
    let size: Int64 = 16 << 20
    func block(_ stamp: String) -> Data {
        Data(String(repeating: stamp + " " + String(repeating: "x", count: 43) + "\n", count: 128).utf8)
    }
    let before = block("2026-12-25 20:54:39")
    let inside = block("2026-12-25 20:54:40")
    let after = block("2026-12-25 20:56:41")
    // Equal timestamps spanning many blocks must not be split.
    for (l, h) in [(0, size / 4), (size / 4, size / 2), (size / 2, size), (0, size)] {
        let result = try times.orderedRange(size: size) { at, count in
            func part(_ a: Int64, _ b: Int64, _ data: Data) -> Data {
                let p = max(a, at), q = min(b, at + Int64(count))
                guard q > p else { return Data() }
                let i = Int(p % Int64(data.count))
                return (data + data).subdata(in: i..<(i + Int(q - p)))
            }
            return part(0, l, before) + part(l, h, inside) + part(h, size, after)
        }
        #expect(result.range.lowerBound <= l && result.range.upperBound >= h)
        #expect(result.range.count <= Int(h - l) + (1 << 20))
        #expect(result.probed <= 42 * 8192)
    }
    let reversed = try times.orderedRange(size: size) { at, _ in at == 0 ? after : before }
    #expect(reversed.range == 0..<size)
    let unclear = try times.orderedRange(size: size) { _, count in Data(repeating: 97, count: count) }
    #expect(unclear.range == 0..<size)
    #expect(throws: CancellationError.self) {
        try times.orderedRange(size: size) { _, _ in throw CancellationError() }
    }
}

@Test(.enabled(if: Lab.enabled)) func fileFilterOrderedExport() throws {
    let lab = Lab()
    let master = try lab.master()
    try master.start()
    defer { master.stop() }
    let fs = try SFTP(master)
    defer { fs.close() }
    let name = "metered-ordered.log"
    let source = lab.dir.appendingPathComponent("remote/" + name)
    let output = try temporary()
    let meter = lab.dir.appendingPathComponent("payload-count")
    defer {
        try? Files.fm.removeItem(at: output)
        try? Files.fm.removeItem(at: source)
        try? Files.fm.removeItem(at: meter)
    }
    func half(_ stamp: String) -> Data {
        Data(String(repeating: stamp + " " + String(repeating: "x", count: 43) + "\n", count: 131072).utf8)
    }
    let input = half("2026-12-25 20:54:39") + Data(wholeLog.utf8) + half("2026-12-25 20:56:41")
    try input.write(to: source)
    let file = try #require(try fs.stat("/" + name))
    let hit = FilterHit(token: filterToken, file: file, relative: name, source: .file, span: nil, reason: "")
    var spec = try filterCase()
    for ordered in [false, true] {
        spec.ordered = ordered
        try Data().write(to: meter)
        let report = try FileSubset(entries: [hit], extract: spec).perform(
            fs: fs, folder: output, control: TransferControl(), verify: true)
        let actual = try lab.read("payload-count").split(separator: "\n").compactMap { Int64($0) }.reduce(0, +)
        print("Mac SFTP ordered=\(ordered) payload=\(actual) / \(input.count)")
        #expect(actual == report.total && report.verified == 1)
        #expect(ordered ? actual < input.count / 8 : actual == input.count)
        #expect(try Data(contentsOf: URL(fileURLWithPath: report.finalPath)) == Data(extractSample.utf8))
    }
}

@Test(.enabled(if: Lab.enabled)) func fileFilterCancelSlowTransfer() throws {
    let lab = Lab()
    let master = try lab.master()
    try master.start()
    defer { master.stop() }
    let name = "slow-cancel.log"
    let source = lab.dir.appendingPathComponent("remote/" + name)
    let folder = try temporary()
    defer {
        try? Files.fm.removeItem(at: source)
        try? Files.fm.removeItem(at: folder)
    }
    try Data(repeating: 65, count: 4 << 20).write(to: source)
    let fs = try SFTP(master)
    defer { fs.close() }
    let file = try #require(try fs.stat("/" + name))
    let hit = FilterHit(token: filterToken, file: file, relative: name, source: .file, span: nil, reason: "")
    let control = TransferControl()
    control.update = { [weak control] bytes, _ in if bytes > 0 { control?.cancel() } }
    #expect(throws: CancellationError.self) {
        try FileSubset(entries: [hit], extract: nil).perform(
            fs: fs, folder: folder, control: control, verify: true)
    }
    #expect(try Files.fm.contentsOfDirectory(atPath: folder.path).isEmpty)
    let check = try SFTP(master)
    defer { check.close() }
    #expect(try check.stat("/" + name)?.size == file.size)
}

@Test func fileFilterRecords() throws {
    let reader = try FileStampReader(filterCase())
    for n in [1, 7, 33, 8192, 32768] {
        var out = Data()
        let e = RecordExtractor(reader, control: TransferControl()) { out.append($0) }
        let input = Data((wholeLog + extractSample + "未换行").utf8)
        for offset in stride(from: 0, to: input.count, by: n) {
            try e.feed(input[offset..<min(input.count, offset + n)])
        }
        try e.finish()
        #expect(e.matched == 4)
        #expect(out == Data((extractSample + extractSample + "未换行").utf8))
    }
    let c = TransferControl()
    let e = RecordExtractor(reader, control: c) { _ in }
    #expect(throws: RecordExtractor.BinaryInput.self) { try e.feed(Data([0, 1, 2])) }
    let archive = RecordExtractor(reader, control: c) { _ in }
    try archive.feed(Data([31]))
    #expect(throws: RecordExtractor.BinaryInput.self) { try archive.feed(Data([139, 10])) }
    #expect(throws: Failure.self) { try e.feed(Data(repeating: 78, count: RecordExtractor.maxLine + 1)) }
    c.cancel()
    #expect(throws: CancellationError.self) { try e.finish() }
}

@Test(.enabled(if: Lab.enabled))
@MainActor func fileFilterFreshness() async throws {
    let lab = Lab()
    let root = try temporary()
    let base = lab.dir.appendingPathComponent("remote/refresh")
    try Files.ensure(base)
    let master = try lab.master()
    defer {
        master.stop()
        try? Files.fm.removeItem(at: root)
        try? Files.fm.removeItem(at: base)
    }
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    let tab = desk.open(master.host, start: false)
    tab.start(makeMaster: { _, _ in master })
    let browser = Browser(desk: desk)
    let model = FileFilterModel()
    browser.path = "/refresh"
    browser.advanced = model
    defer {
        browser.closeFilter()
        tab.shutdown()
        studio.windows.removeAll()
        studio.journal.queue.sync {}
    }
    for _ in 0..<500 where !tab.live { try await Task.sleep(for: .milliseconds(10)) }
    try #require(tab.live)
    let fs = try SFTP(master)
    defer { fs.close() }
    let old = "2026-12-25 20:40:00 first\n2026-12-25 20:42:00 last\n"
    let latest = "2026-12-25 20:55:40 late error\n"
    let active = base.appendingPathComponent("app.log")
    let empty = base.appendingPathComponent("empty.log")
    try Data(old.utf8).write(to: active)
    try Data().write(to: empty)
    browser.remoteItems = try fs.list(browser.path)
    model.draft = try filterCase()
    model.draft.probe = true
    @MainActor func scan() async throws -> FileMatches {
        model.apply(browser)
        for _ in 0..<500 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.busy && model.problem == nil)
        return try #require(model.result)
    }
    #expect(model.result == nil && !model.busy)
    let first = try await scan()
    #expect(first.hits.isEmpty)
    let pending = try #require(first.unknown.first { $0.file.name == "empty.log" })
    try Data((old + latest).utf8).write(to: active)
    let archive = "app.log_20261225205500-20261225205600.gz"
    try Data("new".utf8).write(to: base.appendingPathComponent(archive))
    let fresh = try await scan()
    #expect(Set(fresh.hits.map(\.relative)) == ["app.log", archive])
    #expect(fresh.hits.first { $0.file.name == "app.log" }?.file.size == Int64((old + latest).utf8.count))
    try Data(latest.utf8).write(to: empty)
    let report = try FileSubset(entries: [pending], extract: model.draft).perform(
        fs: fs, folder: root, control: TransferControl(), verify: true)
    #expect(report.files == 1)
    #expect(try Data(contentsOf: root.appendingPathComponent("empty.log.filtered.log")) == Data(latest.utf8))
    model.draft = FileCriteria(name: ".gz")
    let byName = try await scan()
    #expect(byName.hits.map(\.relative) == [archive] && byName.sampled == 0)
    try Files.fm.removeItem(at: base.appendingPathComponent(archive))
    #expect(try await scan().hits.isEmpty)
}

@Test func fileFilterNoNetwork() throws {
    var spec = try filterCase()
    spec.name = "^app.*"
    spec.regex = true
    let rows = [
        FileEntry(path: "/logs/app_20261225205530-20261225205555.gz", kind: .file, size: 64),
        FileEntry(path: "/logs/app.log", kind: .file, size: 1024),
        FileEntry(path: "/logs/app_link", kind: .link, size: 0),
        FileEntry(path: "/logs/test_20261225205530", kind: .file, size: 10),
    ]
    var opened = 0
    var result = FileMatches()
    let engine = try FileScanner(spec, control: TransferControl())
    try engine.scan(
        root: "/logs", current: rows, token: filterToken, hidden: false,
        open: {
            opened += 1
            throw Failure("unexpected")
        }, into: &result)
    #expect(opened == 0)
    #expect(result.hits.count == 1)
    #expect(result.unknown.first?.file.name == "app.log")
    engine.control.cancel()
    #expect(throws: CancellationError.self) {
        try engine.scan(
            root: "/logs", current: rows, token: filterToken, hidden: false, open: { throw Failure("unexpected") },
            into: &result)
    }
}

private func filterRoundtrip(_ key: String, open: () throws -> RemoteFS) throws {
    let base = Lab().dir.appendingPathComponent("remote/filters-\(key)")
    let output = try temporary()
    defer {
        try? FileManager.default.removeItem(at: output)
        try? FileManager.default.removeItem(at: base)
    }
    try Files.ensure(base)
    for name in ["a/x", "b/y"] {
        let sub = base.appendingPathComponent(name)
        try Files.ensure(sub)
        try Data(wholeLog.utf8).write(to: sub.appendingPathComponent("app.log"))
    }
    let big = wholeLog + String(repeating: "2026-12-25 21:55:40.001 outside\n", count: 4096)
    try Data(big.utf8).write(to: base.appendingPathComponent("app-long.log"))
    try Data(repeating: 0, count: 1_000_000).write(to: base.appendingPathComponent("app-binary.log_20261225205530"))
    let archive = "app.log_20261225205530-20261225205600.gz"
    try Data("original".utf8).write(to: base.appendingPathComponent(archive))
    try Data("no time".utf8).write(to: base.appendingPathComponent("app.log.1"))
    try FileManager.default.createSymbolicLink(
        atPath: base.appendingPathComponent("app-alias").path, withDestinationPath: "a")
    var spec = try filterCase()
    spec.name = #"^app.*\.log"#
    spec.regex = true
    spec.recursive = true
    spec.probe = true
    var result = FileMatches()
    try FileScanner(spec, control: TransferControl()).scan(
        root: "/filters-\(key)", current: nil, token: filterToken, hidden: false, open: open, into: &result)
    #expect(result.hits.count == 5, "\(key) \(result.hits.map(\.relative))")
    #expect(result.unknown.count == 1, "\(key) \(result.unknown.map(\.relative))")
    #expect(result.sampled == 4)
    let fs = try open()
    defer { fs.close() }
    for extract in [true, false, true] {
        let subset = FileSubset(entries: result.hits, extract: extract ? spec : nil)
        let report = try subset.perform(fs: fs, folder: output, control: TransferControl(), verify: true)
        #expect(report.files == (extract ? 3 : 5))
        #expect(report.skipped == (extract ? 2 : 0))
        #expect(report.verified == report.files)
    }
    for sub in ["a/x", "b/y"] {
        for suffix in [".filtered.log", ".filtered (2).log"] {
            let copy = try Data(contentsOf: output.appendingPathComponent(sub + "/app.log" + suffix))
            #expect(copy == Data(extractSample.utf8))
        }
    }
    #expect(try Data(contentsOf: output.appendingPathComponent(archive)) == Data("original".utf8))
    #expect(try Data(contentsOf: output.appendingPathComponent("app-long.log")) == Data(big.utf8))
    let unsafe = output.appendingPathComponent("unsafe")
    try Files.ensure(unsafe)
    try FileManager.default.createSymbolicLink(at: unsafe.appendingPathComponent("a"), withDestinationURL: output)
    let entry = try #require(result.hits.first(where: { $0.relative == "a/x/app.log" }))
    #expect(throws: (any Error).self) {
        try FileSubset(entries: [entry], extract: nil).perform(
            fs: fs, folder: unsafe, control: TransferControl(), verify: false)
    }
    #expect(!FileManager.default.fileExists(atPath: output.appendingPathComponent("x/app.log").path))
    #expect(
        try !FileManager.default.contentsOfDirectory(atPath: unsafe.path).contains(where: { $0.hasSuffix(".part") }))

    let retryFolder = output.appendingPathComponent("retry")
    try Files.ensure(retryFolder)
    let other = try #require(result.hits.first { $0.relative == "b/y/app.log" })
    let removed = base.appendingPathComponent(entry.relative)
    try Files.fm.removeItem(at: removed)
    let subset = FileSubset(entries: [entry, other], extract: spec)
    let attempt = FileSubset.Attempt()
    #expect(throws: (any Error).self) {
        try subset.perform(fs: fs, folder: retryFolder, control: TransferControl(), verify: true, attempt: attempt)
    }
    let pending = try #require(attempt.remaining(subset))
    #expect(pending.entries.map(\.relative) == [entry.relative])
    try Data(wholeLog.utf8).write(to: removed)
    #expect(throws: Failure.self) {
        try pending.perform(fs: fs, folder: output, control: TransferControl(), verify: true)
    }
    let retried = try pending.perform(fs: fs, folder: retryFolder, control: TransferControl(), verify: true)
    #expect(retried.files == 1)
    for dir in ["a/x", "b/y"] {
        let sub = retryFolder.appendingPathComponent(dir)
        #expect(try Files.fm.contentsOfDirectory(atPath: sub.path) == ["app.log.filtered.log"])
        #expect(try Data(contentsOf: sub.appendingPathComponent("app.log.filtered.log")) == Data(extractSample.utf8))
    }
}

@Test(.enabled(if: Lab.enabled)) func fileFilterLive() throws {
    let lab = Lab()
    let master = try Lab().master()
    defer { master.stop() }
    try master.start()
    try filterRoundtrip("sftp") { try SFTP(master) }
    var protocols = ["ftp"]
    #if DEBUG
        if ProcessInfo.processInfo.environment["XTP_TLS"] == "1" { protocols.append("ftps") }
    #endif
    for kind in protocols {
        let h = try Host(
            host: "127.0.0.1", port: lab.read(kind), transport: kind == "ftp" ? .ftp : .ftps,
            login: Login(user: "tester"))
        try filterRoundtrip(kind) {
            try FTP(host: h, password: lab.read("password"), testTrust: lab.dir.appendingPathComponent("ca.pem"))
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["XTP_FILTER_BENCH"] == "1")) func fileFilterPerformance() throws
{
    var spec = try filterCase()
    spec.name = #"^app.*\.log"#
    spec.regex = true
    let scanner = try FileScanner(spec, control: TransferControl())
    var result = FileMatches()
    let rows = (0..<50000).map {
        FileEntry(path: "/logs/app\($0).log_20261225140000-20261225150000.gz", kind: .file, size: 512)
    }
    var t = ProcessInfo.processInfo.systemUptime
    try scanner.scan(
        root: "/logs", current: rows, token: filterToken, hidden: false, open: { throw Failure("unexpected") },
        into: &result)
    print("File filter · 50k rows · \((ProcessInfo.processInfo.systemUptime-t)*1000) ms")
    #expect(result.scanned == 50000 && result.sampled == 0 && result.unknown.isEmpty)
    let data = Data(String(repeating: wholeLog, count: 50000).utf8)
    let ext = RecordExtractor(scanner.times, control: TransferControl()) { _ in }
    t = ProcessInfo.processInfo.systemUptime
    for offset in stride(from: 0, to: data.count, by: 32768) {
        try ext.feed(data[offset..<min(data.count, offset + 32768)])
    }
    try ext.finish()
    #expect(ext.matched == 100000)
    print("File filter · stream · \(Double(data.count)/1e6/(ProcessInfo.processInfo.systemUptime-t)) MB/s")
}

@Test(.enabled(if: Lab.enabled && ProcessInfo.processInfo.environment["XTP_FILTER_UI"] == "1"))
@MainActor func fileFilterWindow() async throws {
    _ = NSApplication.shared
    let lab = Lab()
    let root = try temporary()
    let remote = lab.dir.appendingPathComponent("remote/demo")
    let output = root.appendingPathComponent("downloads")
    try Files.ensure(output)
    try Files.ensure(remote.appendingPathComponent("node-a"))
    for name in ["node-a/app.log", "node-a/app-2.log", "node-a/other.log", "app.log"] {
        try Data(wholeLog.utf8).write(to: remote.appendingPathComponent(name))
    }
    for name in ["app.log_20261225205530-20261225205600.gz", "app.log.1"] {
        try Data("original".utf8).write(to: remote.appendingPathComponent(name))
    }
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    let host = try Host(host: "127.0.0.1", port: lab.read("ftp"), transport: .ftp, login: Login(user: "tester"))
    let tab = desk.open(host, start: false)
    tab.site = try RemoteSite(host: host, ssh: nil, ftpPassword: lab.read("password"))
    tab.state = .online
    let browser = Browser(desk: desk)
    browser.local = output
    browser.path = "/demo"
    let model = FileFilterModel()
    browser.advanced = model
    model.draft = try filterCase()
    model.draft.name = #"^app.*\.log"#
    model.draft.regex = true
    model.draft.recursive = true
    model.draft.probe = true
    let page = NSHostingView(
        rootView: FilePanel(desk: desk, browser: browser, remote: true, compact: false)
            .environment(\.colorScheme, .dark).foregroundStyle(Color.primary))
    page.sizingOptions = []
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 650, height: 510), styleMask: .borderless, backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = page
    defer {
        window.contentView = nil
        window.close()
        browser.closeFilter()
        tab.site = nil
        tab.state = .idle
        studio.windows.removeAll()
        try? Files.fm.removeItem(at: root)
        try? Files.fm.removeItem(at: remote)
    }
    @MainActor func refresh() async throws {
        page.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(65))
        page.layoutSubtreeIfNeeded()
    }
    @MainActor func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
    @MainActor func runFilter() async throws {
        model.apply(browser)
        for _ in 0..<500 where model.busy { try await Task.sleep(for: .milliseconds(15)) }
        try await refresh()
        try #require(!model.busy && model.problem == nil, "\(model.problem ?? "")")
    }
    try await runFilter()
    #expect(model.visible.count == 4)
    #expect(model.result?.unknown.count == 1)
    let table = try #require(descendants(page).compactMap { $0 as? FilterEntryTable }.first)
    table.selectAll(nil)
    try await refresh()
    try #require(model.selection.count == 4)
    for width in [650, 460, 320] {
        window.setContentSize(.init(width: width, height: 510))
        try await refresh()
        let picker = try #require(descendants(page).compactMap { $0 as? NSDatePicker }.first)
        let frame = picker.convert(picker.bounds, to: page)
        #expect(frame.minX >= 0 && frame.maxX <= page.bounds.width)
        #expect(table.visibleRect.height > 75)
        if let directory = ProcessInfo.processInfo.environment["XTP_FILTER_CAPTURE"],
            let image = page.bitmapImageRepForCachingDisplay(in: page.bounds)
        {
            page.cacheDisplay(in: page.bounds, to: image)
            let data = try #require(image.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("mac-filter-\(width).png"))
        }
    }
    let handler = try #require(table.handler)
    let writers = table.selectedRowIndexes.compactMap {
        handler.tableView(table, pasteboardWriterForRow: $0) as? NSFilePromiseProvider
    }
    #expect(writers.count == 3)
    #expect(handler.canDrop(into: browser))
    for writer in writers {
        let promise = try #require(writer.userInfo as? SelectionPromise)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let item = Guarded((promise, writer))
            promise.operationQueue(for: writer).addOperation {
                let (provider, writer) = item.with { $0 }
                provider.filePromiseProvider(writer, writePromiseTo: output.appendingPathComponent(provider.name)) {
                    error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        }
    }
    for item in ["node-a/app.log", "node-a/app-2.log", "app.log"] {
        #expect(try Data(contentsOf: output.appendingPathComponent(item)) == Data(wholeLog.utf8))
    }
    #expect(!Files.fm.fileExists(atPath: output.appendingPathComponent("node-a/other.log").path))
    model.pending = true
    try await refresh()
    #expect(model.selection.isEmpty && table.numberOfRows == 1)
    model.draft.range = true
    model.draft.start = model.draft.center.addingTimeInterval(-60)
    model.draft.end = model.draft.center.addingTimeInterval(60)
    try await runFilter()
    #expect(model.visible.count == 4)
    let other = desk.open(host, start: false, selectNow: false)
    other.site = tab.site
    other.state = .online
    model.others = [other.serial]
    try await runFilter()
    try #require(model.visible.count == 8)
    #expect(Set(model.visible.map(\.relative)).count == 8)
    model.select(IndexSet(integersIn: 0..<8))
    model.transfer(browser, folder: output, extract: true)
    for _ in 0..<400 where studio.transfers.active { try await Task.sleep(for: .milliseconds(20)) }
    try #require(studio.transfers.list.count == 2)
    for job in studio.transfers.list {
        #expect(job.state == .done && job.record.filtered == true, "\(job.record.detail)")
    }
    for group in ["127.0.0.1", "127.0.0.1 (2)"] {
        let url = output.appendingPathComponent(group).appendingPathComponent("node-a/app.log.filtered.log")
        #expect(try Data(contentsOf: url) == Data(extractSample.utf8))
    }
    other.state = .idle
    other.site = nil
    model.others = []
    model.draft = FileCriteria()
    // An empty browser cache should not affect the fresh network scan.
    let master = try lab.master()
    let sftp = desk.open(master.host, start: false)
    sftp.start(makeMaster: { _, _ in master })
    defer { sftp.shutdown() }
    for _ in 0..<500 where !sftp.live { try await Task.sleep(for: .milliseconds(10)) }
    try #require(sftp.live)
    browser.path = "/xtp-test-many"
    browser.remoteItems = []
    try await runFilter()
    let large = try #require(descendants(page).compactMap { $0 as? FilterEntryTable }.first)
    #expect(large.numberOfRows == 50_000 && model.result?.limited == true && model.result?.sampled == 0)
    large.scrollRowToVisible(49_999)
    try await refresh()
    #expect(large.rows(in: large.visibleRect).upperBound == 50_000)
    #expect(large.subviews.count < 250)
    large.selectAll(nil)
    #expect(model.selection.count == 50_000 && model.selectedBytes == 51_200_000)
    model.apply(browser)
    browser.closeFilter()
    try await refresh()
    #expect(!model.busy && model.result == nil && !handler.canDrop(into: browser))
}
