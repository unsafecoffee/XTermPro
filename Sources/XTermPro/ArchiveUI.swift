import AppKit
import SwiftUI

struct SectionGrid: View {
    var available: Set<ArchivePart>
    @Binding var parts: Set<ArchivePart>
    var body: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
            alignment: .leading, spacing: 10
        ) {
            ForEach(ArchivePart.allCases.filter { available.contains($0) }) { part in
                Toggle(
                    isOn: Binding(
                        get: { parts.contains(part) },
                        set: { on in
                            var next = parts
                            if on { next.insert(part) } else { next.remove(part) }
                            parts = next
                        })
                ) {
                    HStack(spacing: 5) {
                        Text(part.name)
                        if part.secret { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(Color.ice) }
                    }
                }.controlSize(.regular)
            }
        }
    }
}
struct RestoreSheet: View {
    @ObservedObject var manager: ArchiveManager
    let reader: ArchiveReader
    let baseline: Library
    let available: Set<ArchivePart>
    @Local var parts: Set<ArchivePart>
    @Local var policy = RestorePolicy.keep
    @Environment(\.dismiss) var dismiss
    var snap: Snapshot { reader.snapshot }
    var body: some View {
        SheetShell(L("恢复前预览", "Restore preview"), "arrow.counterclockwise", width: 710) {
            HStack {
                Text(reader.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(snap.date.stamp()).font(.caption).foregroundStyle(Color.muted)
            }
            SectionGrid(available: available, parts: $parts)
            Picker(L("冲突处理", "Conflicts"), selection: $policy) {
                ForEach(RestorePolicy.allCases) { p in Text(p.name).tag(p) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(snap.summary(baseline, parts), id: \.self) { v in
                        Text(v).font(.system(size: 12, design: .monospaced))
                    }
                    if parts.contains(.sessions) {
                        ForEach(snap.library.hosts.filter { baseline.hosts[id: $0.id] != $0 }.prefix(50)) { h in
                            HStack {
                                Text(h.title).fontWeight(.medium)
                                if let old = baseline.hosts[id: h.id] {
                                    Text(old.address).foregroundStyle(Color.muted)
                                    Text("→")
                                }
                                Text(h.address).foregroundStyle(Color.ice)
                            }.font(.caption)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }.frame(height: 145).background(Color.panel, in: RoundedRectangle(cornerRadius: 7))
            Hint(
                policy == .replace
                    ? L(
                        "将替换所选类别，移除仅本机存在的条目。先创建本机加密恢复点。正在写入的日志会保留。",
                        "Selected categories are replaced, including local-only items. A recovery point is created. Active logs stay."
                    )
                    : L(
                        "按唯一编号合并。恢复前先生成本机加密恢复点。未带入的公共账号需重新指定，新导入的自动执行脚本会改为预览。",
                        "Merge by ID after a local recovery point. Relink missing accounts. New auto-run snippets switch to preview."
                    ), warning: policy == .replace)
            if manager.issue { Text(manager.report).lineLimit(3).foregroundStyle(Color.bad) }
        } actions: {
            if manager.busy { ProgressView().controlSize(.small) }
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton()).disabled(manager.busy)
            Button(L("恢复所选内容", "Restore selected")) {
                if policy == .replace
                    && !Dialog.confirm(
                        L("确认覆盖这些类别？", "Replace selected data?"),
                        ArchivePart.allCases.filter { parts.contains($0) }.map(\.name).joined(separator: "、"),
                        L("覆盖", "Replace"))
                {
                    return
                }
                manager.restore(reader, parts: parts, policy: policy, revision: baseline.revision) { ok in
                    if ok { dismiss() }
                }
            }.buttonStyle(IceButton(primary: true)).disabled(manager.busy || parts.isEmpty)
        }.interactiveDismissDisabled(manager.busy)
    }
}
struct ArchivePanel: View {
    @ObservedObject var desk: Desk
    @ObservedObject var draft: SettingsDraft
    @ObservedObject var manager: ArchiveManager
    @Local var password = ""
    @Local var repeated = ""
    @Local var encrypted = false
    @Local var remember = false
    @Local var error = ""
    var backupRoot: URL { manager.resolveBackupRoot(for: draft.prefs) }
    var parts: Set<ArchivePart> { draft.prefs.archiveParts }
    var requires: Bool { parts.contains(where: \.secret) }
    var protection: Bool { encrypted || requires }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Card(L("备份与恢复", "Backups & restore")) {
                SectionGrid(
                    available: Set(ArchivePart.allCases),
                    parts: Binding(
                        get: { parts },
                        set: { value in
                            draft.set(
                                "backup.sections",
                                ArchivePart.allCases.filter { value.contains($0) }.map(\.rawValue).joined(
                                    separator: ","))
                        }))
                Hairline()
                Toggle(
                    L("使用独立的备份密码", "Protect with a backup password"),
                    isOn: Binding(get: { protection }, set: { encrypted = $0 })
                ).disabled(requires)
                if protection {
                    if requires {
                        Text(
                            L(
                                "包含锁标记的项目必须加密，恢复时需要这份备份的密码。",
                                "Locked sections require encryption. Keep this password for restore.")
                        ).font(.caption).foregroundStyle(Color.hot)
                    }
                    HStack {
                        EditField(
                            L("备份密码", "Backup password"), $password, L("独立于主密码", "Separate from master password"),
                            password: true)
                        EditField(L("再次输入", "Confirm password"), $repeated, password: true)
                    }
                    Toggle(
                        L("同时设为自动备份密码，在本机凭据库中加密保存", "Store in the local vault for automatic backups"), isOn: $remember)
                } else {
                    Text(
                        L(
                            "普通备份不含密码库、私钥和解密材料。会话备注及自写脚本仍是可读文本。",
                            "Plain backups omit credentials, private keys and local decryption keys. Notes and scripts are readable."
                        )
                    ).font(.caption).foregroundStyle(Color.muted)
                }
                Text(
                    L(
                        "手动备份和恢复单独执行。自动备份设置在点「完成」后生效。",
                        "Manual backup and restore run separately. Click Done to apply automatic backup settings.")
                )
                .font(.caption).foregroundStyle(Color.muted)
                if !error.isEmpty { Hint(error, warning: true) }
                if !manager.report.isEmpty { Hint(manager.report, warning: manager.issue) }
                HStack {
                    Button(L("创建备份…", "Back up now…")) { manual() }.buttonStyle(IceButton(primary: true)).disabled(
                        manager.busy || parts.isEmpty)
                    Button(L("从备份恢复…", "Restore…")) { restore() }.buttonStyle(IceButton()).disabled(manager.busy)
                    if manager.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button(L("查看恢复点", "Recovery points")) { reveal(manager.recoveryRoot) }.buttonStyle(.plain)
                        .foregroundStyle(Color.ice)
                }
                if let day = manager.status.lastBackup {
                    Text(L("最近一次备份  ", "Last backup  ") + day.stamp()).font(.caption).foregroundStyle(Color.muted)
                }
            }
            schedule
            sync
        }
    }
    var schedule: some View {
        Card(L("自动备份", "Automatic backups")) {
            HStack {
                Picker(L("周期", "Schedule"), selection: draft.choice("backup.frequency")) {
                    Text(L("仅手动", "Manual")).tag("manual")
                    Text(L("每天", "Daily")).tag("daily")
                    Text(L("每周", "Weekly")).tag("weekly")
                    Text(L("每月", "Monthly")).tag("monthly")
                }.frame(width: 185)
                if draft.prefs["backup.frequency"] != "manual" {
                    if draft.prefs["backup.frequency"] == "weekly" {
                        Picker("", selection: draft.choice("backup.weekday")) {
                            let days = L("日一二三四五六", "SMTWTFS").map { String($0) }
                            ForEach(1...7, id: \.self) { i in
                                Text(Language.english ? Calendar.current.weekdaySymbols[i - 1] : "周" + days[i - 1]).tag(
                                    String(i))
                            }
                        }.labelsHidden().frame(width: 109)
                    } else if draft.prefs["backup.frequency"] == "monthly" {
                        Picker("", selection: draft.choice("backup.day")) {
                            ForEach(1...31, id: \.self) { i in Text(L("\(i) 日", "Day \(i)")).tag(String(i)) }
                        }.labelsHidden().frame(width: 88)
                    }
                    DatePicker(
                        "",
                        selection: Binding(
                            get: {
                                let fmt = DateFormatter()
                                fmt.dateFormat = "HH:mm"
                                return fmt.date(from: draft.prefs["backup.time"]) ?? Date()
                            }, set: { draft.set("backup.time", $0.stamp("HH:mm")) }),
                        displayedComponents: [.hourAndMinute]
                    ).labelsHidden()
                }
                Spacer()
                let count = draft.prefs.number("backup.count", 1...365)
                Stepper(
                    L("保留 \(count) 份", "Keep \(count)"),
                    value: Binding(get: { count }, set: { draft.set("backup.count", String($0)) }), in: 1...365)
            }
            Toggle(
                L("修改会话、分组或公共凭据后备份", "Back up after host, group or identity changes"),
                isOn: draft.flag("backup.changes"))
            Toggle(L("升级时保留上版数据快照", "Save a snapshot on version change"), isOn: draft.flag("backup.upgrade"))
            HStack {
                Text(backupRoot.path).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.muted)
                    .textSelection(.enabled)
                Spacer()
                Button(L("更改目录…", "Change folder…")) {
                    if let url = Dialog.files(folders: true).first { draft.set("backup.path", url.path) }
                }.buttonStyle(IceButton(compact: true))
                Tool("folder", L("显示目录", "Show folder")) { reveal(backupRoot) }
                Tool("arrow.counterclockwise", L("恢复默认位置", "Use default location")) { draft.set("backup.path", "") }
            }
            HStack {
                let set = draft.backupPassword != nil
                Text(set ? L("已设置自动备份密码", "Automatic password set") : L("尚未设置自动备份密码", "No automatic backup password"))
                    .foregroundStyle(!set && requires ? Color.hot : Color.muted)
                Spacer()
                if set {
                    Button(L("忘记", "Forget")) { draft.backupPassword = nil }.buttonStyle(.plain)
                }
                Button(L("设置密码…", "Set password…")) { setPassword() }.buttonStyle(IceButton(compact: true))
            }
            Text(
                L(
                    "自动任务在应用运行并解锁时检查。缺少加密密码会跳过敏感备份。保留份数仅适用于自动备份。",
                    "Schedules run while open and unlocked. Protected backups are skipped without a password. Retention applies to automatic backups."
                )
            ).font(.caption).foregroundStyle(Color.muted)
        }
    }
    var sync: some View {
        Card(L("配置位置与同步", "Storage & sync")) {
            Picker(
                L("配置位置", "Location"),
                selection: Binding(
                    get: { draft.prefs["storage"] },
                    set: { value in
                        if value == "local" {
                            draft.set("storage", "local")
                        } else {
                            chooseSync(value)
                        }
                    })
            ) {
                Text(L("仅本机", "Local only")).tag("local")
                Text("iCloud Drive").tag("icloud")
                Text(L("自定义目录", "Custom folder")).tag("folder")
            }
            if let folder = manager.resolveSyncFolder(for: draft.prefs) {
                Text(folder.path).font(.caption).textSelection(.enabled)
                Hint(
                    L(
                        "每台 Mac 单独生成一份配置快照，包含会话、资产、备注、分组、偏好、快捷键与收藏。账号密码、私钥文件、脚本和日志保留在本机。其他设备的快照需预览后手动合并。",
                        "Each Mac publishes a separate snapshot of hosts, notes, assets, groups, preferences, keyboard shortcuts and favorites. Passwords, private keys, scripts and logs stay local. Review other devices before merging."
                    ))
                HStack {
                    Button(L("更新快照", "Publish snapshot")) { manager.sync() }.buttonStyle(IceButton(compact: true))
                        .disabled(manager.busy || folder != manager.syncFolder)
                    Button(L("查看目录", "Reveal")) { reveal(folder) }.buttonStyle(IceButton(compact: true))
                        .disabled(folder != manager.syncFolder)
                    Button(L("切换目录…", "Change folder…")) { chooseSync(draft.prefs["storage"]) }.buttonStyle(
                        IceButton(compact: true))
                    Spacer()
                    Text(manager.status.lastSync?.stamp() ?? "").foregroundStyle(Color.muted).font(.caption)
                }
                ForEach(folder == manager.syncFolder ? manager.available : [], id: \.self) { url in
                    Button(L("预览更新  ", "Review update  ") + url.lastPathComponent) {
                        manager.preview(url, desk: desk, limited: ArchivePart.portable)
                    }.buttonStyle(.plain).foregroundStyle(Color.ice)
                }
            } else {
                Text(L("当前不向其他目录写入同步快照。", "No synced snapshots are written.")).foregroundStyle(Color.muted).font(
                    .caption)
            }
        }
    }
    func chooseSync(_ mode: String) {
        let iCloud = Files.fm.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Mobile Documents/com~apple~CloudDocs")
        if mode == "icloud" && !Files.fm.fileExists(atPath: iCloud.path) {
            error = L(
                "iCloud Drive 尚未启用。请在系统设置中启用，或选择自定义目录。",
                "iCloud Drive is unavailable. Enable it in System Settings or use a custom folder.")
            return
        }
        guard let folder = Dialog.files(folders: true, at: mode == "icloud" ? iCloud : nil).first else { return }
        if mode == "icloud" && folder.path != iCloud.path && !folder.path.hasPrefix(iCloud.path + "/") {
            error = L("请选择 iCloud Drive 中的目录", "Select a folder inside iCloud Drive")
            return
        }
        guard
            Dialog.confirm(
                L("在此目录创建配置快照？", "Publish configuration here?"),
                folder.path + "\n"
                    + L(
                        "会话地址、备注和资产信息会以可读格式保存。不会同步密码、私钥、脚本、历史或日志。",
                        "Host addresses, notes and assets will be readable. Passwords, private keys, scripts, history and logs stay local."
                    ), L("启用", "Enable"), destructive: false)
        else { return }
        draft.set("storage", mode)
        draft.set("sync.path", folder.path)
        error = ""
    }
    func reveal(_ folder: URL) {
        do {
            try Files.ensure(folder)
            NSWorkspace.shared.open(folder)
        } catch { self.error = error.localizedDescription }
    }
    func manual() {
        if protection && (password.isEmpty || password != repeated) {
            error = L("请填写两次一致的备份密码", "Enter the same password twice")
            return
        }
        guard
            let dest = Dialog.destination(
                "XTermPro-" + Date().stamp("yyyyMMdd-HHmmss") + ".xtp", at: backupRoot)
        else { return }
        if protection && remember { draft.backupPassword = password }
        manager.save(parts: parts, url: dest, protection: protection ? .password(password) : .plain)
        error = ""
        password = ""
        repeated = ""
    }
    func restore() {
        if let file = Dialog.files(at: backupRoot).first { manager.preview(file, desk: desk) }
    }
    func setPassword() {
        guard let pass = Dialog.input(L("自动备份密码", "Automatic backup password"), secret: true)?.nilIfEmpty,
            let confirm = Dialog.input(L("再次输入", "Confirm password"), secret: true)
        else { return }
        guard pass == confirm else {
            error = L("两次密码不一致", "Passwords differ")
            return
        }
        draft.backupPassword = pass
        error = ""
    }
}
