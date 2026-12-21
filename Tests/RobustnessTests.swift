import Foundation
import Testing

@testable import XTermPro

@Test func localResumeRejectsUnexpectedFiles() throws {
    let dir = try temporary()
    defer { try? Files.fm.removeItem(at: dir) }
    let target = dir.appendingPathComponent("original")
    let link = dir.appendingPathComponent("alias")
    let hard = dir.appendingPathComponent("link")
    let original = "do not overwrite".utf8Data
    try original.write(to: target)
    let n = Int64(original.count)
    try Files.fm.createSymbolicLink(at: link, withDestinationURL: target)
    #expect(throws: (any Error).self) { _ = try TransferFile.source(link) }
    #expect(throws: (any Error).self) { _ = try TransferFile.destination(link, offset: n) }
    #expect(throws: (any Error).self) { _ = try TransferFile.destination(target, offset: 0) }
    #expect(throws: (any Error).self) { _ = try TransferFile.destination(target, offset: n + 1) }
    #expect(throws: (any Error).self) { _ = try TransferFile.destination(target, offset: n - 1) }
    try Files.fm.linkItem(at: target, to: hard)
    #expect(throws: (any Error).self) { _ = try TransferFile.destination(hard, offset: n) }
    #expect(try Data(contentsOf: target) == original)
}

@Test func guideNavigationAndSearch() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Docs")
    for name in ["使用手册.md", "Guide.en.md"] {
        let text = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
        let items = GuideChapter.parse(text)
        #expect(items.count == 12)
        #expect(Set(items.map(\.title)).count == 12)
        #expect(items.map(\.id) == Array(0..<12))
        #expect(items.contains { $0.matches("ftp ZMODEM") })
        #expect(items.contains { $0.matches("OSC 7") })
        #expect(items.contains { $0.matches("⌘U") })
        #expect(!items.contains { $0.matches("unknown-help-token") })
        for chapter in items {
            #expect(chapter.lines.allSatisfy { $0.filter { $0 == "\u{60}" }.count.isMultiple(of: 2) })
        }
    }
}

@Test(.enabled(if: Lab.enabled)) func pauseCancelAndResume() throws {
    let lab = Lab()
    let master = try lab.master()
    defer { master.stop() }
    try master.start()
    let site = RemoteSite(host: master.host, ssh: master)
    let temp = try temporary()
    defer { try? Files.fm.removeItem(at: temp) }
    let name = "original-contents.bin"
    let local = temp.appendingPathComponent(name)
    let payload = Data(repeating: 0x37, count: 1024 * 1024 + 7)
    let remote = lab.dir.appendingPathComponent("remote/" + name)
    let original = "old destination version".utf8Data
    try payload.write(to: remote)
    try original.write(to: local)
    let request = TransferRecord(
        hostID: master.host.id, title: "Test", direction: .download, name: name, remote: "/" + name, local: local)
    let control = TransferControl(kilobytes: 384)
    let first = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    let stopped = Guarded(false)
    let last = Guarded(Int64.zero)
    control.update = { [weak control] size, _ in
        guard size > 0 else { return }
        last.with { $0 = size }
        control?.pause(true)
        first.signal()
    }
    let job = TransferEngine(
        site: site, request: request, control: control, verify: true, conflict: { _ in .replace }, progress: { _, _ in }
    )
    DispatchQueue.global().async {
        defer { done.signal() }
        do { _ = try job.perform() } catch is CancellationError { stopped.with { $0 = true } } catch {
            Issue.record(error)
        }
    }
    defer { control.cancel() }
    #expect(first.wait(timeout: .now() + 8) == .success)
    let checkpoint = last.snapshot
    #expect(checkpoint > 0 && checkpoint < Int64(payload.count))
    #expect(control.paused)
    #expect(done.wait(timeout: .now() + 0.18) == .timedOut)
    #expect(last.snapshot == checkpoint)
    control.pause(false)
    #expect(first.wait(timeout: .now() + 4) == .success)
    #expect(last.snapshot > checkpoint)
    control.cancel()
    #expect(done.wait(timeout: .now() + 5) == .success)
    #expect(stopped.snapshot)
    #expect(try Data(contentsOf: local) == original)
    let partial = temp.appendingPathComponent(".xtp-" + request.id.uuidString + "-0.part")
    #expect(try FileEntry.local(partial).size == last.snapshot)
    let retry = TransferEngine(
        site: site, request: request, control: TransferControl(), verify: true, conflict: { _ in .replace },
        progress: { _, _ in })
    #expect(try retry.perform().verified == 1)
    #expect(try Data(contentsOf: local) == payload)
    #expect(!Files.fm.fileExists(atPath: partial.path))
}

@Test(.enabled(if: Lab.enabled)) func shortSFTPReadsAreReassembledInOrder() throws {
    let lab = Lab()
    let master = try lab.master()
    defer { master.stop() }
    try master.start()
    let fs = try SFTP(master)
    defer { fs.close() }
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let actual = root.appendingPathComponent("received")
    let payload = Data((0..<419543).map { UInt8(truncatingIfNeeded: $0 >> 6) })
    try payload.write(to: lab.dir.appendingPathComponent("remote/limited-blocks"))
    try fs.receive("/limited-blocks", to: actual, size: Int64(payload.count), offset: 0, control: TransferControl())
    #expect(try Data(contentsOf: actual) == payload)
}

@Test func loginFailureClassification() {
    #expect(SSHFailure("ssh: Connection refused").retryable)
    #expect(SSHFailure("Timeout, server host not responding.").retryable)
    #expect(!SSHFailure("Connection reset\nHost key verification failed.").retryable)
    #expect(!SSHFailure("Permission denied (publickey).\nConnection reset").retryable)
    #expect(!SSHFailure("Could not resolve hostname lab.invalid").retryable)
    #expect(!SSHFailure("REMOTE HOST IDENTIFICATION HAS CHANGED").retryable)
}

@Test func commandContextChecks() {
    for cmd in [
        "sudo -i", "  /usr/bin/ssh server", "command ssh web", "kubectl exec pod -- sh", "a && sudo su -",
        "echo 1; docker exec -it lab bash", "tmux attach", "sudo bash",
    ] {
        #expect(CommandCheck.isNestedLogin(cmd))
    }
    for cmd in ["hostname", "ssh-keygen -l", "docker ps", "echo ssh", "sudo cat /etc/hosts", "pwd"] {
        #expect(!CommandCheck.isNestedLogin(cmd))
    }
    #expect(!CommandCheck.sensitive("pwd", Preferences()))
    #expect(CommandCheck.sensitive("PWD=private", Preferences()))
    #expect(CommandCheck.sensitive("client --pwd private", Preferences()))
    #expect(CommandCheck.sensitive("ssh://example:pass@localhost", Preferences()))
}
