import AppKit
import Combine
import Foundation
import SwiftTerm

enum SessionState: Equatable {
    case idle, waiting, connecting, authenticating, online, offline, failed
    var label: String {
        switch self {
        case .idle: return L("未连接", "Idle")
        case .waiting: return L("等待连接", "Queued")
        case .connecting: return L("正在连接", "Connecting")
        case .authenticating: return L("等待验证", "Authenticating")
        case .online: return L("已连接", "Online")
        case .offline: return L("已断开", "Offline")
        case .failed: return L("连接失败", "Failed")
        }
    }
    var live: Bool { self == .online || self == .connecting || self == .waiting || self == .authenticating }
}

final class Session: ObservableObject, Identifiable, TerminalViewDelegate {
    let id = UUID()
    weak var desk: Desk?
    weak var tabHandle: PaneHandle?
    var host: Host?
    var resolved: Host?
    private(set) var link: SessionLink?
    var master: SSHMaster? { link?.master }
    var shellID: Int32?
    @Published var duplicating = false
    private var sharedShell = false
    // A server may never emit another OSC 7 after a command. Do not reuse an
    // old directory for a duplicate when an alias, function or script ran.
    var freshDirectory = false
    var directoryCompletion: ((String) -> Void)?
    var site: RemoteSite?
    var stream: LogStream?
    var pendingTransfer: TransferRequest?
    var pendingTunnel: Tunnel?
    let meter = Meter()
    var nextSample = Date.distantPast
    var lastScreen = ""
    var waitingForCwd = false
    var reportedHost: String?
    var queryID: UUID?
    @Published var cwdUnverified = false
    private var retried = 0
    private var reconnect: DispatchWorkItem?
    private var archivedViews = [ConsoleView]()
    private var lastOptions: Preferences?
    @Published var generation = UUID()
    @Published var view: ConsoleView
    @Published var state: SessionState = .idle {
        didSet { if oldValue != state { desk?.studio.refreshSessions() } }
    }
    @Published var problem = ""
    @Published var customName = ""
    @Published var color = ""
    @Published var pinned = false
    @Published var unread = false
    @Published var dimensions = ""
    @Published var directory: String?
    @Published var nested = false
    @Published var authPrompt = false
    @Published var paused = false
    @Published var monitorOverride: Bool?
    var hasTerminal: Bool { host == nil || host?.transport == .ssh }
    var local: Bool { host == nil }
    var live: Bool { state == .online && (local || master?.connected == true || site?.ftpPassword != nil) }
    var serial: EndpointToken { EndpointToken(id: id, generation: generation) }
    var displayHost: Host? { resolved ?? host }
    var options: Preferences { desk?.studio.store.prefs ?? Preferences() }
    var prefs: Preferences { options.overriding(host?.options) }
    var monitor: Bool { monitorOverride ?? prefs.enabled("monitor") }
    var title: String { customName.nilIfEmpty ?? host?.title ?? L("本地终端", "Local") }
    var label: String {
        guard let host, customName.isEmpty else { return title }
        switch prefs["tabTitle"] {
        case "ip": return host.host
        case "both": return title == host.host ? title : title + " · " + host.host
        default: return title
        }
    }
    var uploadFolder: String? {
        switch prefs["uploadTarget"] {
        case "fixed": return prefs["fixedPath"].hasPrefix("/") ? prefs["fixedPath"] : nil
        case "current": return nested ? nil : directory
        default: return nil
        }
    }
    var active: Bool { desk?.selected == id }
    var readyForInput: Bool {
        live && hasTerminal && view.process.running && !authPrompt && desk?.studio.store.isLocked == false
    }
    var syncSafe: Bool { readyForInput && !nested && !view.terminal.isCurrentBufferAlternate }
    init(desk: Desk, item: Host?) {
        self.desk = desk
        host = item
        color = item?.color ?? ""
        view = Self.makeTerminal()
        configure()
        meter.notify = { [weak self] title, message in self?.desk?.studio.notify(title, message) }
    }
    private static func makeTerminal() -> ConsoleView {
        ConsoleView(
            frame: NSRect(x: 0, y: 0, width: 812, height: 465),
            font: .monospacedSystemFont(ofSize: 14, weight: .regular),
            options: TerminalOptions(scrollback: 10000, maximumOscBytes: 2 * 1024 * 1024))
    }
    func configure() {
        view.session = self
        view.terminalDelegate = self
        view.terminal.untrustedDirectoryHint = { [weak self] raw in
            guard let self else { return }
            self.observeDirectory(raw)
        }
        let p = prefs
        if lastOptions != p {
            view.apply(p)
            lastOptions = p
            stream?.configure(options)
        }
        dimensions = "\(view.terminal.cols) × \(view.terminal.rows)"
    }
    func activate(focus: Bool = true) {
        guard let desk else { return }
        if desk.selected != id { desk.select(self, focus: focus) } else if focus { view.focus() }
    }
    private func note(_ text: String) {
        view.feed(
            text: "\r\n  \u{1b}[38;5;110m" + Sanitize.text(text).replacingOccurrences(of: "\n", with: "\r\n  ")
                + "\u{1b}[0m\r\n")
    }
    func start(
        reset: Bool = true, localDirectory: String? = nil, oneTime: Credential? = nil,
        ask: @escaping (LoginPrompt, LoginPasswordTarget?, Catalog, Bool) -> PasswordAction? = Dialog.prompt,
        makeMaster: @escaping (Identity, Preferences) throws -> SSHMaster = { try SSHMaster(identity: $0, preferences: $1) }
    ) {
        guard let desk, !desk.studio.store.isLocked else { return }
        reconnect?.cancel()
        reconnect = nil
        if state != .idle {
            shutdown()
            view = Self.makeTerminal()
            lastOptions = nil
        }
        if reset { retried = 0 }
        if let saved = desk.studio.store.data.hosts[id: host?.id] { host = saved }
        generation = UUID()
        let token = generation
        state = .waiting
        problem = ""
        unread = false
        authPrompt = false
        directory = nil
        nested = false
        lastScreen = ""
        meter.reset()
        nextSample = .distantPast
        waitingForCwd = false
        reportedHost = nil
        queryID = nil
        cwdUnverified = false
        resolved = nil
        var attempt = host
        if let oneTime { attempt?.credential = oneTime.id }
        if let attempt { resolved = try? desk.library.resolved(attempt) }
        stream = LogStream(desk.studio.journal, resolved ?? host, id: token)
        stream?.active = !paused
        configure()
        guard let host = attempt else {
            #if XTP_TEST_RESOURCES
                startTerminal(path: "/bin/zsh", args: ["-f"], cwd: localDirectory ?? desk.store.root.path)
            #else
                #if DEBUG
                    if ProcessInfo.processInfo.environment["XTP_LAB"] != nil {
                        startTerminal(path: "/bin/zsh", args: ["-f"], cwd: localDirectory)
                        return
                    }
                #endif
                startTerminal(path: "/bin/zsh", args: ["-l"], cwd: localDirectory)
            #endif
            return
        }
        let identity: Identity
        do {
            identity = try desk.studio.store.resolve(host)
            resolved = identity.host
        } catch {
            failed(error, token)
            return
        }
        if !host.transport.usesSSH {
            if host.transport == .ftp
                && !Dialog.confirm(
                    L("FTP 未加密", "FTP is not encrypted"),
                    L("账号、密码和文件内容会以明文传输。确认连接 ", "Account, password and files will be sent in cleartext. Connect to ")
                        + identity.host.address + "?", L("继续", "Continue"), destructive: false)
            {
                shutdown()
                return
            }
            let typed =
                identity.password
                ?? Dialog.ftpPassword(identity.host, store: desk.store)
            guard let typed else {
                shutdown()
                return
            }
            let endpoint = RemoteSite(host: identity.host, ssh: nil, ftpPassword: typed)
            state = .connecting
            desk.studio.connections.addOperation { [weak self] in
                let result = Result { () throws -> Void in
                    let fs = try endpoint.open()
                    defer { fs.close() }
                    _ = try fs.list("/")
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, token == self.generation else { return }
                    switch result {
                    case .success:
                        self.site = endpoint
                        self.state = .online
                        self.directory = "/"
                        self.didConnect()
                    case .failure(let error): self.failed(error, token)
                    }
                }
            }
            return
        }
        do {
            let master = try makeMaster(identity, prefs)
            let passwordTarget = LoginPasswordTarget(identity, in: desk.library)
            let switchTo = Guarded<Credential?>(nil)
            link = SessionLink(master)
            link?.join(self)
            master.onAuth = { [weak self] asking in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.state = asking ? .authenticating : .connecting
                    if asking {
                        self.desk?.studio.pauseSync(for: self, L("身份验证期间已暂停同步输入", "Sync paused for authentication"))
                    }
                }
            }
            master.onPrompt = { [weak self] prompt in
                mainSync {
                    guard let self, self.generation == token, let store = self.desk?.store, !store.isLocked else {
                        return nil
                    }
                    let canSwitch = self.pendingTransfer == nil && self.pendingTunnel == nil
                    let action = ask(prompt, passwordTarget, store, canSwitch)
                    guard self.generation == token, !store.isLocked else { return nil }
                    switch action {
                    case .reply(let reply): return reply
                    case .reconnect(let ref):
                        // The SSH user is fixed before the password prompt. Cancel this attempt first.
                        switchTo.with { $0 = ref }
                        return nil
                    case nil: return nil
                    }
                }
            }
            desk.studio.connections.addOperation { [weak self, weak master] in
                guard let master else { return }
                DispatchQueue.main.async { if self?.generation == token { self?.state = .connecting } }
                let result = Result { try master.start() }
                DispatchQueue.main.async { [weak self, weak master] in
                    guard let self, let master, self.generation == token else { return }
                    switch result {
                    case .success(let password):
                        if let password, let passwordTarget, let desk = self.desk,
                            desk.store.saveLoginPassword(password, for: passwordTarget)
                        {
                            self.host = desk.library.hosts[id: host.id] ?? host
                            desk.message(L("密码已在本机加密保存", "Password saved locally with encryption"))
                        }
                        self.site = RemoteSite(host: identity.host, ssh: master)
                        if host.transport == .ssh {
                            self.startTerminal(path: Child.ssh, args: master.channel(["-tt"]))
                        } else {
                            self.state = .online
                            self.didConnect()
                        }
                    case .failure(let err):
                        if err is CancellationError, let choice = switchTo.snapshot, let store = self.desk?.store,
                            !store.isLocked, self.pendingTransfer == nil, self.pendingTunnel == nil,
                            store.data.credentials[id: choice.id] == choice, store.secrets[choice.id] != nil,
                            let current = self.host, (store.data.hosts[id: current.id] ?? current) == current
                        {
                            self.start(oneTime: choice, ask: ask, makeMaster: makeMaster)
                        } else {
                            self.failed(err, token)
                        }
                    }
                }
            }
        } catch { failed(error, token) }
    }
    /// The source is already authenticated. Do not re-resolve edited hosts or credentials here.
    func startDuplicate(of source: Session, link: SessionLink, directory: String) {
        guard let desk, state == .idle, source.live, source.link === link, !desk.store.isLocked,
            let host = source.resolved, let command = TabDirectory.launch(directory, token: generation)
        else { return }
        resolved = host
        sharedShell = true
        self.link = link
        link.join(self)
        site = RemoteSite(host: host, ssh: link.master)
        stream = LogStream(desk.studio.journal, host, id: generation)
        stream?.active = !paused
        let token = generation
        view.terminal.registerOscHandler(code: TabDirectory.osc) { [weak self] data in
            guard let self, self.generation == token, self.shellID == nil,
                let pid = TabDirectory.shellID(data, token: token)
            else { return }
            self.shellID = pid
            if self.directory == nil && !self.nested { self.directory = directory }
        }
        startTerminal(path: Child.ssh, args: link.master.channel(["-tt"], command: command))
    }
    private func startTerminal(path: String, args: [String], cwd: String? = nil) {
        var env = Child.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "XTermPro"
        env["TERM_SESSION_ID"] = generation.uuidString
        env.removeValue(forKey: "LC_ALL")
        var directory = NSHomeDirectory()
        #if DEBUG
            if ProcessInfo.processInfo.environment["XTP_LAB"] != nil {
                directory = Files.home.path
                env["HOME"] = directory
            }
        #endif
        if let cwd {
            directory = cwd
            env["PWD"] = cwd
        }
        view.startProcess(
            executable: path, args: args, environment: env.map { $0.key + "=" + $0.value }, currentDirectory: directory)
        if !view.process.running {
            failed(Failure(L("无法启动终端", "Failed to launch terminal")), generation)
            return
        }
        state = .online
        didConnect()
    }
    private func didConnect() {
        stream?.record("connection", local ? "Local shell" : "Connected")
        retried = 0
        if let host { desk?.studio.store.rememberRecent(host.id) }
        if active { view.focus() }
        desk?.connected(self)
        if let t = pendingTunnel {
            pendingTunnel = nil
            desk?.studio.tunnel(t, tab: self, start: true) { [weak self] issue in
                self?.desk?.message(issue ?? (t.name + L(" 已开启", " started")), for: 6)
            }
        }
        if let pending = pendingTransfer {
            pendingTransfer = nil
            pending.send(self)
        }
        sampleIfNeeded()
    }
    func sampleIfNeeded(force: Bool = false) {
        guard let master, live, monitor, force || nextSample <= Date() else { return }
        nextSample = Date().addingTimeInterval(Double(prefs.number("monitorInterval", 3...600)))
        meter.refresh(master, prefs)
    }
    func failed(_ error: Error, _ token: UUID) {
        guard token == generation, state.live else { return }
        let cancelled = error is CancellationError
        problem = cancelled ? L("操作已取消", "Cancelled") : error.localizedDescription
        // Losing a shared link must not trigger a separate login dialog per duplicate.
        let mayRetry = !sharedShell && resolved?.credential == host?.credential
            && (error as? SSHFailure)?.retryable == true
        stream?.record("errors", problem)
        shutdown()
        state = cancelled ? .offline : .failed
        note(problem)
        guard mayRetry, prefs.enabled("reconnect"), retried < prefs.number("reconnectTries", 1...20) else { return }
        let delay = prefs.number("reconnectDelay", 1...300)
        retried += 1
        problem += " · " + L("\(delay) 秒后重连（第 \(retried) 次）", "Retry \(retried) in \(delay)s")
        let job = DispatchWorkItem { [weak self] in self?.start(reset: false) }
        reconnect = job
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(delay), execute: job)
    }
    func didEnd(_ status: Int32?) {
        guard state == .online else { return }
        // The PTY returns waitpid status. A remote shell may exit with a
        // nonzero command result. Only a lost SSH transport calls for retry.
        if let status, status != 0, host != nil {
            let code = (status >> 8) & 0xff
            if master?.connected != true {
                failed(SSHFailure("Connection reset · SSH \(code)"), generation)
            } else if code == 255 || (sharedShell && shellID == nil && code == TabDirectory.unavailable) {
                failed(
                    Failure(
                        code == TabDirectory.unavailable
                            ? L(
                                "无法打开原目录，请检查目录是否存在及访问权限。",
                                "Cannot open the original directory. Check its path and permissions.")
                            : L(
                                "服务器未能打开这个 SSH 通道。请检查会话数限制。",
                                "Unable to open this SSH channel. Check the session limit.")), generation)
            } else {
                shutdown()
                note(L("远端 Shell 已退出，状态码 \(code)", "Remote shell exited with status \(code)"))
            }
        } else {
            shutdown()
        }
    }
    func shutdown() {
        reconnect?.cancel()
        reconnect = nil
        if pendingTransfer != nil {
            desk?.message(title + " · " + L("连接中断，未开始文件传输", "Disconnected before transfer"))
            pendingTransfer = nil
        }
        pendingTunnel = nil
        desk?.studio.transfers.stop(serial)
        desk?.studio.pauseSync(for: self, L("会话已断开，请重新核对目标", "Session disconnected. Review targets."))
        let open = view.process.running
        generation = UUID()
        waitingForCwd = false
        duplicating = false
        sharedShell = false
        freshDirectory = false
        directoryCompletion = nil
        shellID = nil
        reportedHost = nil
        queryID = nil
        directory = nil
        cwdUnverified = false
        stream?.record("connection", "Disconnected")
        stream?.stop()
        stream = nil
        view.session = nil
        if open {
            let pid = view.process.shellPid
            if pid > 1 { kill(pid, SIGHUP) }
            let old = view
            archivedViews.append(old)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                if old.process.running { old.terminate() }
                self?.archivedViews.removeAll { $0 === old }
            }
        }
        let oldLink = link
        link = nil
        oldLink?.leave(self)
        site = nil
        state = .offline
        meter.reset()
        desk?.disconnected(self, link: oldLink)
    }
    func displayed(_ text: String) {
        if !active && !unread { unread = true }
        if !paused { stream?.record("output", text, display: true) }
        if text.isEmpty { return }
        let tail = Sanitize.text(String(text.suffix(512)))
        lastScreen = String((lastScreen + tail).suffix(512))
        let start = lastScreen.lastIndex(of: "\n").map { lastScreen.index(after: $0) } ?? lastScreen.startIndex
        let row = lastScreen[start...].trimmingCharacters(in: .whitespacesAndNewlines)
        let sensitive =
            (row.hasSuffix(":") || row.hasSuffix("：") || row.hasSuffix("?") || row.hasSuffix(")"))
            && CommandCheck.prompt(row)
        if sensitive != authPrompt {
            authPrompt = sensitive
            if sensitive {
                desk?.studio.pauseSync(for: self, L("检测到身份验证提示，已暂停同步", "Sync paused at an authentication prompt"))
            }
        }
        if view.terminal.isCurrentBufferAlternate {
            desk?.studio.pauseSync(for: self, L("进入全屏程序，已暂停同步", "Sync paused in a full-screen program"))
        }
    }
    func directoryUnknown() {
        nested = true
        directory = nil
        desk?.studio.pauseSync(for: self, L("目标环境发生变化，已停止同步", "Shell context changed. Sync stopped."))
    }
    func setLogPaused(_ value: Bool) {
        paused = value
        stream?.active = !paused
        if paused { stream?.pause() }
    }
    private func updateShellContext(_ line: String) {
        if CommandCheck.isNestedLogin(line.clean) { directoryUnknown() }
        if line.clean.matches(#"(^|[;|&\n]\s*)(cd|pushd|popd|chdir)(\s|$)"#) { directory = nil }
    }
    func recordCommand(_ line: String, kind: String = "commands", interactive: Bool = true) {
        guard !authPrompt, !line.clean.isEmpty else { return }
        if interactive { updateShellContext(line) }
        guard !paused else { return }
        desk?.studio.journal.remember(line, host: displayHost)
        stream?.record(kind, line)
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard state == .online, desk?.studio.store.isLocked == false else { return }
        desk?.keyboard(self, Data(data))
    }
    func enter(_ text: String, submit: Bool = true) {
        guard readyForInput else { return }
        let escaped = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var value = escaped
        if text.contains(where: \.isNewline) && view.terminal.bracketedPasteMode {
            value = "\u{1b}[200~" + escaped + "\u{1b}[201~"
        } else if !submit && escaped.contains("\n") {
            return
        } else {
            value = escaped.replacingOccurrences(of: "\n", with: "\r")
        }
        if submit {
            if !view.terminal.isCurrentBufferAlternate { updateShellContext(text) }
            value += "\r"
        }
        view.write(value.utf8Data)
    }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        view.sizeChanged(source: source, newCols: newCols, newRows: newRows)
        DispatchQueue.main.async { [weak self] in self?.dimensions = "\(newCols) × \(newRows)" }
    }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        if let directory { observeDirectory(directory) }
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme)
        else { return }
        if Dialog.confirm(L("使用浏览器打开？", "Open in browser?"), url.absoluteString, L("打开", "Open"), destructive: false) {
            NSWorkspace.shared.open(url)
        }
    }
    func accept(_ urls: [URL]) {
        if local {
            view.write((urls.map { $0.path.shellQuoted }.joined(separator: " ") + " ").utf8Data)
        } else {
            desk?.reviewUpload(urls, to: self)
        }
    }
}
