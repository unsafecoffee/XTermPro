import AppKit
import ServiceManagement
import SwiftUI

enum SettingsID: String, Identifiable, CaseIterable {
    case general, terminal, keys, connection, commands, files, logs, monitor, security, backup, storage, about
    var id: Self { self }
    var title: String {
        switch self {
        case .general: return L("通用", "General")
        case .terminal: return L("终端与输入", "Terminal & input")
        case .keys: return L("快捷键", "Keyboard")
        case .connection: return L("连接与认证", "Connections")
        case .commands: return L("命令与批量", "Commands")
        case .files: return L("文件传输", "File transfer")
        case .logs: return L("日志与回放", "Logs & replay")
        case .monitor: return L("监控与告警", "Monitoring")
        case .security: return L("安全与锁定", "Security")
        case .backup: return L("备份与恢复", "Backup & restore")
        case .storage: return L("存储管理", "Storage")
        case .about: return L("关于", "About")
        }
    }
    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .terminal: return "terminal"
        case .keys: return "keyboard"
        case .connection: return "network"
        case .commands: return "square.stack.3d.up"
        case .files: return "folder"
        case .logs: return "doc.text"
        case .monitor: return "waveform.path.ecg"
        case .security: return "lock.shield"
        case .backup: return "arrow.triangle.2.circlepath"
        case .storage: return "internaldrive"
        case .about: return "info.circle"
        }
    }
    static let wordSelectionKeywords =
        "双击选词 选词范围 选中范围 正则表达式 路径 冒号 端口 double-click double click word selection regex regular expression path port"
    var keywords: String {
        switch self {
        case .general:
            return
                "语言 主题 深色 浅色 启动 主页 恢复 标签 关闭 关闭活动会话前确认 关闭单个标签前确认 记住此选项 全屏 登录 开机 菜单栏 Dock 后台 休眠 防休眠 theme language startup close confirm before closing a single tab remember this choice menu dock login background sleep"
        case .terminal:
            return
                Self.wordSelectionKeywords
                + " 选中 自动复制 右键 粘贴 鼠标 光标 前景 背景图片 自定义背景 内置背景 风景 原神 纯色 壁纸 透明度 不透明度 颜色 高亮 回滚 关键词 编码 字符集 字号 字体 行距 滚轮 缩放 GBK UTF-8 font size cursor clipboard paste mouse keywords scroll background image wallpaper gallery zoom"
                + " 童年回忆 壁纸主题 genshin impact scenery childhood solids "
                + WallpaperPreset.allCases.map(\.keywords).joined(separator: " ")
        case .keys: return "全局 唤出 按键 自定义 热键 快捷键 发送 换行 历史 搜索 shortcuts hotkey keyboard"
        case .connection:
            return
                "SSH FTP SFTP 登录 账号 认证 默认记住密码 保存密码 公共 凭据 私钥 保活 重连 并发 隧道 keepalive login remember password by default save host tunnel identities reconnect"
        case .commands:
            return
                "快捷 撰写 栏 发送 命令 历史 批量 目标 风险 关键字 预览 行数 超时 补全 同步 history command batch completion script snippet timeout"
        case .files:
            return
                "SCP SFTP FTPS Zmodem rz sz 联动 目录 上传 下载 速度 限速 传输 通知 校验 外部 编辑 备份 差异 folder follow upload download speed limit checksum editor"
        case .logs:
            return
                "输出 录制 日志 记录 路径 名称 脱敏 加密 敏感词 保留 归档 清理 正则 回放 log format html json txt retention replay recording privacy"
        case .monitor: return "GPU CPU 指标 监控 采样 刷新 频率 提醒 阈值 通知 内存 磁盘 延迟 network alerts metrics RAM disk threshold"
        case .security:
            return "钥匙串 自动 解密 主密码 启动 密码 Touch ID 锁屏 休眠 空闲 应用锁 password unlock biometric encryption idle master"
        case .backup:
            return
                "iCloud 同步 迁移 配置 位置 目录 定时 导入 导出 备份 密码 恢复 共享 私钥 sync password export import restore schedule credentials"
        case .storage: return "偏好设置 数据 目录 容量 缓存 临时文件 清理 空间 重置 cache data disk preferences reset"
        case .about:
            return
                "许可证 版本 帮助 使用手册 说明书 软件更新 检查更新 自动更新 自动检查更新 MITNC SwiftTerm Sparkle help version licenses guide updates check automatic"
        }
    }
    func contains(_ q: String) -> Bool {
        let values = title + " " + keywords
        return q.split(whereSeparator: \.isWhitespace).allSatisfy { values.containsText(String($0)) }
    }
    var keys: [String] {
        switch self {
        case .general:
            return [
                "language", "theme", "startup", "tabTitle", "confirmClose", "device.confirmCloseTab", "menuBar",
                "background", "awake",
            ]
        case .terminal:
            return [
                "font", "fontSize", "spacing", "scroll", "cursor", "blink", "mouse", "confirmPaste", "encoding",
                "keywords", "regexSelection", "wordPattern", "cursorColor", "darkBG", "darkFG", "lightBG", "lightFG",
                "device.wallpaper", "device.wallpaperSource", "device.wallpaperOpacity", "device.wallpaperMode",
            ]
        case .keys: return KeyMap.defaults.keys.map { "key." + $0 } + ["hotKeys"]
        case .connection:
            return [
                "rememberPassword", "keep", "keepSeconds", "reconnect", "reconnectTries", "reconnectDelay",
                "maxConnect",
            ]
        case .commands:
            return [
                "quickVisible", "composerVisible", "composerHeight", "quickRows", "commandTimeout", "parallel",
                "retainCommand", "retainTargets", "history.off", "historyCount", "historyDays", "risks", "noSuggest",
            ]
        case .files:
            return [
                "uploadTarget", "fixedPath", "fileStyle", "sftpAuto", "followShell", "followFiles", "upLimit",
                "downLimit", "verify", "transferNotify", "editBackup", "editCompare", "editAuto",
            ]
        case .logs:
            return [
                "log", "log.output", "log.commands", "log.identity", "log.time", "log.connection", "log.files",
                "log.batch", "log.snippet", "log.errors", "log.format", "log.path", "log.directory", "log.name",
                "log.retain", "log.days", "log.mb", "redact", "log.record", "log.encrypt", "log.archive",
            ]
        case .monitor:
            return [
                "monitor", "monitorInterval", "cpuThreshold", "memoryThreshold", "diskThreshold", "thresholdColor",
                "monitorAlerts",
            ]
        case .security: return ["lockSleep", "lockIdle", "lockScreen", "lockKeep", "idleMinutes", "touchID"]
        case .backup:
            return [
                "backup.frequency", "backup.path", "backup.count", "backup.time", "backup.weekday", "backup.day",
                "backup.sections", "backup.changes", "backup.upgrade", "storage", "sync.path",
            ]
        default: return []
        }
    }
}
private struct WordSelectionPreview: View {
    let pattern: String
    @Local private var example = L(
        "/home/storage/log  192.0.2.8:22  服务：正常", "/home/storage/log  192.0.2.8:22  status:ok")

