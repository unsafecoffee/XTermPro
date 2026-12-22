import AppKit
import Foundation
import Testing

@testable import XTermPro

private func physicalDirectory(_ url: URL) throws -> String {
    let path = try #require(realpath(url.path, nil))
    defer { free(path) }
    return String(cString: path)
}

@Test func duplicateDirectoryParsesOnlyScopedReplies() throws {
    let token = UUID()
    #expect(TabDirectory.shellID(Array((token.uuidString + ";3021").utf8)[...], token: token) == 3021)
    #expect(TabDirectory.shellID(Array((UUID().uuidString + ";3021").utf8)[...], token: token) == nil)
    for suffix in ["1", "-1", "21;23", "0", "2;id", "10000000000"] {
        #expect(TabDirectory.shellID(Array((token.uuidString + ";" + suffix).utf8)[...], token: token) == nil)
    }
    let reply = "banner\n\0XTP-PWD\03021\0/目录  \0".utf8Data
    #expect(TabDirectory.parse(reply, expected: nil, excluding: [3022])?.path == "/目录  ")
    #expect(TabDirectory.parse(reply, expected: 3022, excluding: []) == nil)
    #expect(TabDirectory.parse(reply, expected: nil, excluding: [3021]) == nil)
    #expect(TabDirectory.parse(reply + reply, expected: nil, excluding: []) == nil)
    for invalid in [
        "", "relative", "/tmp/../tmp", "/./x", "/tmp/\ncmd", "/tmp/a\0b", "/" + String(repeating: "x", count: 4097),
    ] {
        #expect(TabDirectory.launch(invalid, token: token) == nil)
    }
    #expect(TabDirectory.local(getpid()) == nil)
}

@Test func duplicateDirectoryShellRoundTrip() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("中文 100% ' $HOME $(echo wrong) #; & \\ ")
    try Files.ensure(folder)
    let shell = root.appendingPathComponent("report working directory")
    try Files.write(Data("#!/bin/sh\n[ \"$1\" = -l ] || exit 7\npwd -P\n".utf8), to: shell)
    try Files.fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)
    let token = UUID()
    let cmd = try #require(TabDirectory.launch(folder.path, token: token))
    let cwd = try physicalDirectory(folder)
    #expect(!cmd.contains("echo wrong"))
    for name in ["/bin/sh", "/bin/zsh", "/bin/bash"] {
        let result = try Child.run("/usr/bin/env", ["SHELL=" + shell.path, name, "-c", cmd], timeout: 4).checked()
        #expect(result.text.hasPrefix("\u{1b}]6315;" + token.uuidString + ";"))
        #expect(result.text.hasSuffix("\u{7}" + cwd + "\n"))
    }
    let impossible = try #require(TabDirectory.launch(root.appendingPathComponent("missing").path, token: token))
    #expect(try Child.run("/bin/sh", ["-c", impossible], timeout: 4).code == TabDirectory.unavailable)
}

