import AppKit
import SwiftUI

struct FilePage: View {
    @ObservedObject var desk: Desk
    @ObservedObject var browser: Browser
    @ObservedObject var transfers: Transfers
    @Local var queueHeight: CGFloat = 161
    @Local var showHistory = false
    @Local var width: CGFloat = 0
    @Local var historyQuery = ""
    var tab: Session? { desk.active }
    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Hairline()
            if !showHistory {
                GeometryReader { geo in
                    let w = width > 0 ? min(width, geo.size.width - 320) : geo.size.width * 0.46
                    HStack(spacing: 0) {
                        FilePanel(desk: desk, browser: browser, remote: false, compact: false).frame(width: max(276, w))
                        DividerHandle(
                            amount: Binding(get: { w }, set: { width = $0 }),
                            range: 275...max(276, geo.size.width - 320), vertical: true)
                        FilePanel(desk: desk, browser: browser, remote: true, compact: false)
                    }
                }
            }
            if browser.showQueue || showHistory {
                if showHistory {
                    Hairline()
                } else {
                    DividerHandle(amount: $queueHeight, range: 85...350, reverse: true)
                }
                queue.frame(height: showHistory ? nil : queueHeight)
            }
        }.background(Color.canvas)
            .onAppear {
                browser.loadLocal(browser.local)
                browser.rebind()
            }
            .onDisappear { browser.closeFilter() }
    }
    var toolbar: some View {
        HStack(spacing: 9) {
            Button {
                showHistory = false
            } label: {
                Label(L("双栏", "Dual pane"), systemImage: "rectangle.split.2x1")
            }.buttonStyle(IceButton(primary: !showHistory, compact: true))
            if let tab, tab.hasTerminal && tab.master != nil {
                Button(L("下方", "Below")) { desk.fileMode("bottom") }.buttonStyle(IceButton(compact: true))
                Button(L("右侧", "Right")) { desk.fileMode("side") }.buttonStyle(IceButton(compact: true))
            }
            Button {
                showHistory.toggle()
            } label: {
                Label(L("任务历史", "History"), systemImage: "clock.arrow.circlepath")
            }.buttonStyle(IceButton(primary: showHistory, compact: true))
            Spacer(minLength: 4)
            if let tab = desk.active, tab.live, let site = tab.site, !showHistory {
                if site.ssh != nil {
                    Menu {
                        Toggle(L("文件面板跟随终端", "Files follow shell"), isOn: desk.store.flag("followShell"))
                        Toggle(L("终端跟随文件面板", "Shell follows files"), isOn: desk.store.flag("followFiles"))
                        Button(L("读取终端当前目录…", "Read current shell directory…")) { tab.queryDirectory() }.disabled(
                            !tab.hasTerminal)
                        Button(L("在终端进入此目录", "Change terminal folder")) { browser.changeDirectory(browser.path) }
                        Divider()
                        Toggle(L("使用传统 SCP 收发文件", "Transfer via legacy SCP"), isOn: $browser.useSCP)
                        if tab.hasTerminal {
                            Button(L("Zmodem 发送…", "Zmodem send…")) { desk.zmodem(tab, upload: true) }
                            Button(L("Zmodem 接收…", "Zmodem receive…")) { desk.zmodem(tab, upload: false) }
                        }
                    } label: {
                        Text((browser.useSCP ? "SCP" : "SFTP") + " · " + L("目录联动", "Folder sync"))
                    }.menuStyle(.borderlessButton).fixedSize()
                }
                Menu {
                    Button(L("批量上传…", "Upload to hosts…")) { batchUpload(tab) }
                    Button(L("批量下载…", "Download from hosts…")) {
                        desk.show(
                            TransferPicker(
                                desk: desk, urls: [], initial: tab, remote: browser.selection.first?.path ?? "",
                                batch: true, down: true))
                    }
                } label: {
                    Text(L("批量传输", "Batch"))
                }.menuStyle(.borderlessButton).fixedSize()
                if let model = browser.advanced {
                    FilterDownload(browser: browser, model: model)
                } else {
                    Button(L("下载", "Download")) { browser.download(browser.selection, folder: browser.local) }
                        .buttonStyle(
                            IceButton(compact: true)
                        ).disabled(browser.remotePick.isEmpty || browser.localBusy || browser.busy)
                }
                Button(L("上传至 ", "Upload to ") + tab.title.cut(14)) { upload(tab) }.buttonStyle(
                    IceButton(primary: true, compact: true)
                ).disabled(browser.path.isEmpty || browser.localBusy || browser.busy)
            }
            Tool("list.bullet.rectangle", L("显示队列", "Toggle queue"), selected: browser.showQueue) {
                browser.showQueue.toggle()
                showHistory = false
            }
        }.padding(.horizontal, 14).frame(height: 45).background(Color.panel)
    }
    func batchUpload(_ tab: Session) {
        let urls = browser.localFiles.isEmpty ? Dialog.files(multiple: true, either: true) : browser.localFiles
        if !urls.isEmpty {
            desk.show(TransferPicker(desk: desk, urls: urls, initial: tab, remote: browser.path, batch: true))
        }
    }
    func upload(_ tab: Session) {
        let urls = browser.localFiles.isEmpty ? Dialog.files(multiple: true, either: true) : browser.localFiles
        desk.upload(urls, target: tab, directory: browser.path, scp: browser.useSCP)
    }
    var queue: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "arrow.up.arrow.down").foregroundStyle(Color.ice)
                Text(showHistory ? L("传输历史", "Transfer history") : L("传输队列", "Transfer queue")).fontWeight(.semibold)
                let n = transfers.list.filter { $0.state.active }.count
                Text(L("进行中 \(n)", "\(n) active")).font(.caption).foregroundStyle(Color.muted)
                Spacer()
                if showHistory { SearchBar(L("主机或文件名", "Host or file"), text: $historyQuery).frame(width: 215) }
                if !transfers.list.isEmpty {
                    Button(L("清除已结束任务", "Clear finished")) {
                        transfers.list.removeAll { !$0.state.active }
                        transfers.persist()
                    }.buttonStyle(.plain).foregroundStyle(Color.ice)
                }
                if !showHistory { Tool("xmark", L("隐藏", "Hide"), size: 22) { browser.showQueue = false } }
            }.padding(.horizontal, 16).frame(height: showHistory ? 49 : 35).background(Color.panel)
            Hairline()
            if transfers.list.isEmpty {
                Text(L("拖入文件或选择上传后，可在这里跟踪进度。", "Transfers appear here after you drop a file or choose Upload.")).font(
                    .system(size: 12)
                ).foregroundStyle(Color.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(
                            transfers.list.filter {
                                !showHistory
                                    || ($0.record.name + " " + $0.record.title + " " + $0.record.remote).containsText(
                                        historyQuery)
                            }
                        ) { job in
                            TransferRow(desk: desk, transfers: transfers, job: job, history: showHistory)
                            Hairline()
                        }
                    }
                }
            }
        }.font(.system(size: 12))
    }
}
struct TransferRow: View {
    let desk: Desk
    let transfers: Transfers
    @ObservedObject var job: TransferJob
    let history: Bool
    var color: Color { job.state == .failed ? .bad : job.state == .done ? .good : job.state.active ? .ice : .muted }
    var record: TransferRecord { job.record }
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: record.direction == .upload ? "arrow.up.circle" : "arrow.down.circle").font(
                .system(size: 15)
            ).foregroundStyle(color)
            Text(record.title).frame(width: 106, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text((record.zmodem == true ? "Z · " : "") + record.name).fontWeight(.medium)
                if history { Text(record.date.stamp()).font(.caption).foregroundStyle(Color.muted) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(job.state.label).foregroundStyle(color).frame(width: 75, alignment: .leading)
            if job.state.active {
                VStack(spacing: 3) {
                    if job.total > 0 {
                        ProgressView(value: job.fraction).progressViewStyle(.linear).tint(.ice)
                        Text(bytes(job.progress) + " / " + bytes(job.total)).font(.caption).foregroundStyle(Color.muted)
                    } else {
                        Text(L("获取文件信息", "Reading files…")).foregroundStyle(Color.muted)
                    }
                }.frame(width: 158)
                Text(bytes(Int64(max(0, job.rate))) + "/s  ·  " + job.eta).monospacedDigit().frame(width: 146)
            } else {
                Text(record.detail).foregroundStyle(job.state == .failed ? Color.bad : Color.muted).truncationMode(
                    .middle
                ).frame(width: 319, alignment: .leading).textSelection(.enabled)
            }
            HStack(spacing: 5) {
                if job.state.active {
                    if job.state == .running || job.state == .paused {
                        Tool(job.state == .paused ? "play" : "pause", L("暂停或继续", "Pause or resume"), size: 23) {
                            job.pause()
                        }.disabled(record.scp || record.zmodem == true)
                    }
                    Tool("xmark.circle", L("取消传输", "Cancel transfer"), size: 23) { job.control.cancel() }
                } else {
                    if job.state != .done && (record.filtered != true || job.retrySubset != nil) {
                        let label = job.retrySubset == nil ? L("重试", "Retry") : L("仅重试未完成的文件", "Retry unfinished files")
                        Tool("arrow.clockwise", label, size: 23, tint: .ice) { transfers.retry(job) }
                    }
                    Tool("folder", L("显示所在位置", "Show destination"), size: 23) {
                        if record.direction == .download {
                            NSWorkspace.shared.activateFileViewerSelecting([record.local])
                        } else if let session = desk.studio.allSessions.first(where: {
                            $0.live && $0.host?.id == record.hostID
                        }), let window = session.desk {
                            window.select(session, focus: false)
                            window.activate(.files)
                            window.fileBrowser.load(record.remote.remoteParent)
                            window.window?.makeKeyAndOrderFront(nil)
                        } else {
                            desk.message(L("请先连接原服务器", "Connect to the original host first"))
                        }
                    }
                    Tool("info.circle", L("详情", "Details"), size: 23) {
                        Dialog.warn(
                            record.name,
                            record.title + "\n" + record.local.path + "\n" + record.remote + "\n" + record.detail)
                    }
                }
            }.frame(width: 85, alignment: .trailing)
        }.lineLimit(1).padding(.horizontal, 15).frame(height: history ? 51 : 42)
            .help(record.local.path + "\n" + record.remote + "\n" + record.detail)
    }
}
struct FilePanel: View {
    @ObservedObject var desk: Desk
    @ObservedObject var browser: Browser
    var remote: Bool
    var compact: Bool
    @Local var address = ""
    @Local var searching = false
    var session: Session? { desk.active }
    var items: [FileEntry] { remote ? browser.remoteItems : browser.localItems }
    var loading: Bool { remote ? browser.busy : browser.localBusy }
    var picks: Set<String> { remote ? browser.remotePick : browser.localPick }
    var query: Binding<String> { remote ? $browser.query : $browser.localQuery }
    var path: String { remote ? browser.path : browser.local.path }
    var display: [FileEntry] {
        items.filter { (browser.hidden || !$0.hidden) && $0.name.containsText(query.wrappedValue) }
    }
    var enabled: Bool { !remote || (session?.live == true && session?.site != nil) }
    var body: some View {
        VStack(spacing: 0) {
            header
            if enabled {
                if remote, session?.nested == true {
                    Hint(L("实际端点 ", "File endpoint ") + (session?.displayHost?.address ?? ""), warning: true).padding(
                        .horizontal, 8)
                }
                if !browser.edits.isEmpty && remote {
                    HStack {
                        Image(systemName: "square.and.pencil").foregroundStyle(Color.hot)
                        Menu(L("编辑中的文件", "Open documents") + " (\(browser.edits.count))") {
                            ForEach(browser.edits) { document in
                                Button(document.title) { desk.show(DocumentSheet(desk: desk, doc: document)) }
                            }
                        }.menuStyle(.borderlessButton)
                    }.padding(.horizontal, 10).padding(.bottom, 5)
                }
                pathBar
                if remote, let problem = browser.problem {
                    HStack(alignment: .top) {
                        Text(problem).font(.caption).lineLimit(3).textSelection(.enabled)
                        Spacer()
                        Tool("xmark", L("关闭", "Close"), size: 16) { browser.problem = nil }
                    }.foregroundStyle(Color.hot).padding(9).background(Color.warm)
                }
                if remote, !compact, let model = browser.advanced {
                    FileFilterPanel(browser: browser, model: model, regular: regularTable)
                } else {
                    regularTable
                }
            } else {
                offline
            }
        }.background(Color.canvas).frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { address = path }
            .onChange(of: path) { _, new in address = new }
            .onChange(of: desk.selected) { _, _ in if remote { address = browser.path } }
    }
    private var regularTable: some View {
        let visible = display
        return VStack(spacing: 0) {
            Hairline()
            FileList(browser: browser, remote: remote, compact: compact, files: visible, selected: picks)
                .allowsHitTesting(!loading)
                .overlay { if visible.isEmpty { empty.allowsHitTesting(false) } }
            Hairline()
            HStack {
                Text(L("\(visible.count) 项", "\(visible.count) items"))
                if !picks.isEmpty { Text(L("已选 \(picks.count)", "\(picks.count) selected")) }
                Spacer(minLength: 3)
                if remote && !browser.free.isEmpty { Text(L("可用 ", "Free ") + browser.free) }
                if remote && desk.section == .terminal {
                    Tool("arrow.up.arrow.down", L("传输队列", "Queue"), size: 19) { desk.activate(.files) }
                }
            }.font(.caption).foregroundStyle(Color.muted).padding(.horizontal, 12).frame(height: 26)
        }
    }
    var empty: some View {
        Text(
            loading
                ? L("正在加载…", "Loading…")
                : !query.wrappedValue.isEmpty
                    ? L("没有匹配项", "No matches")
                    : remote && path.isEmpty ? L("未能读取目录", "Directory unavailable") : L("空文件夹", "Empty folder")
        )
        .foregroundStyle(Color.muted).font(.system(size: 12)).padding(.top, 36)
    }
    var header: some View {
        HStack(spacing: 2) {
            Text(remote ? session?.displayHost?.title ?? L("远程文件", "Remote") : L("本地文件", "Local files")).font(
                .system(size: 14, weight: .semibold)
            ).lineLimit(1)
            if remote, let v = session?.displayHost, !compact {
                Text((v.transport.usesSSH ? "SFTP" : v.transport.rawValue) + " · " + v.address).font(.caption)
                    .lineLimit(1).foregroundStyle(Color.ice).truncationMode(.middle).help(v.address).padding(
                        .leading, 5)
            }
            Spacer(minLength: 3)
            if loading { ProgressView().controlSize(.small) }
            if enabled {
                if remote && !compact {
                    Button {
                        if browser.advanced != nil {
                            browser.closeFilter()
                        } else {
                            let model = FileFilterModel()
                            model.draft.name = browser.query
                            browser.query = ""
                            searching = false
                            browser.remotePick = []
                            browser.advanced = model
                        }
                    } label: {
                        Label(L("筛选", "Filter"), systemImage: "line.3.horizontal.decrease")
                    }.buttonStyle(IceButton(primary: browser.advanced != nil, compact: true)).fixedSize()
                        .help(L("高级筛选", "Advanced filter")).disabled(browser.busy || browser.path.isEmpty)
                }
                Tool("magnifyingglass", L("搜索", "Search"), selected: searching, size: 24) {
                    if remote { browser.closeFilter() }
                    searching.toggle()
                    if !searching { query.wrappedValue = "" }
                }
                if !compact {
                    Tool("arrow.clockwise", L("刷新", "Reload"), size: 24) { refresh() }
                    if remote {
                        Tool("folder.badge.plus", L("新建目录", "New folder"), size: 24) { browser.create(true) }.disabled(
                            path.isEmpty)
                    }
                }
                actions.disabled(loading)
            }
            if remote && desk.section == .terminal {
                Tool("xmark", L("关闭文件面板", "Close file panel"), size: 24) {
                    desk.filesBelow = false
                    if desk.right == .files { desk.right = .none }
                }
            }
        }.padding(.horizontal, 11).frame(height: 39)
    }
    var actions: some View {
        Menu {
            Button(L("刷新", "Refresh")) { refresh() }
            Toggle(L("显示隐藏文件", "Show hidden files"), isOn: $browser.hidden)
            if remote {
                Button(L("新建文件…", "New file…")) { browser.create(false) }
                Button(L("新建目录…", "New folder…")) { browser.create(true) }
                Button(L("上传到此目录…", "Upload here…")) {
                    if let session {
                        desk.upload(
                            Dialog.files(multiple: true, either: true), target: session, directory: browser.path,
                            scp: browser.useSCP)
                    }
                }
                Button(L("下载所选…", "Download selection…")) {
                    if let url = Dialog.files(folders: true).first { browser.download(browser.selection, folder: url) }
                }.disabled(picks.isEmpty)
                if !browser.copied.isEmpty {
                    Button(browser.cut ? L("移动到这里", "Move here") : L("粘贴", "Paste")) { browser.pasteRemote() }
                }
                Divider()
                Button(
                    browser.bookmarks.contains(path) ? L("取消收藏目录", "Unbookmark") : L("收藏当前目录", "Bookmark this folder")
                ) { browser.bookmark() }
                ForEach(browser.bookmarks, id: \.self) { v in Button(v) { browser.load(v, clicked: true) } }
                if session?.master != nil {
                    Divider()
                    Button(L("读取终端当前目录…", "Read current shell directory…")) { session?.queryDirectory() }.disabled(
                        session?.hasTerminal != true)
                    Button(L("在终端进入此目录", "Change shell folder")) { browser.changeDirectory(path) }
                    Button(L("切换到双栏", "Dual pane")) { desk.fileMode("dual") }
                }
            } else {
                Button(L("选择文件夹…", "Choose folder…")) {
                    if let dir = Dialog.files(folders: true, at: browser.local).first { browser.loadLocal(dir) }
                }
                Button(L("在 Finder 中打开", "Open in Finder")) { NSWorkspace.shared.open(browser.local) }
            }
            Divider()
            Button(L("复制路径", "Copy path")) { Dialog.copy(path) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 25)
    }
    var pathBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Tool("arrow.up", L("上一级", "Parent"), size: 23) { go(path.remoteParent) }
                Tool("house", L("主目录", "Home"), size: 23) {
                    if remote {
                        browser.load(nil, clicked: true)
                    } else {
                        browser.loadLocal(Files.fm.homeDirectoryForCurrentUser)
                    }
                }
                TextField("/", text: $address).onSubmit { go(address) }.font(.system(size: 12, design: .monospaced))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8).frame(height: 28).background(
                        Color.panel, in: RoundedRectangle(cornerRadius: 5)
                    ).help(path)
                if remote {
                    Tool(
                        browser.bookmarks.contains(path) ? "star.fill" : "star", L("收藏目录", "Bookmark folder"), size: 23,
                        tint: browser.bookmarks.contains(path) ? .hot : .muted
                    ) { browser.bookmark() }
                }
            }
            if searching { SearchBar(L("过滤当前目录", "Filter this folder"), text: query) }
        }.padding(.horizontal, 10).padding(.bottom, 9)
    }
    var offline: some View {
        VStack(spacing: 13) {
            Image(systemName: "externaldrive.connected.to.line.below").font(.system(size: 27)).foregroundStyle(
                Color.ice)
            Text(
                session?.state.live == true && session?.local == false
                    ? L("正在连接…", "Connecting…") : L("选择要传输的服务器", "Choose a file server")
            ).fontWeight(.medium)
            if let problem = session?.problem.nilIfEmpty {
                Text(problem).foregroundStyle(Color.hot).textSelection(.enabled).lineLimit(4)
            }
            HStack {
                if let session, !session.local, !session.state.live {
                    Button(L("重连", "Reconnect")) { session.start() }.buttonStyle(IceButton(compact: true))
                }
                Button(L("新建会话", "New session")) { desk.editHost() }.buttonStyle(
                    IceButton(primary: true, compact: true))
                if !desk.library.hosts.isEmpty {
                    Menu(L("已保存会话", "Saved sessions")) {
                        ForEach(desk.library.hosts) { h in
                            Button(h.title) {
                                let tab = desk.open(h)
                                desk.activate(.files)
                                desk.select(tab, focus: false)
                            }
                        }
                    }.fixedSize()
                }
            }
        }.padding(15).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    func go(_ value: String) {
        if remote {
            browser.load(value, clicked: true)
        } else {
            browser.loadLocal(URL(fileURLWithPath: value.expandedPath, relativeTo: browser.local).standardizedFileURL)
        }
    }
    func refresh() { if remote { browser.load(browser.path.nilIfEmpty) } else { browser.loadLocal(browser.local) } }
}
