import AppKit
import Carbon
import SwiftUI

struct KeyCombo {
    var key: String
    var flags: NSEvent.ModifierFlags = []
    init(_ signature: String) {
        let parts = signature.lowercased().split(separator: "+").map(String.init)
        for f in parts.dropLast() {
            if f == "cmd" { flags.insert(.command) }
            if f == "ctrl" { flags.insert(.control) }
            if f == "shift" { flags.insert(.shift) }
            if f == "opt" { flags.insert(.option) }
        }
        key = parts.last ?? ""
        if key == "space" { key = " " }
        if key == "enter" { key = "\r" }
        if key == "escape" { key = "\u{1b}" }
        if key == "up" { key = "\u{f700}" }
        if key == "down" { key = "\u{f701}" }
    }
    var display: String {
        let parts = [
            flags.contains(.control) ? "⌃" : "", flags.contains(.option) ? "⌥" : "", flags.contains(.shift) ? "⇧" : "",
            flags.contains(.command) ? "⌘" : "",
        ]
        return parts.joined()
            + ([" ": "Space", "\r": "↩", "\u{1b}": "Esc", "\u{f700}": "↑", "\u{f701}": "↓"][key] ?? key.uppercased())
    }
    func matches(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        return flags == mods && key == e.charactersIgnoringModifiers?.lowercased()
    }
}
enum KeyMap {
    static let defaults: [String: String] = [
        "new": "cmd+n", "local": "cmd+t", "window": "cmd+shift+n", "close": "cmd+w", "next": "cmd+shift+]",
        "prev": "cmd+shift+[",
        "search": "cmd+shift+f", "quick": "cmd+l", "side": "cmd+b", "files": "cmd+u", "composer": "cmd+e",
        "split": "cmd+d", "stack": "cmd+shift+d", "single": "cmd+shift+0", "commands": "cmd+shift+p",
        "history": "cmd+y", "lock": "cmd+ctrl+l",
        "send": "enter", "newline": "shift+enter", "sendAll": "cmd+enter", "returnFocus": "escape",
        "previousItem": "up", "nextItem": "down",
        "global": "ctrl+opt+t", "globalLock": "ctrl+opt+l",
    ]
    static var descriptions: [(String, String)] {
        [
            ("new", L("新建会话", "New session")), ("local", L("本地终端", "Local shell")), ("window", L("新建窗口", "New window")),
            ("close", L("关闭标签", "Close tab")), ("next", L("下个标签", "Next tab")), ("prev", L("上个标签", "Previous tab")),
            ("search", L("搜索会话", "Find session")), ("quick", L("快速连接", "Quick connect")),
            ("side", L("显示侧栏", "Sidebar")), ("files", L("文件管理", "Files")),
            ("composer", L("撰写栏", "Composer")), ("split", L("左右分屏", "Side by side")), ("stack", L("上下分屏", "Stacked")),
            ("single", L("单个终端", "Single pane")), ("commands", L("快捷命令", "Snippets")),
            ("history", L("历史记录", "Command history")),
            ("lock", L("锁定", "Lock")), ("send", L("发送当前行", "Send current line")), ("sendAll", L("发送全部", "Send all")),
            ("newline", L("换行", "Newline")), ("returnFocus", L("回到终端", "Focus terminal")),
            ("previousItem", L("上一条历史", "Previous entry")),
            ("nextItem", L("下一条历史", "Next entry")), ("global", L("全局唤出", "Show app globally")),
            ("globalLock", L("全局锁定", "Lock globally")),
        ]
    }
}
extension Preferences {
    var shortcutMap: [String: String] { values.filter { $0.key.hasPrefix("key.") || $0.key == "hotKeys" } }
    func combo(_ name: String) -> KeyCombo { KeyCombo(self["key." + name].nilIfEmpty ?? KeyMap.defaults[name] ?? "") }
}

