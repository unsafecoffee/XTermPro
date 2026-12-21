import Foundation
import Testing

@testable import XTermPro

@Test func journalsRespectExclusions() throws {
    let dir = try temporary()
    defer { try? Files.fm.removeItem(at: dir) }
    let catalog = Catalog(root: dir)
    catalog.set("log.encrypt", "1")
    catalog.set("log.record", "1")
    let journal = Journal(catalog)
    let h = Host(host: "work.example.invalid")
    let stream = LogStream(journal, h, id: UUID())
    stream.record("output", "Hello \u{1B}[31mworld\u{1B}[0m\npassw", display: true)
    stream.record("output", "ord: do-not-save\nAUTHORIZATION: do-not-save\n", display: true)
    stream.record("output", "验证码: do-not-save\nsafe second\n", display: true)
    journal.remember("echo ok", host: h)
    journal.remember("export TOKEN=do-not-save", host: h)
    journal.remember("sudo -S password: do-not-save", host: h)
    journal.paused = true
    stream.pause()
    stream.record("output", "do-not-save\n", display: true)
    journal.remember("do-not-save", host: h)
    journal.paused = false
    stream.stop()
    journal.queue.sync {}
    let index = journal.index()
    #expect(index.count == 1)
    let file = try #require(index.first)
    #expect(file.encrypted)
    #expect(!file.url.path.contains(h.host))
    #expect(file.meta.address == h.address)
    let data = try Data(contentsOf: file.url)
    #expect(!data.string.contains("Hello"))
    #expect(!data.string.contains("work.example.invalid"))
    let events = try LogCodec.events(file, key: journal.key)
    #expect(events.count == 5)
    #expect(events.allSatisfy { $0.recorded })
    #expect(events.first?.value == "Hello world")
    #expect(events.filter { $0.value == "[•••]" }.count == 3)
    for format in ["log", "txt", "html", "json", "xtplay"] {
        let exported = try LogCodec.export(events, format: format)
        #expect(!exported.string.contains("do-not-save"))
        #expect(exported.string.contains("Hello"))
    }
    #expect(try LogSearch(query: "HELLO.*World", regex: true).filter(events).count == 1)
    #expect(throws: (any Error).self) { _ = try LogSearch(query: "[", regex: true).filter(events) }
    #expect(try LogCodec.export(events, format: "html").string.contains("<span"))
    #expect(throws: (any Error).self) { _ = try LogCodec.events(file, key: Cipher.randomKey()) }
    let other = Journal(Catalog(root: dir))
    #expect(other.history.count == 1)
    #expect(other.history.first?.command == "echo ok")
    #expect(journal.relatives(file).count == 1)
}
@Test func logRotationAndCleanup() throws {
    let dir = try temporary()
    defer { try? Files.fm.removeItem(at: dir) }
    let store = Catalog(root: dir)
    store.set("log.format", "txt")
    let journal = Journal(store)
    let stream = LogStream(journal, nil, id: UUID())
    stream.record("output", "before\n", display: true)
    var prefs = store.prefs
    prefs["theme"] = "light"
    stream.configure(prefs)
    stream.record("output", "after\n", display: true)
    journal.queue.sync {}
    let index = journal.index()
    #expect(index.count == 1)
    let f = try #require(index.first)
    let extra = f.url.deletingPathExtension().appendingPathExtension("html")
    try Data([7, 11]).write(to: extra)
    try journal.cleanup(index)
    #expect(Files.fm.fileExists(atPath: f.url.path))
    stream.stop()
    journal.queue.sync {}
    #expect(journal.relatives(f).count == 2)
    try journal.cleanup(index)
    #expect(!Files.fm.fileExists(atPath: f.url.path))
    #expect(try Data(contentsOf: extra) == Data([7, 11]))
}
@Test func replayTiming() throws {
    let start = Date()
    let events = [0, 1, 41, 45].map { LogEvent(when: start.addingTimeInterval($0), kind: "output", value: "x") }
    let skipped = Playback(events, skip: true)
    #expect(skipped.times == [0, 1, 3, 5])
    #expect(skipped.index(at: 1.1) == 2)
    #expect(Playback(events, skip: false).duration == 45)
    let unsafe = "\u{1B}]52;c;unsafe\u{7}safe\u{1B}[31mred"
    #expect(!Sanitize.safeColors(unsafe).contains("unsafe"))
    #expect(!Sanitize.markup("<script>").contains("<script>"))
}
@Test func metricCounters() throws {
    let start = Date()
    let first = Sample.parse("XT|CPU|1000|650\nXT|NET|0|1500\nXT|IO|100|250", now: start)
    let next = Sample.parse(
        "XT|CPU|1200|700\nXT|MEM|2000|500\nXT|DISK|200|90\nXT|NET|512|2012\nXT|UP|75000\nXT|IO|356|378", prior: first,
        now: start.addingTimeInterval(2))
    #expect(first.cpu == nil)
    #expect(next.cpu == 75 && next.memory == 75 && next.disk == 45)
    #expect(next.up == 256 && next.down == 256)
    #expect(next.read == 128 && next.write == 64)
    #expect(next.gpu == nil)
    #expect(Probe.assetFields("sys_vendor|Acme\ndisk|nvme0\ndisk|nvme1")["disk"] == "nvme0, nvme1")
}

@Test func redrawsDoNotRepeatOrLeakInput() throws {
    let line = "%   \r \r\u{1B}[0muser % echo 你好\u{1B}[9Decho 你好\r"
    #expect(OutputLine.render(line) == "user % echo 你好")
    #expect(OutputLine.render("old message\rnew\u{1b}[K\r") == "new")
    #expect(OutputLine.render("hello worlt\u{08}d") == "hello world")
    #expect(OutputLine.render("no change\r") == nil)
    #expect(OutputLine.render("No. 1\r\u{1B}[4C2") == "No. 2")
    let dir = try temporary()
    defer { try? Files.fm.removeItem(at: dir) }
    let store = Catalog(root: dir)
    store.set("log.record", "1")
    let j = Journal(store)
    let host = Host(host: "local.example.invalid")
    let stream = LogStream(j, host, id: UUID())
    stream.record("output", line + "\nvalue=secret-value\r\u{1b}[2Kok\npassw", display: true)
    stream.record("output", "ord: private-data\r\u{1b}[2Kcleared\n", display: true)
    stream.stop()
    j.queue.sync {}
    let recording = try #require(j.index().first)
    let raw = try Data(contentsOf: recording.url).string
    #expect(!raw.contains("private-data") && !raw.contains("secret-value"))
    let events = try LogCodec.events(recording, key: j.key)
    #expect(events.map(\.value) == ["user % echo 你好", "[•••]", "[•••]"])
    #expect(events.allSatisfy { $0.colorLine == nil })
}
