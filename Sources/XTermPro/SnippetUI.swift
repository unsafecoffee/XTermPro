import AppKit
import SwiftUI

extension Snippet {
    var group: String {
        guard !category.isEmpty else { return L("未分组", "Ungrouped") }
        guard builtin != nil else { return category }
        let split = category.components(separatedBy: " / ")
        return Language.english ? split.last ?? category : split.first ?? category
    }
    var autoArgs: [String] { tokens.filter { ["IP", "HOST", "NAME", "USER"].contains($0) } }
    var customArgs: [String] { tokens.filter { !autoArgs.contains($0) && $0.matches(#"^[\p{L}_][\p{L}0-9_]*$"#) } }
    func available(on host: Host?) -> Bool { hostID == nil || host?.id == hostID }
    func matches(_ search: String) -> Bool {
        let combined = [title, name, category, note, command, shortcut].joined(separator: " ")
        return search.split(whereSeparator: \.isWhitespace).allSatisfy { combined.containsText(String($0)) }
    }
}
extension Desk {
    var snippets: [Snippet] { library.snippets.filter { $0.available(on: active?.host) } }
    func makeSnippet(_ command: String = "") {
        show(SnippetEdit(desk: self, store: store, item: Snippet(name: "", command: command)))
    }
    func use(_ item: Snippet) {
        guard item.available(on: active?.host) else {
            message(L("此快捷命令仅用于指定主机", "This snippet belongs to another host"))
            return
        }
        if item.hostID != nil && !targetList.allSatisfy({ item.available(on: $0.host) }) {
            message(L("会话专属命令不能发送到其他主机。", "Host-specific snippets cannot target other hosts."))
            return
        }
        if !item.parameters.isEmpty {
            show(Parameters(desk: self, item: item))
        } else {
            applySnippet(item, [:])
        }
    }
    func applySnippet(_ item: Snippet, _ args: [String: String]) {
        if item.behavior == .compose {
            guard active != nil else {
                message(L("请先打开终端", "Open a terminal first"))
                return
            }
            if !item.autoArgs.isEmpty && targetList.count > 1 {
                message(
                    L(
                        "已按当前会话展开变量。如需按目标分别展开，请选择预览执行。",
                        "Variables use the active session. Use preview to expand per target."), for: 6)
            }
            insert(item.expand(args, host: active?.displayHost))
        } else {
            activate(.terminal)
            submit(independent: item.byLine, preview: item.behavior == .preview, snippet: item, args: args)
        }
    }
}
extension Catalog {
    func favoriteSnippet(_ id: UUID) {
        update { lib in if let i = lib.snippets.firstIndex(where: { $0.id == id }) { lib.snippets[i].favorite.toggle() }
        }
    }
    func reorderSnippet(_ id: UUID, before target: UUID) {
        update { d in
            guard let i = d.snippets.firstIndex(where: { $0.id == id }),
                let j = d.snippets.firstIndex(where: { $0.id == target }), i != j
            else { return }
            d.snippets.move(fromOffsets: IndexSet(integer: i), toOffset: j + (i < j ? 1 : 0))
        }
    }
}
struct SnippetDrag: ViewModifier {
    let store: Catalog
    let item: Snippet
    @Local var over = false
    func body(content: Content) -> some View {
        content.overlay(RoundedRectangle(cornerRadius: 6).stroke(over ? Color.ice : .clear))
            .onDrag { InternalDrag.source([item.id], type: InternalDrag.snippets) }
            .onDrop(of: [InternalDrag.snippets], isTargeted: $over) { items in
                InternalDrag.read(items, type: InternalDrag.snippets) { ids in
                    if let id = ids.first { store.reorderSnippet(id, before: item.id) }
                }
            }
    }
}
struct QuickBar: View {
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    @Local var category = ""
    var rows: Int { store.prefs.number("quickRows", 1...4) }
    var list: [Snippet] { desk.snippets.filter { category.isEmpty ? $0.favorite : $0.group == category } }
    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button(L("我的收藏", "Favorites")) { category = "" }
                Divider()
                ForEach(Set(desk.snippets.map(\.group)).sorted(), id: \.self) { value in
                    Button(value) { category = value }
                }
                Divider()
                ForEach(1...4, id: \.self) { num in
                    Button(L("显示 \(num) 行", "Show \(num) rows")) { store.set("quickRows", String(num)) }
                }
                Button(L("隐藏快捷栏", "Hide quick bar")) { desk.toggleQuick() }
            } label: {
                Text(category.nilIfEmpty ?? L("快捷命令", "Favorites")).lineLimit(1).font(.system(size: 12))
            }.menuStyle(.borderlessButton).fixedSize().frame(maxWidth: 103)
            Hairline(vertical: true).frame(height: 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(26), spacing: 5), count: rows), spacing: 6) {
                    ForEach(list) { item in
                        Button {
                            desk.use(item)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item.icon).font(.system(size: 11)).foregroundStyle(
                                    Color.hex(item.color))
                                Text(item.title).font(.system(size: 12)).lineLimit(1)
                            }.padding(.horizontal, 9).frame(height: 26).background(
                                Color.chip, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain).help(item.command + "\n" + item.behavior.label).contextMenu {
                            Button(L("编辑命令…", "Edit command…")) {
                                desk.show(SnippetEdit(desk: desk, store: store, item: item))
                            }
                            Button(L("复制内容", "Copy")) { Dialog.copy(item.command) }
                            Button(item.favorite ? L("取消收藏", "Unfavorite") : L("收藏", "Favorite")) {
                                store.favoriteSnippet(item.id)
                            }
                        }.modifier(SnippetDrag(store: store, item: item))
                    }
                    Tool("plus", L("新建快捷命令", "New snippet"), size: 25) { desk.makeSnippet() }
                }
            }.frame(height: CGFloat(rows * 31 - 5))
            Tool("slider.horizontal.3", L("管理快捷命令", "Manage snippets"), size: 24) {
                desk.show(SnippetLibrary(desk: desk, store: store))
            }
        }.padding(.horizontal, 13).padding(.vertical, 7).background(Color.panel)
    }
}
struct CommandSide: View {
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    @Local var query = ""
    @Local var folded = Set<String>()
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Tool("chevron.left", L("返回会话", "Sessions")) { desk.sideMode = .hosts }
                Text(L("快捷命令", "Snippets")).fontWeight(.medium)
                Spacer()
                Tool("plus", L("添加", "New")) { desk.makeSnippet() }
            }
            SearchBar(L("查找命令", "Find snippets"), text: $query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    let items = desk.snippets.filter { $0.matches(query) }
                    ForEach(Set(items.map(\.group)).sorted(), id: \.self) { name in
                        Button {
                            if !folded.insert(name).inserted { folded.remove(name) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: folded.contains(name) ? "chevron.right" : "chevron.down").font(
                                    .caption2)
                                Text(name).font(.caption).lineLimit(2)
                                Spacer()
                            }.foregroundStyle(Color.muted).padding(.vertical, 6).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if !folded.contains(name) || !query.isEmpty {
                            ForEach(items.filter { $0.group == name }) { v in
                                HStack(spacing: 7) {
                                    Image(systemName: v.icon).foregroundStyle(Color.hex(v.color)).frame(width: 16)
                                    Text(v.title).lineLimit(1)
                                    Spacer()
                                    if v.favorite {
                                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(Color.hot)
                                    }
                                }.padding(.horizontal, 8).frame(height: 29).background(
                                    Color.panel2, in: RoundedRectangle(cornerRadius: 6)
                                )
                                .contentShape(Rectangle()).onTapGesture { desk.use(v) }.help(
                                    v.command + "\n" + v.behavior.label
                                )
                                .contextMenu {
                                    Button(L("编辑…", "Edit…")) {
                                        desk.show(SnippetEdit(desk: desk, store: store, item: v))
                                    }
                                    Button(v.favorite ? L("取消收藏", "Unfavorite") : L("收藏", "Favorite")) {
                                        store.favoriteSnippet(v.id)
                                    }
                                }.modifier(SnippetDrag(store: store, item: v))
                            }
                        }
                    }
                }
            }
            Button(L("管理快捷命令", "Manage snippets")) { desk.show(SnippetLibrary(desk: desk, store: store)) }.buttonStyle(
                IceButton())
        }.padding(11)
    }
}
struct Parameters: View {
    let desk: Desk
    var item: Snippet
    @Local private var args = [String: String]()
    @Environment(\.dismiss) var dismiss
    var body: some View {
        SheetShell(item.title, "text.badge.plus") {
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    ForEach(item.parameters) { parameter in
                        FieldBox(parameter.name) {
                            let value = Binding<String>(
                                get: { args[parameter.name] ?? parameter.fallback }, set: { args[parameter.name] = $0 })
                            if parameter.choices.parts.isEmpty {
                                TextField("", text: value)
                            } else {
                                Picker("", selection: value) {
                                    ForEach(parameter.choices.parts, id: \.self) { v in Text(v).tag(v) }
                                }.labelsHidden()
                            }
                        }
                    }
                    Text(item.expand(resolved, host: desk.active?.displayHost)).font(
                        .system(size: 12, design: .monospaced)
                    ).textSelection(.enabled).foregroundStyle(Color.ice)
                }.padding(4)
            }.frame(maxHeight: 290)
            Hint(
                L(
                    "参数会加上 Shell 引号，按每个目标的登录信息展开。",
                    "Parameters are shell-quoted. Login variables expand for each target."))
        } actions: {
            Spacer()
            Button(L("取消", "Cancel")) { dismiss() }.buttonStyle(IceButton())
            Button(item.behavior.label) {
                let values = resolved
                dismiss()
                DispatchQueue.main.async { desk.applySnippet(item, values) }
            }.buttonStyle(IceButton(primary: true))
        }
    }
    var resolved: [String: String] {
        var result = args
        for p in item.parameters where result[p.name] == nil {
            result[p.name] = p.fallback.nilIfEmpty ?? p.choices.parts.first ?? ""
        }
        return result
    }
}
