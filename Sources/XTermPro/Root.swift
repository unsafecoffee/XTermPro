import AppKit
import SwiftUI

private extension Desk {
    var showsSidebar: Bool { sidebar && section == .terminal }
}

struct Root: View {
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    @ObservedObject var journal: Journal
    @Local private var previewTheme: ColorScheme?
    private var theme: ColorScheme {
        if desk.section == .settings, !store.isLocked, let previewTheme { return previewTheme }
        return store.prefs["theme"] == "light" ? .light : .dark
    }
    var body: some View {
        Group {
            if store.isLocked {
                UnlockView(desk: desk, store: store)
            } else {
                VStack(spacing: 0) {
                    TopBar(desk: desk, store: store)
                    Hairline().padding(.leading, desk.showsSidebar ? desk.sidebarWidth : 0).background(Color.panel)
                    HStack(spacing: 0) {
                        if desk.showsSidebar {
                            VStack(alignment: .leading, spacing: 0) {
                                AppTitle().padding(.leading, 16).frame(height: TabBar.height)
                                Sidebar(desk: desk, store: store)
                            }.frame(width: desk.sidebarWidth).background(Color.panel)
                            DividerHandle(amount: $desk.sidebarWidth, range: 188...400, vertical: true)
                        }
                        VStack(spacing: 0) {
                            if desk.section == .terminal || desk.section == .files {
                                TabBar(desk: desk)
                                Hairline()
                            }
                            switch desk.section {
                            case .terminal: TerminalPage(desk: desk, store: store, journal: journal)
                            case .files:
                                FilePage(desk: desk, browser: desk.fileBrowser, transfers: desk.studio.transfers)
                            case .metrics: MonitorPage(desk: desk, store: store)
                            case .journal: JournalPage(desk: desk, journal: journal)
                            case .settings: SettingsPage(desk: desk, store: store)
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .sheet(
                    item: $desk.modal,
                    onDismiss: {
                        if desk.section == .terminal, desk.command.isEmpty { desk.active?.view.focus() }
                    }
                ) { modal in
                    modal.body.preferredColorScheme(theme)
                }
                .overlay(alignment: .top) {
                    if let hint = desk.dropHint ?? desk.toast {
                        HStack {
                            Image(systemName: desk.dropHint == nil ? "info.circle.fill" : "arrow.up.doc.fill")
                            Text(hint).lineLimit(4)
                        }.padding(.horizontal, 16).padding(.vertical, 10)
                            .foregroundStyle(Color.ice).background(Color.panel2, in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.ice.opacity(0.4)))
                            .shadow(color: .black.opacity(0.15), radius: 9, y: 5).padding(.top, 65).padding(
                                .horizontal, 24
                            ).allowsHitTesting(false)
                    }
                }
                .onChange(of: store.issue) { _, v in
                    if let v {
                        desk.message(v, for: 7)
                        store.issue = nil
                    }
                }
                .onChange(of: journal.issue) { _, v in
                    if let v {
                        desk.message(v, for: 7)
                        journal.issue = nil
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(Color.ink).background(Color.canvas)
        .onPreferenceChange(SettingsThemePreview.self) { previewTheme = $0 }
        .tint(.ice).environment(\.colorScheme, theme).preferredColorScheme(theme).ignoresSafeArea()
    }
}
private struct AppTitle: View {
    var body: some View {
        HStack(spacing: 8) {
            Mark(size: 22)
            Text("XTerm Pro").font(.system(size: 18, weight: .semibold, design: .rounded)).fixedSize()
        }
    }
}

struct TopBar: View {
    static let height: CGFloat = 46
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    @FocusState private var quick: Bool
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                if desk.section == .terminal {
                    Tool("sidebar.left", L("切换侧边栏", "Toggle sidebar")) { desk.sidebar.toggle() }
                }
                if !desk.showsSidebar { AppTitle() }
            }
            .padding(.leading, 90)
            // Align quick connect with the tab strip, but keep room for input in narrow windows.
            .frame(width: desk.showsSidebar ? min(desk.sidebarWidth, 260) : nil, alignment: .leading)
            .padding(.trailing, 3)
            HStack(spacing: 7) {
                Image(systemName: "bolt.horizontal").foregroundStyle(Color.ice)
                TextField(L("快速连接   用户名@主机:端口", "Quick connect   user@host:port"), text: $desk.quick)
                    .focused($quick).textFieldStyle(.plain).font(.system(size: 13))
                    .onSubmit { desk.connectQuick() }.onExitCommand {
                        desk.quickLogin = .automatic
                        quick = false
                        desk.active?.view.focus()
                    }
                    .onChange(of: desk.quick) { _, text in
                        if text.isEmpty { desk.quickLogin = .automatic }
                    }
                if !store.data.credentials.isEmpty {
                    QuickLoginMenu(input: desk.quick, library: store.data, choice: $desk.quickLogin) { quick = true }
                }
                Tool("return", L("连接", "Connect"), size: 22) { desk.connectQuick() }.disabled(desk.quick.clean.isEmpty)
            }.padding(.horizontal, 11).frame(minWidth: 132, maxWidth: 480, minHeight: 33)
                .background(Color.canvas, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(quick ? Color.ice : Color.line))
                .onChange(of: desk.editorFocus) { _, _ in quick = true }
            Spacer(minLength: 1)
            ViewThatFits(in: .horizontal) {
                barButtons(icons: true, text: true).fixedSize()
                barButtons(icons: false, text: true).fixedSize()
                barButtons(icons: true, text: false).fixedSize()
            }
        }.padding(.trailing, 13).frame(height: Self.height).background(Color.panel)
    }
    func barButtons(icons: Bool, text: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(SectionID.allCases) { id in
                Button {
                    if id == .files { desk.activate(.files) } else { desk.activate(id) }
                } label: {
                    HStack(spacing: 6) {
                        if icons { Image(systemName: id.icon).font(.system(size: 13, weight: .medium)) }
                        if text { Text(id.label).font(.system(size: 13, weight: .medium)) }
                    }.padding(.horizontal, text ? 11 : 9).frame(height: 32)
                        .foregroundStyle(id == desk.section ? Color.ice : Color.muted)
                        .background(id == desk.section ? Color.selected : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(alignment: .topTrailing) {
                            if id == .settings {
                                UpdateIndicator(updates: desk.studio.updates).padding(3).allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help(id.label).accessibilityLabel(id.label)
            }
        }
    }
}

struct UnlockView: View {
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    @Local private var password = ""
    @Local private var error = ""
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing: 16) {
            Mark(size: 60)
            Text("XTerm Pro").font(.system(size: 28, weight: .bold, design: .rounded))
            if store.damaged {
                Hint(
                    L("未能打开本机数据，原文件保持不变。", "Could not load local data. Files are unchanged.") + "\n"
                        + (store.issue ?? ""), warning: true)
                Button(L("显示数据目录", "Reveal data directory")) { NSWorkspace.shared.open(store.root) }.buttonStyle(
                    IceButton())
            } else {
                let title =
                    store.needsUnlock || !store.appPasswordSet ? L("主密码", "Master password") : L("启动密码", "App password")
                SecureField(title, text: $password).textFieldStyle(.roundedBorder).controlSize(.large).focused($focus)
                    .onSubmit { submit() }
                if !error.isEmpty { Text(error).foregroundStyle(Color.bad) }
                HStack {
                    if store.prefs.enabled("touchID") && !store.needsUnlock {
                        Button("Touch ID") { desk.studio.biometric() }.buttonStyle(IceButton())
                    }
                    Button(L("解锁", "Unlock")) { submit() }.buttonStyle(IceButton(primary: true))
                }
            }
        }.frame(width: 315).onAppear { focus = true }
    }
    func submit() {
        do {
            try store.unlock(password)
            password = ""
            error = ""
            if !store.isLocked { desk.studio.afterUnlock() }
        } catch {
            self.error = error.localizedDescription
            password = ""
            focus = true
        }
    }
}

struct DividerHandle: View {
    @Binding var amount: CGFloat
    var range: ClosedRange<CGFloat>
    var vertical = false
    var reverse = false
    @Local private var start: CGFloat?
    @Local private var hover = false
    var body: some View {
        ZStack {
            Color.line
            Color.ice.opacity(hover ? 0.65 : 0)
        }.frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .overlay {
                Color.clear.frame(width: vertical ? 6 : nil, height: vertical ? nil : 6).contentShape(Rectangle())
                    .onHover { inside in
                        hover = inside
                        if inside {
                            (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { e in
                            if start == nil { start = amount }
                            let delta = (vertical ? e.translation.width : e.translation.height) * (reverse ? -1 : 1)
                            amount = ((start ?? amount) + delta).clamped(range)
                        }.onEnded { _ in start = nil })
            }.zIndex(5)
    }
}
struct TabBar: View {
    static let height: CGFloat = 41
    @ObservedObject var desk: Desk
    var body: some View {
        HStack(spacing: 5) {
            if desk.tabs.isEmpty {
                Text(desk.section == .files ? L("文件管理", "File manager") : L("起始页", "Start")).foregroundStyle(
                    Color.muted
                ).padding(.leading, 13)
                Spacer()
            } else if desk.showingDock, let dock = desk.dock {
                let groups = dock.groups
                Menu {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        Section(L("窗格 \(index + 1)", "Pane \(index + 1)")) {
                            ForEach(group.tabs, id: \.self) { id in
                                if let tab = desk.tabs[id: id] {
                                    Button {
                                        desk.select(tab)
                                    } label: {
                                        if tab.id == desk.selected {
                                            Label(tab.label, systemImage: "checkmark")
                                        } else {
                                            Text(tab.label)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    ForEach(desk.tabs.filter { !$0.hasTerminal }) { tab in
                        Button(tab.label) { desk.select(tab) }
                    }
                } label: {
                    Label(
                        L(
                            "\(groups.count) 个窗格 · \(desk.terminalIDs.count) 个标签",
                            "\(groups.count) panes · \(desk.terminalIDs.count) tabs"), systemImage: "rectangle.3.group")
                }
                .menuStyle(.borderlessButton).fixedSize().foregroundStyle(Color.muted).padding(.leading, 6)
                .help(L("切换到任意窗格中的标签", "Switch to a tab in any pane"))
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(desk.tabs) { tab in
                                TabLabel(desk: desk, tab: tab).id(tab.id)
                            }
                        }
                    }
                    .background(PaneSurface(canvas: desk.canvas, region: .tabStrip))
                    .onChange(of: desk.selected, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
            Tool("plus", L("新建本地终端", "New local shell")) { desk.open() }
            if desk.section == .terminal {
                if !desk.paneHistory.isEmpty {
                    Tool("arrow.uturn.backward", L("撤销上次布局调整", "Undo layout change")) { desk.undoPaneChange() }
                }
                if desk.panes.count > 1 {
                    Toggle(
                        L("停靠分屏", "Docked panes"),
                        isOn: Binding(
                            get: { desk.dock != nil },
                            set: { if $0 { desk.enableDocking() } else { desk.enableFreeLayout() } })
                    )
                    .toggleStyle(.switch).controlSize(.small).fixedSize().padding(.horizontal, 4)
                    .foregroundStyle(desk.dock != nil ? Color.ice : Color.muted)
                    .help(
                        L(
                            "开启后，拖动标签到边缘分屏或到中央合并。关闭后可自由摆放窗格。",
                            "Drag tabs to edges to split or the center to join. Turn off for floating panes."))
                }
                Menu {
                    ForEach(SplitStyle.allCases) { style in Button(style.label) { desk.setLayout(style) } }
                    Divider()
                    Button(L("停靠分屏", "Dock panes")) { desk.enableDocking() }
                        .disabled(desk.paneFrames.isEmpty)
                    Button(L("自由布局", "Free layout")) { desk.enableFreeLayout() }
                        .disabled(!desk.paneFrames.isEmpty)
                    if !desk.paneFrames.isEmpty {
                        Toggle(L("自由布局自动吸附", "Snap floating panes"), isOn: $desk.paneDocking)
                    }
                    Button(L("撤销上次布局调整", "Undo layout change")) { desk.undoPaneChange() }
                        .disabled(desk.paneHistory.isEmpty)
                    Divider()
                    Button(L("保存为工作区…", "Save workspace…")) { desk.saveWorkspace() }
                    Button(L("管理工作区…", "Manage workspaces…")) {
                        desk.show(WorkspaceList(desk: desk, store: desk.store))
                    }
                } label: {
                    Label(L("分屏", "Split"), systemImage: "rectangle.split.2x1")
                }.menuStyle(.borderlessButton).fixedSize().foregroundStyle(Color.ice).padding(.leading, 6)
                Menu {
                    Button(L("快捷按钮栏", "Quick buttons")) { desk.toggleQuick() }
                    Button(L("底部撰写栏", "Composer")) { desk.toggleComposer() }
                    Button(L("批量发送…", "Broadcast…")) { desk.show(BatchPicker(desk: desk, folder: false)) }
                    Button(L("命令历史…", "Command history…")) {
                        desk.show(HistoryView(desk: desk, journal: desk.studio.journal))
                    }
                    Divider()
                    Button(L("SSH 隧道…", "SSH tunnels…")) { desk.show(TunnelList(desk: desk, store: desk.store)) }
                    Button(L("新建窗口", "New window")) { _ = desk.studio.newWindow() }
                    Button(L("锁定应用", "Lock app")) { desk.studio.lock() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26)
            }
        }.padding(.trailing, 11).frame(height: Self.height).background(Color.panel)
    }
}
struct TabLabel: View {
    @ObservedObject var desk: Desk
    @ObservedObject var tab: Session
    var group: DockGroup? = nil
    var tabLimit: CGFloat = 235
    @Local var hover = false
    var active: Bool { (group?.active ?? desk.selected) == tab.id }
    var height: CGFloat { group == nil ? TabBar.height : DockLayout.stripHeight }
    var body: some View {
        HStack(spacing: 7) {
            if desk.marked.contains(tab.id) {
                Image(systemName: "checkmark.square.fill").foregroundStyle(Color.hot)
            } else if tab.pinned {
                Image(systemName: "pin.fill").foregroundStyle(Color.ice)
            } else if tab.duplicating || tab.state == .waiting || tab.state == .connecting
                || tab.state == .authenticating
            {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(tab.state == .online ? Color.hex(tab.color) : tab.state == .failed ? .bad : .muted).frame(
                    width: 7, height: 7)
            }
            Text(tab.label).lineLimit(1).truncationMode(.middle).fontWeight(active ? .medium : .regular)
            if tab.unread && !active { Circle().fill(Color.hot).frame(width: 6, height: 6) }
            if !tab.pinned { Tool("xmark", L("关闭标签", "Close tab"), size: 18) { desk.close(tab) } }
        }
        .padding(.horizontal, group == nil ? 12 : 9)
        .frame(
            minWidth: group == nil ? 110 : min(94, tabLimit), maxWidth: tabLimit, minHeight: height,
            maxHeight: height, alignment: .trailing
        )
        .fixedSize(horizontal: true, vertical: false)
        .background(
            active
                ? (group != nil && desk.selected == tab.id ? Color.selected : .canvas)
                : hover ? .chip : .panel
        )
        .foregroundStyle(active ? Color.ice : Color.muted)
        .overlay(alignment: .top) {
            if active { Color.hex(tab.color).opacity(desk.selected == tab.id ? 1 : 0.45).frame(height: 2) }
        }
        .overlay(alignment: .trailing) { Hairline(vertical: true) }
        .contentShape(Rectangle()).onHover { hover = $0 }
        .contextMenu { commands }
        .overlay { PaneMotion(tab: tab, kind: .tab, owner: desk, groupID: group?.id) }
        .help(
            (tab.displayHost?.address ?? "zsh") + " · " + tab.state.label
                + (tab.hasTerminal
                    ? L(
                        " · 双击复制，右键改名。拖到边缘分屏，拖到中央合并。",
                        " · Double-click to duplicate, right-click to rename. Drag to an edge to split or the center to join."
                    ) : ""))
    }
    @ViewBuilder var commands: some View {
        Button(L("重命名标签…", "Rename tab…")) { rename() }
        Button(tab.pinned ? L("取消固定", "Unpin") : L("固定标签", "Pin tab")) { tab.pinned.toggle() }
        if tab.hasTerminal {
            Button(L("复制标签（同一目录）", "Duplicate tab in current directory")) { desk.duplicate(tab) }
                .disabled(!tab.live)
        }
        if !tab.local {
            Button(L("新建独立连接", "Open separate connection")) { desk.open(tab.host) }
        }
        Button(L("移到新窗口", "Move to new window")) { desk.pop(tab) }
        Menu(L("标签颜色", "Tab color")) {
            ForEach(Design.colors, id: \.self) { c in
                Button {
                    tab.color = c
                } label: {
                    Text(c.nilIfEmpty ?? L("默认", "Default"))
                    Image(systemName: "circle.fill").foregroundStyle(Color.hex(c))
                }
            }
        }
        if let host = tab.host {
            if desk.library.hosts[id: host.id] == nil {
                Button(L("保存会话…", "Save session…")) { desk.editHost(host) }
            } else {
                Button(L("编辑会话…", "Edit session…")) { desk.editHost(desk.library.hosts[id: host.id]) }
            }
        }
        Divider()
        Button(L("重新连接", "Reconnect")) { tab.restart() }
        if tab.state.live { Button(L("断开连接", "Disconnect")) { if desk.approveClose([tab]) { tab.shutdown() } } }
        Button(L("查看日志", "Show logs")) {
            desk.logFilter = tab.host?.id
            desk.activate(.journal)
        }
        Divider()
        Button(L("关闭其他标签", "Close other tabs")) { desk.closeOthers(tab, after: false) }
        Button(L("关闭右侧标签", "Close tabs to right")) { desk.closeOthers(tab, after: true) }
        Button(L("关闭", "Close")) { desk.close(tab) }.disabled(tab.pinned)
    }
    func rename() { if let name = Dialog.input(L("重命名标签", "Rename tab"), tab.title) { tab.customName = name.clean } }
}
