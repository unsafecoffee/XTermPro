import AppKit
import SwiftUI

/// Exists only while the user has opened the advanced filter. The regular
/// browser retains its original listing and never polls or examines content.
final class FileFilterModel: ObservableObject {
    @Published var draft = FileCriteria() { didSet { if draft != oldValue { invalidate() } } }
    @Published var others = Set<EndpointToken>() { didSet { invalidate() } }
    @Published private(set) var result: FileMatches?
    @Published private(set) var busy = false
    @Published var problem: String?
    @Published var pending = false { didSet { if pending != oldValue { select([]) } } }
    @Published private(set) var selection = IndexSet()
    private(set) var selectedBytes: Int64 = 0
    private(set) var textSelected = false
    private(set) var revision = UUID()
    private var current: TransferControl?
    var visible: [FilterHit] { (pending ? result?.unknown : result?.hits) ?? [] }
    var chosen: [FilterHit] {
        let entries = visible
        return selection.compactMap { entries.indices.contains($0) ? entries[$0] : nil }
    }
    private static let worker: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    deinit { current?.cancel() }

    func select(_ indexes: IndexSet) {
        guard selection != indexes else { return }
        let rows = visible
        var bytes: Int64 = 0
        var text = false
        for i in indexes where rows.indices.contains(i) {
            let count = rows[i].file.size
            bytes = count > Int64.max - bytes ? Int64.max : bytes + count
            if !text && !rows[i].archive { text = true }
        }
        selectedBytes = bytes
        textSelected = text
        selection = indexes
    }
    func invalidate() {
        current?.cancel()
        current = nil
        revision = UUID()
        if busy { busy = false }
        if result != nil { result = nil }
        if problem != nil { problem = nil }
        select([])
    }
    func apply(_ browser: Browser) {
        invalidate()
        guard let active = browser.session, let site = active.site, active.live, !browser.busy,
            !browser.path.isEmpty, !browser.desk.store.isLocked
        else { return }
        let extra = browser.desk.tabs.filter { $0.live && $0.id != active.id && others.contains($0.serial) }
        guard extra.count == others.count, extra.count < 16 else {
            problem = L("请重新选择已连接的会话，最多 16 台", "Select up to 16 connected sessions again")
            return
        }
        var sources = [(active.serial, site)]
        for tab in extra {
            guard let endpoint = tab.site else {
                problem = L("连接已变化", "Connection changed")
                return
            }
            sources.append((tab.serial, endpoint))
        }
        browser.remotePick = []
        let root = browser.path
        let spec = draft
        let hidden = browser.hidden
        let control = TransferControl()
        busy = true
        current = control
        Self.worker.addOperation { [weak self, weak browser] in
            if control.cancelled { return }
            let outcome = Result { () throws -> FileMatches in
                let scanner = try FileScanner(spec, control: control)
                var result = FileMatches()
                var groups = Set<String>()
                for (index, peer) in sources.enumerated() {
                    try control.wait()
                    if result.scanned >= FileScanner.maxEntries {
                        result.limited = true
                        break
                    }
                    var group = ""
                    if sources.count > 1 {
                        let name = peer.1.host.host.replacingOccurrences(of: ":", with: "-")
                        let stem = FileEntry.legalLeaf(name) && name.utf8.count <= 128 ? name : "Host"
                        group = stem
                        var n = 2
                        while !groups.insert(group.lowercased()).inserted {
                            group = "\(stem) (\(n))"
                            n += 1
                        }
                    }
                    // The browser's listing can predate a rotation. Refresh only
                    // when the user applies the filter, on the scan channel.
                    do {
                        try scanner.scan(
                            root: root, current: nil,
                            token: peer.0, group: group, hidden: hidden, open: { try peer.1.open() }, into: &result)
                    } catch {
                        if index == 0 || control.cancelled { throw error }
                        result.skipped += 1
                    }
                }
                return result
            }
            DispatchQueue.main.async {
                guard let self, let browser, self.current === control, !control.cancelled,
                    browser.advanced === self, browser.session?.serial == sources[0].0, browser.path == root,
                    !browser.desk.store.isLocked
                else { return }
                self.current = nil
                self.busy = false
                switch outcome {
                case .success(let matches):
                    self.pending = matches.hits.isEmpty && !matches.unknown.isEmpty
                    self.result = matches
                case .failure(let error): self.problem = error.localizedDescription
                }
            }
        }
    }
    func transfer(_ browser: Browser, folder: URL, extract: Bool, items: [FilterHit]? = nil) {
        guard !busy, browser.advanced === self, result != nil, !browser.desk.store.isLocked else { return }
        let groups = Dictionary(grouping: items ?? chosen, by: \.token)
        let sources = browser.desk.tabs.filter { $0.live && $0.site != nil && groups[$0.serial] != nil }
        guard !groups.isEmpty, groups.count == sources.count else {
            problem = L("连接已变化，请重新筛选", "Connection changed. Filter again.")
            return
        }
        for tab in sources {
            guard let rows = groups[tab.serial], let host = tab.host else { continue }
            let subset = FileSubset(entries: rows, extract: extract ? draft : nil)
            let record = TransferRecord(
                hostID: host.id, title: tab.title, direction: .download, name: subset.displayName,
                remote: browser.path, local: folder)
            browser.desk.studio.transfers.add(record, session: tab, subset: subset)
        }
        browser.showQueue = true
    }
}

