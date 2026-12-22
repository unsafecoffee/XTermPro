import AppKit
import SwiftTerm
import Testing

@testable import XTermPro

@MainActor
private func console(_ preferences: Preferences = Preferences(), cols: Int = 96, rows: Int = 6) -> ConsoleView {
    let view = ConsoleView(
        frame: NSRect(x: 0, y: 0, width: 820, height: 300),
        font: .monospacedSystemFont(ofSize: 14, weight: .regular), options: TerminalOptions())
    view.apply(preferences)
    view.terminal.resize(cols: cols, rows: rows)
    return view
}

@MainActor
private func doubleClick(_ view: ConsoleView, _ col: Int, row: Int = 0) -> String? {
    view.selection.selectWordOrExpression(at: Position(col: col, row: row), in: view.terminal.buffer)
    return view.getSelection()
}

@Test @MainActor func wordSelectionPicksExactlyOnePathOrAddressFromAnyColumn() throws {
    let view = console()
    let tokens = ["/home/storage/log", "dev-1.example:8080", "192.0.2.8:22", "12:34:56", "~/log/a_b.log"]
    view.terminal.feed(text: "cat '" + tokens.joined(separator: "'; '") + "'")
    var start = 5
    for token in tokens {
        for col in start..<(start + token.count) {
            #expect(doubleClick(view, col) == token)
        }
        start += token.count + 4
    }
    #expect(Preferences()["mouse"] == "paste")
    #expect(Preferences().enabled("regexSelection"))
}

@Test @MainActor func wordSelectionHandlesWideCellsComposedTextAndColor() {
    let view = console()
    let token = "路径：/数据/cafe\u{301}/日志"
    view.terminal.feed(text: "🌙 前缀（\u{1b}[34m")
    let first = view.terminal.buffer.x
    view.terminal.feed(text: token)
    let end = view.terminal.buffer.x
    view.terminal.feed(text: "\u{1b}[0m），下一个")
    #expect(end > first + token.count)
    for col in first..<end {
        #expect(doubleClick(view, col) == token)
        #expect(view.selection.start.col == first && view.selection.end.col == end)
    }
}

@Test @MainActor func wordSelectionJoinsSoftWrapsButNeverAdjacentOutputLines() {
    let view = console(cols: 10, rows: 4)
    let path = "/home/storage/log"
    view.terminal.feed(text: "previous\r\ncd " + path + "\r\n/next/line")
    #expect(doubleClick(view, 3, row: 1) == path)
    #expect(doubleClick(view, 9, row: 2) == path)
    #expect(view.selection.start == Position(col: 3, row: 1))
    #expect(view.selection.end == Position(col: 10, row: 2))
    #expect(doubleClick(view, 2, row: 3) == "/next/line")
    view.terminal.feed(text: "\r\none\r\ntwo\r\nthree")
    #expect(view.terminal.buffer.yDisp > 0)
    #expect(doubleClick(view, 4, row: 2) == path)
}

@Test @MainActor func wordSelectionCanBeCustomizedDisabledAndResetWithoutChangingDragging() throws {
    let view = console()
    view.terminal.feed(text: "id=key:value, /home/storage/log (x y)")
    #expect(doubleClick(view, 5) == "key:value")
    var p = Preferences()
    p["wordPattern"] = #"\w+"#
    view.apply(p)
    #expect(doubleClick(view, 5) == "key")
    #expect(doubleClick(view, 8) == "value")
    #expect(doubleClick(view, 22) == "storage")
    p["wordPattern"] = #"(?<=id=)[^,]+"#
    view.apply(p)
    #expect(doubleClick(view, 6) == "key:value")
    #expect(doubleClick(view, 22) == "storage")
    #expect(doubleClick(view, 32) == "(x y)")
    p["regexSelection"] = "0"
    view.apply(p)
    #expect(doubleClick(view, 6) == "")
    #expect(doubleClick(view, 22) == "storage")
    view.apply(Preferences())
    #expect(doubleClick(view, 22) == "/home/storage/log")
    view.selection.startSelection(row: 0, col: 20)
    view.selection.dragExtend(bufferPosition: Position(col: 23, row: 0))
    #expect(view.getSelection() == "sto")
}

@Test func wordSelectionSkipsEmptyMatchesAndRejectsInvalidRules() throws {
    for pattern in ["", " ", "[", "a\nb", String(repeating: "a", count: 513)] {
        #expect(throws: Failure.self) { try WordSelection(pattern) }
    }
    #expect(try WordSelection("(?=a)").matches(in: "abc").isEmpty)
    let sample = "one /tmp/log:42 ; two"
    let hit = NSRange(location: 6, length: 1)
    #expect(
        try WordSelection(WordSelection.defaultPattern).matches(in: sample, covering: hit) == [
            NSRange(location: 4, length: 11)
        ])
    #expect(try WordSelection(#"\w+"#).matches(in: sample).count == 5)
}

@Test @MainActor func wordSelectionDraftValidatesSavesAndRestoresTheRule() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let draft = SettingsDraft(store: store, automatic: false, openAtLogin: false)
    let old = store.data.revision
    draft.set("wordPattern", "[")
    #expect(throws: Failure.self) { try draft.commit(setLogin: { _ in }, setAutomatic: { _ in }) }
    #expect(store.data.revision == old)
    draft.set("wordPattern", #"\w+"#)
    try draft.commit(setLogin: { _ in }, setAutomatic: { _ in })
    #expect(Catalog(root: root).prefs["wordPattern"] == #"\w+"#)
    let cancelled = SettingsDraft(store: store, automatic: false, openAtLogin: false)
    cancelled.flag("regexSelection").wrappedValue = false
    cancelled.close()
    #expect(store.prefs.enabled("regexSelection"))
    let reset = SettingsDraft(store: store, automatic: false, openAtLogin: false)
    reset.reset(SettingsID.terminal.keys)
    try reset.commit(setLogin: { _ in }, setAutomatic: { _ in })
    #expect(Catalog(root: root).prefs["wordPattern"] == WordSelection.defaultPattern)
    #expect(SettingsID.terminal.contains("双击选词"))
    #expect(SettingsID.terminal.contains("正则表达式"))
}
