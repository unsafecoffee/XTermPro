import AppKit
import Foundation
import SwiftUI

enum JobStatus: String {
    case queued, running, done, error, timeout, cancelled, unknown
    var name: String {
        switch self {
        case .queued: return L("等待", "Queued")
        case .running: return L("执行中", "Running")
        case .done: return L("已完成", "Completed")
        case .error: return L("失败", "Failed")
        case .timeout: return L("超时", "Timed out")
        case .cancelled: return L("已取消", "Cancelled")
        case .unknown: return L("状态未知", "Unknown")
        }
    }
    var color: Color {
        switch self {
        case .done: return .good
        case .error: return .bad
        case .timeout, .unknown: return .hot
        case .running: return .ice
        default: return .muted
        }
    }
}
final class BatchResult: Identifiable, ObservableObject {
    let id = UUID()
    let tabID: UUID
    let title: String
    let address: String
    let command: String
    let cancelled = Guarded(false)
    @Published var status = JobStatus.queued
    @Published var code: Int32?
    @Published var duration: Double = 0
    @Published var stdout = ""
    @Published var stderr = ""
    init(_ tab: Session, _ command: String) {
        tabID = tab.id
        title = tab.title
        address = tab.displayHost?.address ?? "localhost"
        self.command = command
    }
    static func script(_ command: String, delay: Int, byLine: Bool, stopOnError: Bool) -> String {
        let normalized = command.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard byLine else { return normalized }
        let values = normalized.components(separatedBy: "\n").filter { !$0.clean.isEmpty }
        let barrier =
            (stopOnError ? "\nxtp_rc=$?\nif [ \"$xtp_rc\" -ne 0 ]; then exit \"$xtp_rc\"; fi" : "")
            + (delay > 0 ? "\nsleep \(Double(delay)/1000)" : "") + "\n"
        return values.joined(separator: barrier)
    }
    func run(
        _ tab: Session, queue: OperationQueue, timeout: Int, delay: Int, byLine: Bool, stopOnError: Bool,
        update: @escaping () -> Void
    ) {
        guard let master = tab.master else {
            status = .error
            return
        }
        let script = Self.script(command, delay: delay, byLine: byLine, stopOnError: stopOnError)
        queue.addOperation { [self, weak tab] in
            let start = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                self.status = .running
                update()
            }
            let outcome = Result {
                try master.execute(script, timeout: Double(timeout), cancel: { self.cancelled.snapshot })
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            DispatchQueue.main.async {
                self.duration = elapsed
                switch outcome {
                case .success(let output):
                    self.stdout = output.text + (output.truncated ? L("\n[输出已截断]", "\n[Output truncated]") : "")
                    self.stderr = output.errors
                    if output.timedOut {
                        self.status = .timeout
                    } else {
                        self.code = output.code
                        self.status = output.code == 0 ? .done : output.code == 255 ? .unknown : .error
                    }
                case .failure(let error):
                    self.status = error is CancellationError ? .cancelled : .error
                    self.stderr = error.localizedDescription
                }
                if tab?.master === master {
                    tab?.stream?.record("batch", "\(self.status.name) · \(self.duration)s · " + self.command)
                }
                update()
            }
        }
    }
}
extension Desk {
    var eligible: [Session] {
        let choices = studio.allSessions.filter { $0.hasTerminal && $0.live }
        return choices.filter { $0.local == (active?.local ?? false) }
    }
    var targetList: [Session] {
        if scope == .current { return active.map { [$0] } ?? [] }
        return snapshot.items.compactMap { target in studio.allSessions.first { $0.serial == target } }
    }
    func resetBatch() {
        sync = false
        syncDraft = ""
        scope = .current
        snapshot = TargetSnapshot([])
        syncPaused = false
        marked = []
    }
    func pauseSync(_ text: String) {
        if sync {
            sync = false
            syncDraft = ""
            syncPaused = true
            message(text, for: 6)
        }
    }
    func choose(_ newScope: BatchScope, items: [Session]) {
        sync = false
        syncDraft = ""
        syncPaused = false
        if newScope == .current {
            resetBatch()
            return
        }
        var seen = Set<UUID>()
        let targets = items.filter { $0.hasTerminal && $0.live && seen.insert($0.id).inserted }
        guard !targets.isEmpty else {
            message(L("当前范围没有可用终端", "No terminals in this scope"))
            return
        }
        snapshot = TargetSnapshot(targets.map(\.serial))
        scope = newScope
        marked = seen
        composerVisible = true
    }
    func useScope(_ selection: BatchScope) {
        let choices = eligible
        switch selection {
        case .current: resetBatch()
        case .all: choose(.all, items: choices)
        case .window: choose(.window, items: choices.filter { $0.desk === self })
        case .split: choose(.split, items: choices.filter { c in visible.contains { $0 === c } })
        case .folder, .selected: show(BatchPicker(desk: self, folder: selection == .folder))
        }
    }
    func validated(interactive: Bool) -> [Session]? {
        guard splitTargetsVisible else {
            checkSplitTargets()
            message(L("分屏中的目标已变化，请重新选择发送范围。", "Visible targets changed. Select the scope again."))
            return nil
        }
        let items = targetList
        guard !store.isLocked, !items.isEmpty, scope == .current || snapshot.valid(against: items.map(\.serial)) else {
            pauseSync(L("目标已改变", "Targets changed"))
            message(L("目标已断开或重连。请重新选择会话。", "A target disconnected or reconnected. Select sessions again."))
            return nil
        }
        if interactive {
            guard items.allSatisfy({ $0.readyForInput && (scope == .current || $0.syncSafe) }) else {
                pauseSync(L("请核对目标状态", "Review terminal state"))
                message(
                    L("目标处于验证、传输或交互状态，发送已暂停", "A target is authenticating, transferring or in a full-screen program."))
                return nil
            }
        } else if !items.allSatisfy({ $0.master?.connected == true && !$0.nested && !$0.authPrompt }) {
            message(
                L(
                    "独立执行仅适用于已连接、身份明确的 SSH 会话",
                    "Independent execution requires connected SSH sessions in their original context."))
            return nil
        }
        return items
    }
    func toggleSync() {
        if sync {
            sync = false
            syncDraft = ""
            return
        }
        if scope == .current {
            show(BatchPicker(desk: self, folder: false))
            return
        }
        guard let targets = validated(interactive: true), let active, targets.contains(where: { $0 === active }) else {
            message(L("请先将当前终端加入目标", "Include the current terminal first"))
            return
        }
        let idList = targets.map(\.serial)
        guard
            Dialog.confirm(
                L("开启实时同步输入？", "Enable synchronized typing?"),
                targets.map { $0.title + " · " + ($0.displayHost?.address ?? "localhost") }.joined(separator: "\n")
                    + "\n\n"
                    + L(
                        "请核对各终端均在普通命令提示符下。嵌套应用的密码提示可能无法识别，输入敏感信息前请关闭同步。",
                        "Check all targets are at a shell prompt. Nested prompts may not be recognized. Disable sync before entering secrets."
                    ),
                L("开启同步", "Enable"), destructive: false), validated(interactive: true)?.map(\.serial) == idList
        else { return }
        sync = true
        syncDraft = ""
        syncPaused = false
        active.view.focus()
    }
    private func visibleCommand(_ source: Session) -> String? {
        if source.authPrompt || source.view.terminal.isCurrentBufferAlternate || source.nested { return nil }
        let row = source.view.currentLine
        guard let prompt = row.range(of: #"^.{0,180}?[#$%❯➜>]\s+"#, options: .regularExpression) else { return nil }
        let cmd = String(row[prompt.upperBound...])
        guard !cmd.hasPrefix(" "), !cmd.isEmpty, !CommandCheck.prompt(cmd) else { return nil }
        return cmd
    }
    func keyboard(_ source: Session, _ data: Data) {
        guard !store.isLocked, source.state == .online else { return }
        let submit = data == Data([13]) || data == Data([10])
        let visible = submit ? visibleCommand(source) : nil
        if !sync {
            if let visible { source.recordCommand(visible) }
            source.view.write(data)
            return
        }
        guard let targets = validated(interactive: true), targets.contains(where: { $0 === source }) else {
            pauseSync(L("当前终端不在已选目标中", "The active terminal is outside the selection"))
            return
        }
        if submit {
            let line = visible ?? syncDraft
            let risk = CommandCheck.hit(line, prefs: prefs)
            if risk != nil || CommandCheck.isNestedLogin(line) || CommandCheck.sensitive(line, prefs) {
                pauseSync(L("已暂停同步，未发送回车", "Sync stopped before Enter"))
                if !approveSend([line], targets, risk: risk ?? L("切换环境或敏感输入", "Context change or sensitive input")) {
                    return
                }
                guard validated(interactive: true)?.map(\.serial) == targets.map(\.serial) else { return }
            }
            if !line.clean.isEmpty { for tab in targets { tab.recordCommand(line, kind: "batch") } }
            syncDraft = ""
        } else if data.count > 1 && (data.contains(10) || data.contains(13)) {
            pauseSync(L("多行粘贴请使用撰写栏", "Use the composer to send multiple lines"))
            return
        } else if data == Data([127]) || data == Data([8]) {
            if !syncDraft.isEmpty { syncDraft.removeLast() }
        } else if data == Data([3]) || data == Data([21]) {
            syncDraft = ""
        } else if let text = String(data: data, encoding: .utf8), text.isLine {
            syncDraft = String((syncDraft + text).suffix(8192))
        }
        for target in targets { target.view.write(data) }
    }
    func approveSend(_ values: [String], _ targets: [Session], risk: String? = nil, independent: Bool = false) -> Bool {
        let hosts = targets.map { $0.title + "  ·  " + ($0.displayHost?.address ?? "localhost") }
        var unique = Set<String>()
        let commands = values.filter { unique.insert($0).inserted }
        let question =
            risk.map { L("检测到风险关键词 ", "Check risk keyword ") + $0 } ?? L("核对命令与目标", "Review command and targets")
        let context =
            independent
            ? L(
                "。独立任务使用 SSH 登录账号及默认目录，不继承当前终端的 cd、su 或临时变量。",
                ". Each SSH job starts with its login identity and default directory. It does not inherit cd, su or temporary shell variables."
            ) : ""
        let a = Dialog.alert(question, L("目标数量 ", "Targets ") + String(targets.count) + context)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 505, height: 255))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let view = NSTextView(frame: scroll.bounds)
        view.isEditable = false
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        view.string = hosts.joined(separator: "\n") + "\n\n" + commands.joined(separator: "\n\n")
        if commands.count > 1, hosts.count == values.count {
            view.string = zip(hosts, values).map { $0.0 + "\n" + $0.1 }.joined(separator: "\n\n")
        }
        scroll.documentView = view
        a.accessoryView = scroll
        a.addButton(withTitle: L("取消", "Cancel"))
        a.addButton(withTitle: L("确认发送", "Send")).hasDestructiveAction = true
        return a.runModal() == .alertSecondButtonReturn
    }
    @discardableResult func submit(
        _ text: String? = nil, independent: Bool = false, preview: Bool = false, snippet: Snippet? = nil,
        args: [String: String] = [:]
    ) -> Bool {
        guard let list = validated(interactive: !independent) else { return false }
        let lines = list.map { target in snippet?.expand(args, host: target.displayHost) ?? text ?? command }
        guard lines.allSatisfy({ !$0.clean.isEmpty && CommandCheck.validText($0) && $0.utf8.count < 120000 }) else {
            message(L("请输入有效命令，避免控制字符或超长内容", "Enter valid commands without control characters or excessive length"))
            return false
        }
        if textOnly && !independent && lines.contains(where: { $0.contains(where: \.isNewline) })
            && list.contains(where: { !$0.view.terminal.bracketedPasteMode })
        {
            message(
                L("目标未开启括号粘贴，不能安全填入多行", "A target does not support inserting multiple lines without executing them."))
            return false
        }
        let tokens = list.map(\.serial)
        let risk = lines.compactMap { CommandCheck.hit($0, prefs: prefs) }.first
        if preview || risk != nil || independent
            || (prefs.enabled("confirmPaste") && lines.contains(where: { $0.contains(where: \.isNewline) }))
        {
            if !approveSend(lines, list, risk: risk, independent: independent) { return false }
            guard validated(interactive: !independent)?.map(\.serial) == tokens else { return false }
        }
        if independent {
            guard !results.contains(where: { $0.status == .running || $0.status == .queued }) else {
                message(L("已有任务在运行", "An existing task is still running"))
                return false
            }
            results = zip(list, lines).map { BatchResult($0.0, $0.1) }
            selectedResult = results.first?.id
            showResults = true
            for (result, tab) in zip(results, list) {
                tab.recordCommand(result.command, kind: "batch", interactive: false)
                result.run(
                    tab, queue: studio.tasks, timeout: prefs.number("commandTimeout", 1...86400),
                    delay: snippet?.delayMS ?? 0, byLine: snippet?.byLine ?? false,
                    stopOnError: snippet?.stopOnError ?? false
                ) { [weak self] in self?.objectWillChange.send() }
            }
        } else {
            for (tab, line) in zip(list, lines) {
                tab.enter(line, submit: !textOnly)
                if !textOnly {
                    tab.recordCommand(
                        line, kind: snippet != nil ? "snippet" : (scope == .current ? "commands" : "batch"))
                }
            }
            if list.count > 1 { message(L("已发送至 \(list.count) 个会话", "Sent to \(list.count) sessions")) }
        }
        if !prefs.enabled("retainTargets") { resetBatch() }
        if !prefs.enabled("retainCommand") && snippet == nil { command = "" }
        historyCursor = nil
        return true
    }
    struct HistoryCursor {
        let draft: String
        let prefix: String?
        let tab: UUID?
        let index: Int
        let entry: UUID

        // Another tab may add commands while the user is paging through history.
        func position(in items: [HistoryItem]) -> Int? {
            if items.indices.contains(index), items[index].id == entry { return index }
            return items.firstIndex { $0.id == entry }
        }
    }
    func recall(older: Bool, prefix: String? = nil) {
        let history = studio.journal.history
        let hostID = active?.displayHost?.id
        var draft = command
        var index = -1
        if let cursor = historyCursor, cursor.tab == selected, cursor.prefix == prefix,
            let previous = cursor.position(in: history), history[previous].command == command
        {
            draft = cursor.draft
            index = previous
        }
        while true {
            index += older ? 1 : -1
            if index < 0 {
                historyCursor = nil
                command = draft
                return
            }
            guard index < history.count else { return }
            let item = history[index]
            // Arrows browse the full journal. Page keys stay on the current
            // host and never replace a one-line command with a script.
            if let prefix {
                guard item.hostID == hostID, item.command.utf8.starts(with: prefix.utf8), item.command != command,
                    item.command.isLine, !item.command.contains(where: \.isNewline)
                else { continue }
            }
            historyCursor = HistoryCursor(draft: draft, prefix: prefix, tab: selected, index: index, entry: item.id)
            command = item.command
            return
        }
    }
    func insert(_ text: String) {
        section = .terminal
        command = text
        toggleComposer(focus: true)
    }
}