    var body: some View {
        let preview = Result { () -> [String] in
            let rule = try WordSelection(pattern)
            guard example.utf16.count <= 1024 else {
                throw Failure(L("测试文本过长，请截取一小段预览。", "Use a shorter sample to preview matches."))
            }
            return rule.matches(in: example).compactMap { range in
                Range(range, in: example).map { String(example[$0]) }
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            Text(L("测试文本（不会保存）", "Sample text (not saved)")).font(.caption).foregroundStyle(Color.muted)
            TextField(L("输入路径或日志片段", "Enter a path or log fragment"), text: $example)
                .font(.system(.body, design: .monospaced)).autocorrectionDisabled()
                .accessibilityLabel(L("选词测试文本", "Selection sample"))
            switch preview {
            case .failure(let error):
                Hint(error.localizedDescription, warning: true)
            case .success(let matches):
                HStack(spacing: 10) {
                    Text(L("匹配预览", "Matches")).font(.caption).foregroundStyle(Color.muted)
                    if matches.isEmpty {
                        Text(L("没有匹配，双击时使用终端默认选词。", "No matches. Double-click uses the terminal default."))
                            .font(.caption).foregroundStyle(Color.muted)
                    } else {
                        ScrollView(.horizontal) {
                            HStack(spacing: 6) {
                                ForEach(matches.indices, id: \.self) { index in
                                    Text(verbatim: matches[index]).font(.system(.body, design: .monospaced))
                                        .foregroundStyle(Color.ice).padding(.horizontal, 7).padding(.vertical, 4)
                                        .background(Color.selected, in: RoundedRectangle(cornerRadius: 5))
                                }
                            }
                        }
                    }
                }.frame(minHeight: 28)
            }
        }
    }
}

struct SettingsThemePreview: PreferenceKey {
    static let defaultValue: ColorScheme? = nil
    static func reduce(value: inout ColorScheme?, nextValue: () -> ColorScheme?) {
        value = nextValue() ?? value
    }
}

struct SettingsPage: View {
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    @Local var query = ""
    @Local var dataSize = ""
    @Local var cacheSize = ""
    @StateObject private var draft: SettingsDraft

