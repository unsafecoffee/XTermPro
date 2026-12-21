import Foundation
import Testing

@testable import XTermPro

func temporary() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("xtp-tests-\(UUID())")
    try Files.ensure(url)
    return url
}
@Test func quickConnect() throws {
    let a = try Host.quick("ops@192.0.2.1:2222")
    #expect(a.login.user == "ops")
    #expect(a.port == "2222")
    #expect(try Host.quick("ops@[::1]:22").address == "ops@[::1]:22")
    #expect(try Host.quick("my-alias").port.isEmpty)
    for bad in [
        "-Ffoo", "-oProxyCommand=bad", "a:b:c", "host:0", "host:65536", "host:", "@host", "-bad@host", "user@a b",
        "host;false", "a\nb", "host:25\nxxx",
    ] {
        #expect(throws: (any Error).self) { try Host.quick(bad) }
    }
}
@Test func capacity() throws {
    var d = Library()
    let f = Folder(name: "Main")
    let sub = Folder(name: "Sub", parent: f.id)
    d.folders = [f, sub]
    d.hosts = (1...500).map {
        Host(
            name: "Web-\($0)", host: "web-\($0).example.invalid", folder: sub.id, note: "Room-\($0)", tags: "rack\($0)")
    }
    try d.validate()
    #expect(d.descendants(f.id).count == 2)
    #expect(d.hosts.filter { $0.searchIndex.containsText("Rack500") }.count == 1)
    let roundtrip = try JSONDecoder().decode(Library.self, from: Files.encoded(d))
    #expect(roundtrip.hosts == d.hosts)
    d.folders[0].parent = sub.id
    #expect(throws: Failure.self) { try d.validate() }
}
@Test func sharedSecrets() throws {
    let dir = try temporary()
    defer { try? Files.fm.removeItem(at: dir) }
    let catalog = Catalog(root: dir)
    let secret = UUID().uuidString
    var shared = Credential(name: "Shared")
    shared.login = Login(user: "user", method: .password, remember: true)
    let web = Host(host: "web", credential: shared.id)
    #expect(catalog.saveCredential(shared, password: secret, makeDefault: true))
    #expect(catalog.saveHost(web, password: nil))
    let raw = try Data(contentsOf: dir.appendingPathComponent("Library.xtdata"))
    #expect(!raw.string.contains(secret))
    let p = try Catalog(root: dir).resolve(web)
    #expect(p.password == secret)
    try catalog.changeMaster(old: "", new: "demo-pass")
    #expect(!Files.fm.fileExists(atPath: dir.appendingPathComponent(".device").path))
    let other = Catalog(root: dir)
    #expect(other.needsUnlock)
    #expect(throws: Failure.self) { try other.unlock("invalid") }
    try other.unlock("demo-pass")
    #expect(try other.resolve(web).password == secret)
    try other.changeMaster(old: "demo-pass", new: "")
    try other.changeLock(old: "", new: "test")
    other.lock()
    #expect(throws: Failure.self) { try other.resolve(web) }
    try other.unlock("test")
    #expect(other.saveCredential(shared, password: "updated", makeDefault: true))
    #expect(try other.resolve(web).password == "updated")
}
@Test func commandsAndSelection() {
    let cmd = Snippet(name: "Test", command: "echo \u{24}{arg} \u{24}{IP}")
    #expect(cmd.expand(["arg": "a'b"], host: Host(host: "test")) == "echo 'a'\\''b' 'test'")
    let a = EndpointToken(id: UUID(), generation: UUID())
    let b = EndpointToken(id: UUID(), generation: UUID())
    #expect(TargetSnapshot([a]).valid(against: [b, a]))
    #expect(!TargetSnapshot([a, b]).valid(against: [b, EndpointToken(id: a.id, generation: UUID())]))
    #expect(CommandCheck.hit("df -h", prefs: Preferences()) == nil)
    #expect(CommandCheck.hit("sudo reboot", prefs: Preferences()) != nil)
    #expect(CommandCheck.sensitive("TOKEN=demo", Preferences()))
    #expect(!CommandCheck.validText("\u{1b}[31m"))
}
