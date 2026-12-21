import Foundation
import Testing

@testable import XTermPro

@Test func hostIndexReflectsEditsAcrossWindows() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let folder = Folder(name: "中心")
    let child = Folder(name: "北京", parent: folder.id)
    let login = Credential(name: "shared", login: Login(user: "operator"))
    let a = Host(
        name: "Cache", host: "cache.invalid", port: "2222", folder: child.id, credential: login.id, tags: "blue",
        favorite: true, asset: ["rack": "RACK42"])
    let b = Host(name: "DB", host: "db.invalid", folder: folder.id, note: "备份")
    #expect(
        store.update {
            $0.folders = [folder, child]
            $0.hosts = [b, a]
            $0.credentials = [login]
            $0.recents = [a.id, UUID(), b.id]
        })
    let first = HostSearch()
    let second = HostSearch()
    let index = store.hostIndex
    #expect(index.favoriteCount == 1)
    #expect(index.subtitle(a) == "operator@cache.invalid:2222  ·  中心 / 北京")
    #expect(first.listing(store, shelf: .all, folded: []).order == [a.id, b.id])
    let collapsed = first.listing(store, shelf: .all, folded: [child.id])
    #expect(collapsed.order == [b.id])
    #expect(collapsed.entries.map(\.count) == [2, 1, 0])
    first.query = "  OPERATOR 北京 rack42 BLUE "
    #expect(first.listing(store, shelf: .all, folded: [folder.id]).order == [a.id])
    #expect(first.listing(store, shelf: .favorites, folded: []).ids == [a.id])
    #expect(second.listing(store, shelf: .recent, folded: []).order == [a.id, b.id])
    store.rememberRecent(b.id)
    store.set("fontSize", "16")
    #expect(index === store.hostIndex)
    #expect(second.listing(store, shelf: .recent, folded: []).order == [b.id, a.id])
    #expect(store.update { $0.credentials[0].login.user = "reader" })
    #expect(index !== store.hostIndex)
    #expect(first.listing(store, shelf: .all, folded: []).order.isEmpty)
    first.query = "reader 北京"
    #expect(first.listing(store, shelf: .all, folded: []).order == [a.id])
    #expect(store.update { $0.folders[1].name = "成都" })
    #expect(first.listing(store, shelf: .all, folded: []).order.isEmpty)
    #expect(store.hostIndex.subtitle(a).contains("中心 / 成都"))
    first.query = "成都"
    #expect(first.listing(store, shelf: .favorites, folded: []).order == [a.id])
    #expect(store.update { $0.hosts[1].favorite = false })
    #expect(first.listing(store, shelf: .favorites, folded: []).order.isEmpty)
    #expect(store.hostIndex.favoriteCount == 0)
    #expect(store.update { $0.credentials.removeAll() })
    #expect(store.hostIndex.incomplete(a))
    #expect(!store.hostIndex.subtitle(a).contains("reader"))
    #expect(store.update { $0.hosts.removeLast() })
    #expect(second.listing(store, shelf: .recent, folded: []).order == [b.id])
    second.query = "备份"
    #expect(second.listing(store, shelf: .all, folded: []).order == [b.id])
}

@Test func logBatchesPreserveLinesAndMirrorBeforeClose() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    store.set("log.time", "0")
    let journal = Journal(store)
    let stream = LogStream(journal, nil, id: UUID())
    let lines = (0..<1500).map { "第 \($0) 行 👋🏽" }
    stream.record("output", lines.joined(separator: "\r\n") + "\r", display: true)
    stream.record("output", "\n\npass", display: true)
    stream.record("output", "word: not-for-storage\r\nlast", display: true)
    journal.queue.sync {}
    let file = try #require(journal.index().first)
    let mirror = file.url.deletingPathExtension().appendingPathExtension("log")
    let expected = lines + ["", "[•••]"]
    #expect(try LogCodec.events(file, key: journal.key).map(\.value) == expected)
    #expect(try String(contentsOf: mirror, encoding: .utf8) == expected.joined(separator: "\n") + "\n")
    stream.stop()
    journal.queue.sync {}
    #expect(try LogCodec.events(file, key: journal.key).map(\.value) == expected + ["last"])
    #expect(try String(contentsOf: mirror, encoding: .utf8).hasSuffix("last\n"))
    #expect(journal.issue == nil)
}

