import Foundation
import SwiftTerm
import Testing

@testable import XTermPro

private final class NoTrust: TerminalDelegate {
    func isProcessTrusted(source: Terminal) -> Bool { false }
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
}

@Test func untrustedDirectoryReports() throws {
    let delegate = NoTrust()
    let terminal = Terminal(delegate: delegate)
    var hints = [String]()
    terminal.untrustedDirectoryHint = { hints.append($0) }
    terminal.feed(text: "\u{1b}]7;file://example.invalid/%E6%96")
    terminal.feed(text: "%87%E4%BB%B6/a%20b\u{7}")
    #expect(hints.count == 1)
    #expect(terminal.hostCurrentDirectory == nil)
    let raw = try #require(hints.first)
    let report = try #require(DirectoryReport(raw))
    #expect(report.host == "example.invalid")
    #expect(report.path == "/文件/a b")
    for invalid in [
        "file://user:x@localhost/private", "https://example.invalid", "file:///private/../etc",
        "file:///tmp/%2E%2E/data", "file:///tmp/x%0Atrash", "file:///tmp/line%00file", "file:///a#x",
        "file://localhost:200/tmp",
    ] {
        #expect(DirectoryReport(invalid) == nil)
    }
}

@Test func shellQueryRoundtrip() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let dir = root.appendingPathComponent("中文 100% +# ? 'path'")
    try Files.ensure(dir)
    for shell in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
        let flags = shell == "/bin/zsh" ? ["-f"] : []
        let result = try Child.run(
            shell, flags + ["-c", "cd " + dir.path.shellQuoted + " && " + DirectoryReport.printCWD], timeout: 4
        ).checked()
        let raw = result.text
        #expect(raw.hasPrefix("\u{1b}]7;file://"))
        #expect(raw.last == "\u{7}")
        let hint = try #require(DirectoryReport(String(raw.dropFirst(4).dropLast())))
        let real = try #require(realpath(dir.path, nil))
        defer { free(real) }
        #expect(hint.path == String(cString: real))
        #expect(hint.host.isEmpty)
    }
}
