import AppKit
import Foundation
import SwiftUI
import Testing

@testable import SwiftTerm
@testable import XTermPro

@Test func compactHistoryKeepsAttributesLinksAndEditableCells() throws {
    let line = BufferLine(cols: 120, isWrapped: true)
    let link = try #require(TinyAtom.lookup(value: "https://example.invalid"))
    defer { link.release() }
    let attr = Attribute(
        fg: .trueColor(red: 7, green: 190, blue: 234), bg: .ansi256(code: 225), style: [.italic, .underline],
        underlineStyle: .curly, underlineColor: .ansi256(code: 42))
    line[0] = CharData(attribute: attr, code: 65)
    line[1] = CharData(attribute: attr, code: 0x754C, size: 2)
    line[2] = CharData(attribute: attr, code: 0, size: 0)
    line[3] = CharData(attribute: attr, code: Int32(CharData.maxRune + 81))
    line[3].setPayload(atom: link)
    line[4] = line[0]
    line[4].setSemanticContent(.output)
    let original = line.getData()
    let generation = line.generation
    let trimmed = line.getTrimmedLength()
    line.compactForHistory()
    #expect(line.isCompact && line.isWrapped && line.generation == generation)
    #expect(line.getTrimmedLength() == trimmed && line.getWidth(index: 1) == 2)
    for (index, cell) in line.getData().enumerated() {
        #expect(cell.code == original[index].code && cell.samePresentation(as: original[index]))
    }
    #expect(line[3].getPayload() as? String == "https://example.invalid")
    #expect(line[4].semanticContent == .output && line[0].semanticContent == .none)
    let snapshot = BufferLine(from: line)
    let target = BufferLine(cols: 64)
    target.copyFrom(snapshot, srcCol: 0, dstCol: 8, len: 5)
    #expect(snapshot.isCompact && line.isCompact && target[11].hasPayload)
    snapshot[3] = CharData.Null
    #expect(!snapshot.isCompact && !snapshot[3].hasPayload && line[3].hasPayload)
    line.resize(cols: 160, fillData: CharData.Null)
    #expect(line.isCompact && !line.hasContent(index: 159))
    line.resize(cols: 2, fillData: CharData.Null)
    line.resize(cols: 80, fillData: CharData.Null)
    #expect(line.isCompact && !line.hasContent(index: 3))
    line[4] = original[3]
    #expect(!line.isCompact && line[4].hasPayload && line[1].attribute == attr)
    line.compactForHistory()
    let recycled = line.recycleGeneration
    line.clear(with: attr)
    #expect(!line.isCompact && line.recycleGeneration == recycled + 1)
    #expect(line.getData().allSatisfy { $0.code == 0 && !$0.hasPayload && $0.attribute == attr })
}

@Test func compactHistoryFallsBackOnUnrepresentableRows() {
    let line = BufferLine(cols: 80)
    line[0] = CharData(attribute: .empty, code: 1 << 24)
    line.compactForHistory()
    #expect(!line.isCompact && line[0].code == 1 << 24)
    for i in 0..<12 {
        let style = Attribute(fg: .ansi256(code: UInt8(i)), bg: .defaultColor, style: .none)
        line[i] = CharData(attribute: style, code: 65)
    }
    line.compactForHistory()
    #expect(!line.isCompact && line[11].attribute.fg == .ansi256(code: 11))
}

