import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Shelf: Int, CaseIterable, Identifiable {
    case all, favorites, recent
    var id: Self { self }
    var title: String {
        switch self {
        case .all: return L("全部会话", "All sessions")
        case .favorites: return L("我的收藏", "Favorites")
        case .recent: return L("最近连接", "Recent")
        }
    }
}
struct TreeEntry: Identifiable {
    var id: UUID
    var host: Host?
    var folder: Folder?
    var indent = 0
    var count = 0
}

struct HostListing {
    let entries: [TreeEntry]
    let order: [UUID]
    let ids: Set<UUID>
    init(_ entries: [TreeEntry]) {
        self.entries = entries
        order = entries.compactMap { $0.host?.id }
        ids = Set(order)
    }
}

/// Shared by windows, rebuilt only when data displayed in the sidebar changes.
/// This holds public session metadata only, never passwords.
final class HostIndex {
    private let hosts: [Host]
    private let folders: [Folder]
    private let credentials: [Credential]
    let favoriteCount: Int
    private lazy var byID = Dictionary(uniqueKeysWithValues: hosts.map { ($0.id, $0) })
    private lazy var paths: [UUID: String] = {
        let parents = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        var result = [UUID: String]()
        func path(_ id: UUID) -> String {
            if let saved = result[id] { return saved }
            guard let item = parents[id] else { return "" }
            let prefix = item.parent.map(path) ?? ""
            let value = prefix.isEmpty ? item.name : prefix + " / " + item.name
            result[id] = value
            return value
        }
        for folder in folders { _ = path(folder.id) }
        return result
    }()
    private lazy var logins = Dictionary(uniqueKeysWithValues: credentials.map { ($0.id, $0.login) })
    private lazy var searchText: [UUID: String] = {
        Dictionary(
            uniqueKeysWithValues: hosts.map { host in
                let group = host.folder.flatMap { paths[$0] } ?? ""
                let user = host.credential.flatMap { logins[$0]?.user } ?? ""
                return (host.id, host.searchIndex + " " + group + " " + user)
            })
    }()

    init(_ library: Library) {
        hosts = library.hosts
        folders = library.folders
        credentials = library.credentials
        favoriteCount = hosts.lazy.filter(\.favorite).count
    }

    func incomplete(_ host: Host) -> Bool {
        guard let id = host.credential else { return host.login.missingKey }
        return logins[id]?.missingKey != false
    }

    func subtitle(_ host: Host) -> String {
        // Catalog validates saved hosts and credentials. Resolving an address
        // for display need not revalidate the connection on every redraw.
        var display = host
        if let id = host.credential, let login = logins[id], !login.missingKey { display.login = login }
        guard let folder = host.folder, let path = paths[folder], !path.isEmpty else { return display.address }
        return display.address + "  ·  " + path
    }

    func entries(_ shelf: Shelf, filter: String, folded: Set<UUID>, recent: [UUID]) -> [TreeEntry] {
        let terms = filter.split(whereSeparator: \.isWhitespace).map(String.init)
        if shelf != .all || !terms.isEmpty {
            let candidates = shelf == .recent ? recent.compactMap { byID[$0] } : hosts
            return candidates.compactMap { h in
                if shelf == .favorites && !h.favorite { return nil }
                if !terms.isEmpty {
                    let search = searchText[h.id] ?? ""
                    guard terms.allSatisfy({ search.containsText($0) }) else { return nil }
                }
                return TreeEntry(id: h.id, host: h)
            }
        }
        let foldersByParent = Dictionary(grouping: folders, by: \.parent)
        let sessions = Dictionary(grouping: hosts, by: \.folder)
        var nodes = [TreeEntry]()
        var counts = [UUID: Int]()
        func count(_ id: UUID) -> Int {
            if let n = counts[id] { return n }
            let n = (sessions[id]?.count ?? 0) + (foldersByParent[id] ?? []).reduce(0) { $0 + count($1.id) }
            counts[id] = n
            return n
        }
        func visit(_ id: UUID?, _ depth: Int) {
            for f in foldersByParent[id] ?? [] {
                nodes.append(TreeEntry(id: f.id, folder: f, indent: depth, count: count(f.id)))
                if !folded.contains(f.id) { visit(f.id, depth + 1) }
            }
            for item in sessions[id] ?? [] { nodes.append(TreeEntry(id: item.id, host: item, indent: depth)) }
        }
        visit(nil, 0)
        return nodes
    }
}

