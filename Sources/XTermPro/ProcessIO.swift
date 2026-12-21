import Darwin
import Foundation

func offMain<T>(_ task: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(with: Result { try task() })
        }
    }
}
func mainSync<T>(_ work: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try work() }
    return try DispatchQueue.main.sync(execute: work)
}

final class Guarded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ initial: Value) { value = initial }
    var snapshot: Value { with { $0 } }
    @discardableResult func with<T>(_ change: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try change(&value)
    }
}

struct JobOutput {
    var data: Data
    var errors: String
    var code: Int32
    var timedOut: Bool
    var truncated: Bool
    var text: String { data.string }
    func checked() throws -> JobOutput {
        if timedOut { throw Failure(L("操作超时，远端状态未知", "Request timed out. Remote status unknown.")) }
        if code != 0 { throw Failure(errors.clean.nilIfEmpty ?? text.clean.nilIfEmpty ?? "Exit \(code)") }
        return self
    }
}

/// Drain diagnostics without dedicating a blocked worker to each long-lived
/// session. At exit the caller can consume the last pipe bytes immediately,
/// even if an event callback hasn't been scheduled yet.
final class PipeTail {
    private let source: DispatchSourceRead
    private let contents = Guarded(Data())
    private let limit: Int
    private let fd: Int32
    init(_ handle: FileHandle, limit: Int) throws {
        self.limit = max(0, limit)
        fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw Failure(String(cString: strerror(errno)))
        }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        source.setEventHandler { [weak self] in self?.contents.with { self?.drain(&$0) } }
        // The handle must outlive cancellation of the descriptor source.
        source.setCancelHandler { try? handle.close() }
        source.activate()
    }
    deinit { source.cancel() }
    private func drain(_ data: inout Data) {
        guard !source.isCancelled else { return }
        var buffer = [UInt8](repeating: 0, count: 16384)
        for _ in 0..<32 {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { return }
            }
            guard n > 0 else {
                source.cancel()
                return
            }
            data.append(contentsOf: buffer.prefix(n))
            if data.count > limit { data.removeFirst(data.count - limit) }
        }
    }
    var text: String {
        contents.with { bytes in
            drain(&bytes)
            return bytes.string
        }
    }
}

/// Small, bounded utility jobs. Drain both streams even after hitting the display limit.
enum Child {
    static let ssh = "/usr/bin/ssh"
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment.filter {
            ["USER", "LOGNAME", "HOME", "TMPDIR", "SHELL", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING"].contains($0.key)
        }
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["LANG"] = "en_US.UTF-8"
        env["LC_ALL"] = "en_US.UTF-8"
        return env
    }
    static func make(_ path: String, _ args: [String], env: [String: String]? = nil) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.environment = env ?? environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }
    static func stop(_ p: Process) {
        if p.isRunning {
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if p.isRunning && p.processIdentifier > 1 { kill(p.processIdentifier, SIGKILL) }
            }
        }
    }
    /// Drain stdout and stderr on the calling worker. Do not enqueue two
    /// additional blocking tasks for every SSH exec request: a saturated global
    /// queue can otherwise leave data unread after the child has exited.
    static func run(
        _ path: String, _ args: [String], timeout: Double = 30, limit: Int = 4 * 1024 * 1024,
        cancel: (() -> Bool)? = nil
    ) throws -> JobOutput {
        if cancel?() == true { throw CancellationError() }
        let process = make(path, args)
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        let readers = [out.fileHandleForReading, err.fileHandleForReading]
        defer {
            for reader in readers { try? reader.close() }
            if process.isRunning { stop(process) }
        }
        var fds = readers.map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        var streams = [Data(), Data()]
        let limits = [max(0, limit), 128 * 1024]
        var buffer = [UInt8](repeating: 0, count: 65536)
        var truncated = false
        var timedOut = false
        let deadline = DispatchTime.now() + max(0, timeout)
        var closeDeadline: DispatchTime?
        while true {
            if cancel?() == true { throw CancellationError() }
            let ended = !process.isRunning
            if ended && fds.allSatisfy({ $0.fd < 0 }) { break }
            let now = DispatchTime.now()
            if !ended && now >= deadline {
                timedOut = true
                stop(process)
                _ = finished.wait(timeout: .now() + 2)
                break
            }
            if ended {
                if let closeDeadline, now >= closeDeadline {
                    truncated = true
                    break
                }
                if closeDeadline == nil { closeDeadline = now + 1 }
            }
            if fds.allSatisfy({ $0.fd < 0 }) {
                _ = finished.wait(timeout: .now() + 0.04)
                continue
            }
            let rc = Darwin.poll(&fds, 2, 60)
            if rc < 0 {
                if errno == EINTR { continue }
                throw Failure(String(cString: strerror(errno)))
            }
            if rc == 0 { continue }
            for index in fds.indices where fds[index].fd >= 0 && fds[index].revents != 0 {
                let n = buffer.withUnsafeMutableBytes { Darwin.read(fds[index].fd, $0.baseAddress!, $0.count) }
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n >= 0 else { throw Failure(String(cString: strerror(errno))) }
                if n == 0 {
                    fds[index].fd = -1
                    continue
                }
                let room = max(0, limits[index] - streams[index].count)
                streams[index].append(contentsOf: buffer.prefix(min(room, n)))
                if n > room { truncated = true }
            }
        }
        if cancel?() == true { throw CancellationError() }
        return JobOutput(
            data: streams[0], errors: streams[1].string, code: process.isRunning ? -1 : process.terminationStatus,
            timedOut: timedOut, truncated: truncated)
    }
}
