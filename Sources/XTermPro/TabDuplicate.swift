import AppKit
import Bridge
import Foundation

/// One authenticated transport, one independent PTY per tab. Background jobs
/// holding SSHMaster don't keep the transport alive after the last tab closes.
final class SessionLink {
    private struct Member {
        weak var session: Session?
        let generation: UUID
    }
    let master: SSHMaster
    private var entries = [Member]()
    var members: [Session] {
        entries.compactMap { entry in
            guard let member = entry.session, member.generation == entry.generation, member.link === self else {
                return nil
            }
            return member
        }
    }
    init(_ master: SSHMaster) {
        self.master = master
        master.onEnd = { [weak self] failure in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for entry in self.entries {
                    guard let tab = entry.session, tab.link === self else { continue }
                    tab.failed(failure, entry.generation)
                }
            }
        }
    }
    func join(_ tab: Session) {
        entries.append(Member(session: tab, generation: tab.generation))
    }
    func leave(_ tab: Session) {
        entries.removeAll { $0.session === tab || $0.session == nil }
        if entries.isEmpty { master.stop() }
    }
}

enum TabDirectory {
    static let osc = 6315
    static let unavailable: Int32 = 72
    static func local(_ pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let length = path.count
        guard xt_shell_directory(pid, &path, length) == 0 else { return nil }
        return String(validatingUTF8: path)
    }
    static func valid(_ value: String) -> Bool {
        value.hasPrefix("/") && value.utf8.count <= 4096 && value.isLine
            && !value.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    }
    static func shellID(_ bytes: ArraySlice<UInt8>, token: UUID) -> Int32? {
        guard bytes.count <= 48, let text = String(bytes: bytes, encoding: .utf8),
            text.hasPrefix(token.uuidString + ";"), let pid = Int32(text.dropFirst(37)), pid > 1
        else { return nil }
        return pid
    }
    /// Never paste into the original PTY. Start the new login shell only after
    /// cd succeeds. Even an OSC 7 path is data, never remote shell syntax.
    static func launch(_ path: String, token: UUID) -> String? {
        guard valid(path) else { return nil }
        let encoded = path.utf8.map { String(format: "\\0%03o", UInt32($0)) }.joined()
        let script = #"""
            d=$(printf "%b" "\#(encoded)") || exit \#(unavailable)
            CDPATH= cd "$d" || exit \#(unavailable)
            printf "\033]\#(osc);\#(token.uuidString);%s\007" "$$"
            if [ -z "$SHELL" ]; then SHELL=/bin/sh; fi
            exec "$SHELL" -l
            """#
        return "exec /bin/sh -c " + script.shellQuoted
    }

    /// Keep initial SSH logins unmodified. On Linux without OSC 7 look only
    /// for the matching PTY under this transport's sshd, via a separate channel.
    /// Never guess between multiple candidates or scrape a prompt for a path.
    static func lookup(pid: Int32?, excluding: [Int32]) -> String {
        let excluded = excluding.filter { $0 > 1 }.map(String.init).joined(separator: " ")
        let script = #"""
            # xtp-tab-directory
            case "$PPID" in ""|1|*[!0-9]*) exit 1;; esac
            case "$(cat /proc/$PPID/comm 2>/dev/null)" in sshd|sshd-session) ;; *) exit 1;; esac
            wanted=\#(pid ?? 0)
            ignored=" \#(excluded) "
            found=
            set -f
            set -- $(LC_ALL=C ps -o pid=,tty= --ppid "$PPID" 2>/dev/null)
            while [ "$#" -ge 2 ]; do
                p=$1; t=$2; shift 2
                case "$p" in ""|*[!0-9]*) exit 1;; esac
                [ "$p" != "$$" ] || continue
                case "$t" in pts/*|tty*) ;; *) continue;; esac
                if [ "$wanted" -gt 1 ]; then
                    [ "$p" = "$wanted" ] || continue
                else
                    case "$ignored" in *" $p "*) continue;; esac
                fi
                [ -z "$found" ] || exit 1
                found=$p
            done
            [ -n "$found" ] || exit 1
            cd -P "/proc/$found/cwd" 2>/dev/null || exit 1
            printf "\000XTP-PWD\000%s\000%s\000" "$found" "$PWD"
            """#
        return "exec /bin/sh -c " + script.shellQuoted
    }
    static func parse(_ data: Data, expected: Int32?, excluding: [Int32]) -> (pid: Int32, path: String)? {
        let parts = data.split(separator: 0, omittingEmptySubsequences: false)
        guard parts.count == 5, parts[1].elementsEqual("XTP-PWD".utf8), parts[4].isEmpty,
            let pid = Int32(String(decoding: parts[2], as: UTF8.self)), pid > 1,
            expected.map({ $0 == pid }) ?? !excluding.contains(pid),
            let path = String(data: parts[3], encoding: .utf8), valid(path)
        else { return nil }
        return (pid, path)
    }
}

extension Desk {
    func duplicate(_ tab: Session) {
        guard tab.desk === self, tabs[id: tab.id] === tab, !store.isLocked, !isClosing, tab.hasTerminal else { return }
        guard tab.live, tab.view.process.running else {
            message(L("请先连接原标签，再双击复制。", "Connect the original tab before duplicating it."))
            return
        }
        guard !tab.nested, !tab.authPrompt else {
            message(L("请先回到原登录环境再复制标签。", "Return to the original login before duplicating this tab."))
            return
        }
        guard !tab.duplicating, !tab.waitingForCwd else { return }
        if tab.local {
            guard let path = TabDirectory.local(tab.view.process.shellPid) else {
                message(L("无法读取本地终端的当前目录。", "Cannot read the local shell directory."))
                return
            }
            openDuplicate(tab, path: path)
            return
        }
        guard let link = tab.link else { return }
        if let path = tab.directory, tab.freshDirectory, !tab.cwdUnverified, TabDirectory.valid(path) {
            openDuplicate(tab, path: path)
            return
        }
        let token = tab.generation
        let expected = tab.shellID
        let otherIDs = link.members.filter { $0 !== tab }.compactMap(\.shellID)
        let lookup = TabDirectory.lookup(pid: expected, excluding: otherIDs)
        tab.duplicating = true
        let master = link.master
        studio.connections.addOperation { [weak tab, weak self] in
            let result = try? master.execute(lookup, timeout: 4).checked()
            let found = result.flatMap { TabDirectory.parse($0.data, expected: expected, excluding: otherIDs) }
            DispatchQueue.main.async { [weak tab, weak self] in
                guard let tab, tab.generation == token else { return }
                tab.duplicating = false
                guard let self, tab.desk === self, tab.master === master, tab.live, !tab.nested, !tab.authPrompt,
                    !self.isClosing, !self.store.isLocked
                else { return }
                if let found {
                    tab.shellID = found.pid
                    self.openDuplicate(tab, path: found.path)
                } else if tab.active && self.section == .terminal && self.modal == nil {
                    tab.queryDirectory { [weak self, weak tab] path in
                        guard let self, let tab, tab.generation == token else { return }
                        self.openDuplicate(tab, path: path)
                    }
                } else {
                    self.message(L("请在原标签读取当前目录后再复制。", "Read the directory in the original tab before duplicating."))
                }
            }
        }
    }

    private func openDuplicate(_ source: Session, path: String) {
        guard source.desk === self, source.live, !store.isLocked, !isClosing, !source.nested, !source.authPrompt,
            let index = tabs.firstIndex(where: { $0 === source }),
            source.local || (source.link != nil && source.resolved != nil && TabDirectory.valid(path))
        else { return }
        studio.pauseSync(for: source, L("复制标签时已暂停同步。", "Sync paused while duplicating a tab."))
        let copy = Session(desk: self, item: source.host)
        copy.color = source.color
        copy.customName = source.customName
        copy.monitorOverride = source.monitorOverride
        copy.paused = source.paused
        attach(copy, beside: source)
        tabs.move(fromOffsets: IndexSet(integer: tabs.count - 1), toOffset: index + 1)
        section = .terminal
        select(copy)
        if let link = source.link {
            copy.startDuplicate(of: source, link: link, directory: path)
        } else {
            copy.start(localDirectory: path)
        }
        copy.view.gbk = source.view.gbk
        if let size = source.view.zoomSize { copy.view.zoomText(size - Int(copy.view.font.pointSize)) }
        if copy.state == .idle {
            detach(copy, stop: true)
            message(L("原连接已变化，请重试。", "The connection changed. Please try again."))
        }
    }
}
