import Foundation
import Testing

@testable import XTermPro

private let labBinaries = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent(".build/lab")
private let haveZ = ["lrz", "lsz"].allSatisfy {
    Files.fm.isExecutableFile(atPath: labBinaries.appendingPathComponent($0).path)
}
@Test func zmodemStructures() throws {
    let vector = Array("123456789".utf8)
    #expect(ZFormat.checksum(vector) == [0x31, 0xc3])
    #expect(ZFormat.checksum(vector, wide: true) == [0x26, 0x39, 0xf4, 0xcb])
    for bad in [
        "/.secret\0" + "0", "../q\0" + "0", "..\0" + "1", "a/b\0" + "0", "a:b\0" + "0", "foo\0-1",
        "foo\0" + "4294967296",
    ] {
        #expect(throws: Failure.self) { try ZBatch.metadata(bad.utf8Data) }
    }
    let pipe = Pipe()
    let other = Pipe()
    let link = ZLink(
        input: pipe.fileHandleForReading.fileDescriptor, output: other.fileHandleForWriting.fileDescriptor, timeout: 1
    ) { false }
    let valid = ZFormat.header(.data, 600, binary: true)
    var corrupt = ZFormat.header(.ready)
    corrupt[10] = corrupt[10] == 49 ? 50 : 49
    try pipe.fileHandleForWriting.write(contentsOf: Data(valid + corrupt + ZFormat.header(.command)))
    #expect(try link.header().offset == 600)
    #expect(throws: Failure.self) { try link.header() }
    #expect(throws: Failure.self) { try link.header() }
}

@Test(.enabled(if: haveZ)) func zmodemRoundtrip() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let remote = root.appendingPathComponent("remote")
    let down = root.appendingPathComponent("download")
    try Files.ensure(remote)
    try Files.ensure(down)
    let name = "中文 test.bin"
    let path = root.appendingPathComponent(name)
    let empty = root.appendingPathComponent("empty.txt")
    let bytes = Data((0...262147).map { UInt8(truncatingIfNeeded: $0) })
    try bytes.write(to: path)
    try Data().write(to: empty)
    let job = ZBatch()
    job.timeout = 4
    func peer(_ cmd: String, _ args: [String]) -> Process {
        let p = Child.make(labBinaries.appendingPathComponent(cmd).path, args)
        p.currentDirectoryURL = remote
        return p
    }
    let files = try job.run(peer("lrz", ["-q", "-E", "-b"]), send: [path, empty])
    #expect(files == [name, "empty.txt"])
    #expect(try Data(contentsOf: remote.appendingPathComponent(name)) == bytes)
    #expect(try Data(contentsOf: remote.appendingPathComponent("empty.txt")).isEmpty)
    for n in files {
        let received = try job.run(peer("lsz", ["-b", "-q", "--", n]), receive: down, expected: n)
        #expect(received == [n])
        #expect(
            try Data(contentsOf: down.appendingPathComponent(n)) == Data(contentsOf: root.appendingPathComponent(n)))
    }
    try "existing".utf8Data.write(to: down.appendingPathComponent(name))
    #expect(throws: Failure.self) { try job.run(peer("lsz", ["-b", "-q", "--", name]), receive: down, expected: name) }
    #expect(try Data(contentsOf: down.appendingPathComponent(name)).string == "existing")
    try Files.fm.removeItem(at: down.appendingPathComponent(name))
    _ = try job.run(peer("lsz", ["-b", "-o", "-q", "--", name]), receive: down, expected: name)
    #expect(try Data(contentsOf: down.appendingPathComponent(name)) == bytes)
    let cancelled = ZBatch()
    cancelled.cancel()
    #expect(throws: CancellationError.self) { try cancelled.run(peer("lrz", ["-q", "-E", "-b"]), send: [path]) }
}

@Test(.enabled(if: Lab.enabled && haveZ && ProcessInfo.processInfo.environment["XTP_Z"] == "1"))
func zmodemSSHChannel() throws {
    let lab = Lab()
    let host = try Host(
        host: "127.0.0.1", port: lab.read("zport"), login: Login(user: "tester", method: .password, remember: true))
    let ssh = try SSHMaster(
        identity: Identity(host: host, password: lab.read("password")), preferences: Preferences(),
        hostFile: lab.dir.appendingPathComponent("zhost"),
        client: URL(fileURLWithPath: ProcessInfo.processInfo.environment["XTP_HELPER"]!))
    defer { ssh.stop() }
    try ssh.start()
    let dir = try temporary()
    defer { try? Files.fm.removeItem(at: dir) }
    let name = "通道 test.bin"
    let file = dir.appendingPathComponent(name)
    let bytes = Data((0...199999).map { UInt8(truncatingIfNeeded: $0) })
    try bytes.write(to: file)
    var rec = TransferRecord(
        hostID: host.id, title: "Z", direction: .upload, name: name, remote: "/" + name, local: file, zmodem: true)
    let site = RemoteSite(host: host, ssh: ssh)
    func transfer() throws -> TransferReport {
        try TransferEngine(
            site: site, request: rec, control: TransferControl(), verify: true, conflict: { _ in .cancel },
            progress: { _, _ in }
        ).perform()
    }
    func step(_ operation: String) throws -> TransferReport {
        do { return try transfer() } catch {
            throw Failure("\(operation) failed · \(error.localizedDescription)")
        }
    }
    let send = try step("SSH Zmodem upload")
    #expect(send.frameCheck && send.total == Int64(bytes.count))
    #expect(try Data(contentsOf: lab.dir.appendingPathComponent("zbinary/" + name)) == bytes)
    // The remote's protect mode must refuse replacement.
    try Data([0x11, 0x21]).write(to: file)
    do {
        _ = try transfer()
        Issue.record("A protected Zmodem target was overwritten")
    } catch {
        #expect(
            error.localizedDescription.hasPrefix(ZFormat.refused.localizedDescription), "\(error.localizedDescription)")
    }
    #expect(ssh.connected)
    #expect(try Data(contentsOf: lab.dir.appendingPathComponent("zbinary/" + name)) == bytes)
    try Files.fm.removeItem(at: file)
    rec.direction = .download
    let received = try step("SSH Zmodem download")
    #expect(received.frameCheck && received.total == Int64(bytes.count))
    #expect(try Data(contentsOf: file) == bytes)
}
