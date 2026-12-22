import Combine
import Foundation

struct HistoryItem: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    var hostID: UUID?
    var title: String
    var command: String
}
struct LogEvent: Codable, Identifiable {
    var id = UUID()
    var when = Date()
    var kind: String
    var value: String
    var colorLine: String?
    var recorded: Bool = false
}
struct LogMeta: Codable {
    var hostID: UUID?
    var title: String
    var address: String
    var date = Date()
    var mirrorExtension: String?
    var recordingID: UUID?
}
struct LogFile: Identifiable {
    let url: URL
    let meta: LogMeta
    var id: URL { url }
    var encrypted: Bool { url.pathExtension == "xtlog" }
    var size: Int64 { (try? FileEntry.local(url).size) ?? 0 }
}
enum Sanitize {
    static let controls = try! NSRegularExpression(
        pattern:
            #"\x1b(?:\][^\u0007]*?(?:\u0007|\x1b\\)|\[[\d;:?<>! ]*[@-~]|[()][A-Za-z0-9]|.)|[\u0000-\u0008\u000b-\u001f\u007f]"#
    )
    static let sgr = try! NSRegularExpression(pattern: #"\x1b\[([0-9;]{0,48})m"#)
    static func text(_ input: String) -> String {
        guard input.utf8.contains(where: { $0 == 127 || ($0 < 32 && $0 != 9 && $0 != 10) }) else { return input }
        return controls.stringByReplacingMatches(
            in: input, range: NSRange(input.startIndex..., in: input), withTemplate: "")
    }

    /// Plain lines and ordinary SGR colors account for most streaming logs. Only
    /// accept complete color codes and a final CR. Everything else (including
    /// cursor movement, OSC and backspaces) goes through the full renderer.
    static func simpleLine(_ input: String) -> (plain: String, color: String?)? {
        var source = input
        return source.withUTF8 { bytes in
            let end = bytes.count - (bytes.last == 13 ? 1 : 0)
            var start = 0
            var i = 0
            var colors = 0
            var plain = ""
            while i < end {
                let byte = bytes[i]
                if byte == 9 || (byte >= 32 && byte != 127) {
                    i += 1
                    continue
                }
                guard byte == 27, i + 2 < end, bytes[i + 1] == 91, colors < 1024 else { return nil }
                var next = i + 2
                while next < end && (bytes[next] == 59 || (48...57).contains(bytes[next])) { next += 1 }
                guard next < end, next - i <= 50, bytes[next] == 109 else { return nil }
                if colors == 0 { plain.reserveCapacity(end) }
                plain += String(decoding: bytes[start..<i], as: UTF8.self)
                colors += 1
                start = next + 1
                i = start
            }
            let original = end == bytes.count ? input : String(decoding: bytes[..<end], as: UTF8.self)
            if colors == 0 { return (original, nil) }
            plain += String(decoding: bytes[start..<end], as: UTF8.self)
            return (plain, original)
        }
    }
    static func safeColors(_ input: String) -> String {
        let matches = sgr.matches(in: input, range: NSRange(input.startIndex..., in: input))
        if matches.isEmpty || matches.count > 1024 { return text(input) }
        var result = ""
        var prev = input.startIndex
        for match in matches {
            if let range = Range(match.range, in: input) {
                result += text(String(input[prev..<range.lowerBound])) + input[range]
                prev = range.upperBound
            }
        }
        return result + text(String(input[prev...]))
    }
    static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
    static func markup(_ line: String) -> String {
        let colors = ["#838c9d", "#ff9490", "#8bdfb0", "#ffd486", "#89b8ff", "#ceaeff", "#70d7ea", "#eef5ff"]
        var html = ""
        var prev = line.startIndex
        var open = false
        for m in sgr.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            guard let range = Range(m.range, in: line), let group = Range(m.range(at: 1), in: line) else { continue }
            html += htmlEscape(String(line[prev..<range.lowerBound]))
            if open {
                html += "</span>"
                open = false
            }
            let args = line[group].split(separator: ";").compactMap { Int($0) }
            if let color = args.first(where: { (30...37).contains($0) || (90...97).contains($0) }) {
                html += "<span style=\"color:" + colors[color % 10] + "\">"
                open = true
            }
            prev = range.upperBound
        }
        return html + htmlEscape(String(line[prev...])) + (open ? "</span>" : "")
    }
}
enum LogCodec {
    static func pack<T: Encodable>(_ value: T, key: Data?, encoder: JSONEncoder = Files.makeEncoder()) throws -> Data {
        var bytes = try encoder.encode(value)
        if let key { bytes = try Cipher.seal(bytes, key: key, context: "xtp.log.1").base64EncodedData() }
        bytes.append(10)
        return bytes
    }
    static func unpack<T: Decodable>(_ type: T.Type, _ data: Data, key: Data?) throws -> T {
        if let key {
            guard let box = Data(base64Encoded: data) else { throw Failure(L("日志格式错误", "Invalid log")) }
            return try JSONDecoder().decode(type, from: Cipher.open(box, key: key, context: "xtp.log.1"))
        }
        return try JSONDecoder().decode(type, from: data)
    }
    static func meta(_ url: URL, key: Data) throws -> LogMeta {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let data = try h.read(upToCount: 32768) ?? Data()
        return try unpack(
            LogMeta.self, Data(data.prefix(while: { $0 != 10 })), key: url.pathExtension == "xtlog" ? key : nil)
    }
    static func events(_ file: LogFile, key: Data, limit: Int = 100000) throws -> [LogEvent] {
        var data = try Data(contentsOf: file.url, options: .mappedIfSafe)
        if data.last != 10, let last = data.lastIndex(of: 10) { data = data.prefix(through: last) }
        var values = [LogEvent]()
        for line in data.split(separator: 10).dropFirst().prefix(limit) {
            values.append(try unpack(LogEvent.self, Data(line), key: file.encrypted ? key : nil))
        }
        return values
    }
    static func export(_ list: [LogEvent], format: String, time: Bool = true) throws -> Data {
        if format == "json" || format == "xtplay" {
            return try Files.encoded(format == "xtplay" ? list.filter(\.recorded) : list)
        }
        let html = format == "html"
        var body =
            html
            ? "<!doctype html><meta charset=utf-8><title>XTerm Pro</title><body style=\"background:#0e1825;color:#e1eaf7\"><pre style=\"white-space:pre-wrap;line-height:1.55\">"
            : ""
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        for ev in list {
            let prefix =
                (time ? "[" + fmt.string(from: ev.when) + "] " : "") + (ev.kind == "output" ? "" : "[" + ev.kind + "] ")
            body += prefix + (html ? Sanitize.markup(ev.colorLine ?? ev.value) : ev.value) + "\n"
        }
        if html { body += "</pre></body>" }
        return body.utf8Data
    }
    static func fileName(_ template: String, _ meta: LogMeta, _ host: Host?) -> String {
        let date = meta.date
        return template.replacingOccurrences(of: "{yyyy-MM-dd}", with: date.stamp("yyyy-MM-dd"))
            .replacingOccurrences(of: "{yyyy-MM}", with: date.stamp("yyyy-MM"))
            .replacingOccurrences(of: "{HHmmss}", with: date.stamp("HHmmss"))
            .replacingOccurrences(of: "{host}", with: meta.title.safeFilename)
            .replacingOccurrences(of: "{ip}", with: host?.host.safeFilename ?? "local")
            .replacingOccurrences(of: "{user}", with: host?.login.user.safeFilename ?? "local")
    }
}
final class LogStream {
    let journal: Journal
    var host: Host?
    var active = true
    private var partial = ""
    private var skipLine = false
    private var meta: LogMeta
    private var file: URL?
    private var dest: URL?
    private var handle: FileHandle?
    private var mirror: FileHandle?
    private var prefs: Preferences
    private var redaction: CommandCheck.Redaction
    private var key: Data?
    private var length = 0
    // These buffers are confined to journal.queue. Flush at the end of each
    // write operation, even for a single line, so readers need no extra timer.
    private let encoder = Files.makeEncoder()
    private var events = Data()
    private var plainText = Data()
    private var lastSecond: TimeInterval?
    private var timePrefix = ""
    private let pending = Guarded(0)
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
    private var overflow = false
    private var ended = false
    private let createdFor: UUID
    init(_ journal: Journal, _ host: Host?, id: UUID) {
        self.journal = journal
        self.host = host
        self.createdFor = id
        self.prefs = journal.prefs.overriding(host?.options)
        redaction = CommandCheck.Redaction(prefs, streaming: true)
        self.meta = LogMeta(hostID: host?.id, title: host?.title ?? "Local", address: host?.address ?? "localhost")
        key = journal.key
        if !prefs.enabled("log.identity") {
            meta.title = "Session"
            meta.hostID = nil
            meta.address = ""
        }
    }
    func configure(_ p: Preferences) {
        let item = host
        journal.queue.async { [self] in
            let next = p.overriding(item?.options)
            if prefs.values.filter({ $0.key.hasPrefix("log") || $0.key == "redact" })
                != next.values.filter({ $0.key.hasPrefix("log") || $0.key == "redact" })
            {
                finish()
                prefs = next
                redaction = CommandCheck.Redaction(next, streaming: true)
                ended = false
                length = 0
                partial = ""
                file = nil
                dest = nil
                meta = LogMeta(hostID: item?.id, title: item?.title ?? "Local", address: item?.address ?? "localhost")
                if !prefs.enabled("log.identity") {
                    meta.title = "Session"
                    meta.hostID = nil
                    meta.address = ""
                }
            }
        }
    }
    func record(_ kind: String, _ text: String, display: Bool = false) {
        guard active && !journal.paused else { return }
        let weight = text.utf8.count + 120
        if !pending.with({ value in
            if value > 8 * 1024 * 1024 { return false }
            value += weight
            return true
        }) {
            if !overflow {
                overflow = true
                journal.queue.async { [self] in
                    partial = ""
                    skipLine = true
                    if !ended && prefs.enabled("log") {
                        writeBatch {
                            try line("errors", L("输出速度过快，部分日志已跳过", "Log queue overflow. Some output was skipped."))
                        }
                    }
                }
            }
            return
        }
        overflow = false
        journal.queue.async { [self] in
            defer { pending.with { $0 -= weight } }
            guard !ended, prefs.enabled("log"), prefs.enabled("log." + kind) else { return }
            writeBatch {
                if display { try output(kind, text) } else { try line(kind, text) }
            }
        }
    }
    private func output(_ kind: String, _ text: String) throws {
        // Split on LF bytes so a CRLF pair is not treated as a single Swift Character.
        // Retain only an unfinished row, including any pending redaction keyword.
        var bytes = text.utf8[...]
        while let lf = bytes.firstIndex(of: 10) {
            let part = bytes[..<lf]
            if !skipLine, partial.utf8.count + part.count <= 131072 {
                let suffix = String(decoding: part, as: UTF8.self)
                try line(kind, partial.isEmpty ? suffix : partial + suffix)
            }
            partial = ""
            skipLine = false
            bytes = bytes[bytes.index(after: lf)...]
        }
        guard !skipLine, !bytes.isEmpty else { return }
        if partial.utf8.count + bytes.count > 131072 {
            skipLine = true
            partial = ""
        } else {
            partial += String(decoding: bytes, as: UTF8.self)
        }
    }
    func pause() {
        journal.queue.async { [self] in
            partial = ""
            skipLine = false
        }
    }
    func stop() {
        active = false
        journal.queue.async { [self] in
            if !ended, !skipLine, !partial.isEmpty { writeBatch { try line("output", partial) } }
            finish()
        }
    }
    private func flush() throws {
        if !events.isEmpty {
            try handle?.write(contentsOf: events)
            events.removeAll(keepingCapacity: true)
        }
        if !plainText.isEmpty {
            try mirror?.write(contentsOf: plainText)
            plainText.removeAll(keepingCapacity: true)
        }
    }
    private func writeBatch(_ build: () throws -> Void) {
        do {
            try build()
            try flush()
        } catch {
            events = Data()
            plainText = Data()
            finish()
            journal.report(error.localizedDescription)
        }
    }
    private func line(_ kind: String, _ text: String) throws {
        let clean: String
        let masked: Bool
        let colored: String?
        if let simple = Sanitize.simpleLine(text) {
            clean = simple.plain
            masked = redaction.matches(clean)
            colored = masked ? nil : simple.color
        } else {
            let raw = Sanitize.text(text)
            let redrawn = kind == "output" ? OutputLine.render(text) : nil
            clean = redrawn ?? raw
            masked = redaction.matches(clean) || (redrawn != nil && redaction.matches(raw))
            colored = !masked && redrawn == nil && text.contains("\u{1b}[") ? Sanitize.safeColors(text) : nil
        }
        let content = masked ? "[•••]" : clean
        let recording = (prefs.enabled("log.record") || prefs["log.format"] == "xtplay") && kind == "output"
        let event = LogEvent(kind: kind, value: content, colorLine: colored, recorded: recording)
        let logKey = prefs.enabled("log.encrypt") ? key : nil
        if length > 8 * 1024 * 1024 {
            try flush()
            finish()
            ended = false
            length = 0
            file = nil
            dest = nil
        }
        if handle == nil {
            let base = journal.root
            try Files.ensure(base)
            let identity = prefs.enabled("log.identity") && logKey == nil ? host : nil
            var pathInfo = meta
            if logKey != nil {
                pathInfo.title = "Session"
                pathInfo.address = ""
            }
            let relative = LogCodec.fileName(prefs["log.directory"], pathInfo, identity)
            let dir = relative.isEmpty ? base : try Files.inside(base, relative)
            try Files.ensure(dir)
            let unique = UUID()
            let name =
                LogCodec.fileName(prefs["log.name"], pathInfo, identity).safeFilename + "_"
                + String(unique.uuidString.prefix(10))
            meta.recordingID = unique
            let format = prefs["log.format"]
            let ext = ["txt", "log", "html", "json", "xtplay"].contains(format) ? format : "log"
            let url = Files.available(
                dir.appendingPathComponent(name + "." + (logKey == nil ? "xtjournal" : "xtlog")))
            let plain = url.deletingPathExtension().appendingPathExtension(ext)
            guard logKey != nil || !Files.fm.fileExists(atPath: plain.path) else {
                throw Failure(L("日志文件名冲突", "Log name conflict"))
            }
            meta.mirrorExtension = logKey == nil ? ext : nil
            try Files.write(LogCodec.pack(meta, key: logKey), to: url)
            file = url
            handle = try FileHandle(forWritingTo: url)
            try handle?.seekToEnd()
            journal.current.insert(url.standardizedFileURL.path)
            if logKey == nil {
                dest = plain
                if ext == "log" || ext == "txt" {
                    try Files.write(Data(), to: plain)
                    mirror = try FileHandle(forWritingTo: plain)
                }
            }
        }
        let data = try LogCodec.pack(event, key: logKey, encoder: encoder)
        events.append(data)
        length += data.count
        if mirror != nil {
            if prefs.enabled("log.time") {
                let second = floor(event.when.timeIntervalSinceReferenceDate)
                if lastSecond != second {
                    timePrefix = "[" + formatter.string(from: event.when) + "] "
                    lastSecond = second
                }
                plainText.append(contentsOf: timePrefix.utf8)
            }
            if kind != "output" { plainText.append(contentsOf: ("[" + kind + "] ").utf8) }
            plainText.append(contentsOf: event.value.utf8)
            plainText.append(10)
        }
        if events.count + plainText.count >= 64 * 1024 { try flush() }
    }
    private func finish() {
        guard !ended else { return }
        ended = true
        try? handle?.close()
        try? mirror?.close()
        handle = nil
        mirror = nil
        if let file {
            journal.current.remove(file.standardizedFileURL.path)
            if let dest, ["html", "json", "xtplay"].contains(dest.pathExtension), let key {
                do {
                    let list = try LogCodec.events(LogFile(url: file, meta: meta), key: key, limit: Int.max)
                    guard !Files.fm.fileExists(atPath: dest.path) else { throw Failure("File already exists") }
                    try Files.write(
                        LogCodec.export(list, format: dest.pathExtension, time: prefs.enabled("log.time")), to: dest)
                } catch { journal.report(error.localizedDescription) }
            }
        }
    }
}
final class Journal: ObservableObject {
    var key: Data
    private let defaultRoot: URL
    var root: URL { resolveRoot(for: prefs) }
    func resolveRoot(for prefs: Preferences) -> URL {
        prefs["log.path"].nilIfEmpty.map { URL(fileURLWithPath: $0.expandedPath) } ?? defaultRoot
    }
    private let options: Guarded<Preferences>
    var prefs: Preferences {
        get { options.snapshot }
        set { options.with { $0 = newValue } }
    }
    let queue = DispatchQueue(label: "io.xtp.journal", qos: .utility)
    var current = Set<String>()
    @Published var paused = false
    @Published var history = [HistoryItem]()
    @Published var issue: String?
    private var historyURL: URL
    private var serial = 0
    init(_ store: Catalog) {
        key = store.secrets.logKey
        options = Guarded(store.prefs)
        defaultRoot = store.root.appendingPathComponent("Logs")
        historyURL = store.root.appendingPathComponent("History.xtdata")
        if !store.needsUnlock { loadHistory() }
    }
    func loadHistory() {
        do {
            if Files.fm.fileExists(atPath: historyURL.path) {
                let bytes = try Cipher.open(Data(contentsOf: historyURL), key: key, context: "xtp.history.1")
                history = try JSONDecoder().decode([HistoryItem].self, from: bytes)
                prune()
            }
        } catch { issue = error.localizedDescription }
    }
    func report(_ error: String) { DispatchQueue.main.async { [weak self] in self?.issue = error } }
    func remember(_ line: String, host: Host?) {
        guard !paused, !prefs.enabled("history.off"), !line.clean.isEmpty, line.utf8.count < 65536,
            !CommandCheck.Redaction(prefs).matches(line),
            !(history.first?.command == line && history.first?.hostID == host?.id)
        else { return }
        history.insert(HistoryItem(hostID: host?.id, title: host?.title ?? "Local", command: line), at: 0)
        prune()
        saveHistory()
    }
    func prune() {
        let cutoff = Date().addingTimeInterval(-Double(prefs.number("historyDays", 1...36500)) * 86400)
        history = Array(history.lazy.filter { $0.date >= cutoff }.prefix(prefs.number("historyCount", 1...50000)))
    }
    func replaceHistory(_ records: [HistoryItem]) throws {
        try queue.sync {
            try Files.write(Cipher.seal(Files.encoded(records), key: key, context: "xtp.history.1"), to: historyURL)
        }
        history = records
    }
    func saveHistory() {
        let list = history
        let k = key
        let url = historyURL
        serial += 1
        queue.async { [weak self] in
            do { try Files.write(Cipher.seal(Files.encoded(list), key: k, context: "xtp.history.1"), to: url) } catch {
                self?.report(error.localizedDescription)
            }
        }
    }
    func index() -> [LogFile] {
        guard let items = Files.fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }
        var all = [LogFile]()
        for case let url as URL in items where ["xtjournal", "xtlog"].contains(url.pathExtension) {
            if let meta = try? LogCodec.meta(url, key: key) { all.append(LogFile(url: url, meta: meta)) }
        }
        return all.sorted { $0.meta.date > $1.meta.date }
    }
    func relatives(_ file: LogFile) -> [URL] {
        guard !file.encrypted, let ext = file.meta.mirrorExtension,
            ["txt", "log", "json", "html", "xtplay"].contains(ext),
            let uid = file.meta.recordingID,
            file.url.deletingPathExtension().lastPathComponent.hasSuffix("_" + uid.uuidString.prefix(10))
        else { return [file.url] }
        let companion = file.url.deletingPathExtension().appendingPathExtension(ext)
        return (try? FileEntry.local(companion).kind) == .file ? [file.url, companion] : [file.url]
    }
    func cleanup(_ list: [LogFile]? = nil) throws {
        let auto = list == nil
        var used: Int64 = 0
        for item in list ?? index() {
            guard !current.contains(item.url.standardizedFileURL.path), let recording = item.meta.recordingID,
                (try? FileEntry.local(item.url).kind) == .file,
                item.url.deletingPathExtension().lastPathComponent.hasSuffix("_" + recording.uuidString.prefix(10))
            else { continue }
            let paths = relatives(item)
            used += paths.reduce(Int64(0)) { $0 + ((try? FileEntry.local($1).size) ?? 0) }
            if auto {
                if prefs["log.retain"] == "days" {
                    if item.meta.date.timeIntervalSinceNow > -86400 * Double(prefs.number("log.days", 1...36500)) {
                        continue
                    }
                } else if prefs["log.retain"] == "capacity" {
                    if used <= Int64(prefs.number("log.mb", 1...1_000_000)) * 1_048_576 { continue }
                } else {
                    continue
                }
            }
            if auto && prefs.enabled("log.archive") {
                let directory = root.appendingPathComponent("Archives")
                try Files.ensure(directory)
                let target = Files.available(directory.appendingPathComponent(item.url.lastPathComponent + ".zip"))
                _ = try Child.run("/usr/bin/zip", ["-jq", target.path] + paths.map(\.path), timeout: 90).checked()
            }
            for url in paths where Files.fm.fileExists(atPath: url.path) {
                try Files.fm.removeItem(at: url)
            }
        }
    }
}
