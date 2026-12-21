import Foundation
import Testing

@testable import XTermPro

struct Lab {
    static var enabled: Bool { ProcessInfo.processInfo.environment["XTP_FIXTURE"] != nil }
    var dir: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["XTP_FIXTURE"]!) }
    func read(_ name: String) throws -> String {
        try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8).clean
    }
    func master(_ unknown: Bool = false) throws -> SSHMaster {
        let item = try Host(
            host: "127.0.0.1", port: read("port"), login: Login(user: "tester", method: .password, remember: true))
        let endpoint = try SSHMaster(
            identity: Identity(host: item, password: read("password")), preferences: Preferences(),
            hostFile: dir.appendingPathComponent(unknown ? UUID().uuidString : "known_hosts"),
            client: URL(fileURLWithPath: ProcessInfo.processInfo.environment["XTP_HELPER"]!))
        return endpoint
    }
}

@Test(.enabled(if: Lab.enabled)) func sshLogin() throws {
    let lab = Lab()
    let master = try lab.master()
    defer { master.stop() }
    try master.start()
    #expect(master.connected)
    let ok = try master.execute("echo XTerm", timeout: 4)
    #expect(ok.code == 0)
    #expect(ok.text.clean == "XTerm")
    let bad = try master.execute("fixture exit")
    #expect(bad.code == 23)
    #expect(bad.errors.contains("exit fixture"))
    let slow = try master.execute("fixture slow", timeout: 0.3)
    #expect(slow.timedOut)
    master.stop()
    #expect(!master.connected)
}
@Test(.enabled(if: Lab.enabled)) func unknownHostCanCancel() throws {
    let master = try Lab().master(true)
    defer { master.stop() }
    let challenges = Guarded([Bool]())
    master.onPrompt = { prompt in
        challenges.with { $0.append(prompt.confirmation) }
        return nil
    }
    do {
        try master.start()
        Issue.record("Connected after declining an unknown host")
    } catch is CancellationError {
        // Declining a fingerprint must be reported as an intentional cancellation.
    } catch {
        Issue.record("Expected a fingerprint prompt, received \(error.localizedDescription)")
    }
    #expect(challenges.snapshot == [true])
    #expect(!master.connected)
    #expect(!Files.fm.fileExists(atPath: master.knownHosts.path))
}

private func roundtrip(_ remote: RemoteFS, _ tag: String) throws {
    defer { remote.close() }
    let base = try remote.home()
    let url = try temporary()
    defer { try? Files.fm.removeItem(at: url) }
    let list = try remote.list(base)
    #expect(list.contains { $0.name == "目录" && $0.directory })
    #expect(try remote.stat("/notes.txt")?.size == 13)
    let sub = base.remoteAppending("目录/图片 \(tag)")
    try remote.mkdir(sub)
    let src = url.appendingPathComponent("测试 文件.txt")
    let dest = url.appendingPathComponent("回读.txt")
    let data = Data((0..<(2 * 1024 * 1024 + 125)).map { UInt8(truncatingIfNeeded: $0) })
    try data.write(to: src)
    let path = sub + "/up file.bin"
    try remote.send(src, to: path, offset: 0, control: TransferControl())
    #expect(try remote.stat(path)?.size == Int64(data.count))
    try remote.receive(path, to: dest, size: Int64(data.count), offset: 0, control: TransferControl())
    #expect(try hashFile(src) == hashFile(dest))
    let moved = sub + "/renamed"
    try remote.rename(path, to: moved, replace: false)
    let check = try remote.stat(moved)
    let file = try #require(check)
    #expect(file.size == Int64(data.count))
    try remote.remove(file)
    try remote.remove(FileEntry(path: sub, kind: .directory, size: 0))
    #expect(try remote.stat(sub) == nil)
}
@Test(.enabled(if: Lab.enabled)) func sftpFiles() throws {
    let master = try Lab().master()
    defer { master.stop() }
    try master.start()
    try roundtrip(SFTP(master), "sftp")
}
@Test(.enabled(if: Lab.enabled)) func ftpFiles() throws {
    let lab = Lab()
    let h = try Host(host: "127.0.0.1", port: lab.read("ftp"), transport: .ftp, login: Login(user: "tester"))
    try roundtrip(FTP(host: h, password: lab.read("password")), "ftp")
}