@Test @MainActor func compactScrollbackPreservesTextAcrossRecyclingSelectionAndReflow() throws {
    let view = ConsoleView(
        frame: NSRect(x: 0, y: 0, width: 820, height: 300), font: .monospacedSystemFont(ofSize: 14, weight: .regular),
        options: TerminalOptions(scrollback: 100))
    var p = Preferences()
    p["scroll"] = "100"
    view.apply(p)
    let terminal = try #require(view.terminal)
    terminal.resize(cols: 64, rows: 6)
    let path = "/home/storage/log"
    let label = "🌙 目录：cafe\u{301}"
    for index in 0..<600 {
        terminal.feed(text: "\(index) \u{1b}[35m\(path)\u{1b}[0m \(label)\r\n")
    }
    let row = terminal.buffer.yBase - 20
    let line = try #require(terminal.getScrollInvariantLine(row: terminal.buffer.linesTop + row))
    let text = line.translateToString(
        trimRight: true, skipNullCellsFollowingWide: true, characterProvider: terminal.getCharacter(for:))
    #expect(line.isCompact && text.hasSuffix("\(path) \(label)"))
    view.selection.selectWordOrExpression(at: Position(col: 10, row: row), in: terminal.buffer)
    #expect(view.getSelection() == path && line.isCompact)
    let before = terminal.getBufferAsData()
    for width in [84, 48, 64] { terminal.resize(cols: width, rows: 6) }
    #expect(terminal.getBufferAsData() == before)
    #expect(terminal.buffer.yBase == 100 && line.isCompact)
}

@Test func mixedOutputPreservesGraphemesModesAndWrapping() throws {
    final class Sink: TerminalDelegate {
        func isProcessTrusted(source: Terminal) -> Bool { false }
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
    }
    let sink = Sink()
    let input = [
        "INFO job=00001 \u{1b}[36mstatus=200 请求成功\u{1b}[0m",
        "cafe\u{301} \u{1b}[31m#\u{fe0f}\u{20e3} 正常\u{1b}[0m 🌙",
        String(repeating: "a", count: 43) + "中文",
        "12345\r\u{1b}[4hNEW图\u{1b}[4l",
        "\u{1b}[?7l" + String(repeating: "x", count: 46) + "Y界Z\u{1b}[?7h",
    ].joined(separator: "\r\n")
    let bytes = Array(input.utf8)
    let reference = Terminal(delegate: sink)
    reference.resize(cols: 40, rows: 10)
    for byte in bytes { reference.feed(byteArray: [byte]) }
    for chunk in [7, 31, bytes.count] {
        let actual = Terminal(delegate: sink)
        actual.resize(cols: 40, rows: 10)
        for offset in stride(from: 0, to: bytes.count, by: chunk) {
            actual.feed(buffer: bytes[offset..<min(offset + chunk, bytes.count)])
        }
        #expect(actual.buffer.x == reference.buffer.x && actual.buffer.y == reference.buffer.y)
        for row in 0..<10 {
            let lhs = try #require(actual.getScrollInvariantLine(row: row))
            let rhs = try #require(reference.getScrollInvariantLine(row: row))
            #expect(lhs.isWrapped == rhs.isWrapped)
            for col in 0..<40 {
                #expect(actual.getCharacter(for: lhs[col]) == reference.getCharacter(for: rhs[col]))
                #expect(lhs[col].samePresentation(as: rhs[col]))
            }
        }
    }
}

@Test func simpleLogLinesMatchTheFullControlParser() {
    let sgr = "\u{1b}[38;2;26;51;102m"
    for text in ["", "\r", "\tHello", "普通文字 🌙\r", "a\(sgr)界\u{1b}[m b\r", "\u{1b}[0m", "e\u{301} \(sgr)ok"] {
        let simple = Sanitize.simpleLine(text)
        #expect(simple?.plain == Sanitize.text(text))
        #expect(simple?.color == (text.contains("\u{1b}[") ? Sanitize.safeColors(text) : nil))
    }
    for text in [
        "x\rupdated", "a\u{08}b", "x\u{1b}[K", "\u{1b}]7;file:///tmp\u{07}", "\u{1b}[1", "x\u{7f}", "a\nb",
        "\u{1b}[" + String(repeating: "1", count: 49) + "m", String(repeating: "\u{1b}[0m", count: 1025),
    ] {
        #expect(Sanitize.simpleLine(text) == nil)
    }
}

