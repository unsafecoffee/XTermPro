import AppKit
import SwiftTerm
import Testing

@testable import XTermPro

private final class PageKeySink: TerminalViewDelegate {
    var input = [String]()
    var bells = 0
    weak var processView: LocalProcessTerminalView?
    func bell(source: TerminalView) { bells += 1 }
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        input.append(String(decoding: data, as: UTF8.self))
        processView?.send(source: source, data: data)
    }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        processView?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

// Construct wheel input only for this view, without posting events to the desktop.
@MainActor private func wheelEvent(_ lines: Int32, zoom: Bool = false) throws -> NSEvent {
    let wheel = try #require(
        CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
    wheel.flags = zoom ? .maskCommand : []
    return try #require(NSEvent(cgEvent: wheel))
}

@Test @MainActor func wheelAfterZoomScrollsShellHistoryWithoutTyping() throws {
    let view = ConsoleView(frame: NSRect(x: 0, y: 0, width: 860, height: 320))
    let sink = PageKeySink()
    view.terminalDelegate = sink
    view.apply(Preferences())
    view.feed(text: (1...160).map { "row \($0)\r\n" }.joined())
    for direction: Int32 in [1, -1, 1] {
        let old = view.font.pointSize
        view.zoomWheel(try wheelEvent(direction, zoom: true))
        try #require(view.font.pointSize != old)
        let bottom = view.terminal.buffer.yDisp
        try #require(bottom > view.terminal.rows)
        view.scrollWheel(with: try wheelEvent(3))
        #expect(view.terminal.buffer.yDisp < bottom)
        view.scrollWheel(with: try wheelEvent(-3))
        #expect(view.terminal.buffer.yDisp == bottom)
        #expect(sink.input.isEmpty)
    }
}

@Test @MainActor func wheelAfterZoomPreservesFullScreenCursorKeys() throws {
    let view = ConsoleView(frame: NSRect(x: 0, y: 0, width: 860, height: 320))
    let sink = PageKeySink()
    view.terminalDelegate = sink
    view.apply(Preferences())
    view.feed(text: "\u{1b}[?1049h\u{1b}[?1h")
    func scroll() throws -> [String] {
        sink.input.removeAll()
        view.scrollWheel(with: try wheelEvent(1))
        view.scrollWheel(with: try wheelEvent(-1))
        return sink.input
    }
    let original = try scroll()
    try #require(original == ["\u{1b}OA", "\u{1b}OB"])
    view.zoomWheel(try wheelEvent(1, zoom: true))
    let zoomed = try scroll()
    #expect(zoomed == original)
    view.zoomText(0)
    let restored = try scroll()
    #expect(restored == original)
    // A host can still explicitly reset to normal cursor keys.
    view.feed(text: "\u{1b}[!p")
    view.zoomWheel(try wheelEvent(-1, zoom: true))
    let normal = try scroll()
    #expect(normal == ["\u{1b}[A", "\u{1b}[B"])
}

@MainActor private func withRunningPager(
    _ program: String, exercise: @MainActor (ConsoleView, PageKeySink) async throws -> Void
) async throws {
    let root = try temporary()
    let view = ConsoleView(frame: NSRect(x: 0, y: 0, width: 860, height: 320))
    let sink = PageKeySink()
    sink.processView = view
    view.terminalDelegate = sink
    view.apply(Preferences())
    defer {
        view.terminate()
        try? Files.fm.removeItem(at: root)
    }
    let vim = program == "/usr/bin/vim"
    try (1...200).map { "sample-\($0)\n" }.joined().write(
        to: root.appendingPathComponent("test.txt"), atomically: true, encoding: .utf8)
    view.startProcess(
        executable: program, args: vim ? ["-Nu", "NONE", "-i", "NONE", "-n", "-X", "-R", "test.txt"] : ["test.txt"],
        environment: ["TERM=xterm-256color", "HOME=\(root.path)", "PATH=/usr/bin:/bin", "LC_ALL=C"],
        currentDirectory: root.path)
    try await exercise(view, sink)
    view.send(txt: vim ? ":q!\r" : "q")
}

