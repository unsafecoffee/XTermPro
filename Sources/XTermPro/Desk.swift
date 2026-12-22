import AppKit
import Combine
import SwiftUI

enum SectionID: String, CaseIterable, Identifiable {
    case terminal, files, metrics, journal, settings
    var id: Self { self }
    var label: String {
        switch self {
        case .terminal: return L("终端", "Terminal")
        case .files: return L("传输", "Files")
        case .metrics: return L("监控", "Monitor")
        case .journal: return L("日志", "Logs")
        case .settings: return L("设置", "Settings")
        }
    }
    var icon: String {
        switch self {
        case .terminal: return "terminal"
        case .files: return "folder"
        case .metrics: return "waveform.path.ecg"
        case .journal: return "doc.text"
        case .settings: return "gearshape"
        }
    }
}
enum SideMode { case hosts, commands }
enum RightMode { case none, monitor, files }

final class Desk: NSObject, ObservableObject, NSWindowDelegate {
    let studio: Studio
    weak var window: NSWindow?
    var store: Catalog { studio.store }
    var prefs: Preferences { store.prefs }
    var library: Library { store.data }
    @Published var section = SectionID.terminal
    @Published var sidebar = true
    @Published var sideMode = SideMode.hosts
    @Published var right = RightMode.none
    @Published var filesBelow = false
    @Published var modal: Modal?
    @Published var toast: String?
    @Published var dropHint: String?
    // Typing in the host search field must not invalidate every terminal pane.
    let hostSearch = HostSearch()
    @Published var quick = ""
    @Published var quickLogin = QuickLogin.automatic
    @Published var sideSelection = Set<UUID>()
    var anchor: UUID?
    @Published var folded = Set<UUID>()
    @Published var tabs: [Session] = []
    @Published var selected: UUID?
    @Published var layout = SplitStyle.single
    @Published var dock: DockTree?
    @Published var freePanes: [UUID] = []
    var panes: [UUID] { dock?.visible ?? freePanes }
    @Published var paneZoom: UUID?
    @Published var ratios: [Double] = [0.5, 0.5, 0.5]
    let canvas = PaneCanvas()
    @Published var paneDocking = false
    @Published var paneFrames = [UUID: CGRect]()
    var paneLayers = [UUID]()
    var paneHistory = [PaneSnapshot]()
    @Published var quickVisible: Bool
    @Published var composerVisible: Bool
    @Published var composerHeight: CGFloat
    @Published var editorFocus = UUID()
    @Published var composerFocus = UUID()
    @Published var searchFocus = UUID()
    @Published var command = ""
    @Published var scope = BatchScope.current
    @Published var snapshot = TargetSnapshot([])
    @Published var marked = Set<UUID>()
    @Published var sync = false
    @Published var textOnly = false
    @Published var historyIndex: Int?
    @Published var showResults = false
    @Published var results = [BatchResult]()
    @Published var selectedResult: UUID?
    @Published var logFilter: UUID?
    @Published var settingsSection = "general"
    private var beforeSettings = SectionID.terminal
    @Published var sidebarWidth: CGFloat = 223
    @Published var inspectorWidth: CGFloat = 274
    @Published var belowHeight: CGFloat = 270
    var fileBrowser: Browser!
    var preHistory = ""
    var syncDraft = ""
    var syncPaused = false
    private var toastEnd: DispatchWorkItem?
    private var listeners = [UUID: AnyCancellable]()
    private var nextLocal = 1
    var isClosing = false
    private var previousTerminal: UUID?

