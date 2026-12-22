import AppKit
import Testing

@testable import XTermPro

private func account(_ user: String = "ops", _ networks: [String] = []) throws -> Credential {
    Credential(
        name: "Team", login: Login(user: user, method: .password, remember: true),
        networks: networks.isEmpty ? nil : try networks.map(CredentialNetwork.init))
}

@Test func sharedCredentialQuickConnectIsOptional() throws {
    var library = Library()
    let automatic = QuickLogin.automatic
    func noQuestion(_: XTermPro.Host, _: Credential) -> Bool? {
        Issue.record("Unexpected credential prompt")
        return nil
    }
    let input = "ops@example.invalid:2022"
    let plain = try #require(try automatic.prepare(input, in: library, confirm: noQuestion))
    #expect(plain.credential == nil && plain.address == input)
    let saved = try account()
    library.credentials = [saved]
    #expect(try automatic.prepare(input, in: library, confirm: noQuestion)?.credential == nil)
    library.defaultCredential = saved.id
    #expect(try QuickLogin.manual.prepare(input, in: library, confirm: noQuestion)?.credential == nil)
    #expect(try automatic.prepare("other@example.invalid", in: library, confirm: noQuestion)?.credential == nil)
    #expect(try automatic.prepare("OPS@example.invalid", in: library, confirm: noQuestion)?.credential == nil)
    for value in [input, "example.invalid", "192.0.2.123:22"] {
        let linked = try #require(try automatic.prepare(value, in: library) { _, ref in ref == saved })
        #expect(linked.credential == saved.id)
        #expect(try library.resolved(linked).login.user == "ops")
        #expect(try automatic.prepare(value, in: library) { _, _ in nil } == nil)
        #expect(try automatic.prepare(value, in: library) { _, _ in false }?.credential == nil)
    }
    let explicit = QuickLogin.shared(saved.id)
    #expect(try explicit.prepare(input, in: library, confirm: noQuestion)?.credential == saved.id)
    #expect(throws: Failure.self) { _ = try explicit.prepare("guest@host", in: library, confirm: noQuestion) }
    library.credentials = []
    #expect(throws: Failure.self) { _ = try explicit.prepare(input, in: library, confirm: noQuestion) }
}

@Test func sharedCredentialAddressBoundaries() throws {
    for value in [
        "", "example.invalid", "10.1.1", "10.0.0.1/24", "192.0.2.0/33", "0.0.0.0/0", "192.0.2.1:22",
        "2001:db8::/129", "192.0.2.0/24/2", "10.0.0.0/-1", "::1\u{0}more", "10.0.0.0/+8", "192.0.2.010",
        "::ffff:192.0.2.02",
    ] {
        #expect(throws: Failure.self) { _ = try CredentialNetwork(value) }
    }
    #expect(try CredentialNetwork.parseList("  ") == nil)
    #expect(throws: Failure.self) { _ = try CredentialNetwork.parseList(" , ，") }
    #expect(
        try CredentialNetwork.parseList("192.0.2.128/25， ::1, 192.0.2.2")?.map(\.description)
            == ["192.0.2.128/25", "::1", "192.0.2.2"])
    let ipv4 = try CredentialNetwork("192.0.2.128/25")
    let ipv6 = try CredentialNetwork("2001:db8:0:1:8000::/65")
    for (network, inside, outside) in [
        (ipv4, "192.0.2.255", "192.0.2.127"),
        (ipv6, "2001:db8:0:1:feff::5", "2001:db8:0:1:7fff::1"),
        (try CredentialNetwork("192.0.2.21"), "192.0.2.21", "192.0.2.22"),
        (try CredentialNetwork("::1"), "::1", "::2"),
    ] {
        let address = try #require(CredentialNetwork.address(inside))
        let other = try #require(CredentialNetwork.address(outside))
        #expect(network.contains(address))
        #expect(!network.contains(other))
        #expect(try JSONDecoder().decode(CredentialNetwork.self, from: JSONEncoder().encode(network)) == network)
    }
    #expect(try CredentialNetwork("192.0.2.9/32") == CredentialNetwork("192.0.2.9"))
    #expect(try CredentialNetwork("2001:db8::/32") == CredentialNetwork("2001:0db8:0::/32"))
}