    init(desk: Desk, store: Catalog) {
        self.desk = desk
        self.store = store
        _draft = StateObject(
            wrappedValue: SettingsDraft(
                store: store, automatic: desk.studio.updates.automatic,
                openAtLogin: SMAppService.mainApp.status == .enabled))
    }
    var section: SettingsID { SettingsID(rawValue: desk.settingsSection) ?? .general }
    var matches: [SettingsID] { SettingsID.allCases.filter { $0.contains(query) } }
    var current: SettingsID { matches.contains(section) ? section : matches.first ?? section }
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                SearchBar(L("搜索设置", "Search settings"), text: $query).padding(.horizontal, 5).padding(.top, 17)
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(matches) { v in
                            Button {
                                desk.settingsSection = v.rawValue
                            } label: {
                                HStack(spacing: 11) {
                                    Image(systemName: v.icon).frame(width: 19)
                                    Text(v.title).lineLimit(1)
                                    Spacer()
                                    if v == .backup && !desk.studio.archives.available.isEmpty {
                                        Circle().fill(Color.hot).frame(width: 6, height: 6)
                                    }
                                    if v == .about { UpdateIndicator(updates: desk.studio.updates) }
                                }.padding(.horizontal, 12).frame(height: 34)
                                    .foregroundStyle(v == current ? Color.ice : Color.ink)
                                    .background(
                                        v == current ? Color.selected : .clear, in: RoundedRectangle(cornerRadius: 7)
                                    ).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.padding(.top, 5)
                }
            }.padding(.horizontal, 10).frame(width: 207).background(Color.panel)
            Hairline(vertical: true)
            VStack(spacing: 0) {
                HStack {
                    Text(matches.isEmpty ? L("没有匹配的设置", "No matching settings") : current.title).font(
                        .system(size: 21, weight: .semibold))
                    Spacer()
                    if draft.prefs["theme"] == "light" {
                        Tool("moon", L("切换深色", "Dark theme")) { draft.set("theme", "dark") }
                    } else {
                        Tool("sun.max", L("切换浅色", "Light theme")) { draft.set("theme", "light") }
                    }
                    Hairline(vertical: true).frame(height: 16)
                    Tool("xmark", L("关闭设置，不保存更改", "Close settings without saving")) {
                        draft.close()
                        desk.closeSettings()
                    }
                }.padding(.horizontal, 26).frame(height: 65)
                if matches.isEmpty {
                    Text(L("试试「字体」「上传」或「锁定」", "Try font, upload or lock")).foregroundStyle(Color.muted).frame(
                        maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) { page }
                            .frame(maxWidth: 920, alignment: .leading).padding(.horizontal, 26).padding(.vertical, 3)
                            .padding(.bottom, 20).frame(maxWidth: .infinity)
                    }.id(current)
                }
                Hairline()
                HStack {
                    if !current.keys.isEmpty {
                        Button(L("恢复本页默认值", "Restore page defaults")) { reset(current) }.buttonStyle(.plain)
                            .foregroundStyle(Color.ice)
                    }
                    Spacer()
                    if draft.hasChanges {
                        Text(L("点「完成」保存，点「×」放弃修改", "Done saves changes. × discards them."))
                            .font(.caption).foregroundStyle(Color.muted)
                    }
                    Button(L("完成", "Done")) { finish() }.buttonStyle(IceButton(primary: true))
                        .disabled(draft.loading)
                        .help(L("保存更改并关闭设置", "Save changes and close settings"))
                }.padding(.horizontal, 24).frame(height: 55).background(Color.panel)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(Color.canvas)
            .preference(key: SettingsThemePreview.self, value: draft.prefs["theme"] == "light" ? .light : .dark)
            .onReceive(desk.$settingsSection.dropFirst()) { value in
                if value == "about" && !matches.contains(.about) { query = "" }
            }
    }
    @ViewBuilder var page: some View {
        switch current {
        case .general: general
        case .terminal: terminal
        case .connection: connection
        case .keys: keySettings
        case .commands: commands
        case .files: files
        case .logs: logs
        case .monitor: monitor
        case .security: security
        case .backup: ArchivePanel(desk: desk, draft: draft, manager: desk.studio.archives)
        case .storage: storage
        case .about: about
        }
    }
    func reset(_ section: SettingsID?) {
        let label = section?.title ?? L("所有偏好", "All preferences")
        if Dialog.confirm(
            L("恢复默认设置？", "Restore defaults?") + " · " + label,
            L("保留服务器、公共凭据、密码和操作记录。", "Sessions, credentials, passwords and records stay intact."), L("恢复默认", "Reset"))
        {
            draft.reset(section?.keys)
        }
    }
    func finish() {
        desk.window?.makeFirstResponder(nil)
        let service = SMAppService.mainApp
        do {
            var needsApproval = false
            try draft.commit(
                setLogin: { enabled in
                    if enabled { try service.register() } else { try service.unregister() }
                    needsApproval = service.status == .requiresApproval
                },
                setAutomatic: { desk.studio.updates.automatic = $0 })
            desk.closeSettings()
            if needsApproval {
                desk.message(L("请在登录项设置中允许 XTerm Pro。", "Allow XTerm Pro in Login Items."))
            }
        } catch { Dialog.warn(error.localizedDescription) }
    }
    func row<V: View>(_ title: String, _ key: String, note: String = "", @ViewBuilder _ content: () -> V) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                if !note.isEmpty {
                    Text(note).font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 5)
            content()
            restoreIcon(key)
        }.frame(minHeight: 27)
    }
    func restoreIcon(_ key: String) -> some View {
        Tool("arrow.counterclockwise", L("恢复此项默认值", "Restore default"), size: 21) {
            draft.reset([key])
        }.opacity(draft.prefs.values[key] == nil ? 0.2 : 1).disabled(draft.prefs.values[key] == nil)
    }
    func flag(_ key: String, _ label: String, _ detail: String = "", invert: Bool = false) -> some View {
        row(label, key, note: detail) {
            Toggle("", isOn: draft.flag(key, invert: invert)).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
    func select(_ key: String, _ label: String, _ options: [(String, String)]) -> some View {
        row(label, key) {
            Picker("", selection: draft.choice(key)) {
                ForEach(options.indices, id: \.self) { i in Text(options[i].1).tag(options[i].0) }
            }.labelsHidden().frame(width: 243)
        }
    }
    func number(_ key: String, _ label: String, _ range: ClosedRange<Int>, suffix: String = "") -> some View {
        row(label, key) {
            let value = Binding<Int>(
                get: { draft.prefs.number(key, range) }, set: { draft.set(key, String($0.clamped(range))) })
            HStack {
                if !suffix.isEmpty { Text(suffix).foregroundStyle(Color.muted).font(.caption) }
                TextField("", value: value, format: .number.grouping(.never)).frame(width: 80).multilineTextAlignment(
                    .trailing)
                Stepper("", value: value, in: range).labelsHidden()
            }.help("\(range.lowerBound)–\(range.upperBound)")
        }
    }
    func text(_ key: String, _ title: String, _ hint: String = "", lines: Int = 1) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                restoreIcon(key)
            }
            TextField(hint, text: draft.choice(key), axis: .vertical).lineLimit(1...lines)
            if !hint.isEmpty { Text(hint).font(.caption).foregroundStyle(Color.muted) }
        }
    }
    func color(_ key: String, _ label: String, _ defaultValue: Int) -> some View {
        HStack(spacing: 7) {
            ColorPicker(
                label,
                selection: Binding(
                    get: { Color.hex(draft.prefs[key], Color(defaultValue)) },
                    set: { value in draft.set(key, NSColor(value).hex) }), supportsOpacity: false
            ).fixedSize()
            restoreIcon(key)
        }
    }
}