final class HotKeys {
    private var refs = [EventHotKeyRef]()
    private var handler: EventHandlerRef?
    var callback: ((UInt32) -> Void)?
    func register(_ key: KeyCombo, _ id: UInt32) -> Bool {
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, ev, user in
                    guard let ev, let user else { return OSStatus(eventNotHandledErr) }
                    var code = EventHotKeyID()
                    guard
                        GetEventParameter(
                            ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                            MemoryLayout<EventHotKeyID>.size, nil, &code) == noErr, code.signature == 0x5854_5031
                    else { return OSStatus(eventNotHandledErr) }
                    Unmanaged<HotKeys>.fromOpaque(user).takeUnretainedValue().callback?(code.id)
                    return noErr
                }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let keys: [String: UInt32] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
            "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
            "7": 26, "-": 27, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45,
            "m": 46, " ": 49,
        ]
        guard let code = keys[key.key], !key.flags.intersection([.control, .command, .option]).isEmpty else {
            return false
        }
        var mods: UInt32 = 0
        if key.flags.contains(.command) { mods |= UInt32(cmdKey) }
        if key.flags.contains(.control) { mods |= UInt32(controlKey) }
        if key.flags.contains(.option) { mods |= UInt32(optionKey) }
        if key.flags.contains(.shift) { mods |= UInt32(shiftKey) }
        var ref: EventHotKeyRef?
        let result = RegisterEventHotKey(
            code, mods, EventHotKeyID(signature: 0x5854_5031, id: id), GetApplicationEventTarget(), 0, &ref)
        if let ref { refs.append(ref) }
        return result == noErr
    }
    func clear() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs = []
    }
    deinit {
        clear()
        if let handler { RemoveEventHandler(handler) }
    }
}
extension Studio {
    func installHotkeys() {
        hotKeys.clear()
        guard store.prefs.enabled("hotKeys") else { return }
        hotKeys.callback = { [weak self] id in if id == 1 { self?.bringFront() } else { self?.lock() } }
        if !hotKeys.register(store.prefs.combo("global"), 1) || !hotKeys.register(store.prefs.combo("globalLock"), 2) {
            current?.message(L("全局快捷键占用或无效，请更换", "Global shortcut unavailable or invalid"))
        }
    }
    func handleKey(_ event: NSEvent) -> Bool {
        guard !store.isLocked,
            event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control)
                || event.modifierFlags.contains(.option),
            let desk = current, desk.window?.isKeyWindow == true, desk.modal == nil, NSApp.modalWindow == nil
        else { return false }
        for item in store.data.snippets
        where !item.shortcut.isEmpty && (item.hostID == nil || item.hostID == desk.active?.host?.id) {
            if KeyCombo(item.shortcut).matches(event) {
                if !event.isARepeat { desk.use(item) }
                return true
            }
        }
        return false
    }
    func installMenus() {
        let bar = NSMenu()
        func group(_ title: String) -> NSMenu {
            let item = bar.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }
        func act(_ menu: NSMenu, _ label: String, _ key: String, _ block: @escaping (Desk) -> Void) {
            let combo = store.prefs.combo(key)
            let chosen = combo.key.isEmpty ? KeyCombo(key) : combo
            menu.addItem(
                MenuAction(label, key: chosen.key, mods: chosen.flags) { [weak self] in
                    guard let self, !self.store.isLocked, NSApp.modalWindow == nil, let desk = self.current,
                        desk.window?.attachedSheet == nil
                    else { return }
                    block(desk)
                })
        }
        let app = group("XTerm Pro")
        app.addItem(
            withTitle: L("关于 XTerm Pro", "About XTerm Pro"),
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        act(app, L("检查更新…", "Check for Updates…"), "") { desk in
            desk.settingsSection = "about"
            desk.activate(.settings)
            MainActor.assumeIsolated { desk.studio.updates.check() }
        }
        act(app, L("设置…", "Settings…"), "cmd+,") { $0.activate(.settings) }
        act(app, L("锁定 XTerm Pro", "Lock XTerm Pro"), "lock") { $0.studio.lock() }
        app.addItem(.separator())
        app.addItem(
            withTitle: L("隐藏 XTerm Pro", "Hide XTerm Pro"), action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h")
        app.addItem(
            withTitle: L("退出 XTerm Pro", "Quit XTerm Pro"), action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        let file = group(L("会话", "Session"))
        act(file, L("新建会话…", "New session…"), "new") { $0.editHost() }
        act(file, L("新建本地终端", "New local terminal"), "local") { $0.open() }
        act(file, L("复制当前标签", "Duplicate current tab"), "") { desk in
            if let tab = desk.active { desk.duplicate(tab) }
        }
        act(file, L("新建窗口", "New window"), "window") { _ = $0.studio.newWindow() }
        act(file, L("快速连接", "Quick connect"), "quick") { $0.editorFocus = UUID() }
        act(file, L("搜索会话", "Search sessions"), "search") { d in
            d.sidebar = true
            d.sideMode = .hosts
            d.activate(.terminal)
            DispatchQueue.main.async { [weak d] in d?.searchFocus = UUID() }
        }
        file.addItem(.separator())
        act(file, L("公共凭据…", "Shared credentials…"), "") { $0.show(CredentialList(desk: $0, store: $0.store)) }
        act(file, L("工作区…", "Workspaces…"), "") { $0.show(WorkspaceList(desk: $0, store: $0.store)) }
        act(file, L("SSH 隧道…", "SSH tunnels…"), "") { $0.show(TunnelList(desk: $0, store: $0.store)) }
        file.addItem(.separator())
        act(file, L("关闭标签页", "Close tab"), "close") { d in
            if let tab = d.active { d.close(tab) } else { d.window?.performClose(nil) }
        }
        let edit = group(L("编辑", "Edit"))
        for (name, sel, key) in [
            (L("撤销", "Undo"), "undo:", "z"), (L("重做", "Redo"), "redo:", "Z"), (L("剪切", "Cut"), "cut:", "x"),
            (L("复制", "Copy"), "copy:", "c"), (L("粘贴", "Paste"), "paste:", "v"),
            (L("全选", "Select All"), "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: name, action: Selector(sel), keyEquivalent: key)
        }
        edit.addItem(.separator())
        act(edit, L("终端内查找", "Find in terminal"), "cmd+f") { $0.active?.view.find() }
        act(edit, L("快捷命令…", "Snippets…"), "commands") { $0.show(SnippetLibrary(desk: $0, store: $0.store)) }
        act(edit, L("历史记录…", "History…"), "history") { $0.show(HistoryView(desk: $0, journal: $0.studio.journal)) }
        act(edit, L("批量发送…", "Broadcast…"), "") { $0.show(BatchPicker(desk: $0, folder: false)) }
        act(edit, L("清屏", "Clear screen"), "cmd+k") { $0.active?.clear() }
        let display = group(L("显示", "View"))
        act(display, L("显示或隐藏侧边栏", "Toggle sidebar"), "side") { $0.sidebar.toggle() }
        act(display, L("撰写栏", "Composer"), "composer") { $0.toggleComposer() }
        act(display, L("快捷按钮栏", "Quick buttons"), "") { $0.toggleQuick() }
        act(display, L("文件管理", "File manager"), "files") { $0.openFiles() }
        display.addItem(.separator())
        act(display, L("放大字号", "Larger font"), "cmd+=") { $0.zoom(1) }
        act(display, L("缩小字号", "Smaller font"), "cmd+-") { $0.zoom(-1) }
        act(display, L("还原字号", "Reset font size"), "cmd+0") { $0.zoom(0) }
        display.addItem(.separator())
        act(display, L("左右分屏", "Side by side"), "split") { $0.setLayout(.horizontal) }
        act(display, L("上下分屏", "Stacked"), "stack") { $0.setLayout(.vertical) }
        act(display, L("单个终端", "Single pane"), "single") { $0.setLayout(.single) }
        act(display, L("平铺所有", "Tile all"), "") { $0.setLayout(.tiled) }
        act(display, L("自由布局", "Free layout"), "") { $0.enableFreeLayout() }
        act(display, L("撤销布局调整", "Undo layout change"), "") { $0.undoPaneChange() }
        let windows = group(L("窗口", "Window"))
        windows.addItem(
            withTitle: L("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: L("缩放", "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        act(windows, L("下一个标签", "Next tab"), "next") { $0.cycle(1) }
        act(windows, L("上一个标签", "Previous tab"), "prev") { $0.cycle(-1) }
        let help = group(L("帮助", "Help"))
        act(help, L("XTerm Pro 使用手册", "XTerm Pro User Guide"), "cmd+?") { $0.show(GuideBook()) }
        NSApp.helpMenu = help
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }
    func refreshMenu() {
        if !store.prefs.enabled("menuBar") && !store.prefs.enabled("background") {
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
            return
        }
        if statusItem == nil { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        statusItem?.button?.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: "XTerm Pro")
        let menu = shortcutMenu()
        menu.addItem(.separator())
        menu.addItem(withTitle: L("退出", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        statusItem?.menu = menu
    }
    func shortcutMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(MenuAction(L("显示 XTerm Pro", "Show XTerm Pro")) { [weak self] in self?.bringFront() })
        guard !store.isLocked else { return menu }
        menu.addItem(
            MenuAction(L("新建会话…", "New connection…")) { [weak self] in
                self?.bringFront()
                self?.current?.editHost()
            })
        menu.addItem(
            MenuAction(L("本地终端", "Local terminal")) { [weak self] in
                self?.bringFront()
                self?.current?.open()
            })
        let favorites = store.data.hosts.filter(\.favorite)
        if !favorites.isEmpty { menu.addItem(.separator()) }
        for host in favorites {
            menu.addItem(
                MenuAction(host.title) { [weak self] in
                    self?.bringFront()
                    self?.current?.open(host)
                })
        }
        return menu
    }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { shortcutMenu() }
}
extension Session {
    func clear() {
        view.feed(text: "\u{1b}[2J\u{1b}[H")
        view.clearScrollback()
    }
    func consoleMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let desk else { return menu }
        func act(_ name: String, _ enabled: Bool = true, _ body: @escaping () -> Void) {
            menu.addItem(MenuAction(name, enabled: enabled, body))
        }
        act(L("复制", "Copy"), view.selectionActive) { [weak self] in self?.view.copy(NSNull()) }
        act(L("粘贴", "Paste")) { [weak self] in self?.view.paste(nil) }
        act(L("全选", "Select all")) { [weak self] in self?.view.selectAll(nil) }
        act(L("查找", "Find")) { [weak self] in self?.view.find() }
        act(L("清屏", "Clear screen")) { [weak self] in self?.clear() }
        menu.addItem(.separator())
        act(L("重新连接", "Reconnect")) { [weak self] in self?.restart() }
        act(L("复制会话", "Duplicate tab")) { [weak self] in desk.open(self?.host) }
        act(L("上传文件…", "Upload files…"), site != nil) { [weak self] in if let self { desk.pickUpload(self) } }
        if master != nil && live {
            act(L("读取终端当前目录…", "Read current directory…")) { [weak self] in self?.queryDirectory() }
            act(L("Zmodem 发送…", "Zmodem send…")) { [weak self] in if let self { desk.zmodem(self, upload: true) } }
            act(L("Zmodem 接收…", "Zmodem receive…")) { [weak self] in if let self { desk.zmodem(self, upload: false) } }
        }
        act(L("打开文件管理器", "File manager"), site != nil) { desk.openFiles() }
        act(L("批量发送…", "Broadcast…")) { desk.show(BatchPicker(desk: desk, folder: false)) }
        let sub = NSMenu()
        for item in desk.library.snippets where item.hostID == nil || item.hostID == host?.id {
            sub.addItem(MenuAction(item.title) { desk.use(item) })
        }
        menu.addItem(withTitle: L("快捷命令", "Snippets"), action: nil, keyEquivalent: "").submenu = sub
        return menu
    }
    func restart() {
        if state.live && desk?.approveClose([self]) != true { return }
        start()
    }
}