/// Keep just the currently displayed result per window. Connection status and
/// the selection are deliberately read live, independently of search results.
final class HostSearch: ObservableObject {
    @Published var query = ""
    private weak var index: HostIndex?
    private var last: (shelf: Shelf, query: String, folded: Set<UUID>, recent: [UUID], result: HostListing)?

    func listing(_ store: Catalog, shelf: Shelf, folded: Set<UUID>) -> HostListing {
        let current = store.hostIndex
        let recent = shelf == .recent ? store.data.recents : []
        if index === current, let last, last.shelf == shelf, last.query == query, last.folded == folded,
            last.recent == recent
        {
            return last.result
        }
        let result = HostListing(current.entries(shelf, filter: query, folded: folded, recent: recent))
        index = current
        last = (shelf, query, folded, recent, result)
        return result
    }
}

extension Library {
    func tree(_ shelf: Shelf, filter: String, folded: Set<UUID>) -> [TreeEntry] {
        HostIndex(self).entries(shelf, filter: filter, folded: folded, recent: recents)
    }
    mutating func relocate(_ ids: Set<UUID>, to folder: UUID?) throws {
        guard folder == nil || folders[id: folder] != nil else {
            throw Failure(L("目标分组已被移除", "Folder no longer exists"))
        }
        for i in folders.indices where ids.contains(folders[i].id) {
            if let folder, descendants(folders[i].id).contains(folder) {
                throw Failure(L("不能移到自己的子分组", "Cannot move a folder into its own subtree"))
            }
            folders[i].parent = folder
        }
        for i in hosts.indices where ids.contains(hosts[i].id) { hosts[i].folder = folder }
    }
}
extension Desk {
    func editHost(_ original: Host? = nil, folder: UUID? = nil) {
        var item = original ?? Host()
        if original == nil {
            item.folder = folder ?? suggestedFolder
            item.credential = library.defaultCredential
        }
        show(HostEditor(desk: self, store: store, item: item))
    }
    func editFolder(_ folder: Folder? = nil, parent: UUID? = nil) {
        guard
            let name = Dialog.input(
                folder == nil ? L("新建分组", "New group") : L("重命名分组", "Rename group"), folder?.name ?? "")?.clean
                .nilIfEmpty
        else { return }
        var f = folder ?? Folder(name: name, parent: parent)
        f.name = name
        if store.update({ $0.folders.upsert(f) }), let id = parent { folded.remove(id) }
    }
    func clearFolder(_ f: Folder) {
        guard
            Dialog.confirm(
                L("删除分组「\(f.name)」？", "Remove group “\(f.name)”?"),
                L("子分组和会话将移至上一级，保留所有服务器。", "All nested groups and sessions will move up one level."),
                L("删除分组", "Remove group"))
        else { return }
        store.update { d in
            for i in d.hosts.indices where d.hosts[i].folder == f.id { d.hosts[i].folder = f.parent }
            for i in d.folders.indices where d.folders[i].parent == f.id { d.folders[i].parent = f.parent }
            d.folders.delete(f.id)
        }
    }
    func removeHosts(_ items: [Host]) {
        let ids = Set(items.map(\.id))
        let summary = items.prefix(6).map(\.title).joined(separator: "、") + (ids.count > 6 ? "…" : "")
        guard
            Dialog.confirm(
                L("删除 \(ids.count) 个会话？", "Delete \(ids.count) sessions?"),
                summary + "\n"
                    + L(
                        "同时移除独立密码和关联隧道、会话专属命令。现有连接保持打开。",
                        "Individual passwords, tunnels and session snippets will be removed. Open connections stay active."
                    ), L("删除", "Delete"))
        else { return }
        if store.change({ d, s in
            d.hosts.removeAll { ids.contains($0.id) }
            d.recents.removeAll { ids.contains($0) }
            d.snippets.removeAll { v in v.hostID.map(ids.contains) == true }
            d.tunnels.removeAll { v in v.hostID.map(ids.contains) == true }
            for id in ids {
                s[id] = nil
                d.bookmarks[id.uuidString] = nil
            }
        }) {
            sideSelection.subtract(ids)
        }
    }
    func toggleFavorite(_ host: Host) {
        store.update { d in if let i = d.hosts.firstIndex(where: { $0.id == host.id }) { d.hosts[i].favorite.toggle() }
        }
    }
    func moveHosts(_ ids: Set<UUID>, _ folder: UUID?) {
        if store.update({ try $0.relocate(ids, to: folder) }), let folder { folded.remove(folder) }
    }
}
struct Sidebar: View {
    @ObservedObject var desk: Desk
    @ObservedObject var store: Catalog
    @ObservedObject private var search: HostSearch
    @Local var shelf = Shelf.all
    @FocusState private var focus: Bool
    init(desk: Desk, store: Catalog) {
        self.desk = desk
        self.store = store
        search = desk.hostSearch
    }
    private var listing: HostListing { search.listing(store, shelf: shelf, folded: desk.folded) }
    var body: some View {
        VStack(spacing: 0) {
            if desk.sideMode == .commands {
                CommandSide(desk: desk, store: store)
            } else {
                SearchBar(L("搜索名称、IP 或标签", "Name, IP or tag"), text: $search.query) {
                    if let h = listing.entries.lazy.compactMap(\.host).first { desk.open(h) }
                }.focused($focus).padding(12)
                VStack(spacing: 2) {
                    shortcut("terminal", L("本地终端", "Local terminal"), store.prefs.combo("local").display) {
                        desk.open()
                    }
                    shortcut(
                        "star", Shelf.favorites.title, "\(store.hostIndex.favoriteCount)",
                        shelf == .favorites
                    ) { toggle(.favorites) }
                    shortcut("clock.arrow.circlepath", Shelf.recent.title, "", shelf == .recent) { toggle(.recent) }
                        .contextMenu { Button(L("清空最近连接", "Clear recent")) { store.update { $0.recents = [] } } }
                }.padding(.horizontal, 9)
                Hairline().padding(.horizontal, 13).padding(.top, 10)
                header
                tree
                footer
            }
        }
        .onChange(of: desk.searchFocus) { _, _ in
            desk.sideMode = .hosts
            shelf = .all
            desk.sideSelection = []
            focus = true
        }
        .onChange(of: search.query) { _, _ in
            if !desk.sideSelection.isEmpty { desk.sideSelection = [] }
        }
    }
    func toggle(_ value: Shelf) {
        shelf = shelf == value ? .all : value
        desk.sideSelection = []
        search.query = ""
    }
    func shortcut(
        _ icon: String, _ label: String, _ tail: String, _ selected: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon).foregroundStyle(selected ? Color.ice : Color.muted).frame(width: 17)
                Text(label).lineLimit(1)
                Spacer()
                Text(tail == "0" ? "" : tail).font(.system(size: 11)).foregroundStyle(Color.muted)
            }.padding(.horizontal, 9).frame(height: 31).background(
                selected ? Color.selected : .clear, in: RoundedRectangle(cornerRadius: 6)
            ).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    var header: some View {
        HStack(spacing: 0) {
            Button {
                toggle(.all)
            } label: {
                HStack(spacing: 5) {
                    Text(shelf.title)
                    if shelf == .all { Text("\(store.data.hosts.count)").monospacedDigit() }
                }.font(.system(size: 12, weight: .medium)).foregroundStyle(Color.muted)
            }.buttonStyle(.plain).lineLimit(1)
            Spacer(minLength: 0)
            Tool("folder.badge.plus", L("新建分组", "New group"), size: 25) { desk.editFolder() }
            Tool("plus", L("新建会话", "New session"), size: 25, tint: .ice) { desk.editHost() }
        }.padding(.leading, 16).padding(.trailing, 10).frame(height: 39)
            .modifier(HostDrop(desk: desk, folder: nil))
    }
    var tree: some View {
        let result = listing
        let index = store.hostIndex
        let entries = result.entries
        let order = result.order
        let searching = !search.query.clean.isEmpty
        let active = desk.active?.host?.id
        let online = Dictionary(grouping: desk.studio.allSessions, by: { $0.host?.id })
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                if searching && !order.isEmpty {
                    HStack {
                        Text(L("匹配 \(order.count) 台", "\(order.count) matches")).monospacedDigit()
                        Spacer()
                        Button(desk.sideSelection == result.ids ? L("取消全选", "Clear") : L("全选结果", "Select all")) {
                            desk.sideSelection = desk.sideSelection == result.ids ? [] : result.ids
                            desk.anchor = order.first
                        }.buttonStyle(.plain).foregroundStyle(Color.ice)
                    }.font(.caption).foregroundStyle(Color.muted).padding(.horizontal, 9).frame(height: 26)
                }
                if entries.isEmpty {
                    Text(
                        !search.query.isEmpty
                            ? L("没有匹配的会话", "No matching sessions")
                            : shelf == .all ? L("还没有保存的会话", "No saved sessions") : L("这里暂时为空", "Nothing here yet")
                    )
                    .foregroundStyle(Color.muted).font(.system(size: 12)).padding(.horizontal, 8).padding(.top, 4)
                }
                ForEach(entries) { entry in
                    let group = online[entry.id] ?? []
                    let state = group.first(where: { $0.live })?.state ?? group.first?.state ?? .idle
                    SidebarEntry(
                        desk: desk, index: index, entry: entry, order: order, state: state,
                        folded: desk.folded.contains(entry.id), searching: searching,
                        selected: desk.sideSelection.contains(entry.id), active: active == entry.id,
                        noSelection: desk.sideSelection.isEmpty)
                }
                Color.clear.frame(height: 40).contentShape(Rectangle()).modifier(HostDrop(desk: desk, folder: nil))
                    .onTapGesture { desk.sideSelection = [] }
            }.padding(.horizontal, 9)
        }.id(Language.english).frame(maxHeight: .infinity)
            .contextMenu {
                Button(L("新建会话…", "New session…")) { desk.editHost() }
                Button(L("新建分组…", "New group…")) { desk.editFolder() }
            }
    }
    var footer: some View {
        VStack(spacing: 8) {
            if desk.sideSelection.count > 1 {
                HStack {
                    Button(L("连接 \(desk.sideSelection.count) 台", "Connect \(desk.sideSelection.count)")) {
                        desk.connectMany(desk.pickedHosts)
                    }.buttonStyle(IceButton(primary: true, compact: true))
                    Button(L("批量编辑", "Edit")) {
                        desk.show(BulkEditor(desk: desk, store: store, ids: desk.sideSelection))
                    }.buttonStyle(IceButton(compact: true))
                    Spacer(minLength: 0)
                    Tool("xmark", L("取消选择", "Deselect"), size: 19) { desk.sideSelection = [] }
                }
            } else {
                Button {
                    desk.editHost()
                } label: {
                    Label(L("新建会话", "New session"), systemImage: "plus").fontWeight(.medium).foregroundStyle(Color.ice)
                        .frame(maxWidth: .infinity, minHeight: 34).background(
                            Color.selected, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain)
            }
            HStack {
                Tool("key", L("公共凭据", "Credentials")) { desk.show(CredentialList(desk: desk, store: store)) }
                Tool("square.grid.2x2", L("工作区", "Workspaces")) { desk.show(WorkspaceList(desk: desk, store: store)) }
                Tool("arrow.left.arrow.right", L("SSH 隧道", "SSH tunnels")) {
                    desk.show(TunnelList(desk: desk, store: store))
                }
                Spacer()
                Tool("terminal", L("快捷命令面板", "Command panel")) { desk.sideMode = .commands }
            }
        }.padding(.horizontal, 12).padding(.vertical, 9)
    }
}
enum InternalDrag {
    static let hosts = "org.xtermpro.hosts"
    static let snippets = "org.xtermpro.snippets"
    static func source(_ ids: Set<UUID>, type: String = hosts) -> NSItemProvider {
        let p = NSItemProvider()
        let data = ids.map(\.uuidString).joined(separator: ",").utf8Data
        p.registerDataRepresentation(forTypeIdentifier: type, visibility: .ownProcess) { done in
            done(data, nil)
            return nil
        }
        return p
    }
    static func read(_ items: [NSItemProvider], type: String = hosts, _ action: @escaping (Set<UUID>) -> Void) -> Bool {
        guard let p = items.first else { return false }
        p.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
            if let data {
                let ids = Set(data.string.parts.compactMap(UUID.init(uuidString:)))
                DispatchQueue.main.async { action(ids) }
            }
        }
        return true
    }
}
struct HostDrop: ViewModifier {
    var desk: Desk
    var folder: UUID?
    @Local var over = false
    func body(content: Content) -> some View {
        content.background(over ? Color.selected : .clear, in: RoundedRectangle(cornerRadius: 6)).onDrop(
            of: [InternalDrag.hosts], isTargeted: $over
        ) { items in InternalDrag.read(items) { desk.moveHosts($0, folder) } }
    }
}
/// One stable child per entry lets LazyVStack defer off-screen rows. Pass
/// display state explicitly instead of subscribing every row to the desk.
private struct SidebarEntry: View {
    let desk: Desk
    let index: HostIndex
    let entry: TreeEntry
    let order: [UUID]
    let state: SessionState
    let folded, searching, selected, active, noSelection: Bool

