import AppKit
import SwiftUI

struct TransferTarget: Identifiable {
    let host: Host
    let session: Session?
    var id: UUID { session?.id ?? host.id }
    var title: String { session?.title ?? host.title }
    var token: EndpointToken? { session?.serial }
}
struct TransferRequest {
    let urls: [URL]
    let remote: String
    let destination: URL?
    let scp: Bool
    func send(_ target: Session) {
        guard let host = target.host, let desk = target.desk, target.live, target.site != nil, !desk.store.isLocked
        else { return }
        if let destination {
            let local = destination.appendingPathComponent(remote.leaf)
            let request = TransferRecord(
                hostID: host.id, title: target.title, direction: .download, name: remote.leaf, remote: remote,
                local: local, scp: scp)
            desk.studio.transfers.add(request, session: target)
        } else {
            desk.upload(urls, target: target, directory: remote, scp: scp, confirmed: true)
        }
    }
}
struct TransferPicker: View {
    @ObservedObject var desk: Desk
    let urls: [URL]
    let initial: Session
    @Local var remote: String
    @Local var batch: Bool
    var down = false
    @Local var groupMode = false
    @Local var group: UUID?
    @Local var chosen = Set<UUID>()
    @Local var destination: URL?
    @Local var error = ""
    @Local var browse = false
    @Local var pathMatches = ""
    @Local var tokens = [UUID: EndpointToken]()
    @Environment(\.dismiss) var dismiss
    var online: [TransferTarget] {
        desk.studio.allSessions.compactMap { tab in
            guard tab.live, tab.site != nil, let h = tab.displayHost else { return nil }
            return TransferTarget(host: h, session: tab)
        }
    }
    var choices: [TransferTarget] {
        if !groupMode { return online }
        let ids = group.map(desk.library.descendants) ?? []
        let items = desk.library.hosts.filter { $0.folder.map(ids.contains) ?? (group == nil) }
        let list = online
        return items.map { h in list.first { $0.host.id == h.id } ?? TransferTarget(host: h, session: nil) }
    }
    var selected: [TransferTarget] { choices.filter { chosen.contains($0.id) } }
    var title: String {
        down ? L("批量下载", "Batch download") : batch ? L("批量上传", "Batch upload") : L("确认上传位置", "Confirm destination")
    }
    var body: some View {
        SheetShell(title, down ? "arrow.down.doc" : "arrow.up.doc", width: 592) {
            if !down {
                Text(
                    urls.prefix(3).map(\.lastPathComponent).joined(separator: "、") + (urls.count > 3 ? "…" : "")
                        + "  ·  " + L("\(urls.count) 项", "\(urls.count) items")
                ).lineLimit(1).fontWeight(.medium)
            }
            if initial.cwdUnverified && !initial.nested && !batch {
                Hint(
                    L(
                        "终端报告的主机名与登录地址不一致，请核对下方实际端点与目录。",
                        "The reported hostname differs from the login address. Verify the actual endpoint and path."),
                    warning: true)
            }
            if initial.nested || (remote.isEmpty && !batch) {
                Hint(
                    L(
                        "无法可靠判断终端所在目录。手动登录到另一台主机后，文件传输仍使用原会话，请核对地址与路径。",
                        "The shell folder is unknown. Transfers use the original session even after nested SSH. Check the endpoint and path."
                    ), warning: true)
            }
            if !batch {
                HStack {
                    Text(L("实际文件连接", "File connection")).foregroundStyle(Color.muted)
                    Spacer()
                    Text(initial.title + "   ·   " + (initial.displayHost?.address ?? "")).foregroundStyle(Color.ice)
                        .lineLimit(1)
                }
            } else {
                chooseTargets
            }
            FieldBox(down ? L("远端文件或文件夹的绝对路径", "Absolute remote path") : L("远端目标目录", "Remote folder")) {
                HStack {
                    TextField(down ? "/var/log/app.log" : "/home/user", text: $remote)
                    Button(L("浏览…", "Browse…")) { browse = true }.buttonStyle(IceButton(compact: true)).disabled(
                        selected.first?.session?.site == nil)
                }
            }
            if down {
                HStack {
                    Text(
                        destination?.path
                            ?? L("选择本地目录，下载内容将按主机分开保存", "Choose a local directory. Each host gets its own folder.")
                    ).lineLimit(2).truncationMode(.middle).foregroundStyle(Color.muted)
                    Spacer()
                    Button(L("选择…", "Choose…")) {
                        if let folder = Dialog.files(folders: true).first { destination = folder }
                    }.buttonStyle(IceButton(compact: true))
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(Color.bad).lineLimit(2) }
        } actions: {
            Text(L("同名时逐个询问", "Confirm file conflicts")).font(.caption).foregroundStyle(Color.muted)
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button((down ? L("开始下载", "Download") : L("开始上传", "Upload")) + (batch ? " · \(selected.count)" : "")) {
                start()
            }.buttonStyle(IceButton(primary: true)).disabled(
                chosen.isEmpty || remote.isEmpty || (down && destination == nil))
        }.onAppear {
            chosen = [initial.id]
            group = initial.host?.folder
            tokens = Dictionary(uniqueKeysWithValues: online.compactMap { v in v.token.map { (v.id, $0) } })
            if !batch && initial.nested { remote = "" }
        }.sheet(isPresented: $browse) {
            if let session = selected.first?.session {
                RemoteFolderPicker(tab: session, allowFile: down, path: $remote)
            }
        }
    }
    @ViewBuilder var chooseTargets: some View {
        HStack {
            Picker("", selection: $groupMode) {
                Text(L("已连接", "Connected")).tag(false)
                Text(L("按分组", "Group")).tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 184)
            if groupMode { FolderPicker(library: desk.library, id: $group) }
            Spacer()
            Button(L("全选", "All")) { chosen = Set(choices.map(\.id)) }.buttonStyle(.plain).foregroundStyle(Color.ice)
            Button(L("清空", "None")) { chosen = [] }.buttonStyle(.plain).foregroundStyle(Color.ice)
        }.onChange(of: groupMode) { _, enabled in chosen = enabled ? Set(choices.map(\.id)) : [initial.id] }
            .onChange(of: group) { _, _ in if groupMode { chosen = Set(choices.map(\.id)) } }
        ScrollView {
            LazyVStack(spacing: 3) {
                ForEach([false, true], id: \.self) { offline in
                    let rows = choices.filter { ($0.session == nil) == offline }
                    if !rows.isEmpty {
                        HStack {
                            Text(offline ? L("离线 · 需确认连接", "Offline · Confirm login") : L("在线", "Connected")).font(
                                .caption
                            ).foregroundStyle(offline ? Color.hot : Color.muted)
                            Spacer()
                        }
                    }
                    ForEach(rows) { v in
                        Toggle(
                            isOn: Binding(
                                get: { chosen.contains(v.id) },
                                set: { on in
                                    if on {
                                        chosen.insert(v.id)
                                        tokens[v.id] = v.token
                                    } else {
                                        chosen.remove(v.id)
                                    }
                                })
                        ) {
                            HStack {
                                Text(v.title)
                                Spacer()
                                Text(v.host.transport.rawValue + " · " + v.host.address).foregroundStyle(Color.muted)
                                    .font(.system(size: 12, design: .monospaced))
                            }.lineLimit(1)
                        }.padding(.horizontal, 10).frame(height: 32).background(
                            Color.panel, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
        }.frame(height: 154)
    }
    func start() {
        let list = selected
        guard !list.isEmpty, list.count == chosen.count,
            list.allSatisfy({ v in v.session == nil || v.token == tokens[v.id] })
        else {
            error = L("连接已变更，请重新选择目标。", "Connections changed. Select targets again.")
            return
        }
        let path = remote
        guard path.first == "/", path.isLine, !path.split(separator: "/").contains(".."),
            !down || FileEntry.legalLeaf(path.leaf)
        else {
            error = L("请输入完整的绝对路径", "Provide an absolute path")
            return
        }
        let offline = list.filter { $0.session == nil }
        if !offline.isEmpty {
            let summary = offline.prefix(8).map { $0.title + "   " + $0.host.host }.joined(separator: "\n")
            guard
                Dialog.confirm(
                    L("先连接 \(offline.count) 台离线服务器？", "Connect \(offline.count) offline hosts?"),
                    summary + "\n\n"
                        + L("成功登录后将按表单自动传输到 ", "After successful login the selected transfer will start at ") + path,
                    L("连接并传输", "Connect & transfer"), destructive: false)
            else { return }
        }
        let useSCP = desk.fileBrowser.useSCP
        dismiss()
        DispatchQueue.main.async {
            guard !desk.store.isLocked else { return }
            for target in list {
                let subdir =
                    target.title.safeFilename + "-" + String(target.host.id.uuidString.prefix(6))
                    + (list.filter { $0.host.id == target.host.id }.count > 1
                        ? "-" + String(target.id.uuidString.prefix(4)) : "")
                let request = TransferRequest(
                    urls: urls, remote: path, destination: destination?.appendingPathComponent(subdir),
                    scp: useSCP && target.host.transport.usesSSH)
                if let tab = target.session, tab.serial == tokens[target.id] {
                    request.send(tab)
                } else if target.session == nil, desk.library.hosts[id: target.host.id] == target.host {
                    let tab = desk.open(target.host, start: false, selectNow: false)
                    tab.pendingTransfer = request
                    tab.start()
                } else {
                    desk.message(L("目标已变化，已跳过 ", "Target changed, skipped ") + target.title)
                }
            }
            if batch {
                desk.fileBrowser.showQueue = true
                desk.activate(.files)
            }
        }
    }
}
struct RemoteFolderPicker: View {
    let tab: Session
    let allowFile: Bool
    @Binding var path: String
    @Local var current = ""
    @Local var rows = [FileEntry]()
    @Local var busy = false
    @Local var error = ""
    @Environment(\.dismiss) var dismiss
    var body: some View {
        SheetShell(L("浏览远程目录", "Browse remote folders") + " · " + tab.title, "folder") {
            HStack {
                Tool("arrow.up", L("上一级", "Up")) { load(current.remoteParent) }.disabled(busy || current == "/")
                Text(current).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
            }
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(rows) { file in
                        Button {
                            if file.directory {
                                load(file.path)
                            } else {
                                path = file.path
                                dismiss()
                            }
                        } label: {
                            HStack {
                                Image(systemName: file.icon).foregroundStyle(Color.ice)
                                Text(file.name).lineLimit(1)
                                Spacer()
                                if file.directory { Image(systemName: "chevron.right").font(.caption) }
                            }.padding(.horizontal, 9).frame(height: 31).background(
                                Color.panel, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain).disabled(busy)
                    }
                }
            }.frame(height: 272)
            if !error.isEmpty { Text(error).foregroundStyle(Color.hot) }
        } actions: {
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button(L("选择此目录", "Use folder")) {
                path = current
                dismiss()
            }.buttonStyle(IceButton(primary: true)).disabled(busy || current.isEmpty || (allowFile && current == "/"))
        }.onAppear { load(nil) }
    }
    func load(_ value: String?) {
        guard let endpoint = tab.site else { return }
        busy = true
        error = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await offMain { () throws -> (String, [FileEntry]) in
                    let fs = try endpoint.open()
                    defer { fs.close() }
                    let dir = try value ?? fs.home()
                    return (dir, try fs.list(dir))
                }
                current = result.0
                rows = result.1.filter { $0.directory || allowFile && $0.kind == .file }
            } catch { self.error = error.localizedDescription }
        }
    }
}