@Test(arguments: ["/usr/bin/vim", "/usr/bin/less"])
@MainActor func wheelAfterZoomMovesInRunningPager(program: String) async throws {
    try await withRunningPager(program) { view, sink in
        let vim = program == "/usr/bin/vim"
        @MainActor func check(_ expected: Int) async throws {
            @MainActor func line() -> String? {
                guard view.terminal.isCurrentBufferAlternate else { return nil }
                let row = vim ? view.terminal.getCursorLocation().y : 0
                return view.terminal.getLine(row: row)?.translateToString(trimRight: true).clean
            }
            for _ in 0..<150 {
                if line() == "sample-\(expected)" || sink.bells != 0 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(sink.bells == 0)
            let actual = line()
            try #require(actual == "sample-\(expected)")
        }
        try await check(1)
        view.scrollWheel(with: try wheelEvent(-2))
        try await check(3)
        view.zoomWheel(try wheelEvent(1, zoom: true))
        view.scrollWheel(with: try wheelEvent(-3))
        try await check(6)
        view.zoomWheel(try wheelEvent(-1, zoom: true))
        view.scrollWheel(with: try wheelEvent(2))
        try await check(4)
    }
}

@MainActor private func pageKey(
    _ key: NSEvent.SpecialKey, flags: NSEvent.ModifierFlags = [.function], repeated: Bool = false
) throws -> NSEvent {
    let chars = String(try #require(Unicode.Scalar(key.rawValue)))
    return try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars, isARepeat: repeated,
            keyCode: key == .pageUp ? 116 : 121))
}

@Test @MainActor func pageKeysSendExactlyOneSequencePerPressAndShiftScrollsLocally() throws {
    let view = ConsoleView(frame: NSRect(x: 0, y: 0, width: 860, height: 320))
    let sink = PageKeySink()
    view.terminalDelegate = sink
    view.feed(text: String(repeating: "row\r\n", count: 100))
    let bottom = view.terminal.buffer.yDisp
    try #require(bottom > view.terminal.rows)
    view.keyDown(with: try pageKey(.pageUp))
    view.keyDown(with: try pageKey(.pageUp, flags: [.function, .numericPad, .capsLock], repeated: true))
    view.keyDown(with: try pageKey(.pageDown, flags: []))
    #expect(sink.input == ["\u{1b}[5~", "\u{1b}[5~", "\u{1b}[6~"])
    #expect(view.terminal.buffer.yDisp == bottom)
    sink.input.removeAll()
    view.keyDown(with: try pageKey(.pageUp, flags: [.shift, .function]))
    #expect(view.terminal.buffer.yDisp == bottom - view.terminal.rows)
    view.keyDown(with: try pageKey(.pageDown, flags: [.shift, .function]))
    #expect(view.terminal.buffer.yDisp == bottom)
    #expect(sink.input.isEmpty)
}

@Test @MainActor func pageKeysStillReachFullScreenApplications() throws {
    let view = ConsoleView(frame: NSRect(x: 0, y: 0, width: 860, height: 320))
    let sink = PageKeySink()
    view.terminalDelegate = sink
    view.feed(text: "\u{1b}[?1049h\u{1b}[?1h")
    try #require(view.terminal.isCurrentBufferAlternate)
    view.keyDown(with: try pageKey(.pageUp))
    view.keyDown(with: try pageKey(.pageDown))
    #expect(sink.input == ["\u{1b}[5~", "\u{1b}[6~"])
    sink.input.removeAll()
    view.feed(text: "\u{1b}[?1049l\u{1b}[?1l")
    view.keyDown(with: try pageKey(.pageUp, flags: [.control, .function]))
    view.keyDown(with: try pageKey(.pageDown, flags: [.control, .function]))
    #expect(sink.input == ["\u{1b}[5;5~", "\u{1b}[6;5~"])
}