@Test func sharedCredentialNarrowestRuleWins() throws {
    let global = try account("root")
    let outer = try account("root", ["192.0.2.0/24"])
    let inner = try account("admin", ["192.0.2.128/25", "2001:db8::/32"])
    var library = Library()
    library.credentials = [inner, global, outer]
    library.defaultCredential = global.id
    try library.validate()
    func suggestion(_ target: String) throws -> UUID? {
        library.suggestedCredential(for: try .quick(target))?.id
    }
    #expect(try suggestion("root@192.0.2.1:1234") == outer.id)
    #expect(try suggestion("192.0.2.127") == outer.id)
    #expect(try suggestion("192.0.2.128") == inner.id)
    #expect(try suggestion("root@192.0.2.128") == nil)
    #expect(try suggestion("admin@[2001:db8::1]:22") == inner.id)
    #expect(try suggestion("::ffff:192.0.2.4") == global.id)
    #expect(try suggestion("alias") == global.id)
    #expect(library.suggestedCredential(for: Host(host: "192.0.2.5", transport: .ftp)) == nil)
    #expect(library.suggestedCredential(for: Host(host: "192.0.2.5", transport: .sftp)) == outer)
    #expect(library.suggestedCredential(for: Host(host: "[2001:db8::42]")) == inner)
    library.defaultCredential = outer.id
    for host in ["192.0.3.1", "alias", "192.0.2.1.invalid", "192.0.2.01", "192.0.2.1.", "2001:db9::2"] {
        #expect(try suggestion(host) == nil, "Unexpected match for \(host)")
    }
    let linked = try QuickLogin.automatic.prepare("admin@192.0.2.150", in: library) { _, _ in nil }
    #expect(linked?.credential == inner.id)
    library.credentials.reverse()
    #expect(try suggestion("192.0.2.128") == inner.id)
    library.credentials.append(try account("duplicate", ["192.0.2.128/25"]))
    #expect(throws: Failure.self) { try library.validate() }
}

@Test func sharedCredentialDefaultsLeaveSavedHostsAlone() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let shared = try account("ops", ["192.0.2.0/24"])
    let other = try account("another")
    let password = UUID().uuidString
    let individual = UUID().uuidString
    let existing = Host(host: "192.0.2.10", login: shared.login)
    try #require(store.saveHost(existing, password: individual))
    try #require(store.saveCredential(shared, password: password, makeDefault: false))
    try #require(store.saveCredential(other, password: UUID().uuidString, makeDefault: true))
    try #require(store.toggleDefaultCredential(shared.id))
    let reopened = Catalog(root: root)
    #expect(reopened.data.defaultCredential == shared.id)
    #expect(reopened.data.hosts == [existing])
    #expect(try reopened.resolve(existing).password == individual)
    #expect(try reopened.resolve(Host(host: "192.0.2.12", credential: shared.id)).password == password)
    let snapshot = try Snapshot.capture(
        reopened.data, secrets: reopened.secrets, parts: [.credentials], history: [], source: "Tests")
    let restored = try RestorePlan.prepare(
        snapshot, parts: [.credentials], policy: .replace, current: Library(),
        secrets: Secrets(), history: [], root: root)
    #expect(restored.library.suggestedCredential(for: existing) == shared)
    #expect(restored.secrets[shared.id] == password)
    let legacy = try JSONEncoder().encode(other)
    #expect(!legacy.string.contains("networks"))
    #expect(try JSONDecoder().decode(Credential.self, from: legacy) == other)
    try #require(reopened.toggleDefaultCredential(shared.id))
    #expect(reopened.data.defaultCredential == nil)
    #expect(!reopened.toggleDefaultCredential(UUID()))
    #expect(reopened.data.defaultCredential == nil)
    let disk = try Data(contentsOf: root.appendingPathComponent("Library.xtdata"))
    #expect(!disk.string.contains(password) && !disk.string.contains(individual))
}