extension Lab {
    func auth(_ method: LoginMethod, agent: String? = nil) throws -> SSHMaster {
        let key = dir.appendingPathComponent("user_key").path
        let login = Login(
            user: method == .challenge ? "otp" : "key", method: method, keyPath: method == .key ? key : "",
            remember: method == .key)
        let host = try Host(host: "127.0.0.1", port: read("port"), login: login)
        return try SSHMaster(
            identity: Identity(host: host, password: method == .key ? read("password") : nil),
            preferences: Preferences(), hostFile: dir.appendingPathComponent("known_hosts"),
            client: URL(fileURLWithPath: ProcessInfo.processInfo.environment["XTP_HELPER"]!), agentSocket: agent)
    }
}
@Test(.enabled(if: Lab.enabled)) func passphraseLogin() throws {
    let master = try Lab().auth(.key)
    defer { master.stop() }
    try master.start()
    #expect(master.connected)
    #expect(try master.execute("echo ok").text.clean == "ok")
}
@Test(.enabled(if: Lab.enabled)) func interactiveLogin() throws {
    let lab = Lab()
    let master = try Lab().auth(.challenge)
    defer { master.stop() }
    let seen = Guarded([String]())
    master.onPrompt = { p in
        seen.with { $0.append(p.message) }
        guard p.message.lowercased().contains("verification code") else { return nil }
        return try? LoginReply(value: lab.read("otp"), remember: true)
    }
    let password = try master.start()
    #expect(password == nil)
    #expect(master.connected)
    #expect(seen.snapshot.count == 1)
}
@Test(.enabled(if: Lab.enabled)) func isolatedAgentKey() throws {
    let lab = Lab()
    let socket = "/tmp/xtp-agent-\(UUID().uuidString)"
    var env = Child.environment
    env["SSH_AUTH_SOCK"] = socket
    env["SSH_AGENT_PID"] = nil
    let agent = Child.make("/usr/bin/ssh-agent", ["-D", "-a", socket], env: env)
    try agent.run()
    defer {
        Child.stop(agent)
        try? Files.fm.removeItem(atPath: socket)
    }
    for _ in 0..<60 where !Files.fm.fileExists(atPath: socket) { usleep(20_000) }
    let add = Child.make("/usr/bin/ssh-add", [lab.dir.appendingPathComponent("agent_key").path], env: env)
    try add.run()
    add.waitUntilExit()
    try #require(add.terminationStatus == 0)
    let master = try lab.auth(.agent, agent: socket)
    defer { master.stop() }
    try master.start()
    #expect(master.connected)
}
@Test(.enabled(if: Lab.enabled)) func tunnelManagement() throws {
    let lab = Lab()
    let master = try Lab().master()
    defer { master.stop() }
    try master.start()
    for kind in TunnelKind.allCases {
        var t = Tunnel()
        t.kind = kind
        t.listen = try lab.read("forward")
        _ = try master.forwarding(t, start: true)
        _ = try master.forwarding(t, start: false)
    }
    var conflict = Tunnel()
    conflict.listen = try lab.read("port")
    #expect(throws: (any Error).self) { _ = try master.forwarding(conflict, start: true) }
    #expect(master.connected)
    #expect(try master.execute("echo ok").text.clean == "ok")
}
@Test(.enabled(if: Lab.enabled)) func metricsOverSSH() throws {
    let master = try Lab().master()
    defer { master.stop() }
    try master.start()
    let out = try master.execute(Probe.script).checked()
    let sample = Sample.parse(out.text)
    #expect(sample.memory == 60 && sample.disk == 40)
    #expect(sample.uptime == 3600)
}

@Test(.enabled(if: Lab.enabled && ProcessInfo.processInfo.environment["XTP_TLS"] == "1"))
func secureFTP() throws {
    let lab = Lab()
    let password = try lab.read("password")
    for kind in ["ftps", "implicit"] {
        var h = try Host(host: "127.0.0.1", port: lab.read(kind), transport: .ftps, login: Login(user: "tester"))
        h.options["ftpsImplicit"] = (kind == "implicit" ? "1" : "0")
        // No device trust change. Reject the private CA until deliberately given
        // its ephemeral certificate on this test-only instance.
        #expect(throws: Failure.self) { try FTP(host: h, password: password).list("/") }
        let scoped = try FTP(host: h, password: password, testTrust: lab.dir.appendingPathComponent("ca.pem"))
        #if DEBUG
            try roundtrip(scoped, kind)
        #else
            // The packaged client must never use the debug trust override.
            #expect(throws: Failure.self) { try scoped.list("/") }
        #endif
    }
}