@Test func duplicateDirectoryProbeRejectsAmbiguousShells() throws {
    // Use the real POSIX loop and reply framing with a deterministic Linux
    // process list. No real process other than this local test shell is read.
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("work '中文' 50%")
    try Files.ensure(folder)
    let path = try physicalDirectory(folder)
    func probe(_ pid: Int32?, excluding ignored: [Int32], parent: String = "sshd-session") throws -> JobOutput {
        let lookup = TabDirectory.lookup(pid: pid, excluding: ignored)
            .replacingOccurrences(of: "cat /proc/$PPID/comm", with: "echo " + parent)
            .replacingOccurrences(
                of: #"ps -o pid=,tty= --ppid "$PPID""#,
                with: #"echo "$$ ? 1800001 pts/0 1800002 pts/1 1800003 ?""#
            )
            .replacingOccurrences(of: #""/proc/$found/cwd""#, with: #""$PWD""#)
        return try Child.run("/bin/sh", ["-c", "cd " + folder.path.shellQuoted + " && " + lookup], timeout: 4)
    }
    #expect(try probe(nil, excluding: []).code != 0)
    #expect(try probe(1_800_003, excluding: []).code != 0)
    #expect(try probe(1_800_002, excluding: [], parent: "other").code != 0)
    let first = try probe(nil, excluding: [1_800_002], parent: "sshd").checked()
    #expect(TabDirectory.parse(first.data, expected: 1_800_001, excluding: [])?.path == path)
    let second = try probe(1_800_002, excluding: []).checked()
    #expect(TabDirectory.parse(second.data, expected: 1_800_002, excluding: [])?.path == path)
}

@MainActor private func eventually(_ predicate: () -> Bool) async throws {
    for _ in 0..<300 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(predicate())
}

@Test @MainActor func duplicateLocalTerminalUsesActualShellFolder() async throws {
    let root = try temporary()
    let folder = root.appendingPathComponent("目录 with 'quotes'")
    try Files.ensure(folder)
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    defer {
        for tab in desk.tabs { tab.shutdown() }
        studio.windows.removeAll()
        studio.journal.queue.sync {}
        try? Files.fm.removeItem(at: root)
    }
    let source = desk.open()
    let neighbor = desk.open(start: false, selectNow: false)
    source.color = "abcd12"
    source.customName = "Example"
    source.view.zoomText(3)
    source.view.gbk = false
    source.enter("cd -- " + folder.path.shellQuoted)
    let cwd = try physicalDirectory(folder)
    try await eventually { TabDirectory.local(source.view.process.shellPid) == cwd }
    desk.duplicate(source)
    let copy = try #require(desk.active)
    #expect(desk.tabs.map(\.id) == [source.id, copy.id, neighbor.id])
    #expect(source.view.process.shellPid != copy.view.process.shellPid)
    #expect(source.generation != copy.generation)
    #expect(copy.title == source.title && copy.color == source.color)
    #expect(copy.view.font.pointSize == source.view.font.pointSize)
    try await eventually { TabDirectory.local(copy.view.process.shellPid) == cwd }
    copy.enter("cd /")
    try await eventually { TabDirectory.local(copy.view.process.shellPid) == "/" }
    #expect(TabDirectory.local(source.view.process.shellPid) == cwd)
    desk.detach(source, stop: true)
    #expect(copy.live && copy.view.process.running)
}

@Test(.enabled(if: Lab.enabled)) @MainActor func duplicateSSHUsesOneConnectionAndIndependentDirectories() async throws {
    let root = try temporary()
    let lab = Lab()
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    defer {
        for session in studio.allSessions { session.shutdown() }
        studio.windows.removeAll()
        studio.journal.queue.sync {}
        try? Files.fm.removeItem(at: root)
    }
    let master = try lab.master()
    let original = desk.open(master.host, start: false)
    original.start(makeMaster: { _, _ in master })
    try await eventually { original.live && original.directory == "/" }
    #expect(studio.store.data.hosts.isEmpty && studio.store.secrets.entries.isEmpty)
    let path = "/目录 'with spaces' & 100%"
    original.enter("cd " + path)
    try await eventually { original.directory == path }
    let token = original.serial
    let tunnel = UUID()
    studio.tunnels[tunnel] = token
    desk.duplicate(original)
    let copy = try #require(desk.active)
    #expect(copy !== original && copy.serial != token)
    #expect(copy.master === master && copy.site?.ssh === master)
    #expect(copy.view.process.shellPid != original.view.process.shellPid)
    try await eventually { copy.live && copy.directory == path && copy.shellID != nil }
    copy.enter("pwd")
    try await eventually { copy.lastScreen.contains(path) }
    #expect(!original.lastScreen.contains("pwd"))
    #expect(original.live && original.directory == path)
    original.enter("cd /silent")
    try await eventually { original.lastScreen.contains("cd /silent") }
    #expect(original.directory == nil)
    desk.select(original)
    desk.duplicate(original)
    try await eventually { desk.tabs.count == 3 && desk.active?.directory == "/silent" }
    let third = try #require(desk.active)
    #expect(third.master === master && third.id != copy.id)
    #expect(copy.directory == path)
    desk.detach(original, stop: true)
    #expect(third.live && copy.live && master.connected)
    #expect(studio.tunnels[tunnel] == copy.serial || studio.tunnels[tunnel] == third.serial)
    copy.enter("echo after-close")
    try await eventually { copy.lastScreen.contains("reply: echo after-close") }
    #expect(!copy.freshDirectory)
    desk.duplicate(copy)
    try await eventually { desk.tabs.count == 3 }
    let fourth = try #require(desk.active)
    try await eventually { fourth.live && fourth.directory == path && fourth.shellID != nil }
    #expect(fourth.master === master && fourth.shellID != copy.shellID)
    desk.detach(fourth, stop: true)
    #expect(copy.live && third.live)
    third.directoryUnknown()
    desk.duplicate(third)
    #expect(desk.tabs.count == 2)
    desk.detach(copy, stop: true)
    #expect(third.live && studio.tunnels[tunnel] == third.serial)
    desk.detach(third, stop: true)
    #expect(!master.connected && studio.tunnels.isEmpty)
}

@Test(.enabled(if: Lab.enabled)) @MainActor func duplicateSSHProtectsOriginalWhenDirectoryDisappears() async throws {
    let root = try temporary()
    let studio = Studio(store: Catalog(root: root))
    let desk = Desk(studio)
    studio.windows = [desk]
    defer {
        for session in studio.allSessions { session.shutdown() }
        studio.windows.removeAll()
        studio.journal.queue.sync {}
        try? Files.fm.removeItem(at: root)
    }
    let master = try Lab().master()
    let source = desk.open(master.host, start: false)
    source.start(makeMaster: { _, _ in master })
    try await eventually { source.live && source.directory == "/" }
    source.observeDirectory("file://127.0.0.1/vanished")
    desk.duplicate(source)
    let copy = try #require(desk.active)
    try await eventually { copy.state == .failed }
    #expect(!copy.problem.isEmpty && source.live && master.connected)
    #expect(source.link?.members.count == 1 && copy.master == nil)
    source.enter("echo still-connected")
    try await eventually { source.lastScreen.contains("reply: echo still-connected") }
    source.observeDirectory("file://127.0.0.1/")
    desk.duplicate(source)
    let liveCopy = try #require(desk.active)
    try await eventually { liveCopy.live && liveCopy.directory == "/" }
    _ = try master.execute("fixture disconnect", timeout: 4)
    try await eventually { !source.state.live && !liveCopy.state.live }
    #expect(source.link == nil && liveCopy.link == nil)
}
