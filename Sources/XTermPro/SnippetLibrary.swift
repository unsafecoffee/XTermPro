import AppKit
import SwiftUI

struct SnippetEdit: View {
    let desk: Desk
    @ObservedObject var store: Catalog
    @Local var item: Snippet
    @Local var page = 0
    @Local var error = ""
    @Environment(\.dismiss) var dismiss
    var body: some View {
        SheetShell(L("编辑快捷命令", "Edit snippet"), "terminal", width: 684) {
            Picker("", selection: $page) {
                Text(L("命令与脚本", "Command")).tag(0)
                Text(L("参数设置", "Parameters")).tag(1)
                Text(L("样式与执行", "Behavior")).tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            VStack(alignment: .leading, spacing: 11) {
                if page == 0 { editor }
                if page == 1 { parameters }
                if page == 2 { options }
            }.frame(
                height: min(365, max(292, (NSScreen.main?.visibleFrame.height ?? 800) - 292)), alignment: .topLeading)
            if !error.isEmpty { Text(error).foregroundStyle(Color.bad).lineLimit(2) }
        } actions: {
            Button(L("读取脚本…", "Load script…")) { loadFile() }.buttonStyle(.plain).foregroundStyle(Color.ice)
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button(L("保存命令", "Save snippet")) { save() }.buttonStyle(IceButton(primary: true))
        }
        .onAppear {
            if item.builtin != nil {
                let category = item.group
                item.name = item.title
                item.builtin = nil
                item.category = category
            }
        }
    }
    @ViewBuilder var editor: some View {
        HStack {
            EditField(L("名称", "Name"), $item.name)
            FieldBox(L("多级分组", "Group path")) {
                HStack {
                    TextField(L("系统/磁盘", "System/Disk"), text: $item.category)
                    Menu {
                        ForEach(Set(store.data.snippets.map(\.group)).sorted(), id: \.self) { v in
                            Button(v) { item.category = v }
                        }
                    } label: {
                        Image(systemName: "folder")
                    }.menuStyle(.borderlessButton).fixedSize()
                }
            }
        }
        ScriptField(source: $item.command)
        Text(
            L(
                "独立参数写成 ＄{参数名}（半角 $）。内置 IP、HOST、USER、NAME。",
                "Use $ followed by {name} for a shell argument. Built-ins include IP, HOST, USER, NAME.")
        ).foregroundStyle(Color.muted).font(.caption)
        HStack {
            Picker(L("点击后", "On click"), selection: $item.behavior) {
                ForEach(CommandBehavior.allCases) { b in Text(b.label).tag(b) }
            }.frame(width: 244)
            Spacer()
            Toggle(L("收藏到快捷按钮栏", "Pin to quick bar"), isOn: $item.favorite)
        }
    }
    @ViewBuilder var parameters: some View {
        Hint(
            L(
                "参数会自动加上单引号，请将它作为独立参数使用。勾选需要填写的变量，未勾选的保留原 Shell 表达式。下拉选项用逗号分隔。",
                "Place parameters outside quotes. Enable placeholders you want filled. Other shell expressions remain unchanged. Separate options with commas."
            ))
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if item.customArgs.isEmpty {
                    Text(
                        L(
                            "尚未定义自选参数。示例  tail -n ＄{行数} /var/log/system.log",
                            "No parameters. Add a placeholder to your command."
                        ).replacingOccurrences(of: "＄", with: "$")
                    ).foregroundStyle(Color.muted)
                }
                ForEach(item.customArgs, id: \.self) { name in
                    let enabled = item.parameters.contains { $0.name == name }
                    HStack {
                        Toggle(
                            name,
                            isOn: Binding(
                                get: { enabled },
                                set: { flag in
                                    if flag {
                                        item.parameters.append(ArgumentDef(name: name))
                                    } else {
                                        item.parameters.removeAll { $0.name == name }
                                    }
                                })
                        ).frame(width: 140, alignment: .leading)
                        if enabled {
                            EditField(L("默认值", "Default"), arg(name, \ArgumentDef.fallback))
                            EditField(L("下拉选项", "Choices"), arg(name, \ArgumentDef.choices))
                        }
                    }
                }
                if !item.autoArgs.isEmpty {
                    Text(L("自动展开 ", "Automatic ") + item.autoArgs.joined(separator: " · ")).foregroundStyle(Color.ice)
                }
            }.padding(4).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    func arg(_ name: String, _ key: WritableKeyPath<ArgumentDef, String>) -> Binding<String> {
        .init(
            get: { item.parameters.first { $0.name == name }?[keyPath: key] ?? "" },
            set: { v in
                if let i = item.parameters.firstIndex(where: { $0.name == name }) {
                    item.parameters[i][keyPath: key] = v
                }
            })
    }
    @ViewBuilder var options: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Picker(L("图标", "Icon"), selection: $item.icon) {
                        ForEach(Design.icons, id: \.self) { s in Image(systemName: s).tag(s) }
                    }.frame(width: 110)
                    ColorStrip(choice: $item.color)
                }
                EditField(L("备注", "Note"), $item.note)
                HStack {
                    FieldBox(L("适用范围", "Scope")) {
                        Picker("", selection: $item.hostID) {
                            Text(L("全局", "All hosts")).tag(nil as UUID?)
                            ForEach(store.data.hosts) { h in Text(h.title).tag(Optional(h.id)) }
                        }.labelsHidden()
                    }
                    EditField(L("快捷键", "Shortcut"), $item.shortcut, "cmd+opt+1")
                }
                Toggle(L("逐行执行（独立 SSH 任务）", "Execute line by line as a separate SSH job"), isOn: $item.byLine)
                if item.byLine {
                    HStack {
                        Toggle(L("失败时停止", "Stop on error"), isOn: $item.stopOnError)
                        Spacer()
                        Text(L("行间等待", "Delay"))
                        TextField("", value: $item.delayMS, format: .number.grouping(.never)).frame(width: 76)
                        Text("ms")
                    }
                    Hint(
                        L(
                            "每行需为完整命令。复杂多行脚本请关闭逐行执行。",
                            "Each line must be self-contained. Disable for multiline shell constructs."))
                }
            }.padding(4)
        }
    }
    func save() {
        item.name = item.name.clean
        item.shortcut = item.shortcut.clean.lowercased()
        if item.name.isEmpty || item.command.clean.isEmpty || !CommandCheck.validText(item.command) {
            error = L("请填写名称及有效命令", "Enter a name and valid command")
            return
        }
        if !item.shortcut.isEmpty {
            if !KeyCombo.valid(item.shortcut, modified: true)
                || KeyMap.defaults.keys.contains(where: {
                    store.prefs.combo($0).display == KeyCombo(item.shortcut).display
                })
                || store.data.snippets.contains(where: {
                    $0.id != item.id && KeyCombo($0.shortcut).display == KeyCombo(item.shortcut).display
                })
            {
                error = L("快捷键无效或已使用，请使用 cmd、opt 或 ctrl 加字符。", "Invalid or duplicate shortcut. Add cmd, opt or ctrl.")
                return
            }
        }
        if item.byLine && item.behavior == .compose { item.behavior = .preview }
        item.delayMS = item.delayMS.clamped(0...60000)
        let names = item.customArgs
        item.parameters.removeAll { !names.contains($0.name) }
        for i in item.parameters.indices {
            let choices = item.parameters[i].choices.parts
            if !choices.isEmpty && !choices.contains(item.parameters[i].fallback) {
                item.parameters[i].fallback = choices[0]
            }
        }
        if store.update({ $0.snippets.upsert(item) }) { dismiss() } else { error = store.issue ?? "" }
    }
    func loadFile() {
        guard let url = Dialog.files().first else { return }
        do {
            guard (try FileEntry.local(url)).size < 120000,
                let value = String(data: try Data(contentsOf: url), encoding: .utf8), CommandCheck.validText(value)
            else { throw Failure(L("请选择小于 120 KB 的 UTF-8 脚本", "Select a UTF-8 script under 120 KB")) }
            if !item.command.isEmpty
                && !Dialog.confirm(L("替换编辑内容？", "Replace the editor text?"), url.lastPathComponent, L("替换", "Replace"))
            {
                return
            }
            item.command = value
            if item.name.isEmpty { item.name = url.lastPathComponent }
            page = 0
        } catch { self.error = error.localizedDescription }
    }
}
extension KeyCombo {
    static func valid(_ value: String, modified: Bool = false) -> Bool {
        let v = KeyCombo(value)
        let fields = value.lowercased().split(separator: "+").map(String.init)
        return v.key.count == 1 && !fields.isEmpty
            && fields.dropLast().allSatisfy { ["cmd", "opt", "ctrl", "shift"].contains($0) }
            && (!modified || !v.flags.intersection([.command, .control, .option]).isEmpty)
    }
}
struct SnippetLibrary: View {
    let desk: Desk
    @ObservedObject var store: Catalog
    @Local var query = ""
    @Local var group = ""
    @Local var editing: Snippet?
    @Local var favorites = false
    @Environment(\.dismiss) var dismiss
    @FocusState private var focused: Bool
    var list: [Snippet] {
        store.data.snippets.filter { v in
            (group.isEmpty || v.group == group || v.group.hasPrefix(group + "/")) && (!favorites || v.favorite)
                && v.matches(query)
        }
    }
    var groups: [String] {
        var result = Set<String>()
        for item in store.data.snippets {
            var path = ""
            for c in item.group.split(separator: "/") {
                path += (path.isEmpty ? "" : "/") + String(c)
                result.insert(path)
            }
        }
        return result.sorted()
    }
    var body: some View {
        SheetShell(L("快捷命令库", "Snippet library"), "terminal", width: 755) {
            HStack {
                SearchBar(L("搜索名称、命令或备注", "Search snippets"), text: $query) {
                    if let item = list.first { use(item) }
                }.focused($focused)
                Picker("", selection: $group) {
                    Text(L("所有分组", "All groups")).tag("")
                    ForEach(groups, id: \.self) { v in Text(v).tag(v) }
                }.labelsHidden().frame(width: 155)
                Tool("star", L("只看收藏", "Favorites only"), selected: favorites) { favorites.toggle() }
                Tool("plus", L("新建", "New"), tint: .ice) { editing = Snippet(name: "", command: "", category: group) }
            }
            ScrollView {
                LazyVStack(spacing: 5) {
                    if list.isEmpty {
                        Text(L("没有匹配的命令", "No matching snippets")).foregroundStyle(Color.muted).padding(38)
                    }
                    ForEach(list) { item in
                        HStack(spacing: 9) {
                            Image(systemName: item.icon).foregroundStyle(Color.hex(item.color)).frame(width: 22)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.title).fontWeight(.medium)
                                    Text(item.group).foregroundStyle(Color.muted).font(.caption)
                                    if item.hostID != nil {
                                        Text(store.data.hosts[id: item.hostID]?.title ?? "—").font(.caption)
                                            .foregroundStyle(Color.hot)
                                    }
                                    Text(KeyCombo(item.shortcut).display).font(.caption).foregroundStyle(Color.ice)
                                }
                                Text(item.command).font(.system(size: 11, design: .monospaced)).foregroundStyle(
                                    Color.muted)
                            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                .onTapGesture(count: 2) { use(item) }
                            Tool(
                                item.favorite ? "star.fill" : "star", L("收藏", "Favorite"),
                                tint: item.favorite ? .hot : .muted
                            ) { store.favoriteSnippet(item.id) }
                            Tool("pencil", L("编辑", "Edit")) { editing = item }
                            Menu {
                                Button(L("复制并修改", "Duplicate")) {
                                    var v = item
                                    v.id = UUID()
                                    v.name = item.title + L(" 副本", " copy")
                                    v.shortcut = ""
                                    v.builtin = nil
                                    editing = v
                                }
                                Button(L("复制命令", "Copy")) { Dialog.copy(item.command) }
                                Button(L("删除…", "Delete…")) {
                                    if Dialog.confirm(
                                        L("删除此命令？", "Remove this snippet?"), item.title, L("删除", "Delete"))
                                    {
                                        store.update { $0.snippets.delete(item.id) }
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 23)
                            Button(item.behavior.label) { use(item) }.buttonStyle(IceButton(compact: true)).disabled(
                                !item.available(on: desk.active?.host))
                        }.padding(9).background(Color.panel, in: RoundedRectangle(cornerRadius: 7)).modifier(
                            SnippetDrag(store: store, item: item)
                        ).help(item.note.nilIfEmpty ?? item.command)
                    }
                }
            }.frame(height: min(380, max(250, (NSScreen.main?.visibleFrame.height ?? 800) - 280)))
        } actions: {
            Button(L("导入", "Import")) { read() }.buttonStyle(IceButton(compact: true))
            Button(L("导出当前列表", "Export list")) { write() }.buttonStyle(IceButton(compact: true))
            if let tab = desk.active, tab.site != nil {
                Button(L("上传本地脚本", "Upload script")) {
                    dismiss()
                    DispatchQueue.main.async { desk.pickUpload(tab) }
                }.buttonStyle(IceButton(compact: true))
            }
            Spacer()
            Button(L("完成", "Done")) { dismiss() }.buttonStyle(IceButton(primary: true))
        }.sheet(item: $editing) { item in SnippetEdit(desk: desk, store: store, item: item) }
            .onAppear { focused = true }
    }
    func use(_ item: Snippet) {
        dismiss()
        DispatchQueue.main.async { desk.use(item) }
    }
    func read() {
        guard let url = Dialog.files().first else { return }
        do {
            guard try FileEntry.local(url).size < 12_000_000 else { throw Failure(L("文件过大", "File is too large")) }
            let data = try JSONDecoder().decode([Snippet].self, from: Data(contentsOf: url))
            guard !data.isEmpty,
                Dialog.confirm(
                    L("导入 \(data.count) 条快捷命令？", "Import \(data.count) snippets?"),
                    L(
                        "导入副本将采用预览执行并清空快捷键，请核实来源。",
                        "Imported copies use preview mode with shortcuts cleared. Check the source."),
                    L("导入", "Import"), destructive: false)
            else { return }
            store.update { d in
                for var v in data {
                    v.id = UUID()
                    v.shortcut = ""
                    v.behavior = .preview
                    v.favorite = false
                    d.snippets.append(v)
                }
            }
        } catch { Dialog.warn(error.localizedDescription) }
    }
    func write() {
        guard let dest = Dialog.destination("XTerm-Pro-Snippets.json") else { return }
        do { try Files.write(Files.encoded(list), to: dest) } catch { Dialog.warn(error.localizedDescription) }
    }
}
