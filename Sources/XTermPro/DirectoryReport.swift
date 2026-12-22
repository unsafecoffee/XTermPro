import Foundation

struct DirectoryReport: Equatable {
    let host: String
    let path: String

    // Encode the bytes of the physical directory, including spaces, '%' and
    // non-ASCII names. This command does not change the shell's startup files.
    static let printCWD =
        #"printf '\033]7;file://%s\007' "$(pwd -P | LC_ALL=C od -An -v -tx1 | tr -d ' \n' | sed 's/0a$//;s/../%&/g;s|%2f|/|g')""#

    init?(_ text: String) {
        guard text.utf8.count <= 8192, text.isLine, text.hasPrefix("file://"),
            let value = URLComponents(string: text), value.user == nil, value.password == nil,
            value.port == nil, value.fragment == nil, value.query == nil,
            let decoded = value.percentEncodedPath.removingPercentEncoding,
            !value.percentEncodedPath.lowercased().contains("%00"),
            decoded.hasPrefix("/"), decoded.isLine, decoded.utf8.count <= 4096
        else { return nil }
        let hostname = value.host?.lowercased() ?? ""
        guard hostname.isEmpty || Host.validHost(hostname) else { return nil }
        let pieces = decoded.split(separator: "/")
        guard !pieces.contains(".."), !pieces.contains(".") else { return nil }
        host = hostname
        path = "/" + pieces.joined(separator: "/")
    }
}
extension Session {
    func observeDirectory(_ raw: String) {
        guard !nested, !local, state == .online else { return }
        guard let report = DirectoryReport(raw) else {
            directory = nil
            return
        }
        if let previous = reportedHost, !report.host.isEmpty, previous != report.host {
            directoryUnknown()
            return
        }
        if !report.host.isEmpty { reportedHost = report.host }
        let explicitlyRequested = waitingForCwd
        let completion = directoryCompletion
        directoryCompletion = nil
        waitingForCwd = false
        queryID = nil
        cwdUnverified = !report.host.isEmpty && report.host != displayHost?.host.lowercased()
        directory = report.path
        freshDirectory = !cwdUnverified
        if !cwdUnverified && (explicitlyRequested || prefs.enabled("followShell")) { desk?.follow(self, report.path) }
        if explicitlyRequested, let completion {
            if !cwdUnverified && report.host.isEmpty {
                DispatchQueue.main.async { completion(report.path) }
            } else {
                desk?.message(L("无法确认原目录，未复制标签。", "Could not verify the path. No tab was opened."))
            }
        } else if explicitlyRequested {
            desk?.message(L("当前目录 ", "Current directory ") + report.path)
        }
    }
    func restoreContext() {
        guard nested, readyForInput, let address = displayHost?.address else { return }
        let token = serial
        guard
            Dialog.confirm(
                L("已返回原始 SSH 登录环境？", "Back at the original SSH login?"),
                address + "\n"
                    + L(
                        "请核对账号与主机，确认已退出二次登录或提权后的 Shell。将清除之前的目录位置。",
                        "Verify the host and user. Leave any nested SSH or privileged shell first. The previous directory will be cleared."
                    ), L("确认已返回", "Confirm"), destructive: false),
            token == serial, readyForInput
        else { return }
        directory = nil
        nested = false
        reportedHost = nil
        cwdUnverified = false
    }
    func queryDirectory(completion: ((String) -> Void)? = nil) {
        guard let desk, let address = displayHost?.address, readyForInput, !nested, !waitingForCwd,
            !view.terminal.isCurrentBufferAlternate,
            !desk.studio.windows.contains(where: { $0.sync && $0.marked.contains(id) }),
            view.currentLine.clean.matches(#"[#$%❯➜>]\s*$"#)
        else {
            self.desk?.message(
                L("请先返回原主机的空闲命令行并退出同步输入。", "Return to an idle prompt on the original host and stop synchronized input.")
            )
            return
        }
        let token = serial
        let prompt = view.currentLine
        let detail =
            address + "\n"
            + L(
                "确认光标停在空闲的 Shell 提示符。将发送一条读取路径的命令，需要 pwd、od、tr 和 sed。不会改动启动文件。",
                "Confirm that the shell is idle. This sends one directory query using pwd, od, tr and sed. Startup files are unchanged."
            ) + "\n\n" + DirectoryReport.printCWD
        guard
            Dialog.confirm(
                completion == nil
                    ? L("读取终端当前目录？", "Read current shell directory?")
                    : L("读取当前目录并复制标签？", "Read the directory and duplicate this tab?"),
                detail, L("读取", "Read"), destructive: false),
            readyForInput,
            token == serial, view.currentLine == prompt, !nested, !view.terminal.isCurrentBufferAlternate
        else { return }
        let query = UUID()
        queryID = query
        directoryCompletion = completion
        waitingForCwd = true
        directory = nil
        enter(DirectoryReport.printCWD)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, self.queryID == query else { return }
            self.waitingForCwd = false
            self.queryID = nil
            self.directoryCompletion = nil
            self.desk?.message(
                L("未收到当前目录，请确认终端已回到空闲提示符。", "No directory report received. Check that the shell is idle."))
        }
    }
}
extension Desk {
    func reviewUpload(_ urls: [URL], to tab: Session) {
        guard !urls.isEmpty, tab.live, tab.site != nil, !store.isLocked else {
            message(L("请先连接文件服务器", "Connect to a file server first"))
            return
        }
        // OSC 7 is only a suggestion. Show the real, immutable SSH endpoint
        // and require a deliberate choice before sending any local data.
        show(TransferPicker(desk: self, urls: urls, initial: tab, remote: tab.uploadFolder ?? "", batch: false))
    }
}
