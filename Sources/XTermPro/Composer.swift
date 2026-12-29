import AppKit
import SwiftUI

struct Composer: View {
    @ObservedObject var desk: Desk
    @ObservedObject var journal: Journal
    @Local private var suggestions: [String] = []
    @Local private var independentMode = false
    @Local private var autoTile = false
    @Local private var focusInput: CodeInput?
    @Local private var heightSave: DispatchWorkItem?
    var isMulti: Bool { desk.command.contains(where: \.isNewline) }
    var batch: Bool { desk.scope != .current }
    var body: some View {
        VStack(spacing: 0) {
            DividerHandle(amount: $desk.composerHeight, range: 36...260, reverse: true)
            if batch || isMulti || independentMode {
                HStack(spacing: 11) {
                    if batch {
                        Tool("keyboard", L("同步输入", "Live typing"), selected: desk.sync, size: 22, tint: .ice) {
                            desk.toggleSync()
                        }
                        Button(desk.sync ? L("同步输入  开", "Sync on") : L("同步输入  关", "Sync off")) { desk.toggleSync() }
                            .buttonStyle(.plain).foregroundStyle(desk.sync ? Color.hot : Color.muted)
                        Hairline(vertical: true).frame(height: 13)
                    }
                    if !independentMode {
                        Button(desk.textOnly ? L("仅发文本  开", "Text only on") : L("仅发文本  关", "Text only off")) {
                            desk.textOnly.toggle()
                        }.buttonStyle(.plain).foregroundStyle(desk.textOnly ? Color.ice : Color.muted)
                    }
                    Spacer()
                    if isMulti {
                        Text(
                            desk.prefs.combo("send").display + " " + L("当前行", "Line") + "   "
                                + desk.prefs.combo("sendAll").display + " " + L("全部", "All")
                        ).foregroundStyle(Color.muted).lineLimit(1)
                    }
                    Button(independentMode ? L("切回交互", "Interactive") : L("独立执行并汇总", "Run as jobs")) {
                        independentMode.toggle()
                    }.buttonStyle(.plain).foregroundStyle(Color.ice)
                }.font(.system(size: 12)).padding(.horizontal, 13).frame(height: 30)
            }
            HStack(spacing: 8) {
                scopes
                ZStack(alignment: .topLeading) {
                    CodePad(
                        text: $desk.command, code: false, focus: desk.composerFocus, keys: keys,
                        ready: { focusInput = $0 }, changed: { complete($0) })
                    if desk.command.isEmpty {
                        Text(L("输入命令，", "Command, ") + desk.prefs.combo("newline").display + L(" 换行", " for new line"))
                            .foregroundStyle(Color.muted).lineLimit(1).padding(.top, 8).padding(.leading, 10)
                            .allowsHitTesting(false)
                    }
                }.background(Color.canvas, in: RoundedRectangle(cornerRadius: 7)).overlay(
                    RoundedRectangle(cornerRadius: 7).stroke(Color.line)
                )
                .overlay(alignment: .bottomLeading) {
                    if !suggestions.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(suggestions, id: \.self) { suggestion in
                                Button {
                                    fill(suggestion)
                                } label: {
                                    HStack {
                                        Text(suggestion).lineLimit(1)
                                        Spacer()
                                        Image(systemName: "arrow.turn.down.left").font(.caption)
                                    }
                                    .padding(.horizontal, 10).frame(height: 29).contentShape(Rectangle())
                                }.buttonStyle(.plain).font(.system(size: 12, design: .monospaced))
                            }
                        }.padding(4).background(Color.panel2, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.line))
                            .shadow(color: .black.opacity(0.2), radius: 8)
                            .offset(y: -max(40, desk.composerHeight))
                    }
                }.zIndex(20)
                options
                Button(action: { sendAll() }) {
                    HStack(spacing: 6) {
                        Text(
                            independentMode
                                ? L("执行", "Run")
                                : batch
                                    ? L("发送至 \(desk.snapshot.items.count) 台", "Send · \(desk.snapshot.items.count)")
                                    : desk.textOnly ? L("填入", "Insert") : L("发送", "Send"))
                        Image(systemName: "return").font(.system(size: 11, weight: .bold))
                    }.fixedSize()
                }.buttonStyle(IceButton(primary: true)).disabled(desk.command.clean.isEmpty)
            }.padding(.horizontal, 12).frame(height: max(32, desk.composerHeight - 10)).padding(.vertical, 6)
        }.background(Color.panel).zIndex(10)
            .onChange(of: desk.composerHeight) { _, v in
                heightSave?.cancel()
                let model = desk
                let job = DispatchWorkItem { [weak desk = model] in desk?.store.set("composerHeight", String(Int(v))) }
                heightSave = job
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: job)
            }
            .onChange(of: desk.command) { _, text in if text.isEmpty { suggestions = [] } }
            .onChange(of: desk.selected) { _, _ in
                suggestions = []
                independentMode = false
            }
    }
    var scopes: some View {
        Menu {
            ForEach(BatchScope.allCases) { id in
                Button {
                    desk.useScope(id)
                } label: {
                    if id == desk.scope { Label(id.label, systemImage: "checkmark") } else { Text(id.label) }
                }
            }
        } label: {
            Text(desk.scope.label + (batch ? " · \(desk.snapshot.items.count)" : "")).font(
                .system(size: 12, weight: .medium)
            ).lineLimit(1)
        }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 10).frame(height: 32).background(
            batch ? Color.selected : Color.chip, in: RoundedRectangle(cornerRadius: 7)
        ).foregroundStyle(batch ? Color.ice : Color.ink)
    }
    var options: some View {
        Menu {
            Button(L("命令历史…", "Command history…")) { desk.show(HistoryView(desk: desk, journal: journal)) }
            Button(L("保存为快捷命令…", "Save as snippet…")) { desk.makeSnippet(desk.command) }.disabled(desk.command.isEmpty)
            Divider()
            Toggle(L("仅发送文本，不回车", "Send text without Enter"), isOn: $desk.textOnly).disabled(independentMode)
            Toggle(L("独立执行并汇总", "Run independently"), isOn: $independentMode)
            Toggle(L("发送后平铺目标", "Tile after send"), isOn: $autoTile).disabled(independentMode)
            Toggle(L("发送后保留命令", "Keep command"), isOn: desk.store.flag("retainCommand"))
            Toggle(L("发送后保留目标", "Keep targets"), isOn: desk.store.flag("retainTargets"))
            if !desk.results.isEmpty { Button(L("查看最近结果", "Last results")) { desk.showResults = true } }
            Divider()
            Button(L("隐藏撰写栏", "Hide composer")) { desk.toggleComposer() }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 19)
    }
    func complete(_ text: String) {
        desk.historyCursor = nil
        suggestions = []
        guard text.count >= 2, !text.contains(where: \.isNewline), !desk.prefs.enabled("noSuggest"),
            !CommandCheck.sensitive(text, desk.prefs)
        else { return }
        var seen = Set<String>()
        let values = desk.snippets.map(\.command) + journal.history.prefix(250).map(\.command)
        for cmd in values
        where cmd.count > text.count && cmd.lowercased().hasPrefix(text.lowercased())
            && !cmd.contains(where: \.isNewline) && seen.insert(cmd).inserted
        {
            suggestions.append(cmd)
            if suggestions.count >= 4 { break }
        }
    }
    func fill(_ text: String) {
        suggestions = []
        desk.historyCursor = nil
        desk.command = text
        desk.composerFocus = UUID()
    }
    func sendAll() {
        suggestions = []
        let targets = desk.targetList
        if desk.submit(independent: independentMode) && !independentMode && autoTile && targets.count > 1 {
            guard targets.allSatisfy({ $0.desk === desk }) else {
                desk.message(L("跨窗口发送已完成，保留原窗口布局。", "Sent across windows. Original layout kept."))
                return
            }
            desk.resetPanePositions()
            desk.paneZoom = nil
            desk.selected = targets.first?.id
            desk.arrangeDock(targets, style: .tiled)
        }
    }
    func keys(_ input: CodeInput, _ e: NSEvent) -> Bool {
        let p = desk.prefs
        if p.combo("sendAll").matches(e) {
            if !e.isARepeat { sendAll() }
            return true
        }
        if p.combo("send").matches(e) {
            if e.isARepeat { return true }
            if !isMulti {
                sendAll()
                return true
            }
            let value = input.string as NSString
            let span = value.lineRange(for: NSRange(location: input.selectedRange().location, length: 0))
            let line = value.substring(with: span).trimmingCharacters(in: .newlines)
            if desk.submit(line, independent: independentMode) {
                desk.command = value as String
                desk.message(
                    L("仅发送当前行；使用 ", "Current line only. Use ") + p.combo("sendAll").display
                        + L(" 发送全部。", " to send all."))
            }
            return true
        }
        if p.combo("newline").matches(e) {
            suggestions = []
            input.insertNewline(nil)
            if desk.composerHeight < 76 { desk.composerHeight = 82 }
            return true
        }
        if p.combo("returnFocus").matches(e) {
            suggestions = []
            desk.active?.view.focus()
            return true
        }
        if e.keyCode == 48, let first = suggestions.first {
            fill(first)
            return true
        }
        if p.combo("previousItem").matches(e) && (!isMulti || desk.historyCursor != nil) {
            suggestions = []
            desk.recall(older: true)
            return true
        }
        if p.combo("nextItem").matches(e) && (!isMulti || desk.historyCursor != nil) {
            suggestions = []
            desk.recall(older: false)
            return true
        }
        if let key = e.specialKey, key == .pageUp || key == .pageDown,
            e.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
            !isMulti, let caret = Range(input.selectedRange(), in: input.string), caret.isEmpty
        {
            suggestions = []
            let prefix = String(input.string[..<caret.lowerBound])
            desk.recall(older: key == .pageUp, prefix: prefix)
            if input.string != desk.command {
                input.string = desk.command
                input.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
                input.scrollRangeToVisible(input.selectedRange())
            }
            return true
        }
        return false
    }
}
extension Catalog {
    func flag(_ key: String) -> Binding<Bool> {
        Binding(get: { self.prefs.enabled(key) }, set: { self.set(key, $0 ? "1" : "0") })
    }
    func choice(_ key: String) -> Binding<String> { Binding(get: { self.prefs[key] }, set: { self.set(key, $0) }) }
}