@Test func streamingRedactionMatchesComposedKeywordsAndColors() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    store.set("redact", "Café,保密,word.+")
    let journal = Journal(store)
    let stream = LogStream(journal, nil, id: UUID())
    stream.record("output", "cafe\u{301} test\r\n保\u{1b}[35m密\u{1b}[0m test\r\nwo", display: true)
    stream.record("output", "rd.+ test\nwordAB\npass\u{1b}[31mword: test\n", display: true)
    stream.stop()
    journal.queue.sync {}
    let file = try #require(journal.index().first)
    let events = try LogCodec.events(file, key: journal.key)
    #expect(events.map(\.value) == ["[•••]", "[•••]", "[•••]", "wordAB", "[•••]"])
    #expect(events.allSatisfy { $0.colorLine == nil })
    #expect(try !Data(contentsOf: file.url).string.contains("test"))
    let mirror = file.url.deletingPathExtension().appendingPathExtension("log")
    #expect(try !Data(contentsOf: mirror).string.contains("test"))
}

@Test func streamingRedactionAgreesWithFullRules() {
    let protected = [
        "export PASSWD=123", "apiKey=123", "_api_key: 123", "private/key", "-access-key",
        "Bearer abc", "Otp 123", "pwd = 123", "--PWD 123", "ssh://u:p@host", "Password:",
        "Passphrase:", "PASSCODE", "verification code", "One-Time", "one time",
        "Authenticator", "pin code", "验证码", "口令", "密码", "动态码", "Are you sure you want to continue connecting",
        "sudo prompt:", "otp:", "passwOrd", "secret", "Token", "Authorization", "API_KEY", "paſſwd",
    ]
    let more = ["status=200 请求成功", "2026-12-22 01:02:03", "word.+", "a.b", "ABC", "cafe\u{301}", "本地", "a"]
    var prefs = Preferences()
    let defaults = CommandCheck.Redaction(prefs, streaming: true)
    for text in protected { #expect(defaults.matches(text)) }
    for words in [prefs["redact"], "", "Word.+,a.b,ABC,本地", "a", "Café", "字,KEY,🌙"] {
        prefs["redact"] = words
        let full = CommandCheck.Redaction(prefs)
        let stream = CommandCheck.Redaction(prefs, streaming: true)
        for text in protected + more {
            for prefix in ["", "log ", "记录 ", "👋 "] {
                let line = prefix + text
                #expect(stream.matches(line) == full.matches(line))
                #expect(stream.matches(line, includingPrompts: false) == full.matches(line, includingPrompts: false))
            }
        }
    }
}

@Test @MainActor func terminalSwitchReusesTheContainerAndKeepsSessionsSeparate() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    defer { studio.windows.removeAll() }
    let first = desk.open(start: false)
    let second = desk.open(start: false)
    first.view.terminal.feed(text: "first")
    second.view.terminal.feed(text: "second")
    let page = NSHostingView(rootView: PaneGrid(desk: desk))
    page.sizingOptions = []
    page.frame = NSRect(x: 0, y: 0, width: 900, height: 480)
    let window = NSWindow(contentRect: page.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = page
    defer { window.contentView = nil }
    page.layoutSubtreeIfNeeded()
    let container = try #require(second.view.superview)
    for item in [first, second, first] {
        desk.select(item, focus: false)
        page.layoutSubtreeIfNeeded()
        #expect(item.view.superview === container && item.view.window === window)
        #expect((item === first ? second : first).view.window == nil)
        #expect(item.view.terminal.getBufferAsData().string.contains(item === first ? "first" : "second"))
    }
    desk.setLayout(.grid)
    page.layoutSubtreeIfNeeded()
    #expect(first.view.window === window && second.view.window === window)
    desk.setLayout(.single)
    page.layoutSubtreeIfNeeded()
    #expect(first.view.window === window && second.view.window == nil)
}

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
