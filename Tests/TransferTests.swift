import Foundation
import Testing

@testable import XTermPro

private func verifyTransfers(site: RemoteSite, label: String, scp: Bool = false) throws {
    let lab = Lab()
    let doc = try temporary()
    defer { try? Files.fm.removeItem(at: doc) }
    let remote = lab.dir.appendingPathComponent("remote")
    let payload = Data(repeating: 0x4A, count: 320237)
    let prior = Data("Keep this version".utf8)
    let source = doc.appendingPathComponent("source \(label).dat")
    try payload.write(to: source)
    let destination = remote.appendingPathComponent("upload-\(label).dat")
    try prior.write(to: destination)
    let req = TransferRecord(
        hostID: site.host.id, title: label, direction: .upload, name: source.lastPathComponent,
        remote: "/" + destination.lastPathComponent, local: source, scp: scp)
    let temp = remote.appendingPathComponent(".xtp-" + req.id.uuidString + "-0.part")
    var job = TransferEngine(
        site: site, request: req, control: TransferControl(), verify: true, conflict: { _ in .skip },
        progress: { _, _ in })
    let skipped = try job.perform()
    #expect(skipped.skipped == 1 && skipped.files == 0)
    #expect(try Data(contentsOf: destination) == prior)
    job.conflict = { _ in .replace }
    if !scp {
        // A wrong resume prefix must make verification fail, preserving the original.
        try Data(repeating: 0x5a, count: 70017).write(to: temp)
        #expect(throws: (any Error).self) { _ = try job.perform() }
        #expect(try Data(contentsOf: destination) == prior)
        try payload.prefix(70017).write(to: temp)
    }
    let sent = try job.perform()
    #expect(sent.files == 1 && sent.verified == 1 && sent.total == Int64(payload.count))
    #expect(try Data(contentsOf: destination) == payload)
    #expect(!Files.fm.fileExists(atPath: temp.path))
    let output = doc.appendingPathComponent("回读 文件.dat")
    var get = req
    get.id = UUID()
    get.local = output
    get.direction = .download
    let partial = doc.appendingPathComponent(".xtp-" + get.id.uuidString + "-0.part")
    if !scp { try payload.prefix(70017).write(to: partial) }
    var download = TransferEngine(
        site: site, request: get, control: TransferControl(), verify: true, conflict: { _ in .replace },
        progress: { _, _ in })
    let got = try download.perform()
    #expect(got.verified == 1)
    #expect(try Data(contentsOf: output) == payload)
    download.conflict = { _ in .rename }
    let dupe = try download.perform()
    #expect(dupe.finalPath != output.path)
    #expect(try Data(contentsOf: URL(fileURLWithPath: dupe.finalPath)) == payload)
    #expect(try Data(contentsOf: output) == payload)
    download.control.cancel()
    #expect(throws: CancellationError.self) { _ = try download.perform() }
}
@Test(.enabled(if: Lab.enabled)) func safeSFTPReplacement() throws {
    let master = try Lab().master()
    defer { master.stop() }
    try master.start()
    try verifyTransfers(site: RemoteSite(host: master.host, ssh: master), label: "sftp")
}
@Test(.enabled(if: Lab.enabled)) func safeFTPReplacement() throws {
    let lab = Lab()
    let h = try Host(host: "127.0.0.1", port: lab.read("ftp"), transport: .ftp, login: Login(user: "tester"))
    try verifyTransfers(site: RemoteSite(host: h, ssh: nil, ftpPassword: try lab.read("password")), label: "ftp")
}
@Test(.enabled(if: Lab.enabled)) func scpFiles() throws {
    let master = try Lab().master()
    defer { master.stop() }
    try master.start()
    try verifyTransfers(site: RemoteSite(host: master.host, ssh: master), label: "scp", scp: true)
}
@Test(.enabled(if: Lab.enabled)) func transferFolders() throws {
    let master = try Lab().master()
    defer { master.stop() }
    try master.start()
    let dir = try temporary()
    defer { try? Files.fm.removeItem(at: dir) }
    let site = RemoteSite(host: master.host, ssh: master)
    let top = dir.appendingPathComponent("树")
    try Files.write(Data(), to: top.appendingPathComponent("sub/empty"))
    try Files.write(Data([10, 20, 30]), to: top.appendingPathComponent("sub/content"))
    let send = TransferRecord(
        hostID: site.host.id, title: "folders", direction: .upload, name: "树", remote: "/trees", local: top)
    var get = send
    get.direction = .download
    get.local = dir.appendingPathComponent("read")
    for rec in [send, get] {
        let job = TransferEngine(
            site: site, request: rec, control: TransferControl(), verify: true, conflict: { _ in .cancel },
            progress: { _, _ in })
        let outcome = try job.perform()
        #expect(outcome.verified == 2)
    }
    #expect(try Data(contentsOf: get.local.appendingPathComponent("sub/content")) == Data([10, 20, 30]))
    #expect(try Data(contentsOf: get.local.appendingPathComponent("sub/empty")).isEmpty)
}
@Test func hostTreeAndBulkEdit() throws {
    var lib = Library()
    var values = Secrets()
    let folder = Folder(name: "中心")
    let child = Folder(name: "华东", parent: folder.id)
    lib.folders = [folder, child]
    lib.hosts = (1...500).map { n in
        Host(
            name: "Web-\(n)", host: "db\(n).example.invalid", folder: folder.id,
            login: Login(user: "user-\(n)", remember: true), note: "Room \(n)", tags: "rack\(n)")
    }
    let before = lib.hosts
    #expect(lib.tree(.all, filter: "", folded: [folder.id]).count == 1)
    #expect(lib.tree(.all, filter: "RACK500 db500", folded: [folder.id]).count == 1)
    let ids = Set(lib.hosts.prefix(3).map(\.id))
    for id in ids { values[id] = "test-only" }
    try lib.bulk(ids, changes: ["folder"], item: Host(folder: child.id), secrets: &values)
    #expect(lib.hosts.filter { $0.folder == child.id }.count == 3)
    #expect(lib.hosts.map(\.host) == before.map(\.host))
    #expect(lib.hosts.map(\.login) == before.map(\.login))
    #expect(values.entries.count == 3)
    #expect(throws: Failure.self) { try lib.relocate([folder.id], to: child.id) }
    try lib.validate()
}

