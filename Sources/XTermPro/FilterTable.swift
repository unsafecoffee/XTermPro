import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Supply each top-level file or folder once. A folder promise contains only
/// the selected descendants, never the rest of the remote directory.
final class SelectionPromise: NSObject, NSFilePromiseProviderDelegate {
    let name: String
    let rows: [FilterHit]
    let isDirectory: Bool
    private weak var tab: Session?
    private let endpoint: RemoteSite
    private let prefs: Preferences
    init(name: String, rows: [FilterHit], tab: Session, endpoint: RemoteSite) {
        self.name = name
        self.rows = rows
        self.tab = tab
        self.endpoint = endpoint
        self.prefs = tab.options
        self.isDirectory = rows[0].relative.contains("/")
    }
    func provider() -> NSFilePromiseProvider {
        let type = isDirectory ? UTType.folder : (UTType(filenameExtension: (name as NSString).pathExtension) ?? .data)
        let value = RemoteFilePromise(fileType: type.identifier, delegate: self)
        value.userInfo = self
        return value
    }
    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { ExportPromise.work }
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        name
    }
    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        do {
            let token = rows[0].token
            guard mainSync({ tab?.serial == token && tab?.live == true && tab?.desk?.store.isLocked == false }),
                FileEntry.legalLeaf(name), rows.allSatisfy({ $0.token == token })
            else { throw CancellationError() }
            let folder = isDirectory ? url : url.deletingLastPathComponent()
            let files: [FilterHit]
            if isDirectory {
                files = try rows.map { item in
                    guard item.relative.hasPrefix(name + "/") else { throw CancellationError() }
                    return FilterHit(
                        token: item.token, file: item.file, relative: String(item.relative.dropFirst(name.count + 1)),
                        source: item.source, span: item.span, reason: item.reason)
                }
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            } else {
                files = rows
            }
            let fs = try endpoint.open()
            defer { fs.close() }
            let subset = FileSubset(entries: files, extract: nil, exactName: isDirectory ? nil : url.lastPathComponent)
            _ = try subset.perform(
                fs: fs, folder: folder, control: TransferControl(kilobytes: prefs.number("downLimit")),
                verify: prefs.enabled("verify"))
            completionHandler(nil)
        } catch { completionHandler(error) }
    }
}

final class FilterEntryTable: NSTableView {
    weak var handler: FilterTable.Coordinator?
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "a" {
            selectAll(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// As in the standard browser, NSTableView creates views only for visible
/// rows. No SwiftUI view or date formatting is allocated per offscreen file.
struct FilterTable: NSViewRepresentable {
    let browser: Browser
    @ObservedObject var model: FileFilterModel
    func makeCoordinator() -> Coordinator { Coordinator(browser, model) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let table = FilterEntryTable()
        let c = context.coordinator
        table.handler = c
        table.delegate = c
        table.dataSource = c
        table.rowHeight = 30
        table.style = .plain
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.registerForDraggedTypes([.fileURL])
        for (i, title) in [L("相对路径", "Relative path"), L("大小", "Size"), L("时间来源", "Time source")].enumerated() {
            let col = NSTableColumn(identifier: .init(String(i)))
            col.title = title
            col.minWidth = i == 0 ? 74 : 55
            col.width = [240, 79, 96][i]
            if i == 1 { col.headerCell.alignment = .right }
            table.addTableColumn(col)
        }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        table.backgroundColor = NSColor(Color.canvas)
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let table = view.documentView as? FilterEntryTable else { return }
        context.coordinator.update(table)
    }
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let browser: Browser
        let model: FileFilterModel
        var drag: [FilterHit] = []
        var revision: UUID?
        private var rows = [FilterHit]()
        private var pending = false
        private var changing = false
        private var groups: [Int: [FilterHit]]?
        private let formatter = DateFormatter()
        init(_ browser: Browser, _ model: FileFilterModel) {
            self.browser = browser
            self.model = model
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
        }
        func update(_ table: FilterEntryTable) {
            changing = true
            defer { changing = false }
            if revision != model.revision || pending != model.pending {
                rows = model.visible
                revision = model.revision
                pending = model.pending
                formatter.timeZone = FileStampReader.zone(model.draft.zone)
                groups = nil
                table.reloadData()
                if !rows.isEmpty { table.scrollRowToVisible(0) }
            }
            if table.selectedRowIndexes != model.selection {
                groups = nil
                table.selectRowIndexes(model.selection, byExtendingSelection: false)
            }
        }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let key = column?.identifier else { return nil }
            let hit = rows[row]
            let field =
                (tableView.makeView(withIdentifier: key, owner: self) as? NSTextField)
                ?? NSTextField(labelWithString: "")
            field.identifier = key
            field.lineBreakMode = .byTruncatingMiddle
            field.font = .systemFont(ofSize: key.rawValue == "0" ? 12.5 : 11.5)
            field.alignment = key.rawValue == "1" ? .right : .left
            field.textColor = key.rawValue == "0" ? .labelColor : .secondaryLabelColor
            switch key.rawValue {
            case "0": field.stringValue = hit.relative
            case "1": field.stringValue = hit.file.sizeLabel
            default: field.stringValue = hit.reason.isEmpty ? hit.source.title : hit.reason
            }
            var hint = hit.relative + "\n" + (hit.reason.isEmpty ? hit.source.title : hit.reason)
            if let span = hit.span {
                func stamp(_ n: Int64) -> String {
                    formatter.string(from: Date(timeIntervalSince1970: Double(n) / 1000))
                }
                hint += " · " + stamp(span.start)
                if span.end != span.start { hint += " – " + stamp(span.end) }
            }
            field.toolTip = hint
            return field
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            if !changing, let table = notification.object as? NSTableView, model.revision == revision {
                groups = nil
                model.select(table.selectedRowIndexes)
            }
        }
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard rows.indices.contains(row), model.revision == revision, browser.advanced === model else { return nil }
            if groups == nil {
                let indexes =
                    tableView.selectedRowIndexes.contains(row) ? tableView.selectedRowIndexes : IndexSet(integer: row)
                var first = [String: Int]()
                var output = [Int: [FilterHit]]()
                drag = []
                for i in indexes where rows.indices.contains(i) {
                    let hit = rows[i]
                    let key = String(hit.relative.prefix(while: { $0 != "/" }))
                    if first[key] == nil { first[key] = i }
                    output[first[key]!, default: []].append(hit)
                    drag.append(hit)
                }
                groups = output
            }
            guard let items = groups?[row], let initial = items.first,
                let tab = browser.desk.tabs.first(where: { $0.serial == initial.token }), tab.live, let site = tab.site
            else { return nil }
            let name = String(initial.relative.prefix(while: { $0 != "/" }))
            return SelectionPromise(name: name, rows: items, tab: tab, endpoint: site).provider()
        }
        func tableView(
            _ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
            operation: NSDragOperation
        ) {
            drag = []
            groups = nil
        }
        func tableView(
            _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
            proposedDropOperation op: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard
                info.draggingPasteboard.canReadObject(
                    forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            else { return [] }
            tableView.setDropRow(-1, dropOperation: .on)
            return .copy
        }
        func tableView(
            _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            guard let tab = browser.session, tab.live,
                let urls = info.draggingPasteboard.readObjects(
                    forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            else { return false }
            browser.desk.upload(urls, target: tab, directory: browser.path, scp: browser.useSCP)
            return true
        }
        func canDrop(into b: Browser) -> Bool {
            b === browser && b.advanced === model && revision == model.revision && !drag.isEmpty
        }
    }
}