    init(_ studio: Studio) {
        self.studio = studio
        quickVisible = studio.store.prefs.enabled("quickVisible")
        composerVisible = studio.store.prefs.enabled("composerVisible")
        composerHeight = CGFloat(studio.store.prefs.number("composerHeight", 34...280))
        super.init()
        fileBrowser = Browser(desk: self)
    }
    var active: Session? { tabs[id: selected] }
    var inLayout: [Session] {
        let list = panes.compactMap { tabs[id: $0] }
        if layout == .single || list.isEmpty { return active.map { [$0] } ?? [] }
        return list
    }
    var visible: [Session] {
        if let zoom = paneZoom, let tab = tabs[id: zoom] { return [tab] }
        return inLayout
    }
    var pickedHosts: [Host] { library.hosts.filter { sideSelection.contains($0.id) } }
    var suggestedFolder: UUID? { pickedHosts.first?.folder }
    func show<V: View>(_ content: V) { modal = Modal(content) }
    func message(_ text: String, for interval: Double = 3.5) {
        toastEnd?.cancel()
        toast = text
        let job = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastEnd = job
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: job)
    }
    func windowDidBecomeKey(_ notification: Notification) {
        studio.focused = self
        if section == .terminal, modal == nil, window?.firstResponder === window { active?.view.focus() }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isClosing { return true }
        if prefs.enabled("background") && studio.windows.count == 1 {
            sender.orderOut(nil)
            return false
        }
        if !studio.canDiscardEditors([self]) || !approveClose(tabs) { return false }
        studio.close(self)
        return true
    }
    func approveClose(
        _ list: [Session], closingTab: Bool = false,
        present: (NSAlert) -> NSApplication.ModalResponse = Dialog.runCloseConfirmation
    ) -> Bool {
        let n = list.filter { $0.state.live }.count
        if n == 0 || !prefs.enabled("confirmClose") { return true }
        // Closing a window or a group can also involve just one live session.
        let canRemember = closingTab && list.count == 1
        if canRemember && !prefs.enabled("device.confirmCloseTab") { return true }
        let alert = Dialog.confirmation(
            L("关闭 \(n) 个活动会话？", "Close \(n) active sessions?"),
            L("正在运行的终端任务和文件传输可能中断。", "Running commands and transfers could be interrupted."),
            L("断开并关闭", "Disconnect & close"))
        if canRemember {
            alert.showsSuppressionButton = true
            let checkbox = alert.suppressionButton
            checkbox?.title = L("记住此选项", "Remember this choice")
            checkbox?.state = .off
            checkbox?.toolTip = L(
                "以后关闭单个标签时不再询问。可在「设置 → 通用」中恢复确认。",
                "Skip confirmation when closing a single tab. Turn it back on in Settings → General.")
        }
        guard present(alert) == .alertSecondButtonReturn else { return false }
        if canRemember && alert.suppressionButton?.state == .on {
            store.set("device.confirmCloseTab", "0")
        }
        return true
    }
    private var sessionRefreshPending = false
    func attach(_ tab: Session, beside source: Session? = nil, includeInDock: Bool = true) {
        paneHistory.removeAll()
        tab.desk = self
        tabs.append(tab)
        if includeInDock, let dock, tab.hasTerminal {
            self.dock = dock.adding(tab.id, beside: source?.id ?? selected, after: source != nil)
        }
        listeners[tab.id] = tab.objectWillChange.sink { [weak self] _ in
            guard let self, !self.sessionRefreshPending else { return }
            self.sessionRefreshPending = true
            DispatchQueue.main.async { [weak self] in
                self?.sessionRefreshPending = false
                self?.objectWillChange.send()
            }
        }
    }
    func detach(_ tab: Session, stop: Bool) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        if stop { tab.shutdown() }
        listeners.removeValue(forKey: tab.id)
        paneHistory.removeAll()
        marked.remove(tab.id)
        let survivor: UUID?
        tabs.remove(at: i)
        if let dock {
            survivor = removeDocked(tab.id, from: dock, moving: !stop)
        } else {
            if freePanes.contains(tab.id) {
                paneFrames[tab.id] = nil
                paneLayers.removeAll { $0 == tab.id }
                freePanes.removeAll { $0 == tab.id }
            }
            if paneZoom == tab.id { paneZoom = nil }
            survivor = paneLayers.last ?? freePanes.first
            if freePanes.count <= 1 {
                paneZoom = nil
                layout = .single
                resetPanePositions()
            }
        }
        if selected == tab.id {
            selected = survivor ?? (tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)].id)
            if active?.hasTerminal == true { previousTerminal = selected }
            active?.view.focus()
        }
        checkSplitTargets()
        if selected == nil || active?.hasTerminal == false, section == .terminal { activate(.terminal) }
        if !stop { pauseSync(L("窗口变化，已暂停同步", "Window changed. Sync stopped.")) }
        if tabs.isEmpty {
            resetBatch()
            showResults = false
            section = .terminal
            right = .none
            filesBelow = false
        }
        fileBrowser.rebind()
        studio.refreshSessions()
    }
    func close(_ tab: Session) {
        if tab.pinned {
            message(L("请先取消固定标签", "Unpin the tab first"))
            return
        }
        if approveClose([tab], closingTab: true) { detach(tab, stop: true) }
    }
    func closeOthers(_ tab: Session, after: Bool) {
        let peers = tabPeers(for: tab)
        guard let index = peers.firstIndex(where: { $0 === tab }) else { return }
        let list = Array(peers.dropFirst(after ? index + 1 : 0)).filter { !$0.pinned && $0 !== tab }
        if approveClose(list) { for other in list { detach(other, stop: true) } }
    }
    func moveTab(_ tab: Session, relativeTo target: Session, after: Bool) {
        guard tab !== target, let source = tab.desk, source.studio === studio,
            source.tabs[id: tab.id] === tab, tabs[id: target.id] === target,
            !source.isClosing, !isClosing, !store.isLocked
        else { return }
        if section == .terminal, let dock, tab.hasTerminal, let group = dock.containing(target.id),
            let index = group.tabs.firstIndex(of: target.id)
        {
            let intent = DockIntent.join(group.id, slot: index + (after ? 1 : 0))
            if let next = dock.moving(tab.id, to: intent) {
                commitDock(next, from: tab, reorder: group.tabs.contains(tab.id))
            }
            return
        }
        if source !== self {
            source.detach(tab, stop: false)
            attach(tab)
        }
        guard let i = tabs.firstIndex(where: { $0 === tab }), let j = tabs.firstIndex(where: { $0 === target })
        else { return }
        let offset = j + (after ? 1 : 0)
        if offset != i && offset != i + 1 {
            tabs.move(fromOffsets: IndexSet(integer: i), toOffset: offset)
        }
        // Selecting a background tab can replace or add a pane. Within this
        // window only the order of the tab strip should change.
        if source !== self { select(tab) }
    }
    func pop(_ tab: Session, at point: NSPoint? = nil) {
        guard tabs.contains(where: { $0 === tab }), !store.isLocked else { return }
        detach(tab, stop: false)
        let other = studio.newWindow()
        other.attach(tab)
        other.select(tab)
        if let point, let win = other.window, let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
            let area = screen.visibleFrame
            let w = min(area.width, win.frame.width)
            let h = min(area.height, win.frame.height)
            let x = (point.x - 230).clamped(area.minX...max(area.minX, area.maxX - w))
            let y = (point.y - h + 65).clamped(area.minY...max(area.minY, area.maxY - h))
            win.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
        }
    }
    func closeSettings() {
        if section == .settings { activate(beforeSettings) }
    }
    func activate(_ section: SectionID) {
        if section == .settings, self.section != .settings { beforeSettings = self.section }
        self.section = section
        if section == .terminal {
            if active?.hasTerminal != true {
                if let tab = tabs[id: previousTerminal] ?? tabs.first(where: { $0.hasTerminal }) {
                    select(tab)
                } else {
                    selected = nil
                    fileBrowser.unbind()
                }
            }
            active?.view.focus()
        }
        if section == .files {
            if selected == nil, let tab = tabs.first(where: { !$0.hasTerminal }) { select(tab, focus: false) }
            fileBrowser.rebind()
        }
    }
    func select(_ tab: Session, focus: Bool = true) {
        guard tabs.contains(where: { $0 === tab }) else { return }
        let old = selected
        if let dock, tab.hasTerminal {
            let group = dock.containing(tab.id)
            if let zoom = paneZoom { paneZoom = group?.tabs.contains(zoom) == true ? tab.id : nil }
            if group?.active != tab.id {
                self.dock = dock.adding(tab.id, beside: old).selecting(tab.id)
            }
        } else if tab.hasTerminal {
            if paneZoom != nil && paneZoom != tab.id { paneZoom = nil }
            if !freePanes.isEmpty && !freePanes.contains(tab.id) {
                paneHistory.removeAll()
                addFloatingPane(tab.id)
            }
        }
        if tab.hasTerminal, !paneFrames.isEmpty, paneLayers.last != tab.id {
            paneLayers.removeAll { $0 == tab.id }
            paneLayers.append(tab.id)
        }
        if old != tab.id { selected = tab.id }
        if tab.unread { tab.unread = false }
        if tab.hasTerminal { previousTerminal = tab.id }
        if !tab.hasTerminal {
            if section != .files { section = .files }
        } else if section != .files && section != .terminal {
            section = .terminal
        }
        if old != tab.id {
            if showResults { showResults = false }
            if historyIndex != nil { historyIndex = nil }
            fileBrowser.rebind()
        }
        checkSplitTargets()
        if focus && section == .terminal { tab.view.focus() }
    }
    @discardableResult
    func open(_ host: Host? = nil, start: Bool = true, selectNow: Bool = true) -> Session {
        let session = Session(desk: self, item: host)
        if host == nil {
            if nextLocal > 1 { session.customName = L("本地终端 ", "Local ") + "\(nextLocal)" }
            nextLocal += 1
        }
        attach(session)
        if selectNow {
            section = .terminal
            select(session)
        }
        if start { session.start() }
        return session
    }
    func connectMany(_ items: [Host]) {
        guard !items.isEmpty else { return }
        if items.count > 8
            && !Dialog.confirm(
                L("连接 \(items.count) 台服务器？", "Connect to \(items.count) servers?"),
                L("请核对会话，连接将按并发上限依次发起。", "Check the selection. Connections are queued."), L("连接", "Connect"),
                destructive: false)
        {
            return
        }
        for (i, item) in items.enumerated() { open(item, selectNow: i == 0) }
        sideSelection = []
    }
    func connectQuick() {
        do {
            let item = try quickLogin.prepare(quick, in: library) { target, credential in
                let choice = Dialog.pick(
                    L("快速连接", "Quick connect"),
                    target.address + "\n" + credential.name + " · " + (credential.login.user.nilIfEmpty ?? "OpenSSH"),
                    [L("使用默认凭据", "Use default"), L("独立登录", "Individual login"), L("取消", "Cancel")])
                return choice == 0 ? true : (choice == 1 ? false : nil)
            }
            guard let item, !store.isLocked else { return }
            quickLogin = .automatic
            quick = ""
            open(item)
        } catch { message(error.localizedDescription) }
    }
    func connected(_ tab: Session) {
        if active === tab {
            if !tab.hasTerminal { section = .files }
            if tab.prefs.enabled("sftpAuto") || !tab.hasTerminal || section == .files || right == .files || filesBelow {
                fileBrowser.rebind(force: true)
            }
            if tab.monitor && right == .none && tab.hasTerminal && !tab.local { right = .monitor }
        }
        studio.refreshMenu()
    }
    func disconnected(_ tab: Session, link: SessionLink?) {
        if snapshot.items.contains(where: { $0.id == tab.id }) {
            pauseSync(L("会话已断开，请重新核对目标", "Session disconnected. Review targets."))
        }
        if active === tab { fileBrowser?.unbind() }
        studio.tunnelEnded(tab, link: link)
    }
    func follow(_ tab: Session, _ path: String) {
        if active === tab && (section == .files || right == .files || filesBelow) { fileBrowser.follow(path) }
    }
    func setLayout(_ style: SplitStyle) {
        resetPanePositions()
        paneZoom = nil
        if style == .single {
            layout = style
            checkSplitTargets()
            active?.view.focus()
            return
        }
        var available = tabs.filter(\.hasTerminal)
        if available.isEmpty {
            open()
            available = tabs.filter(\.hasTerminal)
        }
        if available.count == 1 && style != .tiled {
            let other = open(available[0].host, selectNow: false)
            available.append(other)
        }
        let n = style == .tiled ? available.count : (style == .grid ? 4 : 2)
        var targets = Array(available.prefix(n))
        if let active, active.hasTerminal, !targets.contains(where: { $0 === active }) {
            targets[targets.count - 1] = active
        }
        ratios = [0.5, 0.5, 0.5]
        if !targets.contains(where: { $0.id == selected }), let first = targets.first { selected = first.id }
        arrangeDock(targets, style: style)
        checkSplitTargets()
        section = .terminal
        active?.view.focus()
    }
    func cycle(_ dir: Int) {
        if let index = tabs.firstIndex(where: { $0.id == selected }) {
            select(tabs[(index + dir + tabs.count) % tabs.count])
        }
    }
    func toggleComposer(focus: Bool = false) {
        composerVisible = focus ? true : !composerVisible
        store.set("composerVisible", composerVisible ? "1" : "0")
        if composerVisible {
            DispatchQueue.main.async { [weak self] in self?.composerFocus = UUID() }
        } else {
            active?.view.focus()
        }
    }
    func toggleQuick() {
        quickVisible.toggle()
        store.set("quickVisible", quickVisible ? "1" : "0")
    }
    func zoom(_ delta: Int) {
        if let active, section == .terminal,
            active.view.zoomSize != nil || active.host?.options.values["fontSize"] != nil
        {
            active.view.zoomText(delta)
            return
        }
        let n = delta == 0 ? 14 : (prefs.number("fontSize") + delta).clamped(9...44)
        store.set("fontSize", String(n))
    }
    func saveLayout(_ name: String) -> Layout {
        let saved = tabs.filter { $0.local || library.hosts[id: $0.host?.id] != nil }
        let items = saved.map {
            SavedTab(hostID: $0.host?.id, customName: $0.customName, pinned: $0.pinned, color: $0.color)
        }
        let layerOrder = paneFrames.isEmpty ? panes : paneLayers
        let nodes = layerOrder.compactMap { id in saved.firstIndex(where: { $0.id == id }) }
        let frames = nodes.compactMap { paneFrames[saved[$0].id] }
        return Layout(
            name: name, tabs: items, style: layout, panes: nodes, ratios: ratios,
            active: saved.firstIndex(where: { $0.id == selected }) ?? 0, screen: window?.screen?.localizedName,
            frame: window.map { NSStringFromRect($0.frame) },
            paneFrames: frames.count > 1 && frames.count == nodes.count ? frames : nil,
            paneDocking: paneDocking ? true : nil,
            dock: dock?.saved(index: Dictionary(uniqueKeysWithValues: saved.enumerated().map { ($1.id, $0) })))
    }
    func restore(_ saved: Layout, connect: Bool) {
        resetBatch()
        resetPanePositions()
        paneZoom = nil
        var map = [Int: UUID]()
        for (i, item) in saved.tabs.enumerated() {
            let host = library.hosts[id: item.hostID]
            if item.hostID != nil && host == nil { continue }
            let tab = open(host, start: connect, selectNow: false)
            tab.customName = item.customName
            tab.pinned = item.pinned
            tab.color = item.color
            map[i] = tab.id
        }
        let terminalMap = map.filter { tabs[id: $0.value]?.hasTerminal == true }
        let visibleIDs = saved.panes.compactMap { terminalMap[$0] }
        layout = visibleIDs.count > 1 ? saved.style : .single
        paneDocking = saved.paneDocking ?? false
        ratios = saved.ratios.count == 3 ? saved.ratios.map { $0.clamped(0.15...0.85) } : [0.5, 0.5, 0.5]
        if let records = saved.dock,
            let tree = SavedDock.restore(records, count: saved.tabs.count, map: terminalMap)
        {
            restoreDock(tree, selected: map[saved.active])
        } else if layout != .single, let positions = saved.paneFrames, positions.count == saved.panes.count,
            positions.allSatisfy(PaneLayout.valid)
        {
            freePanes = visibleIDs
            var restored = [UUID: CGRect]()
            for (index, frame) in zip(saved.panes, positions) {
                if let id = map[index], panes.contains(id) { restored[id] = frame }
            }
            paneFrames = restored
            paneLayers = freePanes
        } else if layout != .single {
            arrangeDock(visibleIDs.compactMap { tabs[id: $0] }, style: layout, preferred: map[saved.active])
        }
        if let active = map[saved.active] ?? map.keys.min().flatMap({ map[$0] }), let tab = tabs[id: active] {
            select(tab)
        }
        if let frame = saved.frame {
            let rect = NSRectFromString(frame)
            if rect.width >= 760, rect.height >= 440, rect.width <= 16000, rect.height <= 10000,
                NSScreen.screens.contains(where: {
                    $0.visibleFrame.intersection(rect).width > 320
                        && $0.visibleFrame.contains(NSPoint(x: rect.midX, y: rect.maxY - 30))
                })
            {
                window?.setFrame(rect, display: true)
            }
        }
    }
}
