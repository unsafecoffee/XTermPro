import Foundation
import Testing

@testable import XTermPro

@Test func loginPasswordPromptScope() {
    var h = Host(host: "server", login: Login(user: "ops"))
    let text = "ops@server's password: "
    func prompt(_ value: String, _ kind: String = "") -> LoginPrompt {
        LoginPrompt(host: h, kind: kind, text: value)
    }
    #expect(prompt(text).isPassword)
    #expect(prompt(text).acceptsStoredSecret)
    #expect(!prompt(text, "none").isPassword)
    #expect(!prompt(text, "confirm").isPassword)
    #expect(!prompt(text, "unexpected").isPassword)
    for other in [
        "Password:", "Verification code:", "One-time password:", "other@server's password:",
        "Confirm (yes/no)?", "Enter passphrase for key '/key':", "OTP\nops@server's password:",
        "(ops@server) ops@server's password:",
    ] {
        #expect(!prompt(other).isPassword)
        #expect(!prompt(other).acceptsStoredSecret)
    }
    for method in [LoginMethod.challenge, .agent, .key] {
        h.login.method = method
        #expect(!prompt(text).isPassword)
        #expect(!prompt(text).acceptsStoredSecret)
    }
    let passphrase = prompt("Enter passphrase for key '/key':")
    #expect(!passphrase.isPassword && passphrase.acceptsStoredSecret)
    h.login.method = .password
    h.transport = .sftp
    #expect(prompt(text).isPassword)
}

@Test func rememberPasswordPreference() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let host = Host(host: "example.invalid", login: Login(user: "ops"))
    let identity = try store.resolve(host)
    let quick = try #require(LoginPasswordTarget(identity, in: store.data))
    #expect(!quick.checkedByDefault(store.prefs))
    #expect(store.saveHost(host, password: nil))
    let target = try #require(LoginPasswordTarget(identity, in: store.data))
    #expect(target.checkedByDefault(store.prefs))
    #expect(SettingsID.connection.keys.contains("rememberPassword"))
    #expect(SettingsID.connection.contains("默认记住密码") && SettingsID.connection.contains("remember password"))
    store.set("rememberPassword", "0")
    #expect(!target.checkedByDefault(Catalog(root: root).prefs))
    let value = "  " + UUID().uuidString + "  "
    #expect(store.saveLoginPassword(value, for: target))
    let persisted = Catalog(root: root)
    var saved = try #require(persisted.data.hosts[id: host.id])
    #expect(saved.login.remember)
    #expect(try persisted.resolve(saved).password == value)
    let disk = try Data(contentsOf: root.appendingPathComponent("Library.xtdata"))
    #expect(!disk.string.contains(value.clean))
    #expect(LoginPasswordTarget(try persisted.resolve(saved), in: persisted.data) == nil)
    saved.login.remember = false
    #expect(persisted.saveHost(saved, password: nil))
    #expect(Catalog(root: root).secrets[host.id] == nil)
}

@Test func sharedAndTemporaryPasswords() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let account = Credential(name: "Team", login: Login(user: "ops", method: .password))
    let first = Host(host: "one.invalid", credential: account.id)
    let second = Host(host: "two.invalid", credential: account.id)
    try #require(store.saveCredential(account, password: nil, makeDefault: true))
    try #require(store.saveHost(first, password: nil) && store.saveHost(second, password: nil))
    let target = try #require(LoginPasswordTarget(try store.resolve(first), in: store.data))
    #expect(!target.checkedByDefault(store.prefs))
    let value = UUID().uuidString
    #expect(store.saveLoginPassword(value, for: target))
    #expect(store.secrets[first.id] == nil && store.secrets[second.id] == nil)
    #expect(store.data.defaultCredential == account.id)
    #expect(try Catalog(root: root).resolve(second).password == value)
    let quick = try Host.quick("ops@one.invalid")
    let temp = try #require(LoginPasswordTarget(try store.resolve(quick), in: store.data))
    #expect(!temp.checkedByDefault(store.prefs))
    #expect(store.saveLoginPassword(UUID().uuidString, for: temp))
    #expect(store.data.hosts.count == 3 && store.data.hosts[id: quick.id]?.login.remember == true)
    #expect(store.secrets[quick.id] != store.secrets[account.id])
}