    var body: some View {
        if let f = entry.folder {
            FolderRow(desk: desk, item: f, count: entry.count, depth: entry.indent, folded: folded)
        } else if let h = entry.host {
            HostRow(
                desk: desk, item: h, state: state, depth: entry.indent, order: order, selected: selected,
                active: active, searching: searching, highlight: selected || (active && noSelection),
                subtitle: index.subtitle(h), incomplete: index.incomplete(h))
        }
    }
}
struct FolderRow: View {
    let desk: Desk
    var item: Folder
    var count: Int
    var depth: Int
    let folded: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: folded ? "chevron.right" : "chevron.down").font(
                .system(size: 9, weight: .bold)
            ).frame(width: 11).foregroundStyle(Color.muted)
            Text(item.name).lineLimit(1).fontWeight(.medium)
            Spacer(minLength: 2)
            Text(String(count)).font(.system(size: 11)).foregroundStyle(Color.muted)
        }.padding(.leading, 8 + CGFloat(min(5, depth) * 13)).padding(.trailing, 10).frame(height: 30)
            .contentShape(Rectangle()).onTapGesture {
                if !desk.folded.insert(item.id).inserted { desk.folded.remove(item.id) }
            }.contextMenu {
                Button(L("新建会话…", "New session…")) { desk.editHost(folder: item.id) }
                Button(L("新建子分组…", "New subgroup…")) { desk.editFolder(parent: item.id) }
                Button(L("重命名…", "Rename…")) { desk.editFolder(item) }
                Button(L("移到顶层", "Move to root")) { desk.moveHosts([item.id], nil) }
                Button(L("连接此分组", "Connect group")) {
                    let ids = desk.library.descendants(item.id)
                    desk.connectMany(desk.library.hosts.filter { $0.folder.map(ids.contains) == true })
                }
                Divider()
                Button(L("删除分组…", "Remove group…")) { desk.clearFolder(item) }
            }
            .onDrag { InternalDrag.source([item.id]) }.modifier(HostDrop(desk: desk, folder: item.id))
    }
}
struct HostRow: View {
    let desk: Desk
    let item: Host
    let state: SessionState
    let depth: Int
    let order: [UUID]
    let selected, active, searching, highlight: Bool
    let subtitle: String
    let incomplete: Bool
    @Local var hover = false
    var targets: [Host] { selected ? desk.pickedHosts : [item] }
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(Color.hex(item.color, .muted), lineWidth: 1.2)
                if state.live || state == .failed {
                    Circle().fill(state == .online ? Color.hex(item.color) : state == .failed ? .bad : .hot)
                }
            }.frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                if searching {
                    Text(subtitle).lineLimit(1).truncationMode(.tail)
                        .font(.system(size: 11)).foregroundStyle(Color.muted)
                }
            }
            Spacer(minLength: 1)
            if incomplete {
                Image(systemName: "key.slash").font(.system(size: 11)).foregroundStyle(Color.hot).help(
                    L("待补充凭据或私钥", "Missing identity or private key"))
            }
            if item.favorite { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Color.hot) }
            if item.transport != .ssh {
                Text(item.transport.rawValue).foregroundStyle(Color.muted).font(.system(size: 10))
            }
        }
        .padding(.leading, 14 + CGFloat(min(5, depth) * 14)).padding(.trailing, 10).frame(height: searching ? 46 : 31)
        .background(
            highlight ? Color.selected : hover ? .chip : .clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .overlay(alignment: .leading) { if active { Capsule().fill(Color.ice).frame(width: 2, height: 16) } }
        .contentShape(Rectangle()).onHover { hover = $0 }
        .help(
            [item.title + "  ·  " + state.label, subtitle, item.tags, item.note].filter { !$0.isEmpty }.joined(
                separator: "\n")
        )
        .onTapGesture(count: 2) {
            desk.sideSelection = [item.id]
            desk.open(item)
        }
        .simultaneousGesture(TapGesture().onEnded { select() })
        .onDrag { InternalDrag.source(selected ? desk.sideSelection : [item.id]) }
        .contextMenu { menu }
    }
    func select() {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor = desk.anchor, let i = order.firstIndex(of: anchor),
            let j = order.firstIndex(of: item.id)
        {
            desk.sideSelection = Set(order[min(i, j)...max(i, j)])
        } else if flags.contains(.command) {
            if !desk.sideSelection.insert(item.id).inserted { desk.sideSelection.remove(item.id) }
            desk.anchor = item.id
        } else {
            desk.sideSelection = [item.id]
            desk.anchor = item.id
        }
    }
    @ViewBuilder var menu: some View {
        Button(L("连接", "Connect") + (targets.count > 1 ? " (\(targets.count))" : "")) { desk.connectMany(targets) }
        if let existing = desk.tabs.first(where: { $0.host?.id == item.id }) {
            Button(L("切换到标签", "Show tab")) { desk.select(existing) }
        }
        Button(L("复制 IP / 主机名", "Copy IP or host")) { Dialog.copy(targets.map(\.host).joined(separator: "\n")) }
        if targets.count == 1 {
            Button(L("编辑会话…", "Edit session…")) { desk.editHost(item) }
            Button(L("复制会话…", "Duplicate session…")) {
                var copy = item
                copy.id = UUID()
                copy.name = item.title + L(" 副本", " copy")
                copy.login.remember = false
                desk.editHost(copy)
            }
            Button(item.favorite ? L("取消收藏", "Unfavorite") : L("加入收藏", "Favorite")) { desk.toggleFavorite(item) }
            Button(L("查看日志", "Show logs")) {
                desk.logFilter = item.id
                desk.activate(.journal)
            }
        } else {
            Button(L("批量编辑…", "Bulk edit…")) {
                desk.show(BulkEditor(desk: desk, store: desk.store, ids: desk.sideSelection))
            }
        }
        Menu(L("移到分组", "Move to group")) {
            Button(L("未分组", "Ungrouped")) { desk.moveHosts(Set(targets.map(\.id)), nil) }
            ForEach(desk.library.folders) { f in
                Button(desk.library.folderPath(f.id)) { desk.moveHosts(Set(targets.map(\.id)), f.id) }
            }
        }
        Divider()
        Button(L("删除…", "Delete…")) { desk.removeHosts(targets) }
    }
}
