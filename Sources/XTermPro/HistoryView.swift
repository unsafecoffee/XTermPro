import SwiftUI

enum TimeRange: Int, CaseIterable, Identifiable {
    case all = 0
    case day = 1
    case week = 7
    case month = 30
    case quarter = 90
    var id: Self { self }
    var name: String { self == .all ? L("所有时间", "All time") : L("最近 \(rawValue) 天", "Last \(rawValue) days") }
    func includes(_ date: Date) -> Bool { self == .all || Date().timeIntervalSince(date) <= Double(rawValue) * 86400 }
}
struct HistoryView: View {
    let desk: Desk
    @ObservedObject var journal: Journal
    @Local var query = ""
    @Local var current = false
    @Local var period = TimeRange.all
    @Local var editing: Snippet?
    @Environment(\.dismiss) var dismiss
    @FocusState private var focus: Bool
    var list: [HistoryItem] {
        journal.history.filter { v in
            (!current || v.hostID == desk.active?.host?.id) && period.includes(v.date)
                && (v.title + " " + v.command).containsText(query)
        }
    }
    var body: some View {
        SheetShell(L("命令历史", "Command history"), "clock.arrow.circlepath", width: 690) {
            HStack {
                SearchBar(L("搜索命令或主机名", "Search by command or host"), text: $query) {
                    if let item = list.first { use(item) }
                }.focused($focus)
                Picker("", selection: $period) { ForEach(TimeRange.allCases) { r in Text(r.name).tag(r) } }
                    .labelsHidden().frame(width: 130)
                Toggle(L("当前会话", "Current"), isOn: $current)
            }
            ScrollView {
                LazyVStack(spacing: 5) {
                    if list.isEmpty {
                        Text(L("暂无匹配的命令", "No matching commands")).foregroundStyle(Color.muted).padding(36)
                    }
                    ForEach(list) { v in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(v.command).font(.system(size: 13, design: .monospaced)).lineLimit(3)
                                Text(v.title + "   ·   " + v.date.stamp()).font(.caption).foregroundStyle(Color.muted)
                                    .lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).onTapGesture(
                                count: 2
                            ) { use(v) }
                            Tool("doc.on.doc", L("复制", "Copy")) { Dialog.copy(v.command) }
                            Tool("star", L("收藏", "Save snippet")) { editing = Snippet(name: "", command: v.command) }
                            Tool("arrow.down.to.line", L("填入撰写栏", "Insert")) { use(v) }
                            Tool("minus.circle", L("删除", "Delete")) {
                                journal.history.delete(v.id)
                                journal.saveHistory()
                            }
                        }.padding(10).background(Color.panel, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }.frame(height: 318)
        } actions: {
            Text(L("\(list.count) 条记录", "\(list.count) entries")).foregroundStyle(Color.muted)
            Button(L("清除筛选结果…", "Clear filtered…")) {
                let ids = Set(list.map(\.id))
                if Dialog.confirm(
                    L("清除 \(ids.count) 条命令历史？", "Delete \(ids.count) history entries?"),
                    L("本操作不影响日志。", "Logs are unchanged."), L("清除", "Clear"))
                {
                    journal.history.removeAll { ids.contains($0.id) }
                    journal.saveHistory()
                }
            }.buttonStyle(.plain).foregroundStyle(Color.bad).disabled(list.isEmpty)
            Spacer()
            Button(L("完成", "Done")) { dismiss() }.buttonStyle(IceButton(primary: true))
        }.sheet(item: $editing) { v in SnippetEdit(desk: desk, store: desk.store, item: v) }.onAppear { focus = true }
    }
    func use(_ item: HistoryItem) {
        guard desk.active != nil else {
            Dialog.copy(item.command)
            dismiss()
            desk.message(L("命令已复制", "Copied command"))
            return
        }
        dismiss()
        DispatchQueue.main.async { desk.insert(item.command) }
    }
}
