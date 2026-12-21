import AppKit
import SwiftUI

struct BatchPicker: View {
    @ObservedObject var desk: Desk
    @Local var folder: Bool
    @Local var selected = Set<UUID>()
    @Local var group: UUID?
    @Local var query = ""
    @Environment(\.dismiss) var dismiss
    var hosts: [Session] {
        if folder {
            let ids = group.map(desk.library.descendants) ?? []
            return desk.eligible.filter { tab in
                guard let h = desk.library.hosts[id: tab.host?.id] else { return false }
                return h.folder.map(ids.contains) ?? (group == nil)
            }
        }
        return desk.eligible
    }
    var matching: [Session] { hosts.filter { ($0.title + " " + ($0.displayHost?.address ?? "")).containsText(query) } }
    var chosen: [Session] { hosts.filter { selected.contains($0.id) } }
    var body: some View {
        SheetShell(L("选择发送目标", "Choose targets"), "square.stack.3d.up", width: 586) {
            HStack {
                Picker("", selection: $folder) {
                    Text(L("指定会话", "Sessions")).tag(false)
                    Text(L("会话分组", "Group")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 208)
                if folder {
                    FolderPicker(library: desk.library, id: $group)
                } else {
                    SearchBar(L("查找已连接的会话", "Filter connected sessions"), text: $query)
                }
            }
            HStack {
                Text(L("已选 \(chosen.count) / \(hosts.count)", "Selected \(chosen.count) / \(hosts.count)")).fontWeight(
                    .semibold)
                Spacer()
                Button(L("全部选中", "Select all")) { selected.formUnion(matching.map(\.id)) }.buttonStyle(.plain)
                    .foregroundStyle(Color.ice)
                Button(L("清空", "Clear")) { selected = [] }.buttonStyle(.plain).foregroundStyle(Color.ice)
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    if matching.isEmpty {
                        Text(L("没有可选的已连接会话", "No eligible connections")).foregroundStyle(Color.muted).padding(40)
                    }
                    ForEach(matching) { tab in
                        Button {
                            if !selected.insert(tab.id).inserted { selected.remove(tab.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected.contains(tab.id) ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(Color.ice)
                                Text(tab.title).fontWeight(.medium).lineLimit(1)
                                if desk.active === tab {
                                    Text(L("当前", "Current")).foregroundStyle(Color.ice).font(.caption)
                                }
                                Spacer()
                                Text(tab.displayHost?.address ?? "localhost").font(
                                    .system(size: 12, design: .monospaced)
                                ).lineLimit(1).foregroundStyle(Color.muted)
                                if !tab.syncSafe {
                                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Color.hot)
                                }
                            }.padding(.horizontal, 12).frame(height: 36).contentShape(Rectangle())
                                .background(
                                    selected.contains(tab.id) ? Color.selected : Color.panel,
                                    in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(height: 222)
            Hint(
                L(
                    "仅列出同类型的在线终端。新连接不会自动加入。目标断开或重新登录后需再次选择。",
                    "Only connected terminals of the same kind appear. New connections stay out. Reselect after reconnecting."
                ))
        } actions: {
            Button(L("仅当前会话", "Current only")) {
                desk.resetBatch()
                dismiss()
            }.buttonStyle(.plain).foregroundStyle(Color.ice)
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button(L("选中 \(chosen.count) 个目标", "Select \(chosen.count)")) {
                desk.choose(folder ? .folder : .selected, items: chosen)
                dismiss()
            }.buttonStyle(IceButton(primary: true)).disabled(chosen.isEmpty)
        }
        .onAppear {
            group = desk.active?.host?.folder
            selected = folder ? Set(hosts.map(\.id)) : Set(desk.targetList.map(\.id))
        }
        .onChange(of: group) { _, _ in if folder { selected = Set(hosts.map(\.id)) } }
        .onChange(of: folder) { _, _ in
            query = ""
            selected = Set(hosts.map(\.id))
        }
    }
}
struct ResultBoard: View {
    @ObservedObject var desk: Desk
    var current: BatchResult? { desk.results[id: desk.selectedResult] ?? desk.results.first }
    var running: [BatchResult] { desk.results.filter { $0.status == .queued || $0.status == .running } }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Text(L("独立执行结果", "Task results")).font(.system(size: 17, weight: .semibold))
                if let first = desk.results.first {
                    Text(first.command).lineLimit(1).font(.system(size: 12, design: .monospaced)).foregroundStyle(
                        Color.muted)
                }
                Spacer()
                Button(L("返回终端", "Back to terminal")) {
                    desk.showResults = false
                    desk.active?.view.focus()
                }.buttonStyle(IceButton(compact: true))
            }.padding(.horizontal, 17).frame(height: 52)
            Hairline()
            HStack {
                Text(L("目标会话", "Target")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L("主机与账号", "Host & login")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L("状态", "Status")).frame(width: 78, alignment: .leading)
                Text(L("退出码", "Exit")).frame(width: 66)
                Text(L("耗时", "Elapsed")).frame(width: 62, alignment: .trailing)
            }.padding(.horizontal, 18).frame(height: 30).foregroundStyle(Color.muted).background(Color.panel)
            GeometryReader { geo in
                VStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(desk.results) { result in
                                Button {
                                    desk.selectedResult = result.id
                                } label: {
                                    HStack {
                                        Text(result.title).frame(maxWidth: .infinity, alignment: .leading)
                                        Text(result.address).frame(maxWidth: .infinity, alignment: .leading)
                                        Text(result.status.name).foregroundStyle(result.status.color).frame(
                                            width: 78, alignment: .leading)
                                        Text(result.code.map(String.init) ?? "—").frame(width: 66)
                                        Text(result.duration == 0 ? "—" : String(format: "%.2f s", result.duration))
                                            .frame(width: 62, alignment: .trailing)
                                    }.lineLimit(1).monospacedDigit().padding(.horizontal, 18).frame(height: 31)
                                        .background(desk.selectedResult == result.id ? Color.selected : .clear)
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                    }.frame(height: min(geo.size.height * 0.45, CGFloat(desk.results.count) * 32))
                    Hairline()
                    if let row = current { ResultText(row: row) }
                }
            }
            Hairline()
            HStack(spacing: 14) {
                Text(L("共 \(desk.results.count) 台", "Total \(desk.results.count)"))
                Text(L("完成 ", "Done ") + String(desk.results.filter { $0.status == .done }.count)).foregroundStyle(
                    Color.good)
                Text(
                    L("异常 ", "Issues ")
                        + String(
                            desk.results.filter { [.error, .unknown, .timeout, .cancelled].contains($0.status) }.count)
                ).foregroundStyle(Color.hot)
                Spacer()
                if !running.isEmpty {
                    Button(L("停止等待", "Stop waiting")) { for r in running { r.cancelled.with { $0 = true } } }
                        .buttonStyle(IceButton(compact: true))
                }
                Button(L("导出", "Export")) {
                    if let url = Dialog.destination("XTerm-Pro-\(Date().stamp("yyyyMMdd-HHmmss")).txt") {
                        let result = desk.results.map {
                            [$0.title, $0.address, $0.status.name, $0.command, $0.stdout, $0.stderr].joined(
                                separator: "\n")
                        }.joined(separator: "\n\n")
                        do { try Files.write(result.utf8Data, to: url) } catch {
                            desk.message(error.localizedDescription)
                        }
                    }
                }.buttonStyle(IceButton(compact: true))
                Button(L("查看对应主机", "Show terminal")) {
                    if let target = desk.studio.allSessions.first(where: { $0.id == current?.tabID }),
                        let win = target.desk
                    {
                        desk.showResults = false
                        win.activate(.terminal)
                        win.select(target)
                        win.window?.makeKeyAndOrderFront(nil)
                    }
                }.buttonStyle(IceButton(primary: true, compact: true))
            }.padding(.horizontal, 16).frame(height: 45)
        }.font(.system(size: 12)).background(Color.canvas)
    }
}
struct ResultText: View {
    @ObservedObject var row: BatchResult
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(row.title + "  /  " + L("标准输出与错误", "Output & errors")).fontWeight(.medium)
                Spacer()
                Button(L("复制输出", "Copy output")) { Dialog.copy(row.stdout + "\n" + row.stderr) }.buttonStyle(.plain)
                    .foregroundStyle(Color.ice)
            }
            if [.timeout, .unknown, .cancelled].contains(row.status) {
                Hint(
                    L(
                        "无法确认远端任务是否结束。请先检查主机状态再重试。",
                        "The remote task may still be running. Check the host before retrying."), warning: true)
            }
            ScrollView([.horizontal, .vertical]) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.stdout)
                    if !row.stderr.isEmpty { Text(verbatim: row.stderr).foregroundStyle(Color.bad) }
                }.textSelection(.enabled).font(.system(size: 13, design: .monospaced)).fixedSize()
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.padding(.horizontal, 18).padding(.vertical, 12)
    }
}
