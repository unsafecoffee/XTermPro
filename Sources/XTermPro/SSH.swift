import Bridge
import Darwin
import Foundation

struct LoginPrompt {
    let host: Host
    let message: String
    let confirmation: Bool
    let passwordUser: String?
    var isPassword: Bool { passwordUser != nil }
    let acceptsStoredSecret: Bool

    init(host: Host, kind: String, text: String) {
        self.host = host
        message = text.clean
        confirmation = kind == "confirm" || text.contains("(yes/no")
        let secret = !confirmation && kind.isEmpty
        passwordUser = secret && host.transport.usesSSH && [.password, .automatic].contains(host.login.method)
            ? Self.passwordPrompt(message, host: host) : nil
        acceptsStoredSecret =
            passwordUser != nil
            || (secret && host.login.method == .key && text.hasPrefix("Enter passphrase for key "))
    }

    private static func passwordPrompt(_ message: String, host: Host) -> String? {
        // Only the standard OpenSSH user@host prompt is eligible. In particular,
        // never treat an arbitrary keyboard-interactive challenge as a password.
        let suffix = "'s password:"
        guard message.hasSuffix(suffix), message.isLine else { return nil }
        let address = message.dropLast(suffix.count)
        guard let at = address.lastIndex(of: "@"), !address.contains(where: \.isWhitespace),
            at != address.startIndex, address.index(after: at) != address.endIndex
        else { return nil }
        let user = String(address[..<at])
        guard host.login.user.isEmpty || user == host.login.user else { return nil }
        if let ip = CredentialNetwork.address(host.host) {
            // OpenSSH configuration can redirect even a literal Host. Never reuse a password for a different IP.
            let destination = String(address[address.index(after: at)...])
            guard CredentialNetwork.address(destination) == ip else { return nil }
        }
        return user
    }
}
struct LoginReply {
    let value: String
    var remember = false
}
struct SSHFailure: LocalizedError {
    var message: String
    var retryable: Bool
    var errorDescription: String? { message }
    init(_ message: String) {
        let cleaned = Sanitize.text(message).clean
        let detail = cleaned.lowercased()
        let keyError = [
            "host key verification failed", "remote host identification has changed", "offending key",
            "host key mismatch", "host key has changed",
        ].contains(where: detail.contains)
        let authError = [
            "permission denied", "too many authentication failures", "authentication failed",
            "no supported authentication", "invalid format", "bad permissions", "incorrect passphrase",
        ].contains(where: detail.contains)
        let network = [
            "connection timed out", "connection reset", "no route to host", "network is unreachable", "broken pipe",
            "connection refused", "closed by remote host", "connection closed by", "operation timed out",
            "temporary failure", "timeout, server", "not responding.",
        ].contains(where: detail.contains)
        retryable = network && !keyError && !authError
        let title: String
        if keyError {
            title = L("主机身份验证失败。请先向管理员核对指纹。", "Host verification failed. Check the fingerprint with the administrator.")
        } else if authError {
            title = L("认证失败。请核对账号、密码或私钥。", "Authentication failed. Check your user, password or key.")
        } else if detail.contains("could not resolve hostname") {
            title = L("找不到主机。请检查地址或 SSH 别名。", "Unknown host. Check the address or SSH alias.")
        } else if detail.contains("connection refused") {
            title = L("连接被拒绝。请核对端口和 SSH 服务。", "Connection refused. Check the port and SSH service.")
        } else if detail.contains("timed out") {
            title = L("连接超时。请检查地址、网络或 VPN。", "Connection timed out. Check the address, network or VPN.")
        } else {
            title = ""
        }
        let body = String(cleaned.suffix(4096)).nilIfEmpty ?? L("SSH 连接已结束", "SSH connection ended")
        self.message = title.isEmpty ? body : title + "\n" + body
    }
}

/// A process owned by the app maintains the authenticated connection.
/// Each interactive terminal, SFTP channel or independent command uses this exact socket.
/// The secondary transports have no fallback authentication or direct network path.
final class SSHMaster {
    let host: Host
    let prefs: Preferences
    let directory: URL
    let knownHosts: URL
    let helper: URL
    private let isolated: Bool
    private let agentSocket: String?
    private var control: String { directory.path + "/c" }
    private var promptPath: String { directory.path + "/p" }
    private struct State {
        var stopped = false
        var process: Process?
        var credential: String?
        var passwordToSave: String?
        var listener: Int32 = -1
        var ready = false
        var inPrompt = false
        var cancelled = false
    }
    private let state: Guarded<State>
    // Only a worker waits for the UI. Password and host-key challenges
    // from simultaneous logins must never overlap each other.
    private static let promptGate = NSLock()
    var connected: Bool { state.with { $0.ready && !$0.stopped && $0.process?.isRunning == true } }
    var asking: Bool { state.with { $0.inPrompt } }
    var onEnd: ((SSHFailure) -> Void)?
    var onPrompt: ((LoginPrompt) -> LoginReply?)?
    var onAuth: ((Bool) -> Void)?