@Test @MainActor func sharedCredentialNewFormRespectsIndividualLogins() throws {
    let root = try temporary()
    let store = Catalog(root: root)
    let studio = Studio(store: store)
    let desk = Desk(studio)
    defer {
        studio.journal.queue.sync {}
        try? Files.fm.removeItem(at: root)
    }
    let host = Host(host: "192.0.2.7")
    let form = HostEditor(desk: desk, store: store, item: host, suggestLogin: true)
    #expect(!form.showCredentials && form.credentialID == nil)
    let shared = try account("ops", ["192.0.2.0/24"])
    try #require(store.saveCredential(shared, password: UUID().uuidString, makeDefault: false))
    #expect(form.showCredentials && form.credentialID == shared.id)
    #expect(HostEditor(desk: desk, store: store, item: host).credentialID == nil)
    #expect(HostEditor(desk: desk, store: store, item: host, suggestLogin: true, password: "test").credentialID == nil)
    for login in [Login(user: "personal"), Login(method: .key), Login(remember: true)] {
        var individual = host
        individual.login = login
        #expect(HostEditor(desk: desk, store: store, item: individual, suggestLogin: true).credentialID == nil)
    }
    var missing = host
    missing.credential = UUID()
    try #require(store.update { $0.credentials.removeAll() })
    let broken = HostEditor(desk: desk, store: store, item: missing)
    #expect(broken.showCredentials && broken.credentialID == missing.credential && broken.ref == nil)
}

@Test func sharedCredentialPromptsExcludeChallengesAndStaleChoices() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let host = Host(host: "192.0.2.5", login: Login(user: "ops"))
    func user(_ text: String, kind: String = "") -> String? {
        LoginPrompt(host: host, kind: kind, text: text).passwordUser
    }
    let prompt = "ops@192.0.2.5's password:"
    #expect(user(prompt) == "ops")
    #expect(user(prompt, kind: "confirm") == nil && user(prompt, kind: "none") == nil)
    #expect(user("ops@192.0.2.6's password:") == nil)
    #expect(user("fake@192.0.2.5's password:") == nil)
    #expect(user("OTP:") == nil && user("Password:") == nil)
    #expect(store.passwordChoices(user: "ops", linked: nil, allowSwitch: true).isEmpty)
    let a = try account()
    let b = try account("other")
    let unused = Credential(name: "No password", login: Login(user: "ops", method: .password))
    let key = Credential(
        name: "Key", login: Login(user: "ops", method: .key, keyPath: "/tmp/test-only", remember: true))
    for credential in [a, b, unused, key] {
        try #require(store.saveCredential(credential, password: "fixture", makeDefault: false))
    }
    #expect(store.passwordChoices(user: "ops", linked: nil, allowSwitch: false) == [a])
    #expect(store.passwordChoices(user: "ops", linked: a.id, allowSwitch: true) == [b])
    #expect(store.passwordAction(b, user: "ops", linked: nil, allowSwitch: false) == nil)
    guard case .reply(let reply) = store.passwordAction(a, user: "ops", linked: nil, allowSwitch: true) else {
        Issue.record("Missing shared password reply")
        return
    }
    #expect(reply.value == "fixture" && !reply.remember)
    guard case .reconnect(let selected) = store.passwordAction(b, user: "ops", linked: nil, allowSwitch: true) else {
        Issue.record("Switching users must restart authentication")
        return
    }
    #expect(selected == b)
    try #require(store.update { $0.credentials.delete(a.id) })
    #expect(store.passwordAction(a, user: "ops", linked: nil, allowSwitch: true) == nil)
    try store.changeLock(old: "", new: UUID().uuidString)
    store.lock()
    #expect(store.passwordChoices(user: "ops", linked: nil, allowSwitch: true).isEmpty)
    #expect(store.passwordAction(b, user: "ops", linked: nil, allowSwitch: true) == nil)
}

