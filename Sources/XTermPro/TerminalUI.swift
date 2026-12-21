import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TerminalPage: View {
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    @ObservedObject var journal: Journal
    var body: some View {
        if let tab = desk.active, tab.hasTerminal {
            VStack(spacing: 0) {
                if desk.scope != .current { TargetBar(desk: desk) }
                if desk.showResults && !desk.results.isEmpty {
                    ResultBoard(desk: desk)
                } else {
                    GeometryReader { area in
                        let maxPanelWidth = min(490, max(228, area.size.width - 300))
                        let maxPanelHeight = min(460, max(145, area.size.height - 130))
                        VStack(spacing: 0) {
                            HStack(spacing: 0) {
                                PaneGrid(desk: desk)
                                if desk.right != .none && !tab.local {
                                    DividerHandle(
                                        amount: $desk.inspectorWidth, range: 228...maxPanelWidth, vertical: true,
                                        reverse: true)
                                    if desk.right == .monitor {
                                        Inspector(desk: desk, tab: tab, meter: tab.meter).frame(
                                            width: min(maxPanelWidth, desk.inspectorWidth))
                                    } else {
                                        FilePanel(desk: desk, browser: desk.fileBrowser, remote: true, compact: true)
                                            .frame(width: min(maxPanelWidth, desk.inspectorWidth))
                                    }
                                }
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                            if desk.filesBelow && !tab.local && area.size.height > 222 {
                                DividerHandle(amount: $desk.belowHeight, range: 145...maxPanelHeight, reverse: true)
                                FilePanel(desk: desk, browser: desk.fileBrowser, remote: true, compact: false).frame(
                                    height: min(maxPanelHeight, desk.belowHeight))
                            }
                        }
                    }
                }
                if desk.quickVisible {
                    Hairline()
                    QuickBar(desk: desk, store: store)
                }
                if desk.composerVisible { Composer(desk: desk, journal: journal) }
                Hairline()
                StatusBar(desk: desk, session: tab, meter: tab.meter, journal: journal)
            }.background(Color.canvas)
        } else if let swatch = store.prefs.wallpaperSource.preset?.swatch {
            StartPage(desk: desk, store: store)
                .background(Color(swatch.rgb))
                .environment(\.colorScheme, swatch.light ? .light : .dark)
        } else {
            StartPage(desk: desk, store: store)
                .background { if store.wallpaper != nil { TerminalBackdrop(store: store) } }
        }
    }
}
struct StartPage: View {
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    var recent: [Host] { Array(store.data.recents.compactMap { store.data.hosts[id: $0] }.prefix(4)) }
    var body: some View {
        GeometryReader { area in
            let small = area.size.height < 495
            VStack(spacing: 0) {
                Spacer(minLength: small ? 6 : 14)
                Mark(size: small ? 48 : 68).shadow(color: Color.ice.opacity(0.2), radius: 32)
                Text("XTerm Pro").font(.system(size: small ? 27 : 35, weight: .semibold, design: .rounded)).padding(
                    .top, small ? 7 : 18)
                Text(L("打开本地终端，或连接到远程主机。", "Open a local shell or connect to a remote host.")).font(.system(size: 14))
                    .foregroundStyle(Color.muted).padding(.top, 6)
                VStack(spacing: 9) {
                    tile("server.rack", L("新建 SSH 会话", "New SSH session"), "new") { desk.editHost() }
                    tile("terminal", L("打开本地终端", "Open local terminal"), "local") { desk.open() }
                    tile("bolt.horizontal", L("快速连接", "Quick connect"), "quick") { desk.editorFocus = UUID() }
                }.frame(width: min(343, max(220, area.size.width - 36))).padding(.top, small ? 12 : 30)
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(L("最近连接", "Recent")).font(.caption).foregroundStyle(Color.muted)
                        HStack {
                            ForEach(recent) { item in
                                Button {
                                    desk.open(item)
                                } label: {
                                    HStack(spacing: 7) {
                                        Circle().fill(Color.hex(item.color)).frame(width: 6, height: 6)
                                        Text(item.title).lineLimit(1)
                                    }.padding(.horizontal, 12).frame(height: 29).background(Color.chip, in: Capsule())
                                }.buttonStyle(.plain).help(item.host)
                            }
                        }
                    }.padding(.top, small ? 10 : 26).frame(maxWidth: 520).padding(.horizontal, 20)
                }
                Spacer(minLength: 15)
                HStack(spacing: 13) {
                    Button(L("公共凭据", "Credentials")) { desk.show(CredentialList(desk: desk, store: store)) }
                    Text("·")
                    Button(L("工作区", "Workspaces")) { desk.show(WorkspaceList(desk: desk, store: store)) }
                    Text("·")
                    Button(L("快捷键", "Shortcuts")) {
                        desk.settingsSection = "keys"
                        desk.activate(.settings)
                    }
                    Text("·")
                    Button(L("使用手册", "User guide")) { desk.show(GuideBook()) }
                }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.muted).padding(
                    .bottom, small ? 8 : 23)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(
                RadialGradient(
                    colors: [Color.ice.opacity(0.055), .clear], center: .center, startRadius: 0, endRadius: 414))
        }
    }
    func tile(_ icon: String, _ name: String, _ shortcut: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: icon).frame(width: 20).font(.system(size: 15)).foregroundStyle(Color.ice)
                Text(name).font(.system(size: 14, weight: .medium))
                Spacer()
                Text(store.prefs.combo(shortcut).display).font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.muted)
            }.padding(.horizontal, 18).frame(height: 48).background(Color.panel, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.line))
        }.buttonStyle(.plain)
    }
}
struct PaneGrid: View {
    @ObservedObject var desk: Desk
    var body: some View {
        let items = desk.visible
        GeometryReader { geo in
            if items.count > 1 {
                let cols =
                    desk.layout == .vertical
                    ? 1
                    : desk.layout == .horizontal
                        ? 2 : desk.layout == .grid ? 2 : max(1, Int(ceil(sqrt(Double(items.count)))))
                let rows = desk.layout == .grid ? 2 : (items.count + cols - 1) / cols
                VStack(spacing: 0) {
                    ForEach(0..<rows, id: \.self) { r in
                        HStack(spacing: 0) {
                            ForEach(0..<cols, id: \.self) { c in
                                let i = r * cols + c
                                let ratio = cols == 2 ? desk.ratios[min(2, r + 1)] : 0.5
                                let w = max(1, geo.size.width - CGFloat(cols - 1))
                                if i < items.count {
                                    Pane(desk: desk, tab: items[i], split: true).id(items[i].id)
                                        .frame(width: cols == 2 ? w * (c == 0 ? ratio : 1 - ratio) : w / CGFloat(cols))
                                } else {
                                    Button {
                                        desk.open()
                                    } label: {
                                        Label(L("新建终端", "New terminal"), systemImage: "plus")
                                    }.buttonStyle(IceButton()).frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                                if c < cols - 1 {
                                    if cols == 2 {
                                        DividerHandle(
                                            amount: ratioBinding(min(2, r + 1), w), range: 0.15 * w...0.85 * w,
                                            vertical: true)
                                    } else {
                                        Hairline(vertical: true)
                                    }
                                }
                            }
                        }.frame(
                            height: max(1, geo.size.height - CGFloat(rows - 1))
                                * (rows == 2 ? (r == 0 ? desk.ratios[0] : 1 - desk.ratios[0]) : 1 / CGFloat(rows)))
                        if r < rows - 1 {
                            if rows == 2 {
                                let height = max(1, geo.size.height - 1)
                                DividerHandle(amount: ratioBinding(0, height), range: 0.15 * height...0.85 * height)
                            } else {
                                Hairline()
                            }
                        }
                    }
                }
            } else if let tab = items.first {
                Pane(desk: desk, tab: tab, split: desk.paneZoom != nil).id(tab.id)
            }
        }.clipped()
    }
    func ratioBinding(_ index: Int, _ size: CGFloat) -> Binding<CGFloat> {
        Binding(
            get: { desk.ratios[index] * size }, set: { desk.ratios[index] = Double(($0 / size).clamped(0.15...0.85)) })
    }
}
struct Pane: View {
    @ObservedObject var desk: Desk
    @ObservedObject var tab: Session
    var split: Bool
    var body: some View {
        let active = desk.selected == tab.id
        VStack(spacing: 0) {
            if split {
                HStack(spacing: 8) {
                    Circle().fill(tab.live ? Color.ice : .muted).frame(width: 6, height: 6)
                    Text(tab.title).lineLimit(1)
                    Spacer()
                    Tool(
                        desk.paneZoom == nil
                            ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
                        L("放大或还原面板", "Zoom or restore pane"), size: 20
                    ) { zoom() }
                }.padding(.horizontal, 10).frame(height: 28).foregroundStyle(active ? Color.ice : .muted)
                    .background(active ? Color.selected : .panel).contentShape(Rectangle())
                    .onTapGesture(count: 2) { zoom() }.simultaneousGesture(TapGesture().onEnded { desk.select(tab) })
            }
            if tab.hasTerminal {
                ConsoleMount(session: tab).padding(.leading, 13).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { TerminalBackdrop(store: desk.store) }.clipped()
            } else {
                Spacer()
            }
            if tab.state != .online {
                HStack(spacing: 10) {
                    if tab.state.live { ProgressView().controlSize(.small) }
                    Text(tab.state.label).fontWeight(.medium).foregroundStyle(tab.state == .failed ? Color.bad : .muted)
                    if !tab.problem.isEmpty { Text(tab.problem).lineLimit(2).textSelection(.enabled).help(tab.problem) }
                    Spacer()
                    Button(tab.state.live ? L("取消", "Cancel") : L("连接", "Connect")) {
                        if tab.state.live { tab.shutdown() } else { tab.start() }
                    }
                    .buttonStyle(IceButton(primary: true, compact: true))
                }.padding(10).background(Color.panel2)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { if active && split { Rectangle().strokeBorder(Color.ice.opacity(0.6)).allowsHitTesting(false) } }
            .clipped()
    }
    func zoom() {
        desk.select(tab)
        desk.paneZoom = desk.paneZoom == tab.id ? nil : tab.id
    }
}
struct StatusBar: View {
    @ObservedObject var desk: Desk
    @ObservedObject var session: Session
    @ObservedObject var meter: Meter
    @ObservedObject var journal: Journal
    var body: some View {
        HStack(spacing: 11) {
            Circle().fill(session.live ? Color.ice : .muted).frame(width: 6, height: 6)
            Text(session.host?.transport.rawValue ?? L("本地", "Local")).foregroundStyle(Color.ice)
            Text(session.displayHost?.address ?? "zsh").lineLimit(1).truncationMode(.middle).help(
                session.displayHost?.address ?? "zsh")
            if let host = session.host, desk.library.hosts[id: host.id] == nil {
                Button(L("保存会话", "Save")) { desk.editHost(host) }.buttonStyle(.plain).foregroundStyle(Color.ice)
            }
            if session.master != nil, session.live {
                Menu {
                    Button(L("读取当前目录…", "Read current directory…")) { session.queryDirectory() }
                    Button(L("复制目录", "Copy path")) { if let dir = session.directory { Dialog.copy(dir) } }.disabled(
                        session.directory == nil)
                    if session.nested {
                        Button(L("确认已返回原主机…", "Confirm return to original host…")) { session.restoreContext() }
                    }
                } label: {
                    Text(
                        session.nested
                            ? L("环境已变更", "Context changed") : (session.directory ?? L("目录未报告", "No directory"))
                    ).lineLimit(1).truncationMode(.middle)
                }.menuStyle(.borderlessButton).frame(maxWidth: 150).help(
                    session.directory ?? L("读取当前目录", "Read current directory"))
            }
            Spacer(minLength: 0)
            if session.monitor && !meter.samples.isEmpty {
                let sample = meter.latest
                Text(
                    "CPU " + sample.percent(sample.cpu) + "   " + L("内存 ", "RAM ") + sample.percent(sample.memory)
                        + "   " + sample.ping
                ).lineLimit(1)
            }
            if session.master != nil {
                Tool("waveform.path.ecg", L("监控面板", "Monitor"), selected: desk.right == .monitor, size: 22) {
                    desk.right = desk.right == .monitor ? .none : .monitor
                }
                Tool("folder", L("右侧文件面板", "Files on right"), selected: desk.right == .files, size: 22) {
                    if desk.right == .files { desk.right = .none } else { desk.fileMode("side") }
                }
            }
            let logging = session.prefs.enabled("log") && !session.paused && !journal.paused
            Tool(
                logging ? "record.circle" : "pause.circle",
                logging ? L("暂停日志", "Pause logging") : L("恢复日志", "Resume logging"), size: 22,
                tint: logging ? .ice : .muted
            ) {
                if !session.prefs.enabled("log") {
                    desk.settingsSection = "logs"
                    desk.activate(.settings)
                } else if journal.paused {
                    journal.paused = false
                    session.setLogPaused(false)
                } else {
                    session.setLogPaused(!session.paused)
                }
            }
            Text(session.dimensions).fixedSize()
            Menu {
                ForEach(["UTF-8", "GBK"], id: \.self) { name in
                    Button(name) {
                        session.view.gbk = name == "GBK"
                        session.objectWillChange.send()
                    }
                }
            } label: {
                Text(session.view.gbk ? "GBK" : "UTF-8")
            }.menuStyle(.borderlessButton).fixedSize()
        }.padding(.horizontal, 13).frame(height: 30).background(Color.panel)
            .foregroundStyle(Color.muted).font(.system(size: 11, design: .monospaced))
    }
}
struct TargetBar: View {
    @ObservedObject var desk: Desk
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: desk.sync ? "keyboard" : "square.stack.3d.up")
            Text(desk.sync ? L("实时同步输入", "Live broadcast") : L("批量发送", "Broadcast")).fontWeight(.semibold)
            Text(L("\(desk.snapshot.items.count) 个目标", "\(desk.snapshot.items.count) targets"))
            Button {
                desk.show(BatchPicker(desk: desk, folder: false))
            } label: {
                Text(desk.targetList.map(\.title).joined(separator: "  ·  ")).lineLimit(1).truncationMode(.middle)
            }.buttonStyle(.plain)
            if desk.snapshot.items.count != desk.targetList.count { Text(L("目标已变更", "Targets changed")).bold() }
            Spacer()
            Button(L("退出批量模式", "Exit broadcast")) { desk.resetBatch() }.buttonStyle(.plain)
            Tool("xmark", L("退出", "Exit"), size: 20, tint: .hot) { desk.resetBatch() }
        }.padding(.horizontal, 14).frame(height: 34).foregroundStyle(Color.hot).background(Color.warm).font(
            .system(size: 12))
    }
}