    init(
        identity: Identity, preferences: Preferences, hostFile: URL? = nil, client: URL? = nil,
        agentSocket: String? = nil
    ) throws {
        try identity.host.validate()
        try identity.host.login.validate()
        #if DEBUG
            self.isolated = hostFile != nil || ProcessInfo.processInfo.environment["XTP_LAB"] != nil
        #else
            self.isolated = hostFile != nil
        #endif
        self.agentSocket = agentSocket
        host = identity.host
        prefs = preferences
        directory = URL(fileURLWithPath: "/tmp/xtp-\(UUID().uuidString)", isDirectory: true)
        knownHosts = hostFile ?? Files.home.appendingPathComponent("known_hosts")
        let exe = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        helper = client ?? exe.deletingLastPathComponent().appendingPathComponent("XTPPrompt")
        state = Guarded(State(credential: identity.password))
    }
    private func masterArgs() -> [String] {
        var args = [
            "-N", "-M", "-S", control, "-o", "ControlPersist=no", "-o", "ControlMaster=yes",
            "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-o", "ClearAllForwardings=yes",
            "-o", "StrictHostKeyChecking=ask", "-o", "UpdateHostKeys=no", "-o", "ConnectTimeout=18",
            "-o", "NumberOfPasswordPrompts=1", "-o", "UseKeychain=no", "-o", "AddKeysToAgent=no",
            "-o", "UserKnownHostsFile=\"\(knownHosts.path)\" ~/.ssh/known_hosts",
            "-o", "ServerAliveInterval=\(prefs.enabled("keep") ? prefs.number("keepSeconds",5...600) : 0)",
            "-o", "ServerAliveCountMax=3", "-o", "EscapeChar=none", "-o", "PermitLocalCommand=no",
        ]
        if isolated {
            args.insert(contentsOf: ["-F", "/dev/null"], at: 0)
            if let i = args.firstIndex(where: { $0.hasPrefix("UserKnownHostsFile=") }) {
                args[i] = "UserKnownHostsFile=\"\(knownHosts.path)\""
            }
        }
        if !host.port.isEmpty { args += ["-p", host.port] }
        if !host.login.user.isEmpty { args += ["-l", host.login.user] }
        switch host.login.method {
        case .automatic: break
        case .password: args += ["-o", "PreferredAuthentications=password,keyboard-interactive"]
        case .challenge: args += ["-o", "PreferredAuthentications=keyboard-interactive"]
        case .agent: args += ["-o", "PreferredAuthentications=publickey", "-o", "IdentityFile=none"]
        case .key:
            args += [
                "-i", host.login.keyPath.expandedPath, "-o", "IdentitiesOnly=yes", "-o",
                "PreferredAuthentications=publickey,keyboard-interactive",
            ]
        }
        args += ["--", host.host]
        return args
    }
    func channel(_ options: [String] = [], command: String? = nil) -> [String] {
        var args = [
            "-F", "/dev/null", "-S", control, "-o", "ControlMaster=no", "-o", "BatchMode=yes",
            "-o", "ProxyCommand=/usr/bin/false", "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-e", "none",
        ]
        args += options + ["--", host.host]
        if let command { args.append(command) }
        return args
    }
    var scpOptions: [String] {
        ["-F", "/dev/null", "-o", "ControlPath=\(control)", "-o", "BatchMode=yes", "-o", "ProxyCommand=/usr/bin/false"]
    }
    /// Returns an opted-in password only once the authenticated master is ready.
    @discardableResult func start() throws -> String? {
        guard Files.fm.isExecutableFile(atPath: helper.path) else {
            throw Failure(L("应用缺少认证组件，请重新构建", "Missing prompt helper. Rebuild the app."))
        }
        guard !state.with({ $0.stopped || $0.process != nil }) else { throw CancellationError() }
        let errors = Pipe()
        let diagnostics = try PipeTail(errors.fileHandleForReading, limit: 128 * 1024)
        try Files.ensure(knownHosts.deletingLastPathComponent())
        if mkdir(directory.path, 0o700) != 0 { throw Failure(L("无法创建连接目录", "Cannot create connection folder")) }
        let listener = xt_listen(promptPath)
        guard listener >= 0 else {
            stop()
            throw Failure(L("无法打开认证通道", "Could not open the authentication prompt channel"))
        }
        state.with { $0.listener = listener }
        var env = Child.environment
        if isolated { env["SSH_AUTH_SOCK"] = agentSocket }
        env["SSH_ASKPASS"] = helper.path
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["XTP_PROMPT_PATH"] = promptPath
        env["DISPLAY"] = "xtp"
        let process = Child.make(Child.ssh, masterArgs(), env: env)
        process.standardError = errors
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            let notify = self.state.with { s -> Bool in
                defer { s.ready = false }
                return s.ready && !s.stopped
            }
            if notify { self.onEnd?(SSHFailure(diagnostics.text)) }
        }
        do {
            try state.with { status in
                guard !status.stopped else { throw CancellationError() }
                try process.run()
                status.process = process
            }
        } catch {
            stop()
            throw error
        }
        let parent = process.processIdentifier
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while self?.state.with({ !$0.stopped && !$0.ready && $0.listener == listener }) == true {
                let fd = xt_accept(listener, parent)
                guard fd >= 0 else { break }
                self?.answer(fd)
                close(fd)
            }
        }
        var ticks = 0
        while process.isRunning && !state.with({ $0.stopped || $0.cancelled }) {
            if Files.fm.fileExists(atPath: control) {
                if (try? Child.run(Child.ssh, channel(["-O", "check"]), timeout: 2).code) == 0 {
                    let result = state.with { state -> (ready: Bool, password: String?) in
                        if state.stopped || state.cancelled || !process.isRunning { return (false, nil) }
                        state.credential = nil
                        state.ready = true
                        defer { state.passwordToSave = nil }
                        return (true, state.passwordToSave)
                    }
                    guard result.ready else { break }
                    closePrompt()
                    return result.password
                }
            }
            if !asking { ticks += 1 }
            if ticks > 600 {
                stop()
                throw SSHFailure("SSH connection timed out")
            }
            usleep(65_000)
        }
        let cancelled = state.with { $0.stopped || $0.cancelled }
        stop()
        if cancelled { throw CancellationError() }
        throw SSHFailure(diagnostics.text)
    }
    private func answer(_ fd: Int32) {
        func get() -> String? {
            var data = [UInt8](repeating: 0, count: 65536)
            let n = xt_receive(fd, &data, data.count)
            return n >= 0 ? String(decoding: data.prefix(Int(n)), as: UTF8.self) : nil
        }
        guard let kind = get(), let text = get(), !state.with({ $0.stopped }) else { return }
        let prompt = LoginPrompt(host: host, kind: kind, text: text)
        var reply = state.with { s -> LoginReply? in
            // A later challenge may be a fallback after a rejected password.
            s.passwordToSave = nil
            guard prompt.acceptsStoredSecret, let value = s.credential else { return nil }
            s.credential = nil
            return LoginReply(value: value)
        }
        if reply == nil {
            state.with { $0.inPrompt = true }
            onAuth?(true)
            Self.promptGate.lock()
            if !state.with({ $0.stopped }) {
                reply = onPrompt?(prompt)
            }
            Self.promptGate.unlock()
            state.with { $0.inPrompt = false }
            onAuth?(false)
        }
        guard let reply, reply.value.isLine, !state.with({ $0.stopped }) else {
            state.with { $0.cancelled = true }
            return
        }
        if prompt.isPassword && reply.remember && !reply.value.isEmpty {
            state.with { if !$0.stopped { $0.passwordToSave = reply.value } }
        }
        let bytes = reply.value.utf8Data
        if bytes.withUnsafeBytes({ xt_send(fd, $0.baseAddress, $0.count) }) != 0 {
            state.with { $0.passwordToSave = nil }
        }
    }
    func execute(_ command: String, timeout: Double = 30, cancel: (() -> Bool)? = nil) throws -> JobOutput {
        guard connected, !command.utf8.contains(0) else {
            throw Failure(L("连接已结束或命令无效", "Connection closed or invalid command"))
        }
        return try Child.run(Child.ssh, channel(["-T"], command: command), timeout: timeout, cancel: cancel)
    }
    func forwarding(_ tunnel: Tunnel, start: Bool) throws -> String {
        guard connected else { throw Failure(L("请连接指定服务器", "Connect to this host first")) }
        try tunnel.validate()
        return try Child.run(
            Child.ssh, channel(["-O", start ? "forward" : "cancel", "-" + tunnel.kind.rawValue, tunnel.spec]),
            timeout: 10
        ).checked().text
    }
    private func closePrompt() {
        let fd = state.with { s in
            defer { s.listener = -1 }
            return s.listener
        }
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }
    func stop() {
        let process = state.with { s in
            s.stopped = true
            s.ready = false
            s.credential = nil
            s.passwordToSave = nil
            return s.process
        }
        closePrompt()
        if let process { Child.stop(process) }
        try? Files.fm.removeItem(at: directory)
    }
    deinit { stop() }
}