@Test @MainActor func sharedCredentialPickerKeepsManualEntrySeparate() throws {
    _ = NSApplication.shared
    let alert = NSAlert()
    alert.addButton(withTitle: L("确定", "OK"))
    alert.showsSuppressionButton = true
    alert.suppressionButton?.state = .on
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 358, height: 27))
    let first = try account()
    let second = try account()
    let other = try account("admin")
    let box = PasswordChoiceView(alert: alert, field: field, user: "ops", choices: [first, second, other])
    alert.accessoryView = box
    #expect(box.selected == nil && !field.isHidden)
    #expect(box.picker.numberOfItems == 4)
    field.stringValue = "temporary test value"
    box.picker.selectItem(at: 2)
    #expect(box.picker.sendAction(box.picker.action, to: box.picker.target))
    #expect(box.selected == second && field.isHidden && field.stringValue.isEmpty)
    #expect(alert.suppressionButton?.state == .off && alert.suppressionButton?.isEnabled == false)
    box.picker.selectItem(at: 3)
    #expect(box.picker.sendAction(box.picker.action, to: box.picker.target))
    #expect(box.selected == other && alert.buttons.first?.title == L("重新连接", "Reconnect"))
    box.picker.selectItem(at: 0)
    #expect(box.picker.sendAction(box.picker.action, to: box.picker.target))
    #expect(box.selected == nil && !field.isHidden && field.stringValue.isEmpty)
    #expect(alert.suppressionButton?.state == .on && alert.suppressionButton?.isEnabled == true)
}

@Test(.enabled(if: Lab.enabled))
@MainActor func sharedCredentialRealSSHDifferentLoginPaths() async throws {
    let root = try temporary()
    let store = Catalog(root: root)
    let studio = Studio(store: store)
    let desk = Desk(studio)
    studio.windows = [desk]
    defer {
        for tab in desk.tabs { tab.shutdown() }
        studio.windows.removeAll()
        studio.journal.queue.sync {}
        try? Files.fm.removeItem(at: root)
    }
    let lab = Lab()
    let reference = try lab.master()
    let id = try account("tester", ["127.0.0.1"])
    try #require(try store.saveCredential(id, password: lab.read("password"), makeDefault: false))
    let port = try lab.read("port")
    let endpoint = "127.0.0.1:\(port)"
    let auto = try #require(try QuickLogin.automatic.prepare("tester@" + endpoint, in: store.data) { _, _ in nil })
    #expect(auto.credential == id.id)
    let manual = try Host.quick("tester@" + endpoint)
    let different = try Host.quick("previous@" + endpoint)
    try #require(store.saveHost(manual, password: nil) && store.saveHost(different, password: nil))
    for original in [auto, manual, different] {
        var prompts = [String]()
        var attempts = [String]()
        let tab = desk.open(original, start: false)
        tab.start(
            ask: { prompt, _, catalog, canSwitch in
                guard let user = prompt.passwordUser, canSwitch else {
                    Issue.record("Unexpected authentication question")
                    return nil
                }
                prompts.append(user)
                return catalog.passwordAction(id, user: user, linked: prompt.host.credential, allowSwitch: canSwitch)
            },
            makeMaster: { identity, prefs in
                attempts.append(identity.host.login.user)
                return try SSHMaster(
                    identity: identity, preferences: prefs, hostFile: reference.knownHosts, client: reference.helper)
            })
        for _ in 0..<400 {
            if tab.live || !tab.state.live { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(tab.live, "Expected authenticated test session")
        #expect(attempts == (original.id == different.id ? ["previous", "tester"] : ["tester"]))
        #expect(prompts == (original.id == auto.id ? [] : [original.login.user]))
        #expect(tab.resolved?.login.user == "tester")
        #expect(tab.host == original)
        #expect(store.secrets[original.id] == nil)
        #expect(store.data.hosts == [manual, different])
        tab.shutdown()
    }
    #expect(Catalog(root: root).data.hosts == [manual, different])
}