@Test(arguments: ["/usr/bin/vim", "/usr/bin/less"])
@MainActor func pageKeysScrollInsideTheRunningProgram(program: String) async throws {
    try await withRunningPager(program) { view, _ in
        @MainActor func checkTop(first: Bool) async throws {
            @MainActor func matches() -> Bool {
                guard view.terminal.isCurrentBufferAlternate,
                    let top = view.terminal.getLine(row: 0)?.translateToString(trimRight: true).clean,
                    top.hasPrefix("sample-"), let number = Int(top.dropFirst("sample-".count))
                else { return false }
                return first ? number == 1 : number > 1
            }
            for _ in 0..<150 {
                if matches() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(matches())
        }
        try await checkTop(first: true)
        view.keyDown(with: try pageKey(.pageDown))
        try await checkTop(first: false)
        view.keyDown(with: try pageKey(.pageUp))
        try await checkTop(first: true)
    }
}

@Test(arguments: ["/bin/bash", "/bin/zsh"])
@MainActor func pageKeysNavigatePrefixHistoryInRealPTY(shell: String) async throws {
    let root = try temporary()
    let view = ConsoleView(frame: NSRect(x: 0, y: 0, width: 860, height: 320))
    defer {
        view.terminate()
        try? Files.fm.removeItem(at: root)
    }
    let history = root.appendingPathComponent("history")
    let inputrc = root.appendingPathComponent("inputrc")
    let zsh = shell == "/bin/zsh"
    try "ss -lntp\npwd\nss -ti | vim -\necho ss\n".write(to: history, atomically: true, encoding: .utf8)
    try #"""
    "\e[5~": history-search-backward
    "\e[6~": history-search-forward

    """#.write(to: inputrc, atomically: true, encoding: .utf8)
    try #"""
    bindkey -e
    bindkey '^[[5~' history-beginning-search-backward
    bindkey '^[[6~' history-beginning-search-forward
    fc -R "$HOME/history"

    """#.write(to: root.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
    view.startProcess(
        executable: shell, args: zsh ? ["-di"] : ["--noprofile", "--norc", "-i"],
        environment: [
            "HOME=\(root.path)", "PATH=/nonexistent", "HISTFILE=\(history.path)", "INPUTRC=\(inputrc.path)",
            "ZDOTDIR=\(root.path)", "TERM=xterm-256color", "LC_ALL=C", "PS1=xtp$ ",
            "BASH_SILENCE_DEPRECATION_WARNING=1",
        ], currentDirectory: root.path)
    func checkLine(_ expected: String) async throws {
        func line() -> String? {
            // ZLE blanks the end of the previous match with literal spaces.
            view.terminal.getLine(row: view.terminal.getCursorLocation().y)?.translateToString(trimRight: true).clean
        }
        for _ in 0..<150 {
            if line() == "xtp$ " + expected { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(line() == "xtp$ " + expected)
    }
    // Wait for the line editor. ZLE can discard input queued during startup.
    for _ in 0..<150 {
        if view.currentLine == "xtp$ " { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(view.currentLine == "xtp$ ")
    view.send(txt: "ss")
    try await checkLine("ss")
    for (key, expected): (NSEvent.SpecialKey, String) in [
        (.pageUp, "ss -ti | vim -"), (.pageUp, "ss -lntp"), (.pageDown, "ss -ti | vim -"),
    ] {
        view.keyDown(with: try pageKey(key))
        try await checkLine(expected)
    }
    // macOS Bash 3.2 stops at the newest match. ZLE also restores the draft.
    if zsh {
        view.keyDown(with: try pageKey(.pageDown))
        try await checkLine("ss")
    }
}

@Test @MainActor func pageKeysComposerFiltersByHostAndPrefixAndRestoresTheUnsentDraft() throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    defer {
        for session in desk.tabs { session.shutdown() }
        studio.journal.queue.sync {}
        try? Files.fm.removeItem(at: root)
    }
    let host = Host(host: "example.invalid")
    desk.open(host, start: false)
    func entry(_ command: String) -> HistoryItem {
        HistoryItem(hostID: host.id, title: host.title, command: command)
    }
    let other = HistoryItem(hostID: UUID(), title: "Other", command: "ss other")
    studio.journal.history = [
        other, entry("ss a\nss b"), entry("echo ss"), entry("ss -ti | vim -"), entry("pwd"), entry("ss -lntp"),
    ]
    let composer = Composer(desk: desk, journal: studio.journal)
    let input = CodeInput()
    func draft(_ text: String, caret: Int) {
        desk.command = text
        input.string = text
        input.setSelectedRange(NSRange(location: caret, length: 0))
    }
    func press(_ key: NSEvent.SpecialKey, _ expected: String, caret: Int = 2) throws {
        let event = try pageKey(key)
        #expect(composer.keys(input, event))
        #expect(input.string == expected)
        #expect(desk.command == expected)
        #expect(input.selectedRange() == NSRange(location: caret, length: 0))
    }
    draft("ss draft", caret: 2)
    try press(.pageDown, "ss draft")
    try press(.pageUp, "ss -ti | vim -")
    studio.journal.history.insert(other, at: 0)
    try press(.pageUp, "ss -lntp")
    try press(.pageUp, "ss -lntp")
    try press(.pageDown, "ss -ti | vim -")
    try press(.pageDown, "ss draft")
    draft("no", caret: 2)
    try press(.pageUp, "no")
    draft("", caret: 0)
    try press(.pageUp, "echo ss", caret: 0)
    try press(.pageDown, "", caret: 0)
    studio.journal.history.insert(entry("查询🔎 设备"), at: 0)
    draft("查询🔎", caret: 4)
    try press(.pageUp, "查询🔎 设备", caret: 4)
    try press(.pageDown, "查询🔎", caret: 4)
    let up = try pageKey(.pageUp)
    let shifted = try pageKey(.pageUp, flags: [.shift])
    #expect(!composer.keys(input, shifted))
    draft("ss\npwd", caret: 2)
    #expect(!composer.keys(input, up))
    draft("ss", caret: 2)
    input.setSelectedRange(NSRange(location: 0, length: 1))
    #expect(!composer.keys(input, up))
    #expect(studio.journal.history.count == 8)
    desk.recall(older: true)
    #expect(desk.command == "查询🔎 设备")
    desk.recall(older: true)
    #expect(desk.command == "ss other")
    desk.recall(older: false)
    desk.recall(older: false)
    #expect(desk.command == "ss")
}

@Test(.enabled(if: Lab.enabled))
@MainActor func pageKeysTraverseTheSSHSessionWithoutAnImplicitEnter() async throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    defer {
        for session in desk.tabs { session.shutdown() }
        studio.windows.removeAll()
        studio.journal.queue.sync {}
        try? Files.fm.removeItem(at: root)
    }
    let master = try Lab().master()
    let remote = desk.open(master.host, start: false)
    func waitFor(_ marker: String) async throws {
        for _ in 0..<300 {
            if remote.live, remote.lastScreen.contains(marker) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(remote.lastScreen.contains(marker))
    }
    remote.start(makeMaster: { _, _ in master })
    try await waitFor("tester@lab")
    remote.enter("fixture page-keys")
    try await waitFor("page-keys ready")
    remote.view.keyDown(with: try pageKey(.pageUp, flags: [.shift, .function]))
    remote.view.keyDown(with: try pageKey(.pageUp))
    remote.view.keyDown(with: try pageKey(.pageDown))
    remote.view.send(txt: "!")
    try await waitFor("page-keys 1b5b357e1b5b367e21")
    remote.enter("fixture wheel-zoom")
    try await waitFor("wheel-zoom ready")
    try #require(remote.view.terminal.isCurrentBufferAlternate)
    remote.view.zoomWheel(try wheelEvent(1, zoom: true))
    remote.view.scrollWheel(with: try wheelEvent(1))
    remote.view.zoomWheel(try wheelEvent(-1, zoom: true))
    remote.view.scrollWheel(with: try wheelEvent(-1))
    remote.view.send(txt: "!")
    try await waitFor("wheel-zoom 1b4f411b4f4221")
    #expect(!remote.view.terminal.isCurrentBufferAlternate)
    #expect(studio.journal.history.isEmpty)
}
