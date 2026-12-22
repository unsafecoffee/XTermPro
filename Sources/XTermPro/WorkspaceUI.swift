import AppKit
import SwiftUI

extension Desk {
    func saveWorkspace() {
        var layout = saveLayout("")
        guard !layout.tabs.isEmpty else {
            Dialog.warn(L("请先打开已保存的会话或本地终端", "Open a saved session or local terminal first"))
            return
        }
        let detail = L(
            "保存本窗口的标签、分屏比例和屏幕位置。临时远程连接及同步输入不会保存。",
            "Save this window's tabs, splits and position. Temporary connections and broadcast state are excluded.")
        guard
            let name = Dialog.input(L("保存工作区", "Save workspace"), hint: L("工作区名称", "Workspace name"), detail: detail)?
                .clean.nilIfEmpty
        else { return }
        layout.name = name
        if store.update({ $0.workspaces.append(layout) }) { message(L("已保存工作区", "Workspace saved") + " · " + name) }
    }
}
struct WorkspaceList: View {
    let desk: Desk
    @ObservedObject var store: Catalog
    @Environment(\.dismiss) var dismiss
    @Local var connect = false
    @Local var newWindow = true
    var body: some View {
        SheetShell(L("工作区", "Workspaces"), "square.grid.2x2", width: 645) {
            HStack {
                Toggle(L("在新窗口打开", "New window"), isOn: $newWindow)
                Toggle(L("打开并连接", "Connect on open"), isOn: $connect)
                Spacer()
                Button(L("保存当前布局…", "Save layout…")) { desk.saveWorkspace() }.buttonStyle(IceButton(compact: true))
            }
            ScrollView {
                LazyVStack(spacing: 7) {
                    if store.data.workspaces.isEmpty {
                        Text(L("打开几个会话，排好分屏后保存即可重复使用。", "Arrange your panes, then save this window for next time."))
                            .foregroundStyle(Color.muted).padding(.top, 22)
                    }
                    ForEach(store.data.workspaces) { item in
                        HStack(spacing: 10) {
                            Image(systemName: "rectangle.split.2x2").font(.title2).foregroundStyle(Color.ice)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.name).fontWeight(.semibold)
                                Text(
                                    L("\(item.tabs.count) 个标签", "\(item.tabs.count) tabs") + "   ·   "
                                        + (item.dock != nil
                                            ? L("停靠分屏", "Docked panes")
                                            : item.paneFrames == nil ? item.style.label : L("自由布局", "Free layout"))
                                        + "   ·   " + (item.screen ?? "")
                                ).font(.caption).foregroundStyle(Color.muted)
                                Text(
                                    item.tabs.map { v in
                                        v.customName.nilIfEmpty ?? store.data.hosts[id: v.hostID]?.title
                                            ?? (v.hostID == nil ? L("本地终端", "Local") : L("已移除", "Removed"))
                                    }.joined(separator: "  /  ")
                                ).font(.caption).foregroundStyle(Color.muted)
                            }.lineLimit(1)
                            Spacer()
                            Tool("pencil", L("重命名", "Rename")) { rename(item) }
                            Tool("doc.on.doc", L("复制", "Duplicate")) {
                                var copy = item
                                copy.id = UUID()
                                copy.name += L(" 副本", " copy")
                                store.update { $0.workspaces.append(copy) }
                            }
                            Tool("trash", L("删除", "Delete")) {
                                if Dialog.confirm(L("删除工作区？", "Delete workspace?"), item.name, L("删除", "Delete")) {
                                    store.update { $0.workspaces.delete(item.id) }
                                }
                            }
                            Button(L("恢复", "Open")) { launch(item) }.buttonStyle(
                                IceButton(primary: true, compact: true))
                        }.padding(13).background(Color.panel, in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }.frame(height: 292)
            Hint(
                L(
                    "仅恢复标签时不会连接服务器。恢复后默认只向当前会话发送命令。",
                    "Offline restore opens tabs without connecting. Broadcast stays off."))
        } actions: {
            Spacer()
            Button(L("完成", "Done")) { dismiss() }.buttonStyle(IceButton())
        }
    }
    func rename(_ item: Layout) {
        guard let name = Dialog.input(L("工作区名称", "Workspace name"), item.name)?.clean.nilIfEmpty else { return }
        var v = item
        v.name = name
        store.update { $0.workspaces.upsert(v) }
    }
    func launch(_ item: Layout) {
        if connect && item.tabs.count > 8
            && !Dialog.confirm(
                L("打开并连接？", "Connect sessions?"), L("包含 \(item.tabs.count) 个标签", "Includes \(item.tabs.count) tabs"),
                L("连接", "Connect"), destructive: false)
        {
            return
        }
        dismiss()
        DispatchQueue.main.async {
            if newWindow {
                _ = desk.studio.newWindow(item, connect: connect)
            } else {
                desk.activate(.terminal)
                desk.restore(item, connect: connect)
            }
        }
    }
}
struct TunnelList: View {
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    @Local var editing: Tunnel?
    @Local var pending = Set<UUID>()
    @Local var errors = [UUID: String]()
    @Environment(\.dismiss) var dismiss
    var body: some View {
        SheetShell(L("SSH 隧道", "SSH tunnels"), "arrow.left.arrow.right", width: 666) {
            Hint(
                L(
                    "转发请求使用 127.0.0.1 作为监听地址。远程监听仍受服务器 GatewayPorts 配置影响。关闭关联连接将结束转发。",
                    "Requests use 127.0.0.1. Server GatewayPorts policy affects remote listeners. Disconnecting closes related forwards."
                ))
            ScrollView {
                LazyVStack(spacing: 8) {
                    if store.data.tunnels.isEmpty {
                        Text(L("可添加本地转发、远程转发或动态 SOCKS5。", "Create a local, remote or dynamic SOCKS5 forward."))
                            .foregroundStyle(Color.muted).padding(.top, 36)
                    }
                    ForEach(store.data.tunnels) { t in
                        let active = desk.studio.tunnels[t.id] != nil
                        let waiting = pending.contains(t.id)
                        HStack(spacing: 9) {
                            Circle().fill(active ? Color.good : errors[t.id] != nil ? .bad : .muted).frame(
                                width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(t.name + "   ·   " + t.kind.label).fontWeight(.medium)
                                Text(
                                    (store.data.hosts[id: t.hostID]?.title ?? L("未找到主机", "Host unavailable")) + "   "
                                        + t.spec
                                ).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.muted)
                                    .textSelection(.enabled)
                                if let error = errors[t.id] {
                                    Text(error).font(.caption).foregroundStyle(Color.bad).textSelection(.enabled)
                                }
                            }
                            Spacer()
                            if waiting { ProgressView().controlSize(.small) }
                            Text(active ? L("运行中", "Active") : L("未运行", "Stopped")).font(.caption).foregroundStyle(
                                active ? Color.good : .muted)
                            Tool("pencil", L("编辑", "Edit")) { editing = t }.disabled(active || waiting)
                            Tool("trash", L("删除", "Delete")) {
                                if Dialog.confirm(L("删除隧道配置？", "Delete tunnel?"), t.name, L("删除", "Delete")) {
                                    store.update { $0.tunnels.delete(t.id) }
                                }
                            }.disabled(active || waiting)
                            Button(active ? L("停止", "Stop") : L("启动", "Start")) { run(t, start: !active) }.buttonStyle(
                                IceButton(primary: !active, compact: true)
                            ).disabled(waiting)
                        }.padding(12).background(Color.panel, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }.frame(height: 283)
        } actions: {
            Button(L("添加隧道…", "Add tunnel…")) {
                var t = Tunnel()
                t.hostID =
                    store.data.hosts.first { $0.id == desk.active?.host?.id && $0.transport.usesSSH }?.id
                    ?? store.data.hosts.first { $0.transport.usesSSH }?.id
                editing = t
            }.buttonStyle(IceButton())
            Spacer()
            Button(L("完成", "Done")) { dismiss() }.buttonStyle(IceButton(primary: true))
        }.sheet(item: $editing) { v in TunnelEditor(store: store, item: v) }
    }
    func run(_ t: Tunnel, start: Bool) {
        let studio = desk.studio
        let token = studio.tunnels[t.id]
        let tab = studio.allSessions.first { v in
            start ? v.host?.id == t.hostID && v.live && v.master != nil : token == v.serial
        }
        guard let tab else {
            if start, let host = store.data.hosts[id: t.hostID] {
                if Dialog.confirm(
                    L("需要先连接 SSH", "SSH connection required"), host.title + " · " + host.address,
                    L("连接并启动隧道", "Connect & start tunnel"), destructive: false)
                {
                    dismiss()
                    DispatchQueue.main.async {
                        let session = desk.open(host, start: false)
                        session.pendingTunnel = t
                        session.start()
                    }
                }
            } else {
                errors[t.id] = L("关联主机不可用", "The host is unavailable")
            }
            return
        }
        errors[t.id] = nil
        pending.insert(t.id)
        studio.tunnel(t, tab: tab, start: start) { msg in
            errors[t.id] = msg
            pending.remove(t.id)
        }
    }
}
struct TunnelEditor: View {
    @ObservedObject var store: Catalog
    @Local var item: Tunnel
    @Local var error = ""
    @Environment(\.dismiss) var dismiss
    var body: some View {
        SheetShell(L("转发配置", "Port forwarding"), "point.3.connected.trianglepath.dotted") {
            EditField(L("名称", "Name"), $item.name)
            FieldBox(L("SSH 服务器", "SSH server")) {
                Picker("", selection: $item.hostID) {
                    Text(L("选择已保存的会话", "Select saved host")).tag(nil as UUID?)
                    ForEach(store.data.hosts.filter { $0.transport.usesSSH }) { v in
                        Text(v.title + " · " + v.host).tag(Optional(v.id))
                    }
                }.labelsHidden()
            }
            Picker("", selection: $item.kind) { ForEach(TunnelKind.allCases) { kind in Text(kind.label).tag(kind) } }
                .labelsHidden().pickerStyle(.segmented)
            EditField(
                item.kind == .remote ? L("远端监听端口", "Remote listen port") : L("本机监听端口", "Local listen port"),
                $item.listen)
            if item.kind != .dynamic {
                HStack {
                    EditField(L("目标地址", "Destination"), $item.destination)
                    EditField(L("目标端口", "Port"), $item.port).frame(width: 124)
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(Color.bad) }
        } actions: {
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button(L("保存", "Save")) {
                do {
                    guard item.hostID != nil else { throw Failure(L("请先保存一个 SSH 会话", "Save an SSH session first")) }
                    try item.validate()
                    if item.name.clean.isEmpty { item.name = item.kind.label + " · " + item.listen }
                    if store.update({ $0.tunnels.upsert(item) }) { dismiss() } else { error = store.issue ?? "" }
                } catch { self.error = error.localizedDescription }
            }.buttonStyle(IceButton(primary: true))
        }
    }
}