@Test func staleLoginMustNotReplaceCredentials() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    var host = Host(host: "example.invalid", login: Login(user: "ops"))
    try #require(store.saveHost(host, password: nil))
    let target = try #require(LoginPasswordTarget(try store.resolve(host), in: store.data))
    let candidate = UUID().uuidString
    host.login.user = "different"
    try #require(store.saveHost(host, password: nil))
    #expect(!store.saveLoginPassword(candidate, for: target))
    #expect(store.secrets[host.id] == nil)
    host.login.user = "ops"
    host.note = "keep this newer edit"
    try #require(store.saveHost(host, password: nil))
    try store.changeLock(old: "", new: UUID().uuidString)
    store.lock()
    #expect(!store.saveLoginPassword(candidate, for: target))
    #expect(store.secrets[host.id] == nil)
    try store.unlock("", biometric: true)
    #expect(store.saveLoginPassword(candidate, for: target))
    #expect(store.data.hosts[id: host.id]?.note == host.note)
    #expect(!store.saveLoginPassword(UUID().uuidString, for: target))
    #expect(store.secrets[host.id] == candidate)
    try #require(
        store.change { d, s in
            d.hosts.delete(host.id)
            s[host.id] = nil
        })
    #expect(!store.saveLoginPassword(candidate, for: target))
    #expect(store.data.hosts.isEmpty && store.secrets.entries.isEmpty)
}

@Test(.enabled(if: Lab.enabled)) func sshRemembersOnlyAfterLogin() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let lab = Lab()
    let reference = try lab.master()
    let secret = try lab.read("password")
    var host = reference.host
    host.login = Login(user: "tester")
    let store = Catalog(root: root)
    try #require(store.saveHost(host, password: nil))
    let initial = try store.resolve(host)
    let target = try #require(LoginPasswordTarget(initial, in: store.data))
    let knownHosts = root.appendingPathComponent("known_hosts")
    func connect(_ identity: Identity, _ reply: LoginReply?) throws -> String? {
        let master = try SSHMaster(
            identity: identity, preferences: store.prefs, hostFile: knownHosts, client: reference.helper)
        defer { master.stop() }
        master.onPrompt = { request in
            if request.confirmation { return LoginReply(value: "yes", remember: true) }
            #expect(request.isPassword)
            return reply
        }
        let result = try master.start()
        #expect(master.connected)
        return result
    }
    #expect(throws: CancellationError.self) { _ = try connect(initial, nil) }
    #expect(throws: SSHFailure.self) { _ = try connect(initial, LoginReply(value: UUID().uuidString, remember: true)) }
    #expect(try connect(initial, LoginReply(value: secret)) == nil)
    #expect(Catalog(root: root).secrets[host.id] == nil)
    let value = try #require(try connect(initial, LoginReply(value: secret, remember: true)))
    try #require(store.saveLoginPassword(value, for: target))
    let reopened = Catalog(root: root)
    let saved = try #require(reopened.data.hosts[id: host.id])
    // Decline any new password prompt. The login must now use the persisted credential.
    #expect(try connect(try reopened.resolve(saved), nil) == nil)
}

@Test(.enabled(if: Lab.enabled)) func rejectedPasswordDiscardedBeforeInteractiveFallback() throws {
    let lab = Lab()
    let reference = try lab.master()
    var host = reference.host
    host.login = Login(user: "otp", method: .password)
    let master = try SSHMaster(
        identity: Identity(host: host, password: nil), preferences: Preferences(),
        hostFile: reference.knownHosts, client: reference.helper)
    defer { master.stop() }
    let steps = Guarded([Bool]())
    master.onPrompt = { prompt in
        steps.with { $0.append(prompt.isPassword) }
        if prompt.isPassword { return LoginReply(value: UUID().uuidString, remember: true) }
        guard prompt.message.lowercased().contains("verification code") else { return nil }
        return try? LoginReply(value: lab.read("otp"))
    }
    let password = try master.start()
    #expect(master.connected)
    #expect(steps.snapshot == [true, false])
    #expect(password == nil)
}
