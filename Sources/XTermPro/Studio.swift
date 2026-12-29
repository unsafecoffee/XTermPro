import AppKit
import LocalAuthentication
import ServiceManagement
import SwiftUI
import UserNotifications

final class DeskWindow: NSWindow {
    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        guard !styleMask.contains(.fullScreen), windowTitlebarLayoutDirection == .leftToRight,
            let close = standardWindowButton(.closeButton), let titlebar = close.superview
        else { return }
        // Move the native controls as a group, preserving AppKit's spacing and hit targets.
        let current = close.convert(close.bounds, to: nil)
        let dx = 16 - current.minX
        // On older macOS versions the transparent title bar can be shorter than our row.
        let lowerBound = titlebar.convert(titlebar.bounds, to: nil).minY
        let dy = max(lowerBound - current.minY, frame.height - TopBar.height / 2 - current.midY)
        guard dx != 0 || dy != 0 else { return }
        for type: ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = standardWindowButton(type), let parent = button.superview else { continue }
            let target = button.convert(button.bounds, to: nil).offsetBy(dx: dx, dy: dy)
            button.setFrameOrigin(parent.convert(target, from: nil).origin)
        }
    }
}

final class Studio: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let store: Catalog
    let journal: Journal
    let transfers = Transfers()
    let connections = OperationQueue()
    let tasks = OperationQueue()
    var archives: ArchiveManager!
    @MainActor lazy var updates = SoftwareUpdates(studio: self)
    var windows = [Desk]()
    private var retained = [NSWindow]()
    weak var focused: Desk?
    var current: Desk? { focused ?? windows.first }
    var allSessions: [Session] { windows.flatMap(\.tabs) }
    var statusItem: NSStatusItem?
    var statusTimer: Timer?
    var lastInput = Date()
    private var prevent: NSObjectProtocol?
    private var observers = [NSObjectProtocol]()
    var tunnels = [UUID: EndpointToken]()
    private var startupDone = false
    private var shutdownPending = false
    private var observer: Any?
    var actions = [String: () -> Void]()
    var access: LAContext?
    let hotKeys = HotKeys()
    override convenience init() { self.init(store: Catalog()) }
    init(store: Catalog) {
        self.store = store
        journal = Journal(store)
        super.init()
        transfers.studio = self
        archives = ArchiveManager(self)
        store.onLibraryUpdate = { [weak self] old, new in self?.changed(old, new) }
        connections.maxConcurrentOperationCount = store.prefs.number("maxConnect", 1...12)
        tasks.maxConcurrentOperationCount = store.prefs.number("parallel", 1...12)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        NSWindow.allowsAutomaticWindowTabbing = false
        applyAppearance()
        installMenus()
        installObservers()
        _ = newWindow()
        if !store.isLocked { afterUnlock() } else { refreshMenu() }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        NSApp.activate(ignoringOtherApps: true)
    }
    func applyAppearance() {
        NSApp.appearance = NSAppearance(named: store.prefs["theme"] == "light" ? .aqua : .darkAqua)
        for window in retained { window.backgroundColor = NSColor(Color.panel) }
    }
    @discardableResult func newWindow(_ layout: Layout? = nil, connect: Bool = false) -> Desk {
        let model = Desk(self)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rect = NSRect(x: 0, y: 0, width: min(1240, screen.width - 46), height: min(788, screen.height - 54))
        let w = DeskWindow(
            contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        model.window = w
        w.title = "XTerm Pro"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.delegate = model
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.backgroundColor = NSColor(Color.panel)
        w.contentMinSize = NSSize(width: 864, height: 520)
        w.center()
        if windows.isEmpty {
            w.setFrameAutosaveName("XTermPro.main")
        } else if let key = current?.window {
            w.cascadeTopLeft(from: NSPoint(x: key.frame.minX + 24, y: key.frame.maxY - 24))
        }
        windows.append(model)
        retained.append(w)
        let host = NSHostingView(rootView: Root(desk: model, store: store, journal: journal))
        host.sizingOptions = []
        w.contentView = host
        w.makeKeyAndOrderFront(nil)
        if let layout { model.restore(layout, connect: connect) }
        focused = model
        return model
    }
    private var refreshPending = false
    func refreshSessions() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            for window in self.windows { window.objectWillChange.send() }
        }
    }
    func pauseSync(for session: Session, _ message: String) {
        for window in windows where window.sync && (window === session.desk || window.marked.contains(session.id)) {
            window.pauseSync(message)
        }
    }
    func canDiscardEditors(_ desks: [Desk]) -> Bool {
        let edits = desks.flatMap { $0.fileBrowser.edits }
        if edits.contains(where: { $0.busy }) {
            Dialog.warn(L("正在保存远端文件，请在保存完成后关闭。", "Wait for the remote file save to complete."))
            return false
        }
        let drafts = edits.filter { $0.dirty || $0.external }
        if drafts.isEmpty { return true }
        let detail =
            store.isLocked
            ? L("解锁后可查看并另存草稿。", "Unlock to review or save drafts.")
            : drafts.prefix(8).map(\.title).joined(separator: "\n")
        return Dialog.confirm(
            L("关闭编辑并放弃未保存的修改？", "Discard unsaved editor changes?"),
            detail + "\n"
                + L(
                    "请先保存并关闭外部编辑器中的文件。继续将删除本地临时副本。",
                    "Save and close files in external editors first. Temporary copies will be removed."),
            L("放弃并关闭", "Discard and close"))
    }
    func close(_ desk: Desk) {
        if !shutdownPending && windows.count == 1 { saveWindows() }
        desk.isClosing = true
        desk.fileBrowser.edits.forEach { $0.finish() }
        for session in desk.tabs { session.shutdown() }
        windows.removeAll { $0 === desk }
        retained.removeAll { $0 === desk.window }
        if focused === desk { focused = windows.first }
        refreshSessions()
        if windows.isEmpty && !shutdownPending && !store.prefs.enabled("background") {
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
    func saveWindows() {
        guard store.canSave, !windows.isEmpty else { return }
        let layouts = windows.map { $0.saveLayout("Auto") }.filter { !$0.tabs.isEmpty }
        store.update { $0.lastWindows = layouts }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { bringFront() }
        return true
    }
    func bringFront() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = current?.window {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            _ = newWindow()
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if shutdownPending { return .terminateNow }
        let updating = updates.isRestarting
        if updates.preparingInstallation && !updating {
            current?.message(L("请先完成或取消本次更新。", "Finish or cancel the update before quitting."))
            return .terminateCancel
        }
        if updating {
            do {
                try updates.ensureRecovery()
            } catch {
                updates.stopRestart(error)
                return .terminateCancel
            }
        }
        if !canDiscardEditors(windows) { return .terminateCancel }
        if !store.isLocked && store.prefs.enabled("confirmClose")
            && (allSessions.contains { $0.state.live } || transfers.active)
        {
            if !Dialog.confirm(
                L("退出 XTerm Pro？", "Quit XTerm Pro?"),
                L("正在运行的命令和文件传输会中断。", "Active commands and transfers may be interrupted."), L("退出", "Quit"))
            {
                return .terminateCancel
            }
        }
        shutdownPending = true
        // An update must not replace saved layouts or transfer history with an empty window.
        if !updating { saveWindows() }
        transfers.stopAll()
        for desk in windows { desk.fileBrowser.edits.forEach { $0.finish() } }
        for tab in allSessions { tab.shutdown() }
        journal.queue.sync {}
        if !updating { transfers.persist() }
        if let prevent { ProcessInfo.processInfo.endActivity(prevent) }
        hotKeys.clear()
        return .terminateNow
    }
    func afterUnlock() {
        lastInput = Date()
        if !startupDone {
            startupDone = true
            journal.key = store.secrets.logKey
            journal.loadHistory()
            transfers.load(store.secrets.logKey)
            let behavior = store.prefs["startup"]
            if behavior == "local" {
                current?.open()
            } else if ["restore", "connect"].contains(behavior) {
                for (index, saved) in store.data.lastWindows.enumerated() {
                    if index == 0 {
                        current?.restore(saved, connect: behavior == "connect")
                    } else {
                        _ = newWindow(saved, connect: behavior == "connect")
                    }
                }
            }
            journal.queue.async { [weak self] in
                do { try self?.journal.cleanup() } catch { self?.journal.report(error.localizedDescription) }
            }
            archives.start()
        }
        self.refreshMenu()
        applyActivity()
        installHotkeys()
        current?.active?.view.focus()
    }
    func changed(_ previous: Library, _ next: Library) {
        if previous.credentials != next.credentials {
            for desk in windows {
                if case .shared(let id) = desk.quickLogin, previous.credentials[id: id] != next.credentials[id: id] {
                    desk.quickLogin = .automatic
                }
            }
        }
        let p = next.preferences
        let old = previous.preferences
        journal.prefs = p
        connections.maxConcurrentOperationCount = p.number("maxConnect", 1...12)
        tasks.maxConcurrentOperationCount = p.number("parallel", 1...12)
        transfers.pool.maxConcurrentOperationCount = p.number("parallel", 1...12)
        if old != p {
            for desk in windows {
                if old["quickVisible"] != p["quickVisible"] { desk.quickVisible = p.enabled("quickVisible") }
                if old["composerVisible"] != p["composerVisible"] {
                    desk.composerVisible = p.enabled("composerVisible")
                }
                if old["composerHeight"] != p["composerHeight"] {
                    desk.composerHeight = CGFloat(p.number("composerHeight", 36...260))
                }
            }
            if old["theme"] != p["theme"] { applyAppearance() }
            if old["language"] != p["language"] || old.shortcutMap != p.shortcutMap {
                installMenus()
                installHotkeys()
            }
            applyActivity()
            if old["historyDays"] != p["historyDays"] || old["historyCount"] != p["historyCount"] {
                journal.prune()
                journal.saveHistory()
            }
        }
        if old != p || previous.hosts != next.hosts {
            for session in allSessions {
                if let item = next.hosts[id: session.host?.id], session.host?.options != item.options {
                    session.host?.options = item.options
                    session.resolved?.options = item.options
                    session.stream?.host = session.displayHost
                }
                session.configure()
            }
        }
        if old != p || previous.hosts != next.hosts || previous.snippets != next.snippets
            || previous.workspaces != next.workspaces
        {
            refreshMenu()
        }
        archives?.onChange(previous, next)
    }
    @MainActor func tick() {
        if store.isLocked || !startupDone || updates.isRestarting { return }
        if store.lockConfigured, store.prefs.enabled("lockIdle"),
            Date().timeIntervalSince(lastInput) >= Double(store.prefs.number("idleMinutes", 1...1440) * 60)
        {
            lock()
            return
        }
        for tab in allSessions { tab.sampleIfNeeded() }
        archives.tick()
        updates.tick()
    }
    private func dismissModalForLock() {
        guard store.isLocked, let modal = NSApp.modalWindow else { return }
        if let panel = modal as? NSSavePanel {
            panel.cancel(nil)
        } else {
            NSApp.stopModal(withCode: .cancel)
            modal.orderOut(nil)
        }
        // Nested modal prompts unwind one at a time in AppKit.
        DispatchQueue.main.async { [weak self, weak modal] in
            if NSApp.modalWindow !== modal { self?.dismissModalForLock() }
        }
    }
    func lock() {
        guard !store.isLocked else { return }
        guard store.lockConfigured else {
            current?.settingsSection = "security"
            current?.activate(.settings)
            current?.message(L("请先设置启动密码或主密码", "Set an app password or master password first"))
            return
        }
        for desk in windows {
            desk.modal = nil
            desk.quickLogin = .automatic
            desk.resetBatch()
            desk.window?.makeFirstResponder(nil)
            if !store.prefs.enabled("lockKeep") { for tab in desk.tabs { tab.shutdown() } }
        }
        store.lock()
        dismissModalForLock()
        refreshMenu()
    }
    func biometric() {
        guard store.isLocked, !store.needsUnlock, store.prefs.enabled("touchID") else { return }
        let auth = LAContext()
        access = auth
        var error: NSError?
        guard auth.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            Dialog.warn(L("无法使用 Touch ID", "Touch ID unavailable"), error?.localizedDescription ?? "")
            return
        }
        auth.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, localizedReason: L("解锁 XTerm Pro", "Unlock XTerm Pro")
        ) { [weak self] ok, _ in
            DispatchQueue.main.async {
                guard let self, ok, self.access === auth else { return }
                try? self.store.unlock("", biometric: true)
                self.afterUnlock()
            }
        }
    }
    private func installObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    guard let self, self.store.lockConfigured,
                        self.store.prefs.enabled(name == NSWorkspace.willSleepNotification ? "lockSleep" : "lockScreen")
                    else { return }
                    self.lock()
                })
        }
        observers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
            ) { [weak self] _ in
                if self?.store.prefs.enabled("lockScreen") == true && self?.store.lockConfigured == true {
                    self?.lock()
                }
            })
        observer = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel])
        { [weak self] event in
            self?.lastInput = Date()
            if event.type == .keyDown, self?.handleKey(event) == true { return nil }
            if event.type == .scrollWheel, self?.handleWheelZoom(event) == true { return nil }
            return event
        }
    }
    // Intercept only the Command gesture over a console. Ordinary scrolling,
    // including mouse reporting to remote programs, stays with SwiftTerm.
    func handleWheelZoom(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command,
            !store.isLocked, let window = event.window, window.attachedSheet == nil,
            let desk = windows.first(where: { $0.window === window }), desk.section == .terminal,
            let content = window.contentView
        else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var hit = content.hitTest(point)
        while let view = hit {
            if let console = view as? ConsoleView, console.session?.desk === desk {
                console.zoomWheel(event)
                return true
            }
            hit = view.superview
        }
        return false
    }
    func applyActivity() {
        if store.prefs.enabled("awake") && prevent == nil {
            prevent = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled], reason: "XTerm Pro active sessions")
        } else if !store.prefs.enabled("awake"), let token = prevent {
            ProcessInfo.processInfo.endActivity(token)
            prevent = nil
        }
    }
    func notify(_ title: String, _ text: String) {
        guard !store.isLocked, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let note = UNMutableNotificationContent()
            note.title = title
            note.body = text
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: note, trigger: nil))
        }
    }
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void
    ) { completion([.banner, .sound]) }
    func tunnelEnded(_ tab: Session, link: SessionLink?) {
        let replacement = link?.members.first(where: { $0.live })?.serial
        for (id, owner) in tunnels where owner.id == tab.id { tunnels[id] = replacement }
    }
    func tunnel(_ tunnel: Tunnel, tab: Session, start: Bool, finished: @escaping (String?) -> Void) {
        guard let master = tab.master, master.connected else {
            finished(L("请连接指定服务器", "Connect first"))
            return
        }
        let token = tab.serial
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try master.forwarding(tunnel, start: start) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success:
                    let owner =
                        tab.serial == token ? token : self.allSessions.first { $0.master === master && $0.live }?.serial
                    self.tunnels[tunnel.id] = start ? owner : nil
                    finished(nil)
                case .failure(let error): finished(error.localizedDescription)
                }
            }
        }
    }
}
