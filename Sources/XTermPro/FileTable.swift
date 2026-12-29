import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The internal format contains only an opaque ID. Finder receives a standard
/// file promise, while the sibling table uses the source's immutable selection.
final class RemoteFilePromise: NSFilePromiseProvider {
    static let localType = NSPasteboard.PasteboardType("org.xtermpro.remote-file")
    private let dragID = UUID().uuidString
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [Self.localType] + super.writableTypes(for: pasteboard)
    }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == Self.localType { return dragID }
        return super.pasteboardPropertyList(forType: type)
    }
    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard)
        -> NSPasteboard.WritingOptions
    {
        type == Self.localType ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }
}
final class ExportPromise: NSObject, NSFilePromiseProviderDelegate {
    let item: FileEntry
    let endpoint: RemoteSite
    let options: Preferences
    let session: EndpointToken
    weak var tab: Session?
    static let work: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()
    init(_ item: FileEntry, _ tab: Session, _ site: RemoteSite) {
        self.item = item
        self.tab = tab
        endpoint = site
        options = tab.options
        session = tab.serial
    }
    func provider() -> NSFilePromiseProvider {
        let type =
            item.directory ? UTType.folder : (UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data)
        let provider = RemoteFilePromise(fileType: type.identifier, delegate: self)
        provider.userInfo = self
        return provider
    }
    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { Self.work }
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        item.name
    }
    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        do {
            guard mainSync({ tab?.serial == session && tab?.desk?.store.isLocked == false }),
                FileEntry.legalLeaf(item.name)
            else { throw CancellationError() }
            let record = TransferRecord(
                hostID: endpoint.host.id, title: endpoint.host.title, direction: .download, name: item.name,
                remote: item.path, local: url)
            let engine = TransferEngine(
                site: endpoint, request: record, control: TransferControl(kilobytes: options.number("downLimit")),
                verify: options.enabled("verify"), conflict: { _ in .cancel }, progress: { _, _ in })
            let report = try engine.perform()
            DispatchQueue.main.async { [weak tab] in
                tab?.stream?.record("files", "Finder · " + record.name + " · " + report.explanation)
            }
            completionHandler(nil)
        } catch { completionHandler(error) }
    }
}
final class EntryTable: NSTableView {
    weak var controller: FileList.Coordinator?
    override func menu(for event: NSEvent) -> NSMenu? {
        let i = row(at: convert(event.locationInWindow, from: nil))
        if i >= 0, !selectedRowIndexes.contains(i) { selectRowIndexes([i], byExtendingSelection: false) }
        if i < 0 { deselectAll(nil) }
        return controller?.menu()
    }
    @objc func copy(_ sender: Any?) { controller?.copy(false) }
    @objc func cut(_ sender: Any?) { controller?.copy(true) }
    @objc func paste(_ sender: Any?) { controller?.paste() }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: controller?.open()
        case 51, 117: controller?.remove()
        case 126 where event.modifierFlags.contains(.command): controller?.parent()
        case 125 where event.modifierFlags.contains(.command): controller?.open()
        default: super.keyDown(with: event)
        }
    }
}
struct FileList: NSViewRepresentable {
    let browser: Browser
    let remote: Bool
    let compact: Bool
    let files: [FileEntry]
    let selected: Set<String>
    func makeCoordinator() -> Coordinator { Coordinator(browser, remote) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let view = EntryTable()
        let c = context.coordinator
        c.table = view
        view.controller = c
        view.delegate = c
        view.dataSource = c
        view.style = .plain
        view.rowHeight = 29
        view.intercellSpacing = NSSize(width: 8, height: 0)
        view.allowsMultipleSelection = true
        view.allowsColumnReordering = false
        view.usesAlternatingRowBackgroundColors = false
        view.backgroundColor = NSColor(Color.canvas)
        view.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for (title, w) in [
            (L("名称", "Name"), 195.0), (L("大小", "Size"), 85.0), (L("修改时间", "Modified"), 134.0), (L("权限", "Mode"), 61.0),
        ] {
            let key = String(view.numberOfColumns)
            let column = NSTableColumn(identifier: .init(key))
            column.title = title
            column.width = w
            column.minWidth = key == "0" ? 70 : w - 19
            column.resizingMask = key == "0" ? [.autoresizingMask, .userResizingMask] : [.userResizingMask]
            column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            if key == "1" { column.headerCell.alignment = .right }
            view.addTableColumn(column)
        }
        view.target = c
        view.doubleAction = #selector(Coordinator.open)
        view.allowsEmptySelection = true
        view.registerForDraggedTypes(remote ? [.fileURL] : [RemoteFilePromise.localType])
        view.setDraggingSourceOperationMask(.copy, forLocal: false)
        view.setDraggingSourceOperationMask(.copy, forLocal: true)
        view.draggingDestinationFeedbackStyle = .regular
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        c.observer = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: scroll, queue: .main
        ) { [weak c] _ in c?.fit() }
        scroll.postsFrameChangedNotifications = true
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.update(files, selected: selected)
        c.fit()
    }
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var table: EntryTable?
        let b: Browser
        let remote: Bool
        var source = [FileEntry]()
        var rows = [FileEntry]()
        var observer: NSObjectProtocol?
        var changing = false
        var dragFiles = [FileEntry]()
        var dragEndpoint: EndpointToken?
        var lastWidth: CGFloat = 0
        var selected: [FileEntry] {
            table?.selectedRowIndexes.compactMap { self.rows.indices.contains($0) ? self.rows[$0] : nil } ?? []
        }
        init(_ browser: Browser, _ remote: Bool) {
            b = browser
            self.remote = remote
        }
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
        func fit() {
            guard let table, let scroll = table.enclosingScrollView else { return }
            let width = scroll.contentSize.width
            if width < 90 || abs(width - lastWidth) < 1 { return }
            lastWidth = width
            table.tableColumns[3].isHidden = !remote || width < 545
            table.tableColumns[2].isHidden = width < 411
            table.tableColumns[1].isHidden = width < 218
            let rest = table.tableColumns.dropFirst().filter { !$0.isHidden }.reduce(0) { $0 + $1.width + 8 }
            table.tableColumns[0].width = max(70, width - rest - 14)
        }
        func update(_ entries: [FileEntry], selected: Set<String>, force: Bool = false) {
            guard let table else { return }
            changing = true
            defer { changing = false }
            if force || entries != source {
                source = entries
                rows = source
                if let descriptor = table.sortDescriptors.first {
                    let asc = descriptor.ascending
                    rows.sort { a, b in
                        if a.directory != b.directory { return a.directory }
                        let x = asc ? a : b
                        let y = asc ? b : a
                        switch descriptor.key {
                        case "1": return x.size < y.size
                        case "2": return (x.date ?? .distantPast) < (y.date ?? .distantPast)
                        case "3": return x.perm < y.perm
                        default: return x.name.localizedStandardCompare(y.name) == .orderedAscending
                        }
                    }
                }
                table.reloadData()
            }
            let indexes = IndexSet(rows.indices.filter { selected.contains(rows[$0].path) })
            if indexes != table.selectedRowIndexes { table.selectRowIndexes(indexes, byExtendingSelection: false) }
        }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            update(source, selected: Set(selected.map(\.path)), force: true)
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let key = tableColumn?.identifier else { return nil }
            let item = rows[row]
            let cell: NSTableCellView
            if let prior = tableView.makeView(withIdentifier: key, owner: self) as? NSTableCellView {
                cell = prior
            } else {
                cell = NSTableCellView()
                cell.identifier = key
                let field = NSTextField(labelWithString: "")
                field.lineBreakMode = .byTruncatingMiddle
                field.translatesAutoresizingMaskIntoConstraints = false
                field.font = .systemFont(ofSize: key.rawValue == "0" ? 12.5 : 11.5)
                field.alignment = key.rawValue == "1" ? .right : .left
                cell.addSubview(field)
                cell.textField = field
                var inset: CGFloat = 0
                if key.rawValue == "0" {
                    inset = 26
                    let icon = NSImageView()
                    icon.translatesAutoresizingMaskIntoConstraints = false
                    cell.addSubview(icon)
                    cell.imageView = icon
                    NSLayoutConstraint.activate([
                        icon.widthAnchor.constraint(equalToConstant: 16),
                        icon.heightAnchor.constraint(equalToConstant: 16),
                        icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 3),
                        icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    ])
                }
                NSLayoutConstraint.activate([
                    field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset),
                    field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                    field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            let text: String
            switch key.rawValue {
            case "0": text = item.name
            case "1": text = item.sizeLabel
            case "2": text = item.date?.stamp("yyyy-MM-dd HH:mm") ?? "—"
            default: text = item.perm
            }
            cell.textField?.stringValue = text
            cell.textField?.textColor = key.rawValue == "0" ? .labelColor : .secondaryLabelColor
            cell.imageView?.image = NSImage(systemSymbolName: item.icon, accessibilityDescription: nil)
            cell.imageView?.contentTintColor = NSColor(item.directory ? Color.ice : Color.muted)
            cell.toolTip = item.path
            return cell
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !changing else { return }
            let paths = Set(selected.map(\.path))
            if remote { b.remotePick = paths } else { b.localPick = paths }
        }
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard rows.indices.contains(row) else { return nil }
            let item = rows[row]
            if !remote { return URL(fileURLWithPath: item.path) as NSURL }
            guard let tab = b.session, let site = b.endpoint, item.kind == .file || item.directory else { return nil }
            return ExportPromise(item, tab, site).provider()
        }
        func tableView(
            _ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
            forRowIndexes rowIndexes: IndexSet
        ) {
            dragFiles = rowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
            dragEndpoint = b.session?.serial
        }
        func tableView(
            _ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
            operation: NSDragOperation
        ) {
            dragFiles = []
            dragEndpoint = nil
        }
        func tableView(
            _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
            proposedDropOperation op: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard let tab = b.session, tab.live, tab.site != nil, !b.path.isEmpty else { return [] }
            if !remote, let from = info.draggingSource as? FilterEntryTable {
                guard from.handler?.canDrop(into: b) == true else { return [] }
            } else if !remote {
                guard let from = info.draggingSource as? EntryTable, from.controller?.remote == true,
                    from.controller?.b === b,
                    from.controller?.dragEndpoint == tab.serial
                else { return [] }
            } else if !info.draggingPasteboard.canReadObject(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            {
                return []
            }
            if rows.indices.contains(row), rows[row].directory, op == .on {
                tableView.setDropRow(row, dropOperation: .on)
            } else {
                tableView.setDropRow(-1, dropOperation: .on)
            }
            return .copy
        }
        func tableView(
            _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            let dest = rows.indices.contains(row) && rows[row].directory && dropOperation == .on ? rows[row].path : nil
            if remote {
                guard
                    let urls = info.draggingPasteboard.readObjects(
                        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
                    let tab = b.session
                else { return false }
                b.desk.upload(urls, target: tab, directory: dest ?? b.path, scp: b.useSCP)
            } else if let from = info.draggingSource as? FilterEntryTable, let handler = from.handler {
                guard handler.canDrop(into: b) else { return false }
                handler.model.transfer(
                    b, folder: dest.map { URL(fileURLWithPath: $0) } ?? b.local,
                    extract: false, items: handler.drag)
            } else {
                guard let from = info.draggingSource as? EntryTable, let sender = from.controller, sender.remote,
                    sender.b === b,
                    sender.dragEndpoint == b.session?.serial, !sender.dragFiles.isEmpty
                else { return false }
                b.download(sender.dragFiles, folder: dest.map { URL(fileURLWithPath: $0) } ?? b.local)
            }
            return true
        }
        func parent() {
            if remote {
                b.load(b.path.remoteParent, clicked: true)
            } else {
                b.loadLocal(b.local.deletingLastPathComponent())
            }
        }
        @objc func open() {
            guard let entry = selected.first else { return }
            if entry.directory {
                if remote { b.load(entry.path, clicked: true) } else { b.loadLocal(URL(fileURLWithPath: entry.path)) }
            } else if remote {
                b.edit(entry)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
            }
        }
        func remove() { if remote { b.remove(selected) } }
        func copy(_ cut: Bool) {
            guard !selected.isEmpty else { return }
            if remote {
                b.copyRemote(selected, cut: cut)
            } else {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects(selected.map { URL(fileURLWithPath: $0.path) as NSURL })
            }
        }
        func paste() {
            let pb = NSPasteboard.general
            if remote {
                if b.clipboardToken == pb.changeCount, !b.copied.isEmpty {
                    b.pasteRemote()
                } else if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
                    as? [URL], let tab = b.session
                {
                    b.desk.upload(urls, target: tab, directory: b.path, scp: b.useSCP)
                }
            } else if b.clipboardToken == pb.changeCount && !b.copied.isEmpty {
                b.download(b.copied, folder: b.local)
            }
        }
        func menu() -> NSMenu {
            let list = selected
            let menu = NSMenu()
            menu.autoenablesItems = false
            func add(_ title: String, _ handler: @escaping () -> Void) { menu.addItem(MenuAction(title, handler)) }
            if let item = list.first {
                if item.directory { add(L("打开目录", "Open folder")) { self.open() } }
                if remote {
                    add(L("下载到本地面板", "Download to local pane")) { self.b.download(list, folder: self.b.local) }
                    add(L("下载到…", "Download to…")) {
                        if let dest = Dialog.files(folders: true).first { self.b.download(list, folder: dest) }
                    }
                    if item.kind == .file && list.count == 1 {
                        add(L("内置编辑器", "Edit")) { self.b.edit(item) }
                        add(L("使用外部编辑器…", "External editor…")) { self.b.edit(item, external: true) }
                    }
                    if list.count == 1 {
                        add(L("重命名…", "Rename…")) { self.b.rename(item) }
                        add(L("属性与权限…", "Properties & permissions…")) { self.b.properties(item) }
                    }
                    menu.addItem(.separator())
                    add(L("剪切", "Cut")) { self.copy(true) }
                } else {
                    if let tab = b.session, tab.site != nil, !b.path.isEmpty {
                        add(L("上传到远程面板", "Upload to remote pane")) {
                            self.b.desk.upload(
                                list.map { URL(fileURLWithPath: $0.path) }, target: tab, directory: self.b.path,
                                scp: self.b.useSCP)
                        }
                    }
                    add(L("在 Finder 中显示", "Show in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting(list.map { URL(fileURLWithPath: $0.path) })
                    }
                }
                add(L("复制", "Copy")) { self.copy(false) }
                add(L("复制路径", "Copy path")) { Dialog.copy(list.map(\.path).joined(separator: "\n")) }
                if remote && b.endpoint?.ssh != nil {
                    add(L("压缩…", "Compress…")) { self.b.archive(list, extract: false) }
                    if !item.directory && list.count == 1 {
                        add(L("解压…", "Extract…")) { self.b.archive(list, extract: true) }
                    }
                }
            }
            if remote || !b.copied.isEmpty {
                add(remote && b.cut && !b.copied.isEmpty ? L("移动到这里", "Move here") : L("粘贴", "Paste")) { self.paste() }
            }
            if remote {
                menu.addItem(.separator())
                add(L("新建文件…", "New file…")) { self.b.create(false) }
                add(L("新建目录…", "New folder…")) { self.b.create(true) }
                if !list.isEmpty {
                    menu.addItem(.separator())
                    add(L("删除…", "Delete…")) { self.remove() }
                }
            }
            add(L("刷新", "Refresh")) {
                if self.remote { self.b.load(self.b.path) } else { self.b.loadLocal(self.b.local) }
            }
            return menu
        }
    }
}