@Test func logBatchRotatesWithMatchingTextFiles() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let journal = Journal(Catalog(root: root))
    journal.prefs["log.time"] = "0"
    let stream = LogStream(journal, nil, id: UUID())
    // Both the plain and the colored versions are stored in the journal.
    // Cross its 8 MiB segment boundary in one call without filling the input queue.
    let payload = String(repeating: "x", count: 4096)
    let rows = (0..<1024).map { "\($0) \u{1b}[32m\(payload)\u{1b}[0m\n" }.joined()
    stream.record("output", rows, display: true)
    stream.stop()
    journal.queue.sync {}
    let files = journal.index()
    #expect(files.count == 2)
    var numbers = [Int]()
    for file in files {
        let values = try LogCodec.events(file, key: journal.key).map(\.value)
        let mirror = file.url.deletingPathExtension().appendingPathExtension("log")
        let text = try String(contentsOf: mirror, encoding: .utf8)
        #expect(text == values.joined(separator: "\n") + "\n")
        let ids = values.compactMap { Int($0.prefix { $0 != " " }) }
        let first = try #require(ids.first)
        #expect(ids == Array(first..<(first + values.count)))
        numbers.append(contentsOf: ids)
    }
    #expect(numbers.sorted() == Array(0..<1024))
}

@Test func logPolicyChangesAndOversizeLinesStayIsolated() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let journal = Journal(Catalog(root: root))
    let stream = LogStream(journal, nil, id: UUID())
    stream.record("output", "before\nline to forget", display: true)
    stream.pause()
    stream.record("output", "visible\n", display: true)
    var policy = journal.prefs
    policy["redact"] = "my-secret-word"
    policy["log.encrypt"] = "1"
    stream.configure(policy)
    stream.record("output", "MY-secr", display: true)
    stream.record("output", "et-word x\notp: 123\nuser@example.invalid\n", display: true)
    stream.record("output", String(repeating: "X", count: 131073), display: true)
    stream.record("output", "suffix to skip\n\u{1b}[32m彩色\u{1b}[0m\n", display: true)
    stream.stop()
    journal.queue.sync {}
    let files = journal.index()
    #expect(files.count == 2)
    let plain = try #require(files.first { !$0.encrypted })
    let encrypted = try #require(files.first { $0.encrypted })
    #expect(try LogCodec.events(plain, key: journal.key).map(\.value) == ["before", "visible"])
    let events = try LogCodec.events(encrypted, key: journal.key)
    #expect(events.map(\.value) == ["[•••]", "[•••]", "user@example.invalid", "彩色"])
    #expect(events.last?.colorLine == "\u{1b}[32m彩色\u{1b}[0m")
    #expect(journal.relatives(encrypted).count == 1)
    #expect(try !Data(contentsOf: encrypted.url).string.contains("user@example.invalid"))
}

@Test func transferChunksSurvivePoolDrainAndShortReads() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let url = root.appendingPathComponent("payload")
    let block = Data((0..<32768).map { UInt8(truncatingIfNeeded: $0) })
    var data = Data()
    for _ in 0..<33 { data.append(block) }
    data.append(contentsOf: [10, 11, 12])
    try data.write(to: url)
    let file = try TransferFile.source(url)
    defer { try? file.close() }
    var parts = [Data]()
    while let chunk = try file.readTransferChunk(upToCount: 32768), !chunk.isEmpty { parts.append(chunk) }
    #expect(parts.count == 34)
    #expect(parts.last == Data([10, 11, 12]))
    #expect(parts.dropLast().allSatisfy { $0 == block })
    let cancelled = TransferControl()
    cancelled.cancel()
    #expect(throws: CancellationError.self) { try hashFile(url, control: cancelled) }
    try file.close()
    #expect(throws: (any Error).self) { _ = try file.readTransferChunk(upToCount: 1) }
}
