import AppKit
import SwiftUI

struct LogSearch {
    var query: String
    var regex: Bool
    var kind: String = ""
    func filter(_ events: [LogEvent]) throws -> [LogEvent] {
        let expression: NSRegularExpression?
        if regex && !query.isEmpty {
            guard query.count <= 512 else { throw Failure(L("正则表达式太长", "Regex is too long")) }
            expression = try NSRegularExpression(pattern: query, options: .caseInsensitive)
        } else {
            expression = nil
        }
        return events.filter { event in
            if !kind.isEmpty && event.kind != kind { return false }
            if let expression {
                return expression.firstMatch(
                    in: event.value, range: NSRange(event.value.startIndex..., in: event.value)) != nil
            }
            return event.value.containsText(query)
        }
    }
    func ranges(_ input: String) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let value = regex ? query : NSRegularExpression.escapedPattern(for: query)
        let expr = try? NSRegularExpression(pattern: value, options: .caseInsensitive)
        return expr?.matches(in: input, range: NSRange(input.startIndex..., in: input)).prefix(250).map(\.range) ?? []
    }
}
struct LogViewRow: View {
    let event: LogEvent
    let search: LogSearch
    var content: AttributedString {
        let value = event.value
        var text = AttributedString(value)
        if search.query.isEmpty { return text }
        for span in search.ranges(value) {
            if let range = Range(span, in: value), let start = AttributedString.Index(range.lowerBound, within: text),
                let end = AttributedString.Index(range.upperBound, within: text)
            {
                text[start..<end].foregroundColor = Color(0x37250F)
                text[start..<end].backgroundColor = Color(0xFFCF90)
            }
        }
        return text
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(event.when.stamp("HH:mm:ss")).foregroundStyle(Color.muted).fixedSize()
            if event.kind != "output" {
                Text(event.kind).foregroundStyle(event.kind == "errors" ? Color.bad : Color.ice).fontWeight(.medium)
            }
            Text(content).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).fixedSize(
                horizontal: false, vertical: true)
        }.font(.system(size: 12, design: .monospaced)).padding(.vertical, 2).padding(.horizontal, 15)
            .contextMenu { Button(L("复制此行", "Copy line")) { Dialog.copy(event.value) } }
    }
}
struct JournalPage: View {
    @ObservedObject var desk: Desk
    @ObservedObject var journal: Journal
    @Local var files = [LogFile]()
    @Local var active: URL?
    @Local var events = [LogEvent]()
    @Local var matches = [LogEvent]()
    @Local var hostFilter = ""
    @Local var period = TimeRange.all
    @Local var query = ""
    @Local var regex = false
    @Local var kind = ""
    @Local var error = ""
    @Local var busy = false
    @Local var replay = false
    @Local var allFiles = false
    @Local var generation = UUID()
    @Local var indexToken = UUID()
    @Local var searchToken = UUID()
    @Local var lastSearch = LogSearch(query: "", regex: false)
    @Local var title = ""
    @Local var archive: [URL] = []
    @Local var indexLoading = false
    var current: LogFile? { files.first { $0.url == active } }
    var list: [LogFile] {
        files.filter { v in
            (desk.logFilter == nil || v.meta.hostID == desk.logFilter) && period.includes(v.meta.date)
                && (v.meta.title + " " + v.meta.address).containsText(hostFilter)
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            HStack(spacing: 0) {
                caseList.frame(width: 263).background(Color.panel)
                Hairline(vertical: true)
                VStack(spacing: 0) {
                    searchBar
                    Hairline()
                    if !error.isEmpty { Hint(error, warning: true).padding(12) }
                    if busy { ProgressView().controlSize(.small).padding(8) }
                    if !events.isEmpty || current != nil || allFiles {
                        titleBar
                        Hairline()
                        if replay {
                            ReplayPane(events: events.filter(\.recorded)).id(active)
                        } else {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 1) {
                                    if matches.isEmpty && !busy {
                                        Text(L("没有匹配的记录", "No matching events")).foregroundStyle(Color.muted).padding(
                                            20)
                                    }
                                    ForEach(matches) { event in LogViewRow(event: event, search: lastSearch) }
                                }.padding(.vertical, 10)
                            }.id(searchToken)
                        }
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "doc.text.magnifyingglass").font(.system(size: 32)).foregroundStyle(
                                Color.ice)
                            Text(L("选择左侧的会话日志", "Select a session log")).font(.title3.weight(.medium))
                            Text(L("日志支持全文搜索，回放只显示已录制的输出。", "Search text or replay recorded output.")).foregroundStyle(
                                Color.muted)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.onAppear { reload() }.onChange(of: period) { _, _ in filterChanged() }.onChange(of: hostFilter) { _, _ in
            filterChanged()
        }
        .onChange(of: desk.logFilter) { _, _ in filterChanged() }
        .onChange(of: query) { _, _ in if !allFiles { search() } }
        .onChange(of: regex) { _, _ in if !allFiles { search() } }
        .onChange(of: kind) { _, _ in if !allFiles { search() } }
        .onDisappear {
            generation = UUID()
            searchToken = UUID()
            indexToken = UUID()
        }
    }
    var header: some View {
        HStack(spacing: 12) {
            Text(L("会话日志", "Session logs")).font(.system(size: 20, weight: .semibold))
            Circle().fill(journal.paused ? Color.hot : desk.prefs.enabled("log") ? .ice : .muted).frame(
                width: 7, height: 7)
            Text(
                journal.paused
                    ? L("已暂停", "Paused")
                    : desk.prefs.enabled("log") ? L("记录中", "Logging on") : L("全局关闭", "Global logging off")
            ).foregroundStyle(Color.muted)
            Spacer()
            Button(journal.paused ? L("恢复记录", "Resume") : L("暂停记录", "Pause")) {
                journal.paused.toggle()
                if journal.paused { for tab in desk.studio.allSessions { tab.stream?.pause() } }
            }.buttonStyle(IceButton(compact: true))
            Button(L("打开目录", "Open folder")) {
                do {
                    try Files.ensure(journal.root)
                    NSWorkspace.shared.open(journal.root)
                } catch { self.error = error.localizedDescription }
            }.buttonStyle(IceButton(compact: true))
            Tool("arrow.clockwise", L("刷新", "Refresh")) { reload() }
            Tool("gearshape", L("日志设置", "Log settings")) {
                desk.settingsSection = "logs"
                desk.activate(.settings)
            }
        }.padding(.horizontal, 20).frame(height: 57)
    }
    var caseList: some View {
        VStack(spacing: 9) {
            SearchBar(L("会话、IP 或用户名", "Host, IP or username"), text: $hostFilter).padding(.top, 13)
            HStack {
                Picker("", selection: $period) { ForEach(TimeRange.allCases) { r in Text(r.name).tag(r) } }
                    .labelsHidden().controlSize(.small)
                Spacer()
                if indexLoading { ProgressView().controlSize(.small) }
                Text(L("\(list.count) 份", "\(list.count) files")).foregroundStyle(Color.muted).font(.caption)
            }
            if desk.logFilter != nil {
                Button(L("清除会话限定", "Clear host filter")) { desk.logFilter = nil }.buttonStyle(.plain).foregroundStyle(
                    Color.ice)
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    if list.isEmpty && !indexLoading {
                        Text(L("这里还没有日志", "No logs available")).foregroundStyle(Color.muted).padding(.top, 28)
                    }
                    ForEach(list) { file in
                        Button {
                            select(file)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    if file.encrypted {
                                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(Color.ice)
                                    }
                                    Text(file.meta.title).fontWeight(.medium)
                                    Spacer()
                                    Text(bytes(file.size)).font(.caption2).foregroundStyle(Color.muted)
                                }
                                if !file.meta.address.isEmpty {
                                    Text(file.meta.address).font(.caption).foregroundStyle(Color.muted)
                                }
                                Text(file.meta.date.stamp()).font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Color.muted)
                            }.lineLimit(1).padding(10).contentShape(Rectangle()).background(
                                file.url == active ? Color.selected : .clear, in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain).contextMenu {
                            Button(L("显示日志文件", "Reveal log")) {
                                NSWorkspace.shared.activateFileViewerSelecting([file.url])
                            }
                            Button(L("删除此日志…", "Delete log…")) { remove([file]) }
                        }
                    }
                }
            }
            HStack {
                Button(L("打开回放…", "Load recording…")) { loadRecording() }.buttonStyle(.plain).foregroundStyle(Color.ice)
                Spacer()
                Menu {
                    Button(L("按保留策略清理", "Apply retention policy")) { remove(nil) }
                    Button(L("删除筛选出的日志…", "Delete matching logs…")) { remove(list) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 25)
            }.padding(.bottom, 12)
        }.padding(.horizontal, 12)
    }
    var searchBar: some View {
        HStack(spacing: 10) {
            SearchBar(L("搜索日志正文", "Search log contents"), text: $query) { search() }
            Toggle(L("正则", "Regex"), isOn: $regex).controlSize(.small)
            Picker("", selection: $kind) {
                Text(L("全部类型", "All types")).tag("")
                ForEach(["output", "commands", "connection", "batch", "files", "snippet", "errors"], id: \.self) {
                    type in Text(eventLabel(type)).tag(type)
                }
            }.labelsHidden().frame(width: 111).controlSize(.small)
            Button(L("跨日志搜索", "Search all")) { findAcross() }.buttonStyle(IceButton(compact: true)).disabled(
                query.isEmpty || list.isEmpty)
        }.padding(.horizontal, 16).frame(height: 55)
    }
    var titleBar: some View {
        HStack(spacing: 10) {
            Text(title).fontWeight(.medium).lineLimit(1)
            Text("\(matches.count) / \(events.count)").font(.caption).foregroundStyle(Color.muted)
            Spacer()
            Picker("", selection: $replay) {
                Text(L("正文", "Text")).tag(false)
                Text(L("回放", "Replay")).tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 116).controlSize(.small).disabled(allFiles)
            Tool("doc.on.doc", L("复制筛选结果", "Copy results"), size: 25) {
                Dialog.copy(matches.map(\.value).joined(separator: "\n"))
            }
            Menu {
                ForEach(["txt", "log", "html", "json", "xtplay"], id: \.self) { format in
                    Button(format.uppercased()) { export(format) }.disabled(
                        format == "xtplay" && matches.first(where: { $0.recorded }) == nil)
                }
            } label: {
                Label(L("导出", "Export"), systemImage: "square.and.arrow.up")
            }.menuStyle(.borderlessButton).fixedSize()
        }.padding(.horizontal, 16).frame(height: 43).background(Color.panel2)
    }
    func eventLabel(_ key: String) -> String {
        [
            "output": L("终端输出", "Output"), "commands": L("命令", "Commands"), "connection": L("连接", "Connections"),
            "batch": L("批量", "Batch"), "files": L("传输", "Files"), "snippet": L("快捷命令", "Snippets"),
            "errors": L("错误", "Errors"),
        ][key] ?? key
    }
    func filterChanged() {
        if active == nil || !list.contains(where: { $0.url == active }) {
            if let first = list.first {
                select(first)
            } else {
                generation = UUID()
                active = nil
                events = []
                matches = []
                allFiles = false
                busy = false
            }
        }
    }
    func reload() {
        indexLoading = true
        let id = UUID()
        indexToken = id
        journal.queue.async {
            let index = journal.index()
            DispatchQueue.main.async {
                guard indexToken == id else { return }
                indexLoading = false
                files = index
                if let file = current ?? list.first {
                    select(file)
                } else {
                    active = nil
                    matches = []
                    events = []
                    title = ""
                }
            }
        }
    }
    func select(_ file: LogFile) {
        active = file.url
        title = file.meta.title
        busy = true
        allFiles = false
        replay = false
        error = ""
        matches = []
        events = []
        let id = UUID()
        generation = id
        let key = journal.key
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try LogCodec.events(file, key: key) }
            DispatchQueue.main.async {
                guard generation == id else { return }
                busy = false
                switch result {
                case .success(let values):
                    events = values
                    search()
                case .failure(let e): error = e.localizedDescription
                }
            }
        }
    }
    func search() {
        if allFiles {
            findAcross()
            return
        }
        let id = UUID()
        let items = events
        let spec = LogSearch(query: query, regex: regex, kind: kind)
        searchToken = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard searchToken == id else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try spec.filter(items) }
                DispatchQueue.main.async {
                    guard searchToken == id else { return }
                    switch result {
                    case .success(let values):
                        matches = values
                        lastSearch = spec
                        error = ""
                    case .failure(let e):
                        error = e.localizedDescription
                        matches = []
                    }
                }
            }
        }
    }
    func findAcross() {
        guard !query.isEmpty else {
            if let first = list.first { select(first) }
            return
        }
        let files = list
        let key = journal.key
        let id = UUID()
        let spec = LogSearch(query: query, regex: regex, kind: kind)
        busy = true
        active = nil
        generation = id
        searchToken = id
        allFiles = true
        error = ""
        events = []
        matches = []
        replay = false
        title = L("跨日志搜索", "All log matches")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () -> [LogEvent] in
                var out = [LogEvent]()
                for file in files {
                    let rows = try spec.filter(LogCodec.events(file, key: key))
                    for var row in rows {
                        row.id = UUID()
                        row.value = file.meta.title + " · " + file.meta.date.stamp("MM-dd") + "   " + row.value
                        out.append(row)
                        if out.count >= 20000 { return out }
                    }
                }
                return out
            }
            DispatchQueue.main.async {
                guard id == generation else { return }
                busy = false
                switch result {
                case .success(let rows):
                    matches = rows
                    events = rows
                    lastSearch = spec
                    if rows.count >= 20000 {
                        error = L("仅显示前 20,000 条结果，请缩小时间范围。", "Showing first 20,000 matches. Narrow the period.")
                    }
                case .failure(let e): error = e.localizedDescription
                }
            }
        }
    }
    func remove(_ values: [LogFile]?) {
        let msg =
            values.map { L("删除 \($0.count) 份日志？", "Delete \($0.count) logs?") }
            ?? L("现在按保留策略清理日志？", "Apply retention now?")
        guard
            Dialog.confirm(
                msg, L("正在写入的日志会保留。清理操作无法撤销。", "Active logs are kept. This cannot be undone."), L("继续", "Continue"))
        else { return }
        journal.queue.async {
            do { try journal.cleanup(values) } catch { journal.report(error.localizedDescription) }
            DispatchQueue.main.async { reload() }
        }
    }
    func loadRecording() {
        guard let url = Dialog.files().first else { return }
        do {
            guard try FileEntry.local(url).size < 48 * 1024 * 1024 else { throw Failure(L("文件过大", "File too large")) }
            let list = try JSONDecoder().decode([LogEvent].self, from: Data(contentsOf: url)).filter(\.recorded)
            guard !list.isEmpty else { throw Failure(L("没有可回放内容", "Empty recording")) }
            generation = UUID()
            active = nil
            title = url.lastPathComponent
            events = list
            matches = list
            kind = ""
            query = ""
            allFiles = false
            busy = false
            replay = true
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    func export(_ ext: String) {
        guard let location = Dialog.destination(title.safeFilename + "-" + Date().stamp("yyyyMMdd-HHmmss") + "." + ext)
        else { return }
        if current?.encrypted == true || allFiles {
            guard
                Dialog.confirm(
                    L("导出未加密的文件？", "Export unencrypted data?"), location.path, L("导出", "Export"), destructive: false)
            else { return }
        }
        do {
            try Files.write(LogCodec.export(matches, format: ext), to: location)
            desk.message(L("已导出 ", "Exported ") + location.lastPathComponent)
        } catch { self.error = error.localizedDescription }
    }
}
