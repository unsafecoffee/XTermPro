import Foundation
import Testing

@testable import XTermPro

private struct ArchiveLab {
    let directory: URL
    let catalog: Catalog
    let journal: Journal
    let keyFile: URL
    let keyMarker = UUID().uuidString
    let privateMarker = UUID().uuidString
    let password = UUID().uuidString
    var peer: XTermPro.Host
    var ref: Credential
    init() throws {
        let root = try temporary()
        directory = root
        catalog = Catalog(root: root)
        keyFile = root.appendingPathComponent("synthetic-private")
        // A non-functional marker to test the handling of protected attachments.
        try Files.write(
            "-----BEGIN OPENSSH PRIVATE KEY-----\n\(keyMarker)\n-----END OPENSSH PRIVATE KEY-----".utf8Data, to: keyFile
        )
        ref = Credential(name: "Operators", login: Login(user: "ops", method: .password, remember: true))
        let folder = Folder(name: "East")
        peer = Host(name: "Web01", host: "web01.example.invalid", folder: folder.id, credential: ref.id, favorite: true)
        let k = Host(host: "key.example.invalid", login: Login(user: "key", method: .key, keyPath: keyFile.path))
        catalog.update {
            $0.folders = [folder]
            $0.preferences["theme"] = "light"
            $0.preferences["log.encrypt"] = "1"
        }
        _ = catalog.saveCredential(ref, password: privateMarker, makeDefault: true)
        _ = catalog.saveHost(peer, password: nil)
        _ = catalog.saveHost(k, password: nil)
        journal = Journal(catalog)
        let stream = LogStream(journal, peer, id: UUID())
        stream.record("output", "fixture-log-line\n", display: true)
        stream.stop()
        journal.remember("echo fixture history", host: peer)
        journal.queue.sync {}
    }
    func build(_ parts: Set<ArchivePart>, protect: Bool) throws -> URL {
        let files = parts.contains(.logs) ? journal.index() : []
        let item = try Snapshot.capture(
            catalog.data, secrets: catalog.secrets, parts: parts, history: journal.history, logCount: files.count,
            source: "Fixture")
        let dest = directory.appendingPathComponent(UUID().uuidString + ".xtp")
        try ArchiveFile.write(
            item, logs: files, logKey: journal.key, protection: protect ? .password(password) : .plain, url: dest)
        return dest
    }
}
@Test func portableSnapshot() throws {
    let lab = try ArchiveLab()
    defer { try? Files.fm.removeItem(at: lab.directory) }
    let url = try lab.build(ArchivePart.portable, protect: false)
    let raw = try Data(contentsOf: url)
    #expect(!raw.string.contains(lab.keyMarker))
    #expect(!raw.string.contains(lab.keyFile.path))
    #expect(!raw.string.contains(lab.privateMarker))
    #expect(!raw.string.contains("fixture-log-line"))
    #expect(!raw.string.contains("fixture history"))
    let device = try Data(contentsOf: lab.directory.appendingPathComponent(".device"))
    #expect(!raw.string.contains(device.base64EncodedString()))
    let read = try ArchiveReader(url: url, protection: .plain)
    #expect(read.snapshot.library.hosts.count == 2)
    #expect(read.snapshot.keys == nil && read.snapshot.passwords == nil)
    let plan = try RestorePlan.prepare(
        read.snapshot, parts: read.snapshot.sections, policy: .replace, current: Library(), secrets: Secrets(),
        history: [], root: lab.directory)
    let h = try #require(plan.library.hosts[id: lab.peer.id])
    #expect(throws: Failure.self) { _ = try plan.library.resolved(h) }
    #expect(plan.library.preferences["theme"] == "light")
    let keyHost = try #require(plan.library.hosts.first(where: { $0.login.method == .key }))
    #expect(plan.library.incomplete(keyHost))
    #expect(throws: Failure.self) { _ = try plan.library.resolved(keyHost) }
    let sameMachine = try RestorePlan.prepare(
        read.snapshot, parts: read.snapshot.sections, policy: .replace, current: lab.catalog.data,
        secrets: lab.catalog.secrets, history: [], root: lab.directory)
    #expect(sameMachine.library.hosts[id: keyHost.id]?.login.keyPath == lab.keyFile.path)
    #expect(throws: Failure.self) { _ = try lab.build([.credentials], protect: false) }
    #expect(throws: Failure.self) { _ = try lab.build([.keys], protect: false) }
}
@Test func restoreCrossDevice() throws {
    let lab = try ArchiveLab()
    let dest = try temporary()
    defer {
        try? Files.fm.removeItem(at: lab.directory)
        try? Files.fm.removeItem(at: dest)
    }
    let url = try lab.build(Set(ArchivePart.allCases), protect: true)
    let raw = try Data(contentsOf: url)
    #expect(!raw.string.contains(lab.keyMarker) && !raw.string.contains(lab.privateMarker))
    let peer = Catalog(root: dest)
    let j = Journal(peer)
    let before = peer.data
    #expect(throws: Failure.self) { _ = try ArchiveReader(url: url, protection: .password("wrong")) }
    #expect(peer.data == before)
    let reader = try ArchiveReader(url: url, protection: .password(lab.password))
    let tx = ArchiveTransaction(
        catalog: peer, journal: j, archive: reader, sections: reader.snapshot.sections, policy: .replace,
        baseline: before.revision)
    let result = try tx.perform()
    #expect(result.entries == 2 && result.files == 1)
    #expect(Files.fm.fileExists(atPath: result.recovery.path))
    let current = Catalog(root: dest)
    let cloned = try #require(current.data.hosts[id: lab.peer.id])
    #expect(cloned.favorite)
    #expect(try current.resolve(cloned).password == lab.privateMarker)
    let key = try #require(current.data.hosts.first { $0.login.method == .key })
    #expect(key.login.keyPath.hasPrefix(dest.path + "/Identities/"))
    #expect(try String(contentsOfFile: key.login.keyPath, encoding: .utf8).contains(lab.keyMarker))
    #expect(j.history.first?.command == "echo fixture history")
    #expect(j.key != lab.journal.key)
    let log = try #require(j.index().first)
    #expect(try LogCodec.events(log, key: j.key).first?.value == "fixture-log-line")
    #expect(throws: Failure.self) { _ = try tx.perform() }
    let rollback = try ArchiveReader(url: result.recovery, protection: .device(current.secrets.logKey))
    #expect(rollback.snapshot.library.hosts.isEmpty)
}
@Test func rejectIncompleteArchive() throws {
    let lab = try ArchiveLab()
    defer { try? Files.fm.removeItem(at: lab.directory) }
    let url = try lab.build([.sessions, .logs], protect: true)
    var bytes = try Data(contentsOf: url)
    bytes.removeLast(3)
    try bytes.write(to: url)
    let reader = try ArchiveReader(url: url, protection: .password(lab.password))
    let before = lab.catalog.data
    let job = ArchiveTransaction(
        catalog: lab.catalog, journal: lab.journal, archive: reader, sections: reader.snapshot.sections,
        policy: .replace, baseline: before.revision)
    #expect(throws: (any Error).self) { _ = try job.perform() }
    #expect(before == lab.catalog.data)
    #expect(lab.journal.index().count == 1)
}
@Test func backupPolicySchedule() throws {
    var prefs = Preferences()
    let cal = Calendar(identifier: .gregorian)
    var d = DateComponents()
    d.year = 2026
    d.month = 2
    d.day = 28
    d.hour = 22
    d.minute = 20
    let instant = try #require(cal.date(from: d))
    prefs["backup.frequency"] = "monthly"
    prefs["backup.day"] = "31"
    prefs["backup.time"] = "22:30"
    #expect(Timetable.slot(prefs, at: instant, cal: cal) == nil)
    prefs["backup.time"] = "22:00"
    #expect(Timetable.slot(prefs, at: instant, cal: cal) != nil)
    prefs["backup.frequency"] = "weekly"
    prefs["backup.weekday"] = "1"
    #expect(Timetable.slot(prefs, at: instant, cal: cal) == nil)
    prefs["backup.weekday"] = "7"
    #expect(Timetable.slot(prefs, at: instant, cal: cal) != nil)
}