struct FilterDownload: View {
    @ObservedObject var browser: Browser
    @ObservedObject var model: FileFilterModel
    var body: some View {
        if model.result == nil {
            Button(L("下载", "Download")) { browser.download(browser.selection, folder: browser.local) }
                .buttonStyle(IceButton(compact: true))
                .disabled(browser.remotePick.isEmpty || browser.localBusy || browser.busy || model.busy)
        } else {
            Button(L("下载原文件", "Originals")) {
                model.transfer(browser, folder: browser.local, extract: false)
            }.buttonStyle(IceButton(compact: true))
                .disabled(model.selection.isEmpty || browser.localBusy || browser.busy || model.busy)
                .help(L("保留相对目录，同名文件自动改名", "Keep relative paths and rename duplicates"))
        }
    }
}

struct FileFilterPanel<Regular: View>: View {
    @ObservedObject var browser: Browser
    @ObservedObject var model: FileFilterModel
    let regular: Regular
    @Local private var more = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) {
                        nameField.frame(minWidth: 110)
                        options.fixedSize()
                    }
                    VStack(spacing: 6) {
                        nameField
                        HStack(spacing: 6) { options }
                    }
                }
                if model.draft.mode != .none {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            rangePicker
                            clocks
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            rangePicker
                            clocks
                        }
                    }
                    if model.draft.mode == .auto || model.draft.mode == .content {
                        HStack(spacing: 6) {
                            if model.draft.mode == .auto {
                                Toggle(L("补查内容", "Sample undated files"), isOn: $model.draft.probe)
                            }
                            Text(
                                model.draft.samples
                                    ? L("每台最多 32 个文件，首尾各 8 KiB", "Up to 32 files per host, 8 KiB at each end")
                                    : L("按文件名中的时间点或区间匹配", "Match timestamps or intervals in filenames")
                            )
                            .font(.caption).foregroundStyle(Color.muted).lineLimit(2)
                        }
                    }
                }
                if more {
                    extraOptions
                    if model.draft.mode != .none {
                        Toggle(L("加速导出有序日志", "Speed up ordered log exports"), isOn: $model.draft.ordered)
                        Text(L("仅用于按时间升序的 SFTP 大文件，乱序可能漏行",
                               "Large SFTP files only. Out-of-order records may be missed."))
                            .foregroundStyle(Color.muted).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let problem = model.problem {
                    Text(problem).foregroundStyle(Color.hot).font(.caption).lineLimit(2).help(problem)
                }
                if model.busy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L("正在查找文件…", "Finding files…")).foregroundStyle(Color.muted)
                    }
                }
            }.padding(9).background(Color.panel, in: RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 9)
                .padding(.bottom, 7).font(.system(size: 12)).controlSize(.small)
            if let result = model.result {
                summary(result)
                Hairline()
                FilterTable(browser: browser, model: model)
                    .overlay {
                        if model.visible.isEmpty {
                            Text(L("没有匹配文件，请调整条件", "No matching files. Adjust the filter."))
                                .foregroundStyle(Color.muted).allowsHitTesting(false)
                        }
                    }
                Hairline()
                HStack(spacing: 8) {
                    Text(L("已扫描 \(result.scanned) 项", "Scanned \(result.scanned)"))
                    if result.sampled > 0 { Text(L("抽样 \(result.sampled)", "Sampled \(result.sampled)")) }
                    if result.limited { Text(L("达到扫描上限", "Scan limit reached")).foregroundStyle(Color.hot) }
                    if result.skipped > 0 {
                        Text(L("不可读 \(result.skipped) 处", "Unreadable \(result.skipped)")).foregroundStyle(Color.hot)
                    }
                    Spacer(minLength: 2)
                    if !model.selection.isEmpty {
                        Text(
                            L("已选 \(model.selection.count) 项", "\(model.selection.count) selected") + " · "
                                + bytes(model.selectedBytes))
                    }
                }.font(.caption).foregroundStyle(Color.muted).lineLimit(1).padding(.horizontal, 11).frame(height: 26)
            } else {
                regular
            }
        }
    }

    private var nameField: some View {
        HStack(spacing: 4) {
            Image(systemName: "line.3.horizontal.decrease").foregroundStyle(Color.muted)
            TextField(L("按文件名筛选", "Filename"), text: $model.draft.name)
                .textFieldStyle(.plain).onSubmit { if !model.busy { model.apply(browser) } }
            Button {
                model.draft.regex.toggle()
            } label: {
                Text(".*").font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(model.draft.regex ? Color.ice : Color.muted)
                    .frame(width: 25, height: 20)
                    .background(
                        model.draft.regex ? Color.ice.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 4)
                    )
            }.buttonStyle(.plain).help(L("正则表达式", "Regular expression"))
                .accessibilityLabel(L("正则表达式", "Regular expression"))
        }.padding(.horizontal, 7).frame(height: 27).background(Color.canvas, in: RoundedRectangle(cornerRadius: 5))
    }

    @ViewBuilder private var options: some View {
        Picker(L("时间来源", "Time source"), selection: $model.draft.mode) {
            ForEach(FileTimeMode.allCases, id: \.self) { value in Text(value.title).tag(value) }
        }.labelsHidden().frame(width: 109)
        Toggle(L("子目录", "Subfolders"), isOn: $model.draft.recursive).fixedSize()
        Tool("slider.horizontal.3", L("时区、时间格式与其他会话", "Time zone, format and other sessions"), selected: more, size: 22)
        {
            more.toggle()
        }
        Button(model.busy ? L("取消", "Cancel") : L("筛选", "Filter")) {
            if model.busy { model.invalidate() } else { model.apply(browser) }
        }.buttonStyle(IceButton(primary: true, compact: true)).disabled(browser.busy || browser.path.isEmpty)
        Tool("xmark", L("关闭高级筛选", "Close advanced filter"), size: 21) { browser.closeFilter() }
    }
    private var rangePicker: some View {
        Picker(L("时间范围", "Window"), selection: $model.draft.range) {
            Text(L("时间点", "Point")).tag(false)
            Text(L("起止时间", "Range")).tag(true)
        }.labelsHidden().frame(width: 86)
    }
    private func clock(_ title: String, _ time: Binding<Date>) -> some View {
        FilterClock(title: title, time: time, zone: FileStampReader.zone(model.draft.zone) ?? .current).fixedSize()
    }
    @ViewBuilder private var clocks: some View {
        if model.draft.range {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    clock(L("开始时间", "Start"), $model.draft.start)
                    Text(L("至", "to"))
                    clock(L("结束时间", "End"), $model.draft.end)
                }
                VStack(alignment: .leading, spacing: 4) {
                    clock(L("开始时间", "Start"), $model.draft.start)
                    clock(L("结束时间", "End"), $model.draft.end)
                }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    clock(L("时间点", "Time"), $model.draft.center)
                    minutes
                }
                VStack(alignment: .leading, spacing: 4) {
                    clock(L("时间点", "Time"), $model.draft.center)
                    minutes
                }
            }
        }
    }
    private var minutes: some View {
        HStack(spacing: 4) {
            Text(L("前", "Before"))
            TextField("5", value: $model.draft.before, format: .number.grouping(.never)).frame(width: 42)
            Text(L("后", "After"))
            TextField("5", value: $model.draft.after, format: .number.grouping(.never)).frame(width: 42)
            Text(L("分钟", "min"))
        }.fixedSize()
    }
    private var extraOptions: some View {
        HStack(spacing: 6) {
            TextField(L("本机时区 / +08:00", "Local / +08:00"), text: $model.draft.zone)
                .frame(minWidth: 80, maxWidth: 140).help("UTC · +08:00 · Asia/Shanghai")
            TextField(L("自动识别时间格式", "Automatic format"), text: $model.draft.format)
                .help("yyyyMMddHHmmss · dd/MM/yyyy HH:mm:ss,SSS")
            let peers = browser.desk.tabs.filter { $0.live && $0.id != browser.session?.id && $0.site != nil }
            if !peers.isEmpty || !model.others.isEmpty {
                Menu {
                    Text(L("同时查找以下会话的相同路径", "Include this path on other sessions"))
                    ForEach(peers) { peer in
                        Toggle(
                            peer.title,
                            isOn: Binding(
                                get: { model.others.contains(peer.serial) },
                                set: {
                                    if $0 { model.others.insert(peer.serial) } else { model.others.remove(peer.serial) }
                                }))
                    }
                    Divider()
                    Button(L("仅当前会话", "Current session only")) { model.others.removeAll() }
                } label: {
                    Text(L("会话", "Sessions") + " \(model.others.count+1)")
                }.menuStyle(.borderlessButton).fixedSize()
            }
        }
    }
    private func summary(_ result: FileMatches) -> some View {
        HStack(spacing: 5) {
            Button(L("匹配 \(result.hits.count)", "Matches \(result.hits.count)")) { model.pending = false }
                .buttonStyle(IceButton(primary: !model.pending, compact: true))
            if !result.unknown.isEmpty {
                Button(L("待确认 \(result.unknown.count)", "Uncertain \(result.unknown.count)")) { model.pending = true }
                    .buttonStyle(IceButton(primary: model.pending, compact: true))
            }
            Spacer(minLength: 0)
            Tool("checklist", L("全选当前列表", "Select visible results"), size: 23) {
                model.select(
                    model.selection.count == model.visible.count ? [] : IndexSet(integersIn: 0..<model.visible.count))
            }
            if model.draft.mode != .none {
                Button(L("按时间导出", "Export range")) {
                    model.transfer(browser, folder: browser.local, extract: true)
                }.buttonStyle(IceButton(compact: true))
                    .disabled(!model.textSelected || browser.localBusy)
                    .help(
                        L(
                            "导出匹配的文本记录和续行，压缩包请下载原文件",
                            "Export timestamped records including continuation lines. Download archives separately."))
            }
            Menu {
                Button(L("下载原文件到…", "Download originals to…")) { pick(false) }
                if model.draft.mode != .none {
                    Button(L("按时间导出到…", "Export range to…")) { pick(true) }.disabled(!model.textSelected)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }.menuStyle(.borderlessButton).fixedSize()
                .disabled(model.selection.isEmpty)
        }.padding(.horizontal, 10).padding(.bottom, 7).lineLimit(1)
    }
    private func pick(_ extract: Bool) {
        if let dir = Dialog.files(folders: true, at: browser.local).first {
            model.transfer(browser, folder: dir, extract: extract)
        }
    }
}

/// SwiftUI's macOS date field omits seconds. The native field keeps them
/// editable and honours the time zone selected for this operation.
private struct FilterClock: NSViewRepresentable {
    let title: String
    @Binding var time: Date
    let zone: TimeZone
    func makeCoordinator() -> Target { Target($time) }
    final class Target: NSObject {
        var value: Binding<Date>
        init(_ value: Binding<Date>) { self.value = value }
        @objc func update(_ sender: NSDatePicker) { value.wrappedValue = sender.dateValue }
    }
    func makeNSView(context: Context) -> NSDatePicker {
        let clock = NSDatePicker()
        clock.datePickerStyle = .textFieldAndStepper
        clock.locale = Locale(identifier: L("zh_CN", "en_GB"))
        clock.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
        clock.controlSize = .small
        clock.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        clock.target = context.coordinator
        clock.action = #selector(Target.update)
        clock.setAccessibilityLabel(title)
        return clock
    }
    func updateNSView(_ view: NSDatePicker, context: Context) {
        context.coordinator.value = $time
        if view.timeZone != zone { view.timeZone = zone }
        if view.dateValue != time { view.dateValue = time }
    }
}