@Test(.enabled(if: Lab.enabled)) func changedHostRefusesLogin() throws {
    let lab = Lab()
    let reference = try lab.master()
    let file = lab.dir.appendingPathComponent("different_host")
    let before = try Data(contentsOf: file)
    let master = try SSHMaster(
        identity: Identity(host: reference.host, password: lab.read("password")), preferences: Preferences(),
        hostFile: file, client: reference.helper)
    defer { master.stop() }
    let prompted = Guarded(false)
    master.onPrompt = { _ in
        prompted.with { $0 = true }
        return nil
    }
    do {
        try master.start()
        Issue.record("Unexpected connection after a host key change")
    } catch let failure as SSHFailure {
        #expect(!failure.retryable)
        #expect(failure.message.lowercased().contains("host key"), "\(failure.message)")
    }
    #expect(!master.connected)
    #expect(!prompted.snapshot)
    #expect(try Data(contentsOf: file) == before)
}

@Test(.enabled(if: Lab.enabled)) func unexpectedSSHDisconnect() throws {
    let master = try Lab().master()
    defer { master.stop() }
    let recorded = Guarded([SSHFailure]())
    let ended = DispatchSemaphore(value: 0)
    master.onEnd = { reason in
        recorded.with { $0.append(reason) }
        ended.signal()
    }
    try master.start()
    try #require(master.connected)
    let failed = try master.execute("fixture disconnect", timeout: 5)
    #expect(failed.code != 0)
    try #require(ended.wait(timeout: .now() + 5) == .success)
    let reasons = recorded.snapshot
    try #require(reasons.count == 1)
    #expect(reasons[0].retryable, "\(reasons[0].message)")
    #expect(!master.connected)
    #expect(throws: Failure.self) { try master.execute("echo already closed") }
}

@Test(.enabled(if: Lab.enabled)) func firstTrustAndReuse() throws {
    let lab = Lab()
    let first = try lab.master(true)
    defer { first.stop() }
    let requested = Guarded([Bool]())
    first.onPrompt = { prompt in
        requested.with { $0.append(prompt.confirmation) }
        return prompt.confirmation ? LoginReply(value: "yes") : nil
    }
    try first.start()
    #expect(requested.snapshot == [true])
    #expect(first.connected)
    let saved = try Data(contentsOf: first.knownHosts)
    #expect(!saved.isEmpty)
    first.stop()
    let next = try SSHMaster(
        identity: Identity(host: first.host, password: lab.read("password")), preferences: Preferences(),
        hostFile: first.knownHosts, client: first.helper)
    defer { next.stop() }
    next.onPrompt = { prompt in
        requested.with { $0.append(prompt.confirmation) }
        return nil
    }
    try next.start()
    #expect(next.connected)
    #expect(requested.snapshot == [true])
    #expect(try Data(contentsOf: first.knownHosts) == saved)
    #expect(try next.execute("echo trusted").text.clean == "trusted")
}

@Test(.enabled(if: Lab.enabled)) func preAuthNetworkLoss() throws {
    let lab = Lab()
    let saved = lab.dir.appendingPathComponent("not_trusted")
    let rejected = try Host(host: "127.0.0.1", port: lab.read("unavailable"), login: Login(user: "tester"))
    let master = try SSHMaster(
        identity: Identity(host: rejected, password: nil), preferences: Preferences(),
        hostFile: saved, client: URL(fileURLWithPath: ProcessInfo.processInfo.environment["XTP_HELPER"]!))
    defer { master.stop() }
    let prompted = Guarded(false)
    master.onPrompt = { _ in
        prompted.with { $0 = true }
        return nil
    }
    do {
        try master.start()
        Issue.record("An endpoint without a handshake was accepted")
    } catch let reason as SSHFailure {
        #expect(reason.retryable, "\(reason.message)")
        #expect(!reason.message.lowercased().contains("host key"))
    }
    #expect(!prompted.snapshot && !master.connected)
    #expect(!Files.fm.fileExists(atPath: saved.path))
}
