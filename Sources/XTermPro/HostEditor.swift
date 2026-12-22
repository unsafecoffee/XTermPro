import AppKit
import SwiftUI

struct FolderPicker: View {
    let library: Library
    @Binding var id: UUID?
    var body: some View {
        Picker("", selection: $id) {
            Text(L("未分组", "Ungrouped")).tag(nil as UUID?)
            ForEach(library.folders) { f in Text(library.folderPath(f.id)).tag(Optional(f.id)) }
        }.labelsHidden().frame(maxWidth: .infinity)
    }
}
struct IdentityPicker: View {
    let library: Library
    @Binding var id: UUID?
    var body: some View {
        Picker("", selection: $id) {
            Text(L("独立登录", "Individual login")).tag(nil as UUID?)
            if let id, library.credentials[id: id] == nil { Text(L("凭据待补充", "Missing credential")).tag(Optional(id)) }
            ForEach(library.credentials) { v in
                Text(v.name + " · " + v.login.user + (library.defaultCredential == v.id ? "  ★" : "")).tag(
                    Optional(v.id))
            }
        }.labelsHidden().frame(maxWidth: .infinity)
    }
}
struct LoginFields: View {
    @Binding var login: Login
    @Binding var password: String
    var saved: Bool
    var ssh: Bool
    var body: some View {
        HStack(spacing: 14) {
            EditField(
                L("用户名", "Username"), $login.user, ssh ? L("留空使用 OpenSSH 设置", "Use OpenSSH default") : "anonymous")
            if ssh {
                FieldBox(L("认证方式", "Authentication")) {
                    Picker("", selection: $login.method) {
                        ForEach(LoginMethod.allCases) { m in Text(m.label).tag(m) }
                    }.labelsHidden().frame(maxWidth: .infinity)
                }
            }
        }
        if login.method == .key && ssh {
            if login.missingKey { Hint(L("请在这台 Mac 上选择私钥文件。", "Select a private key on this Mac."), warning: true) }
            FieldBox(L("私钥文件", "Identity file")) {
                HStack {
                    TextField("~/.ssh/id_ed25519", text: $login.keyPath)
                    Button(L("选择…", "Choose…")) { if let u = Dialog.files().first { login.keyPath = u.path } }
                        .buttonStyle(IceButton(compact: true))
                }
            }
        }
        if !ssh || [.password, .automatic, .key].contains(login.method) {
            Toggle(
                login.method == .key ? L("记住私钥口令", "Remember passphrase") : L("记住密码", "Remember password"),
                isOn: $login.remember)
            if login.remember {
                EditField(
                    login.method == .key ? L("私钥口令", "Passphrase") : L("密码", "Password"), $password,
                    saved
                        ? L("留空保留原密码", "Leave blank to keep current password")
                        : L("本机加密保存，不使用钥匙串", "Encrypted locally without Keychain"), password: true)
            } else {
                Text(L("在连接时询问，动态验证码只用于本次登录。", "Ask on connection. One-time codes are never saved.")).font(.caption)
                    .foregroundStyle(Color.muted)
            }
        } else if login.method == .challenge {
            Hint(L("按服务器提示输入密码和动态验证码。", "Supply passwords and one-time codes when prompted."))
        }
    }
}
struct HostEditor: View {
    let desk: Desk
    @ObservedObject var store: Catalog
    @Local var item: Host
    @Local var suggestLogin = false
    @Local var password = ""
    @Local var page = 0
    @Local var manage = false
    @Local var loading = false
    @Local var error = ""
    @Environment(\.dismiss) var dismiss
    var original: Host? { store.data.hosts[id: item.id] }
    var saved: Bool { store.secrets[item.id] != nil }
    // Follow the address only in a fresh form. A manual selection, including "Individual", wins.
    var credentialID: UUID? {
        guard suggestLogin else { return item.credential }
        guard item.login == Login(), password.isEmpty else { return nil }
        return store.data.suggestedCredential(for: item)?.id
    }
    var showCredentials: Bool { !store.data.credentials.isEmpty || item.credential != nil }
    var credentialBinding: Binding<UUID?> {
        Binding(get: { credentialID }, set: { id in
            suggestLogin = false
            item.credential = id
        })
    }
    var ref: Credential? { store.data.credentials[id: credentialID] }
    var pages: [String] {
        [
            L("基本信息", "General"), L("认证与重连", "Connection"), L("终端", "Terminal"), L("日志与监控", "Logs & metrics"),
            L("资产信息", "Assets"),
        ]
    }
    var body: some View {
        SheetShell(
            original == nil ? L("新建会话", "New session") : L("编辑会话", "Edit session") + "   " + item.title, "server.rack",
            width: 668
        ) {
            Picker("", selection: $page) {
                ForEach(pages.indices, id: \.self) { i in Text(pages[i]).tag(i) }
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    switch page {
                    case 0: basic
                    case 1: connection
                    case 2: terminal
                    case 3: logs
                    default: assets
                    }
                }.padding(3).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: max(240, min(376, (NSScreen.main?.visibleFrame.height ?? 780) - 300)))
            if !error.isEmpty { Text(error).foregroundStyle(Color.bad).lineLimit(3).textSelection(.enabled) }
        } actions: {
            Button(L("管理公共凭据", "Shared credentials")) { manage = true }.buttonStyle(.plain).foregroundStyle(Color.ice)
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button(L("保存", "Save")) { commit(false) }.buttonStyle(IceButton()).keyboardShortcut(.defaultAction)
            Button(L("保存并连接", "Save & connect")) { commit(true) }.buttonStyle(IceButton(primary: true))
        }.sheet(isPresented: $manage) { CredentialList(desk: desk, store: store) }
    }
    @ViewBuilder var basic: some View {
        HStack(spacing: 15) {
            EditField(L("会话名称", "Session name"), $item.name, L("默认使用主机地址", "Defaults to host"))
            FieldBox(L("分组", "Group")) {
                HStack {
                    FolderPicker(library: store.data, id: $item.folder)
                    Tool("folder.badge.plus", L("新建分组", "New group")) {
                        let n = store.data.folders.count
                        desk.editFolder()
                        if store.data.folders.count > n { item.folder = store.data.folders.last?.id }
                    }
                }
            }
        }
        HStack(spacing: 15) {
            EditField(L("主机地址", "Host"), $item.host, "192.0.2.1")
            FieldBox(L("协议", "Protocol")) {
                Picker("", selection: $item.transport) { ForEach(Transport.allCases) { p in Text(p.rawValue).tag(p) } }
                    .labelsHidden()
                    .onChange(of: item.transport) { old, new in
                        if item.port == String(old.defaultPort) { item.port = "" }
                        if !new.usesSSH { item.login.method = .password }
                    }
            }.frame(width: 132)
            EditField(L("端口", "Port"), $item.port, String(item.transport.defaultPort)).frame(width: 116)
        }
        HStack(spacing: 15) {
            if showCredentials {
                FieldBox(L("凭据", "Credentials")) { IdentityPicker(library: store.data, id: credentialBinding) }
            }
            Button {
                page = 1
            } label: {
                FieldBox(L("认证方式", "Authentication")) {
                    HStack {
                        Text((ref?.login ?? item.login).method.label).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Color.muted)
                    }.padding(.horizontal, 9).frame(height: 28).background(
                        Color.panel2, in: RoundedRectangle(cornerRadius: 6))
                }
            }.buttonStyle(.plain)
        }
        if credentialID == nil {
            EditField(
                L("用户名", "Username"), $item.login.user, L("密码与私钥可在「认证与重连」设置", "Set passwords and keys in Connection"))
        } else if let ref {
            Hint(
                L(
                    "将使用「\(ref.name)」中的 \(ref.login.user.nilIfEmpty ?? "OpenSSH") 登录。更新公共凭据后下次登录生效。",
                    "Will use \(ref.login.user.nilIfEmpty ?? "OpenSSH") from “\(ref.name)”. Shared edits apply next login."
                ))
        } else {
            Hint(L("请选择凭据或切换到独立登录。", "Select credentials or use individual login."), warning: true)
        }
        HStack(spacing: 15) {
            EditField(L("标签", "Tags"), $item.tags, L("逗号分隔", "Comma-separated"))
            EditField(L("备注", "Notes"), $item.note)
        }
        HStack(spacing: 10) {
            Text(L("标识色", "Color")).foregroundStyle(Color.muted)
            ColorStrip(choice: $item.color)
            Spacer()
            Toggle(L("加入收藏", "Favorite"), isOn: $item.favorite)
        }
        if item.transport == .ftp {
            Hint(
                L("FTP 以明文传输密码和文件，建议优先选择 FTPS 或 SFTP。", "FTP sends data in cleartext. Prefer FTPS or SFTP."),
                warning: true)
        }
    }
    @ViewBuilder var connection: some View {
        if showCredentials {
            FieldBox(L("账号来源", "Identity")) { IdentityPicker(library: store.data, id: credentialBinding) }
        }
        if let ref {
            Hint(
                ref.name + " · " + ref.login.user + " · " + ref.login.method.label + "\n"
                    + L("修改公共凭据会影响所有引用它的会话。", "Changes to this identity affect every linked session."), warning: true)
        } else if credentialID == nil {
            LoginFields(login: $item.login, password: $password, saved: saved, ssh: item.transport.usesSSH)
        }
        if item.transport.usesSSH {
            Hairline()
            overrideChoice("keep", L("保持连接", "Keep alive"))
            optionNumber("keepSeconds", L("保活间隔（秒）", "Keepalive seconds"), 5...600)
            overrideChoice("reconnect", L("网络异常自动重连", "Reconnect on network errors"))
            optionNumber("reconnectTries", L("重试次数", "Retry limit"), 1...20)
            optionNumber("reconnectDelay", L("重试间隔（秒）", "Seconds between retries"), 1...300)
        } else if item.transport == .ftps {
            Hairline()
            overrideChoice(
                "ftpsImplicit", L("FTPS 连接方式", "FTPS mode"),
                [("0", L("显式 TLS", "Explicit TLS")), ("1", L("隐式 TLS", "Implicit TLS"))])
            Hint(
                L(
                    "默认使用显式 TLS，端口 990 默认使用隐式 TLS。连接需要可信证书。",
                    "Explicit TLS by default, or implicit on port 990. A trusted certificate is required."))
        }
    }
    @ViewBuilder var terminal: some View {
        overrideChoice("encoding", L("字符编码", "Encoding"), [("UTF-8", "UTF-8"), ("GBK", "GBK")])
        overrideChoice(
            "mouse", L("鼠标操作", "Mouse"),
            [
                ("paste", L("选中复制，右键粘贴", "Copy on select, right paste")),
                ("menu", L("选中复制，右键菜单", "Copy on select, right menu")), ("standard", L("标准复制粘贴", "Standard shortcuts")),
            ])
        optionNumber("fontSize", L("字号", "Font size"), 9...44)
        optionNumber("scroll", L("回滚行数", "Scrollback"), 100...200000)
        overrideChoice("sftpAuto", L("连接后打开 SFTP", "Open SFTP on login"))
        overrideChoice("followShell", L("文件面板跟随终端", "Files follow shell"))
        overrideChoice("followFiles", L("终端跟随文件面板", "Shell follows files"))
        Hint(L("留空或选择跟随全局时，使用设置页的值。", "Blank and inherited fields use application settings."))
    }
    @ViewBuilder var logs: some View {
        overrideChoice("log", L("会话日志", "Logging"))
        overrideChoice("log.output", L("终端输出", "Terminal output"))
        overrideChoice("log.commands", L("命令记录", "Command log"))
        overrideChoice("log.record", L("终端回放", "Replay recording"))
        overrideChoice("log.encrypt", L("加密日志", "Encrypt logs"))
        overrideChoice("monitor", L("采集监控指标", "Collect metrics"))
        optionNumber("monitorInterval", L("采集间隔（秒）", "Poll interval in seconds"), 3...600)
        Hint(
            L(
                "监控通过现有 SSH 连接执行只读查询。日志与命令历史分开管理。",
                "Monitoring uses read-only probes over SSH. Command history is separate from logs."))
    }
    func overrideChoice(
        _ key: String, _ title: String, _ pairs: [(String, String)] = [("1", L("开启", "On")), ("0", L("关闭", "Off"))]
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(
                "",
                selection: Binding<String>(
                    get: { item.options.values[key] ?? "" }, set: { item.options.values[key] = $0.nilIfEmpty })
            ) {
                Text(key == "ftpsImplicit" ? L("按端口自动选择", "Automatic by port") : L("跟随全局", "Inherit")).tag("")
                ForEach(pairs.indices, id: \.self) { i in Text(pairs[i].1).tag(pairs[i].0) }
            }.labelsHidden().frame(width: 245)
        }
    }
    func optionNumber(_ key: String, _ title: String, _ range: ClosedRange<Int>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(range.lowerBound)–\(range.upperBound)").foregroundStyle(Color.muted).font(.caption)
            TextField(
                store.prefs[key],
                text: Binding(
                    get: { item.options.values[key] ?? "" },
                    set: { item.options.values[key] = String($0.filter(\.isNumber).prefix(6)).nilIfEmpty })
            ).frame(width: 100)
        }
    }
    var assets: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button(L("从已连接主机采集…", "Inspect connected host…")) { collect() }.buttonStyle(IceButton(compact: true))
                    .disabled(loading)
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button(L("添加字段…", "Add field…")) {
                    if let key = Dialog.input(L("自定义字段名称", "Custom field name"))?.clean.nilIfEmpty,
                        item.extra[key] == nil
                    {
                        item.extra[key] = ""
                    }
                }.buttonStyle(IceButton(compact: true))
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 11) {
                ForEach(AssetField.allCases) { a in EditField(a.name, Binding.field($item.asset, a.rawValue)) }
                ForEach(item.extra.keys.sorted(), id: \.self) { key in
                    HStack(alignment: .bottom) {
                        EditField(key, Binding.field($item.extra, key))
                        Tool("minus.circle", L("移除", "Remove")) { item.extra[key] = nil }
                    }
                }
            }
        }
    }
    func collect() {
        guard
            let tab = desk.studio.allSessions.first(where: {
                $0.live && $0.host?.id == item.id && $0.displayHost?.host == item.host && $0.master != nil
            }), let master = tab.master
        else {
            error = L("请先用此会话连接 SSH，再采集硬件信息。", "Connect this SSH session first.")
            return
        }
        loading = true
        error = ""
        let token = tab.serial
        Task { @MainActor in
            defer { loading = false }
            do {
                let fields = try await offMain {
                    Probe.assetFields(try master.execute(Probe.assets, timeout: 15).checked().text)
                }
                guard tab.serial == token, !store.isLocked else { return }
                let changes = AssetField.allCases.compactMap { a -> String? in
                    guard let value = fields[a.rawValue], value != item.asset[a.rawValue] else { return nil }
                    return "\(a.name)    \(item.asset[a.rawValue]?.nilIfEmpty ?? "—")   →   \(value)"
                }
                if changes.isEmpty {
                    error = L(
                        "没有可更新字段，部分设备信息可能需要更高权限。",
                        "No changes. Some hardware fields may require additional permissions.")
                    return
                }
                if Dialog.confirm(
                    L("预览资产变更", "Preview changes") + " · " + item.host, changes.joined(separator: "\n"),
                    L("填入表单", "Apply to form"), destructive: false)
                {
                    item.asset.merge(fields) { _, new in new }
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    func commit(_ connect: Bool) {
        var item = self.item
        item.credential = credentialID
        item.normalize()
        if item.transport.usesSSH && [.challenge, .agent].contains(item.login.method) { item.login.remember = false }
        if item.login.method != .key { item.login.keyPath = "" }
        do {
            try item.validate()
            if item.credential != nil {
                guard let ref else { throw Failure(L("请选择有效凭据", "Choose valid credentials")) }
                if !item.transport.usesSSH && ![.password, .automatic].contains(ref.login.method) {
                    throw Failure(L("FTP 需要密码凭据", "FTP requires password credentials"))
                }
            }
            for (key, range) in [
                "reconnectTries": 1...20, "keepSeconds": 5...600, "reconnectDelay": 1...300, "monitorInterval": 3...600,
                "fontSize": 9...44, "scroll": 100...200000,
            ] {
                if let v = item.options.values[key], !range.contains(Int(v) ?? 0) {
                    throw Failure("\(key)   \(range.lowerBound)–\(range.upperBound)")
                }
            }
            if let old = original,
                old.host != item.host || old.port != item.port || old.transport != item.transport
                    || old.login.user != item.login.user,
                saved && password.isEmpty && item.login.remember || item.credential != nil
            {
                guard
                    Dialog.confirm(
                        L("确认新登录目标", "Confirm new target"),
                        L("之前关联的凭据将用于 ", "Linked credentials will be used for ") + item.address, L("继续", "Continue"),
                        destructive: false)
                else { return }
            }
            if item.credential == nil && item.login.remember && password.isEmpty && !saved {
                page = 1
                throw Failure(L("请输入要记住的密码，或取消勾选。", "Enter a password or turn off Remember."))
            }
            guard store.saveHost(item, password: password.nilIfEmpty), let host = store.data.hosts[id: item.id] else {
                throw Failure(store.issue ?? "")
            }
            password = ""
            dismiss()
            if connect {
                DispatchQueue.main.async { desk.open(host) }
            } else {
                desk.message(L("已保存会话", "Session saved") + " · " + item.title)
            }
        } catch { self.error = error.localizedDescription }
    }
}