extension SettingsPage {
    @ViewBuilder var general: some View {
        Card(L("外观与启动", "Appearance & startup")) {
            HStack(spacing: 18) {
                FieldBox(L("界面语言", "Language")) {
                    Picker("", selection: draft.choice("language")) {
                        Text("简体中文").tag("zh")
                        Text("English").tag("en")
                    }.labelsHidden().frame(maxWidth: .infinity)
                }
                FieldBox(L("界面主题", "Theme")) {
                    Picker("", selection: draft.choice("theme")) {
                        Label(L("深色", "Dark"), systemImage: "moon").tag("dark")
                        Label(L("浅色", "Light"), systemImage: "sun.max").tag("light")
                    }.labelsHidden().pickerStyle(.segmented)
                }
            }
            Hairline()
            select(
                "startup", L("启动时", "On launch"),
                [
                    ("home", L("打开起始页", "Show start page")), ("local", L("打开本地终端", "Local terminal")),
                    ("restore", L("恢复标签，不连接", "Restore tabs offline")), ("connect", L("恢复并连接", "Restore and connect")),
                ])
            select(
                "tabTitle", L("标签标题", "Tab title"),
                [
                    ("name", L("会话名称", "Name")), ("ip", L("IP 或域名", "Address")),
                    ("both", L("名称与 IP", "Name and address")),
                ])
            flag("confirmClose", L("关闭活动会话前确认", "Confirm before closing active sessions"))
            if draft.prefs.enabled("confirmClose") {
                flag(
                    "device.confirmCloseTab", L("关闭单个标签前确认", "Confirm before closing a single tab"),
                    L(
                        "在关闭弹窗中勾选「记住此选项」会关闭此提醒。",
                        "Selecting “Remember this choice” in the close dialog turns off this prompt.")
                ).padding(.leading, 16)
            }
        }
        Card("macOS") {
            flag("menuBar", L("菜单栏快捷连接", "Menu bar shortcuts"), L("快速连接收藏的服务器。", "Quickly open favorite hosts."))
            flag(
                "background", L("关闭最后一个窗口后在后台运行", "Keep running in background"),
                L("保留当前连接，可从菜单栏重新打开。", "Keeps sessions active and adds a menu bar icon."))
            flag("awake", L("防止 Mac 自动休眠", "Prevent automatic system sleep"))
            HStack {
                Text(L("登录 Mac 时启动", "Open at login")).fontWeight(.medium)
                Spacer()
                Toggle("", isOn: $draft.openAtLogin).labelsHidden().toggleStyle(.switch)
                    .controlSize(.small)
            }.padding(.trailing, 33)
            if SMAppService.mainApp.status == .requiresApproval {
                Button(L("打开登录项设置", "Open login items")) { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(
                    IceButton(compact: true))
            }
        }
        Card(L("常用设置", "Common settings")) {
            flag(
                "log", L("默认记录会话日志", "Enable session logs"), L("独立会话可覆盖全局设置。", "Individual sessions can override this.")
            )
            HStack {
                Text(L("本地密码解密方式", "Local credential protection"))
                Spacer()
                Button(draft.hasMaster ? L("主密码", "Master password") : L("自动解密", "Automatic")) {
                    desk.settingsSection = "security"
                    query = ""
                }.buttonStyle(IceButton(compact: true))
            }
            if !draft.hasMaster {
                Hint(
                    L(
                        "自动解密方便直接登录。能同时读取本机数据和解密材料的人也可能取得密码。",
                        "Automatic unlock is convenient. Someone with both local data and the device key could read saved passwords."
                    ), warning: true)
            }
            HStack {
                Text(L("配置与备份", "Configuration & backups"))
                Spacer()
                Button(L("管理备份", "Manage backups")) {
                    desk.settingsSection = "backup"
                    query = ""
                }.buttonStyle(IceButton(compact: true))
            }
        }
    }
    @ViewBuilder var terminal: some View {
        let selectionFirst = !query.clean.isEmpty && SettingsID.wordSelectionKeywords.containsText(query.clean)
        if selectionFirst { wordSelection }
        WallpaperSettings(store: draft, search: query)
        Card(L("文字与色彩", "Text & colors")) {
            row(L("等宽字体", "Monospace font"), "font") {
                // Saved family names such as Menlo resolve to a face such as Menlo-Regular.
                let saved = draft.prefs["font"]
                let face = NSFont(name: saved, size: 14)?.fontName ?? saved
                let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
                Picker("", selection: Binding(get: { face }, set: { draft.set("font", $0) })) {
                    ForEach(Set(names + [face]).sorted(), id: \.self) { f in Text(f).tag(f) }
                }.labelsHidden().frame(width: 245)
            }
            number("fontSize", L("字号", "Font size"), 9...44, suffix: "pt")
            Text(L("⌘ + 滚轮缩放当前终端，⌘0 还原字号。", "⌘ + scroll to zoom a terminal. Press ⌘0 to reset."))
                .font(.caption).foregroundStyle(Color.muted)
            number("spacing", L("行距", "Line spacing"), 100...180, suffix: "%")
            number("scroll", L("回滚行数", "Scrollback lines"), 100...200000)
            HStack {
                let light = draft.prefs.terminalIsLight
                color(light ? "lightFG" : "darkFG", L("前景", "Text"), light ? 0x192F44 : 0xDFEAF7)
                Spacer()
                if let swatch = draft.prefs.wallpaperSource.preset?.swatch {
                    HStack(spacing: 7) {
                        Text(L("背景", "Background"))
                        Circle().fill(Color(swatch.rgb)).frame(width: 16, height: 16)
                            .overlay(Circle().stroke(Color.muted, lineWidth: 1))
                        Text(swatch.hex).font(.system(size: 12, design: .monospaced))
                    }.help(L("选择「默认背景」后可自定义颜色", "Choose Default to customize the background color"))
                } else {
                    color(light ? "lightBG" : "darkBG", L("背景", "Background"), light ? 0xFFFFFF : 0x0D1826)
                }
                Spacer()
                color("cursorColor", L("光标", "Cursor"), light ? 0x046C9B : 0x89D9FF)
            }
            text(
                "keywords", L("关键词高亮", "Highlight words"), L("逗号分隔，不区分大小写", "Comma-separated, case insensitive"),
                lines: 3)
        }
        Card(L("光标与输入", "Cursor & input")) {
            select(
                "cursor", L("光标形状", "Cursor shape"),
                [("block", L("方块", "Block")), ("bar", L("竖线", "Bar")), ("underline", L("下划线", "Underline"))])
            flag("blink", L("光标闪烁", "Blinking cursor"))
            select("encoding", L("默认编码", "Encoding"), [("UTF-8", "UTF-8"), ("GBK", "GBK")])
            select(
                "mouse", L("鼠标操作", "Mouse actions"),
                [
                    ("paste", L("选中复制，右键粘贴", "Copy on select, right paste")),
                    ("menu", L("选中复制，右键菜单", "Copy on select, right menu")),
                    ("standard", L("标准 ⌘C / ⌘V", "Standard ⌘C / ⌘V")),
                ])
            flag("confirmPaste", L("多行粘贴前预览", "Preview multiline paste"))
            Hint(L("在终端中按住 Shift 再点右键，可随时打开完整菜单。", "Shift + right-click always opens the full terminal menu."))
        }
        if !selectionFirst { wordSelection }
    }
    @ViewBuilder var wordSelection: some View {
        Card(L("双击选词", "Double-click selection")) {
            flag(
                "regexSelection", L("按正则表达式选词", "Select using a regular expression"),
                L(
                    "双击匹配范围内的任意字符即可选中整段。拖选和右键操作保持不变。",
                    "Double-click anywhere in a match to select it. Dragging and right-clicking are unchanged."))
            if draft.prefs.enabled("regexSelection") {
                HStack {
                    Text(L("选词范围", "Pattern")).fontWeight(.medium)
                    Spacer()
                    restoreIcon("wordPattern")
                }
                TextField(L("正则表达式", "Regular expression"), text: draft.choice("wordPattern"))
                    .font(.system(.body, design: .monospaced)).autocorrectionDisabled()
                    .accessibilityLabel(L("选词正则表达式", "Selection pattern"))
                WordSelectionPreview(pattern: draft.prefs["wordPattern"])
            }
        }
    }
    @ViewBuilder var connection: some View {
        Card(L("登录方式", "Authentication")) {
            flag(
                "rememberPassword", L("默认记住密码", "Remember passwords by default"),
                L(
                    "登录已保存的独立 SSH 或 SFTP 会话时，默认勾选「记住密码」。登录成功后在本机加密保存。关闭此项会保留已存密码。",
                    "Preselect Remember password for saved, individual SSH and SFTP sessions. Passwords are encrypted locally after login. Turning this off keeps saved passwords."
                ))
            HStack {
                Text(
                    L("已保存 \(store.data.credentials.count) 套公共凭据", "\(store.data.credentials.count) shared identities"))
                Spacer()
                Button(L("管理公共凭据…", "Manage credentials…")) { desk.show(CredentialList(desk: desk, store: store)) }
                    .buttonStyle(IceButton())
            }
            number("maxConnect", L("同时建立的连接数", "Concurrent login attempts"), 1...12)
            Hint(
                L(
                    "密码、私钥、SSH Agent 或交互式认证可在会话中独立选择。首次连接请核对服务器指纹。",
                    "Choose password, key, SSH Agent or interactive login per session. Verify host fingerprints on first use."
                ))
        }
        Card(L("保活与重连", "Keepalive & reconnect")) {
            flag("keep", L("SSH 保活", "SSH keepalive"))
            number("keepSeconds", L("保活间隔", "Keepalive interval"), 5...600, suffix: "s")
            flag("reconnect", L("网络异常时自动重连", "Reconnect after network errors"))
            number("reconnectTries", L("重试次数", "Retry limit"), 1...20)
            number("reconnectDelay", L("两次重试的间隔", "Retry interval"), 1...300, suffix: "s")
            Hint(
                L(
                    "连接参数下次登录生效。主动断开、认证失败或主机指纹异常时不自动重试。",
                    "Changes apply on reconnect. Manual disconnects, authentication failures and host key changes stop retries."
                ))
        }
        HStack {
            Button(L("SSH 隧道…", "SSH tunnels…")) { desk.show(TunnelList(desk: desk, store: store)) }.buttonStyle(
                IceButton())
            Button(L("工作区…", "Workspaces…")) { desk.show(WorkspaceList(desk: desk, store: store)) }.buttonStyle(
                IceButton())
        }
    }
    @ViewBuilder var commands: some View {
        Card(L("快捷命令与撰写栏", "Snippets & composer")) {
            flag("quickVisible", L("显示快捷按钮栏", "Show quick bar"))
            number("quickRows", L("按钮栏行数", "Quick bar rows"), 1...4)
            flag("composerVisible", L("显示底部撰写栏", "Show composer"))
            flag("noSuggest", L("建议历史命令和快捷命令", "Suggest commands"), invert: true)
            flag("retainCommand", L("发送后保留输入内容", "Keep text after sending"))
            flag("retainTargets", L("发送后保留目标范围", "Keep broadcast targets after sending"))
            HStack {
                Button(L("管理快捷命令", "Manage snippets")) { desk.show(SnippetLibrary(desk: desk, store: store)) }
                    .buttonStyle(IceButton(compact: true))
                Button(L("查看历史", "Show history")) { desk.show(HistoryView(desk: desk, journal: desk.studio.journal)) }
                    .buttonStyle(IceButton(compact: true))
            }
        }
        Card(L("批量与独立任务", "Broadcast & jobs")) {
            number("parallel", L("并发任务上限", "Concurrency limit"), 1...12)
            number("commandTimeout", L("独立任务超时", "Job timeout"), 1...86400, suffix: "s")
            text(
                "risks", L("风险命令确认词", "Risk keywords"),
                L("逗号分隔。在批量发送、粘贴和撰写栏发送时检查。", "Comma-separated. Checked for broadcast, paste and composer sends."),
                lines: 4)
        }
        Card(L("历史记录", "History")) {
            flag("history.off", L("自动记录命令历史", "Save history"), invert: true)
            number("historyCount", L("保留条数", "Entry limit"), 1...50000)
            number("historyDays", L("保留天数", "Days to keep"), 1...36500)
            Hint(L("历史和日志共用敏感词排除规则，可在「日志与回放」中编辑。", "History and logs share redaction settings in Logs & replay."))
        }
    }
    @ViewBuilder var files: some View {
        Card(L("布局与目录", "Layout & directories")) {
            select(
                "fileStyle", L("文件管理器位置", "Default file view"),
                [
                    ("dual", L("独立双栏", "Dual pane")), ("bottom", L("终端下方", "Below terminal")),
                    ("side", L("终端右侧", "Right of terminal")),
                ])
            flag("sftpAuto", L("SSH 登录后自动读取 SFTP 目录", "Open SFTP after SSH login"))
            flag(
                "followShell", L("文件面板跟随终端", "File browser follows terminal"),
                L("需要远端 Shell 发送 OSC 7 目录报告。", "Requires OSC 7 directory reporting."))
            flag(
                "followFiles", L("终端跟随文件面板", "Terminal follows file browser"),
                L("仅在识别到空闲提示符时发送切换目录命令。", "Sends cd only at an apparent idle prompt."))
            select(
                "uploadTarget", L("拖入终端时上传到", "Drop destination"),
                [
                    ("current", L("当前终端所在目录", "Current shell folder")), ("ask", L("每次询问", "Always ask")),
                    ("fixed", L("固定路径", "Fixed folder")),
                ])
            if draft.prefs["uploadTarget"] == "fixed" { text("fixedPath", L("远端绝对目录", "Remote folder"), "/home/user") }
            Hint(
                L(
                    "无法确认目录或检测到二次 SSH 时会重新询问。FTP 使用明文，FTPS 使用证书校验，端口 990 使用隐式 TLS。",
                    "Unknown folders or nested SSH require confirmation. FTP is plaintext. FTPS verifies certificates and uses implicit TLS on port 990."
                ))
        }
        Card(L("队列与校验", "Transfers & checksums")) {
            number("parallel", L("并发任务上限", "Concurrency limit"), 1...12)
            number(
                "upLimit", L("单任务上传限速", "Per-upload rate limit"), 0...1_000_000,
                suffix: L("KB/s，0 不限", "KB/s · 0 unlimited"))
            number(
                "downLimit", L("单任务下载限速", "Per-download rate limit"), 0...1_000_000,
                suffix: L("KB/s，0 不限", "KB/s · 0 unlimited"))
            flag(
                "verify", L("使用 SHA-256 校验文件", "Verify SHA-256"),
                L(
                    "服务器无法提供哈希值时将重新读取文件。关闭后仅检查大小，重试会从头传输。",
                    "May read the file again. When disabled, only length is checked and retries start over."))
            flag("transferNotify", L("完成后发送系统通知", "Notify on completion"))
        }
        Card(L("远程编辑", "Remote editor")) {
            flag("editBackup", L("保存前备份原文件", "Back up originals"))
            flag("editCompare", L("上传前预览差异", "Review changes before upload"))
            flag(
                "editAuto", L("外部编辑器保存后自动上传", "Upload on external save"),
                L("开启对比时，先显示差异，确认后上传。", "With review enabled, approve changes first."))
        }
    }
}
extension SettingsPage {
    @ViewBuilder var logs: some View {
        Card(L("会话日志", "Session logs")) {
            flag("log", L("默认记录会话日志", "Enable session logs"))
            HStack {
                Button(desk.studio.journal.paused ? L("恢复记录", "Resume logging") : L("暂时暂停", "Pause logging")) {
                    desk.studio.journal.paused.toggle()
                    if desk.studio.journal.paused { for tab in desk.studio.allSessions { tab.stream?.pause() } }
                    desk.objectWillChange.send()
                }.buttonStyle(IceButton(compact: true))
                Button(L("查看日志…", "Open viewer…")) { desk.activate(.journal) }.buttonStyle(IceButton(compact: true))
            }
            Hairline()
            LazyVGrid(
                columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                alignment: .leading, spacing: 11
            ) {
                ForEach(
                    ["output", "commands", "time", "identity", "connection", "files", "batch", "snippet", "errors"],
                    id: \.self
                ) { code in
                    let title =
                        [
                            "output": L("终端输出", "Terminal output"), "commands": L("输入的命令", "Commands"),
                            "time": L("显示时间", "Timestamps"), "identity": L("IP、用户名和会话名", "Session identity"),
                            "connection": L("连接与断开", "Connection events"), "files": L("文件传输", "File transfers"),
                            "batch": L("批量发送", "Broadcast"), "snippet": L("快捷命令", "Snippets"),
                            "errors": L("应用错误", "Errors"),
                        ][code] ?? code
                    Toggle(title, isOn: draft.flag("log." + code))
                }
            }
            flag(
                "log.record", L("录制终端输出以便回放", "Record terminal output for replay"),
                L("仅重现脱敏后可记录的输出行，不发送指令。", "Replays sanitized output lines without executing commands."))
            flag(
                "log.encrypt", L("加密新日志", "Encrypt new logs"),
                L("加密时只写入内部加密格式，导出时选择可读格式。", "Encrypted logs have no plaintext companion. Choose a format on export."))
            text(
                "redact", L("隐私过滤词", "Redaction keywords"),
                L(
                    "逗号分隔。命中时隐藏整行并排除历史记录。未知敏感信息无法保证自动识别，输入前可暂停记录。",
                    "Matched lines are hidden and excluded from history. Pause logging before entering sensitive information."
                ), lines: 4)
        }
        Card(L("文件与命名", "Files & naming")) {
            select(
                "log.format", L("附加保存格式", "Additional output format"),
                [("log", "LOG"), ("txt", "TXT"), ("html", "HTML"), ("json", "JSON"), ("xtplay", L("回放文件", "Replay"))]
            ).disabled(draft.prefs.enabled("log.encrypt"))
            HStack {
                Text(desk.studio.journal.resolveRoot(for: draft.prefs).path).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                Button(L("更改目录…", "Change folder…")) {
                    if let dir = Dialog.files(folders: true).first { draft.set("log.path", dir.path) }
                }.buttonStyle(IceButton(compact: true))
                restoreIcon("log.path")
            }
            text("log.directory", L("子目录模板", "Subfolder pattern"), "{yyyy-MM}/{yyyy-MM-dd}")
            text("log.name", L("文件名模板", "Name pattern"), "{host}   {ip}   {user}   {yyyy-MM-dd}   {HHmmss}")
            Hint(
                L(
                    "更换目录后，已有日志保留在原位置。HTML、JSON 与回放文件在日志分段结束时生成。",
                    "Existing logs stay in their original folder. HTML, JSON and replay files are finalized when a segment closes."
                ))
        }
        Card(L("日志清理", "Retention")) {
            select(
                "log.retain", L("保留策略", "Retention"),
                [
                    ("forever", L("永久保留", "Keep forever")), ("days", L("按天数", "By age")),
                    ("capacity", L("按容量", "By size")),
                ])
            if draft.prefs["log.retain"] == "days" { number("log.days", L("保留天数", "Days to keep"), 1...36500) }
            if draft.prefs["log.retain"] == "capacity" {
                number("log.mb", L("容量上限", "Storage limit"), 1...1_000_000, suffix: "MiB")
            }
            flag(
                "log.archive", L("自动清理前压缩归档", "Archive before automatic cleanup"),
                L("压缩包保存在 Archives，单独管理。", "ZIP files in Archives are managed separately."))
        }
    }
    @ViewBuilder var monitor: some View {
        Card(L("SSH 主机监控", "SSH monitoring")) {
            flag(
                "monitor", L("默认开启采集", "Enable by default"),
                L("仅使用已连接的 SSH 通道，可在单台会话中覆盖。", "Uses connected SSH channels. Each session can override this."))
            number("monitorInterval", L("刷新间隔", "Sampling interval"), 3...600, suffix: "s")
            Hint(
                L(
                    "采集面向 Linux，依赖系统的只读命令和权限。每个连接在内存中保留最近 360 个采样点。",
                    "Read-only Linux probes depend on host tools and permissions. Keeps the last 360 samples per connection in memory."
                ))
        }
        Card(L("资源阈值", "Alert thresholds")) {
            number("cpuThreshold", "CPU", 1...100, suffix: "%")
            number("memoryThreshold", L("内存", "RAM"), 1...100, suffix: "%")
            number("diskThreshold", L("根分区", "Root disk"), 1...100, suffix: "%")
            flag("thresholdColor", L("超过阈值时变色", "Highlight over threshold"))
            flag("monitorAlerts", L("首次超过阈值时发送 Mac 通知", "Notify when crossing a threshold"))
        }
    }
    @ViewBuilder var security: some View {
        Card(L("本地凭据保护", "Local credentials")) {
            HStack {
                Image(systemName: "key.fill").foregroundStyle(Color.ice)
                Text(draft.hasMaster ? L("使用主密码解密", "Master password") : L("自动解密", "Automatic unlock")).fontWeight(
                    .semibold)
                Spacer()
                if draft.master != nil {
                    Button(L("撤销主密码更改", "Undo master password change")) { draft.master = nil }
                        .buttonStyle(IceButton(compact: true))
                } else {
                    Button(draft.hasMaster ? L("修改主密码", "Change master password") : L("启用主密码", "Set master password")) {
                        changePassword(master: true)
                    }.buttonStyle(IceButton(compact: true))
                    if draft.hasMaster {
                        Button(L("切回自动解密", "Use automatic unlock")) { changePassword(master: true, remove: true) }
                            .buttonStyle(IceButton(compact: true))
                    }
                }
            }
            if draft.hasMaster {
                Hint(
                    L(
                        "首次打开需要主密码解锁凭据，无法通过 Touch ID 替代。请妥善保管主密码和加密备份。",
                        "The master password unlocks credentials on startup. Keep it and an encrypted backup safe."))
            } else {
                Hint(
                    L(
                        "不使用 macOS 钥匙串。当前模式把本机解密材料和加密凭据分别存在应用数据目录。能取得两者的人可能读取已保存密码。",
                        "No Keychain storage. Data and a separate device key live in the application data folder. Access to both could reveal passwords."
                    ), warning: true)
            }
            Text(
                L(
                    "主密码保护本地凭据库。应用锁用于遮蔽界面。备份密码用于跨 Mac 迁移，三者互相独立。",
                    "Master password protects the vault, app lock hides the UI and backup password protects exports.")
            ).font(.caption).foregroundStyle(Color.muted)
        }
        Card(L("应用锁", "Application lock")) {
            HStack {
                Text(
                    draft.appPasswordSet
                        ? L("启动密码已设置", "App password enabled") : L("未设置独立启动密码", "No separate app password"))
                Spacer()
                if draft.lock != nil {
                    Button(L("撤销启动密码更改", "Undo app password change")) { draft.lock = nil }
                        .buttonStyle(IceButton(compact: true))
                } else {
                    Button(draft.appPasswordSet ? L("修改启动密码", "Change password") : L("设置启动密码", "Set app password")) {
                        changePassword(master: false)
                    }.buttonStyle(IceButton(compact: true))
                    if draft.appPasswordSet {
                        Button(L("移除", "Remove")) { changePassword(master: false, remove: true) }.buttonStyle(
                            IceButton(compact: true))
                    }
                }
            }
            Group {
                flag(
                    "touchID", L("用 Touch ID 解锁应用", "Allow Touch ID"),
                    L("需要 Mac 支持并已录入指纹。", "Requires an enrolled fingerprint."))
                flag("lockScreen", L("随系统锁屏", "Lock with screen"))
                flag("lockSleep", L("Mac 休眠时锁定", "Lock on sleep"))
                flag("lockIdle", L("空闲后自动锁定", "Lock after inactivity"))
                if draft.prefs.enabled("lockIdle") {
                    number("idleMinutes", L("空闲时间", "Idle time"), 1...1440, suffix: L("分钟", "min"))
                }
                flag("lockKeep", L("锁定时保持连接", "Keep connections while locked"))
            }.disabled(!draft.lockConfigured)
            Button(L("立即锁定", "Lock now") + "    " + store.prefs.combo("lock").display) { desk.studio.lock() }
                .buttonStyle(IceButton(compact: true)).disabled(!store.lockConfigured)
        }
    }
    func changePassword(master: Bool, remove: Bool = false) {
        let label = master ? L("主密码", "Master password") : L("启动密码", "App password")
        let set = master ? draft.hasMaster : draft.appPasswordSet
        var old = ""
        var new = ""
        if set {
            guard let current = Dialog.input(label, detail: L("验证当前密码", "Enter the existing password"), secret: true)
            else { return }
            old = current
        }
        if !remove {
            guard let pass = Dialog.input(label, detail: L("输入新密码", "New password"), secret: true),
                let repeated = Dialog.input(label, detail: L("再次输入新密码", "Repeat the new password"), secret: true)
            else { return }
            if pass.isEmpty || pass != repeated {
                Dialog.warn(L("密码不能为空，两次输入必须一致。", "Enter matching, nonempty passwords."))
                return
            }
            new = pass
        }
        do {
            if master {
                draft.master = try store.prepareMaster(old: old, new: new)
            } else {
                draft.lock = try store.prepareLock(old: old, new: new)
            }
        } catch { Dialog.warn(error.localizedDescription) }
    }
    @ViewBuilder var keySettings: some View {
        Card(L("全局快捷键", "Global hotkeys")) {
            flag("hotKeys", L("在其他应用前唤出或锁定", "Allow global summon and lock"))
            Hint(
                L(
                    "点击快捷键按钮后按下新的组合键。应用级操作建议包含 ⌘。撰写栏的 Enter、方向键与 Esc 可单独设置。",
                    "Click a shortcut to record a replacement. Composer keys can use Enter, arrows and Esc."))
        }
        Card(L("按键设置", "Key bindings")) {
            ForEach(KeyMap.descriptions.indices, id: \.self) { i in
                let pair = KeyMap.descriptions[i]
                row(pair.1, "key." + pair.0) {
                    Button(draft.prefs.combo(pair.0).display) {
                        desk.show(ShortcutSheet(draft: draft, id: pair.0, title: pair.1))
                    }.buttonStyle(IceButton(compact: true))
                }
            }
        }
    }
    @ViewBuilder var storage: some View {
        Card(L("应用数据", "Application data")) {
            Text(store.root.path).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            HStack {
                Text(L("总容量 ", "Total ") + dataSize)
                Text("·")
                Text(L("缓存 ", "Cache ") + cacheSize)
                Spacer()
                Button(L("在 Finder 打开", "Open in Finder")) { NSWorkspace.shared.open(store.root) }.buttonStyle(
                    IceButton(compact: true))
                Button(L("清理缓存…", "Clean cache…")) { clearCache() }.buttonStyle(IceButton(compact: true))
            }
            Hint(
                L(
                    "不要手动删除凭据库或隐藏的解密文件。迁移数据请使用「备份与恢复」。",
                    "Do not remove hidden device keys or vault files. Use Backup & restore to migrate."))
        }.onAppear { measure() }
        Card(L("偏好设置", "Preferences")) {
            HStack {
                Button(L("单独备份偏好…", "Export preferences…")) {
                    if let url = Dialog.destination("XTermPro-Preferences.xtp") {
                        desk.studio.archives.save(parts: [.preferences, .shortcuts], url: url, protection: .plain)
                    }
                }.buttonStyle(IceButton())
                Button(L("恢复偏好…", "Restore preferences…")) {
                    if let url = Dialog.files().first {
                        desk.studio.archives.preview(url, desk: desk, limited: [.preferences, .shortcuts])
                    }
                }.buttonStyle(IceButton())
                Spacer()
                Button(L("全部恢复默认…", "Reset preferences…")) { reset(nil) }.buttonStyle(IceButton(destructive: true))
            }
        }
    }
    func measure() {
        let root = store.root
        Task { @MainActor in
            let used = try? await offMain { (Files.directorySize(root), Files.directorySize(Files.cache)) }
            dataSize = bytes(used?.0 ?? 0)
            cacheSize = bytes(used?.1 ?? 0)
        }
    }
    func clearCache() {
        let keep = Set(desk.studio.windows.flatMap { $0.fileBrowser.edits }.map { $0.cache.standardizedFileURL.path })
        guard
            Dialog.confirm(
                L("清理非活动临时文件？", "Remove unused temporary files?"),
                L(
                    "当前打开的草稿会保留。清理将移除之前异常退出留下的临时副本。",
                    "Open drafts are kept. This removes temporary copies left by interrupted edits."), L("清理", "Clean"))
        else { return }
        do {
            for url in (try? Files.fm.contentsOfDirectory(at: Files.cache, includingPropertiesForKeys: nil)) ?? [] {
                if !keep.contains(url.standardizedFileURL.path),
                    url.lastPathComponent.hasPrefix("Edit-") || UUID(uuidString: url.lastPathComponent) != nil
                {
                    try Files.fm.removeItem(at: url)
                }
            }
            measure()
        } catch { Dialog.warn(error.localizedDescription) }
    }
    @ViewBuilder var about: some View {
        Card {
            HStack(spacing: 16) {
                Mark(size: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text("XTerm Pro").font(.title.bold())
                    Text(
                        UpdateVersion.current
                            + "    ·    macOS   /   Apple Silicon + Intel"
                    ).foregroundStyle(Color.muted)
                }
            }.padding(.vertical, 12)
        }
        UpdatePanel(updates: desk.studio.updates, automatic: $draft.automatic)
        Card {
            HStack {
                Button(L("使用手册", "User guide")) { desk.show(GuideBook()) }.buttonStyle(IceButton())
                Button(L("项目许可", "Project license")) { resource("XTermPro-LICENSE", "txt") }.buttonStyle(IceButton())
                Menu(L("第三方许可", "Third-party licenses")) {
                    Button("SwiftTerm") { resource("SwiftTerm-LICENSE", "txt") }
                    Button("Sparkle") { resource("Sparkle-LICENSE", "txt") }
                }.fixedSize()
            }
        }
    }
    func resource(_ name: String, _ ext: String) {
        if let url = Bundle.main.url(forResource: name, withExtension: ext),
            let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
        {
            NSWorkspace.shared.open(
                [url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil
            )
        }
    }
}
