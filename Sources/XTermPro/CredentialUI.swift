import SwiftUI

struct QuickLoginMenu: View {
    let input: String
    let library: Library
    @Binding var choice: QuickLogin
    let focus: () -> Void

    var body: some View {
        let target = input.isEmpty ? nil : try? Host.quick(input)
        let suggested = target.flatMap { library.suggestedCredential(for: $0) }
        let selected = selectedCredential(suggested)
        let label = selected?.name ?? (choice == .manual ? L("独立", "Manual") : "")
        Menu {
            option(.automatic, L("自动选择", "Automatic") + (suggested.map { " · " + $0.name } ?? ""))
            option(.manual, L("独立登录", "Individual login"))
            Divider()
            ForEach(library.credentials) { ref in
                option(
                    .shared(ref.id),
                    ref.name + " · " + (ref.login.user.nilIfEmpty ?? "OpenSSH")
                        + (library.defaultCredential == ref.id ? "  ★" : "")
                )
                .disabled(!ref.accepts(user: target?.login.user ?? "") || ref.login.missingKey)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "key")
                if !label.isEmpty {
                    Text(label).lineLimit(1).truncationMode(.tail)
                }
            }.font(.system(size: 12)).foregroundStyle(selected == nil ? Color.muted : .ice)
        }.menuStyle(.borderlessButton).menuIndicator(.visible)
            .frame(width: label.isEmpty ? 36 : 98)
            .help(
                selected.map { $0.name + " · " + ($0.login.user.nilIfEmpty ?? "OpenSSH") }
                    ?? L("选择本次登录凭据", "Choose a login for this connection")
            )
            .accessibilityLabel(L("快速连接凭据", "Quick Connect credentials"))
            .accessibilityValue(label.nilIfEmpty ?? L("自动选择", "Automatic"))
    }

    private func selectedCredential(_ suggested: Credential?) -> Credential? {
        switch choice {
        case .automatic: return suggested
        case .shared(let id): return library.credentials[id: id]
        case .manual: return nil
        }
    }

    private func option(_ login: QuickLogin, _ title: String) -> some View {
        Button {
            choice = login
            focus()
        } label: {
            if choice == login { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

struct CredentialList: View {
    let desk: Desk
    @ObservedObject var store: Catalog
    @Environment(\.dismiss) var dismiss
    @Local var editing: Credential?
    var body: some View {
        SheetShell(L("公共凭据", "Shared credentials"), "key", width: 580) {
            if !store.data.credentials.isEmpty {
                Hint(
                    L(
                        "新会话会预选默认账号。快速连接可点钥匙切换。已保存的会话保持原设置。",
                        "New sessions preselect the default. Use the key in Quick Connect to switch. Saved sessions keep their settings."
                    ))
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    if store.data.credentials.isEmpty {
                        Text(
                            L(
                                "可直接独立登录。多台主机使用同一账号时，可在这里添加公共凭据。",
                                "Sign in individually, or add a shared login here for several hosts.")
                        )
                        .foregroundStyle(Color.muted).padding(30)
                    }
                    ForEach(store.data.credentials) { item in
                        let n = store.data.hosts.filter { $0.credential == item.id }.count
                        HStack(spacing: 9) {
                            Image(systemName: "person.badge.key").foregroundStyle(Color.ice).font(.system(size: 16))
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(item.name).fontWeight(.medium)
                                    if store.data.defaultCredential == item.id {
                                        Text(L("默认", "Default")).font(.caption).foregroundStyle(Color.ice)
                                    }
                                }
                                Text(summary(item, count: n)).font(.caption).foregroundStyle(Color.muted)
                            }.lineLimit(1)
                            Spacer()
                            let active = store.data.defaultCredential == item.id
                            Button {
                                store.toggleDefaultCredential(item.id)
                            } label: {
                                Label(
                                    active ? L("取消默认", "Unset default") : L("设为默认", "Set default"),
                                    systemImage: active ? "star.fill" : "star")
                            }.buttonStyle(IceButton(compact: true)).fixedSize()
                            Tool("pencil", L("编辑", "Edit")) { editing = item }
                            Tool("trash", L("移除", "Remove")) { remove(item, n) }
                        }.padding(11).background(Color.panel, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }.frame(height: 236)
        } actions: {
            Button(L("添加公共凭据", "Add identity")) {
                var v = Credential()
                v.login.method = .password
                editing = v
            }.buttonStyle(IceButton())
            Spacer()
            Button(L("完成", "Done")) { dismiss() }.buttonStyle(IceButton(primary: true))
        }.sheet(item: $editing) { item in
            CredentialEditor(
                store: store, item: item, makeDefault: store.data.defaultCredential == item.id,
                networkText: item.networks?.map(\.description).joined(separator: ", ") ?? "", showNetworks: item.scoped)
        }
    }
    private func summary(_ item: Credential, count: Int) -> String {
        var parts = [item.login.user.nilIfEmpty ?? "OpenSSH"]
        if [.password, .automatic].contains(item.login.method), item.login.remember, store.secrets[item.id] != nil {
            parts.append(L("已记住密码", "Saved password"))
        } else if item.login.method == .password {
            parts.append(L("连接时询问", "Ask on login"))
        } else {
            parts.append(item.login.method.label)
        }
        parts.append(L("已关联 \(count) 台", "\(count) linked"))
        if let ranges = item.networks, !ranges.isEmpty {
            parts.append(L("\(ranges.count) 条 IP 规则", ranges.count == 1 ? "1 IP rule" : "\(ranges.count) IP rules"))
        }
        return parts.joined(separator: " · ")
    }
    func remove(_ item: Credential, _ n: Int) {
        let body = n > 0 ? L("\(n) 个会话将显示「凭据待补充」，重新指定后才可连接。", "\(n) sessions will require a replacement identity.") : ""
        if Dialog.confirm(L("删除凭据 ", "Delete identity ") + item.name + "?", body, L("删除", "Delete")) {
            store.change { d, s in
                if d.defaultCredential == item.id { d.defaultCredential = nil }
                d.credentials.delete(item.id)
                s[item.id] = nil
            }
        }
    }
}
struct CredentialEditor: View {
    @ObservedObject var store: Catalog
    @Local var item: Credential
    @Local var makeDefault: Bool
    @Local var networkText = ""
    @Local var showNetworks = false
    @Local var password = ""
    @Local var error = ""
    @Environment(\.dismiss) var dismiss
    var saved: Bool { store.secrets[item.id] != nil }
    var affected: [Host] { store.data.hosts.filter { $0.credential == item.id } }
    var body: some View {
        SheetShell(L("登录凭据", "Login identity"), "person.badge.key") {
            EditField(L("凭据名称", "Name"), $item.name, L("例如 生产运维账号", "e.g. Operations"))
            LoginFields(login: $item.login, password: $password, saved: saved, ssh: true)
            Toggle(L("新建会话时默认使用", "Default for new sessions"), isOn: $makeDefault)
            DisclosureGroup(L("按 IP 自动选择（可选）", "Auto-select by IP (optional)"), isExpanded: $showNetworks) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("192.0.2.0/24, 2001:db8::/48", text: $networkText)
                        .textFieldStyle(.roundedBorder).accessibilityLabel(L("IP 或网段", "IP or network"))
                    Text(
                        L(
                            "用逗号分隔 IP 或网段。填写后，仅对匹配的 IP 自动选择，快速连接时无需再选账号。",
                            "Separate IPs or networks with commas. Auto-selection is then limited to matching IPs, including Quick Connect."
                        )
                    )
                    .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 7)
            }
            if !affected.isEmpty {
                Hint(
                    L("此账号已关联 \(affected.count) 台主机。", "Linked to \(affected.count) hosts.") + " "
                        + affected.prefix(4).map(\.title).joined(separator: ", "), warning: true)
            }
            if !error.isEmpty { Text(error).foregroundStyle(Color.bad) }
        } actions: {
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button(L("保存", "Save")) { save() }.buttonStyle(IceButton(primary: true)).keyboardShortcut(.defaultAction)
        }
    }
    func save() {
        item.name = item.name.clean
        item.login.user = item.login.user.clean
        if item.login.method != .key { item.login.keyPath = "" }
        if [.challenge, .agent].contains(item.login.method) { item.login.remember = false }
        if item.login.remember && password.isEmpty && !saved {
            error = L("请输入密码或取消勾选「记住密码」。", "Enter a password or uncheck Remember.")
            return
        }
        if affected.contains(where: { !$0.transport.usesSSH }), ![.automatic, .password].contains(item.login.method) {
            error = L("关联 FTP 会话时请使用密码认证。", "FTP requires a password identity.")
            return
        }
        do {
            item.networks = try CredentialNetwork.parseList(networkText)
        } catch {
            showNetworks = true
            self.error = error.localizedDescription
            return
        }
        if store.saveCredential(item, password: password.nilIfEmpty, makeDefault: makeDefault) {
            password = ""
            dismiss()
        } else {
            error = store.issue ?? ""
        }
    }
}
struct BulkEditor: View {
    let desk: Desk
    @ObservedObject var store: Catalog
    let ids: Set<UUID>
    @Local var changes = Set<String>()
    @Local var item = Host()
    @Local var error = ""
    @Environment(\.dismiss) var dismiss
    var body: some View {
        SheetShell(L("批量编辑 · \(ids.count) 个会话", "Bulk edit · \(ids.count) sessions"), "checklist", width: 590) {
            Hint(
                L(
                    "仅替换勾选的属性。主机地址和名称始终保留，未勾选的属性不变。",
                    "Only checked properties are replaced. Hostnames and addresses stay unchanged."))
            row("folder", L("分组", "Group")) { FolderPicker(library: store.data, id: $item.folder) }
            if !store.data.credentials.isEmpty || changes.contains("credential") {
                row("credential", L("公共凭据", "Identity")) {
                    Picker("", selection: $item.credential) {
                        Text(L("请选择", "Choose")).tag(nil as UUID?)
                        ForEach(store.data.credentials) { v in Text(v.name + " · " + v.login.user).tag(Optional(v.id)) }
                    }.labelsHidden()
                }
            }
            row("port", L("端口", "Port")) { TextField(L("默认", "Default"), text: $item.port) }
            row("tags", L("标签", "Tags")) {
                TextField(L("替换标签，逗号分隔", "Replace tags, comma-separated"), text: $item.tags)
            }
            row("note", L("备注", "Note")) { TextField(L("留空将清除备注", "Empty clears notes"), text: $item.note) }
            row("color", L("标识色", "Color")) { ColorStrip(choice: $item.color) }
            row("favorite", L("收藏", "Favorite")) { Toggle(L("加入收藏", "Favorite"), isOn: $item.favorite) }
            if changes.contains("credential") {
                Hint(
                    L(
                        "应用公共凭据会清除此批会话的独立登录信息。",
                        "Shared credentials replace individual logins for the selected sessions."), warning: true)
            }
            if !error.isEmpty { Text(error).foregroundStyle(Color.bad).lineLimit(3) }
        } actions: {
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button(L("应用 \(changes.count) 项修改", "Apply \(changes.count) changes")) { apply() }.buttonStyle(
                IceButton(primary: true)
            ).disabled(changes.isEmpty)
        }
    }
    func row<V: View>(_ key: String, _ title: String, @ViewBuilder content: () -> V) -> some View {
        HStack {
            Toggle(
                title,
                isOn: Binding(
                    get: { changes.contains(key) },
                    set: { on in if on { changes.insert(key) } else { changes.remove(key) } })
            ).frame(width: 135, alignment: .leading)
            content().disabled(!changes.contains(key)).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    func apply() {
        guard !changes.contains("credential") || item.credential != nil else {
            error = L("请先选择公共凭据", "Choose shared credentials first")
            return
        }
        if changes.contains("credential")
            && !Dialog.confirm(
                L("替换 \(ids.count) 个登录配置？", "Replace \(ids.count) logins?"),
                store.data.credentials[id: item.credential]?.name ?? "", L("替换", "Replace"))
        {
            return
        }
        if store.change({ d, s in try d.bulk(ids, changes: changes, item: item, secrets: &s) }) {
            dismiss()
            desk.message(L("已更新 \(ids.count) 个会话", "Updated \(ids.count) sessions"))
        } else {
            error = L("全部未更新。", "No updates applied. ") + (store.issue ?? "")
        }
    }
}
extension Library {
    mutating func bulk(_ ids: Set<UUID>, changes: Set<String>, item: Host, secrets: inout Secrets) throws {
        guard ids.isSubset(of: Set(hosts.map(\.id))) else {
            throw Failure(L("会话已变化，请重新选择", "Sessions changed. Reselect targets."))
        }
        for i in hosts.indices where ids.contains(hosts[i].id) {
            if changes.contains("folder") { hosts[i].folder = item.folder }
            if changes.contains("credential") {
                guard let ref = credentials[id: item.credential],
                    hosts[i].transport.usesSSH || [.automatic, .password].contains(ref.login.method)
                else { throw Failure(hosts[i].title + " · " + L("凭据类型不适用", "Incompatible credential")) }
                hosts[i].credential = item.credential
                hosts[i].login = Login()
                secrets[hosts[i].id] = nil
            }
            if changes.contains("tags") { hosts[i].tags = item.tags }
            if changes.contains("note") { hosts[i].note = item.note }
            if changes.contains("port") { hosts[i].port = item.port.clean }
            if changes.contains("color") { hosts[i].color = item.color }
            if changes.contains("favorite") { hosts[i].favorite = item.favorite }
            do { try hosts[i].validate() } catch { throw Failure(hosts[i].title + " · " + error.localizedDescription) }
        }
    }
}