@Test(.enabled(if: Lab.enabled)) func editAndConflict() throws {
    let master = try Lab().master()
    defer { master.stop() }
    try master.start()
    let fs = try SFTP(master)
    defer { fs.close() }
    let cache = try temporary()
    defer { try? Files.fm.removeItem(at: cache) }
    let source = Lab().dir.appendingPathComponent("remote/editor.txt")
    let original = "中文\nfirst\n".utf8Data
    let replacement = "中文\nsecond\n".utf8Data
    let other = "other user saved something\n".utf8Data
    try original.write(to: source)
    let entry = try #require(try fs.stat("/editor.txt"))
    let base = try RemoteText.read(fs, entry.path, cache: cache)
    #expect(base == original)
    let diff = try RemoteText.diff(base, replacement, cache)
    #expect(diff.contains("+second") && diff.contains("-first"))
    let backup = try #require(
        try RemoteText.replace(fs, entry, expected: base, updated: replacement, cache: cache, backup: true))
    #expect(try RemoteText.read(fs, backup, cache: cache) == base)
    #expect(try Data(contentsOf: source) == replacement)
    try other.write(to: source)
    #expect(throws: Failure.self) {
        _ = try RemoteText.replace(fs, entry, expected: replacement, updated: base, cache: cache, backup: true)
    }
    #expect(try Data(contentsOf: source) == other)
    #expect(throws: Failure.self) {
        _ = try RemoteText.replace(fs, entry, expected: other, updated: Data([0, 1]), cache: cache, backup: true)
    }
    #expect(try Data(contentsOf: source) == other)
}
