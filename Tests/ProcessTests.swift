import Foundation
import Testing

@testable import XTermPro

@Test func simultaneousOutput() throws {
    let all = Guarded([String]())
    DispatchQueue.concurrentPerform(iterations: 18) { i in
        do {
            let payload = "job-\(i)"
            let output = try Child.run("/bin/sh", ["-c", "printf '%s' \(payload); printf er-\(i) >&2"], timeout: 8)
            if output.code != 0 || output.text != payload || output.errors != "er-\(i)" || output.timedOut {
                all.with { $0.append(payload) }
            }
        } catch { all.with { $0.append(error.localizedDescription) } }
    }
    #expect(all.snapshot.isEmpty)
    let both = try Child.run(
        "/bin/sh", ["-c", "/usr/bin/head -c 160000 /dev/zero >&2; /usr/bin/head -c 500000 /dev/zero"], timeout: 4,
        limit: 17491)
    #expect(both.truncated)
    #expect(both.data.count == 17491)
    #expect(both.errors.utf8.count == 128 * 1024)
    #expect(!both.timedOut)
    #expect(throws: CancellationError.self) { try Child.run("/usr/bin/true", [], cancel: { true }) }
}

@Test func diagnosticTail() throws {
    // The snapshot must work before EOF, including when the event handler
    // has not run yet. Check retention and the final bytes after EOF too.
    for i in 0..<30 {
        let pipe = Pipe()
        let tail = try PipeTail(pipe.fileHandleForReading, limit: 80)
        let first = "ready \(i)"
        try pipe.fileHandleForWriting.write(contentsOf: first.utf8Data)
        #expect(tail.text == first)
        let payload = String(repeating: "-", count: 170) + "Host key verification failed. \(i)"
        try pipe.fileHandleForWriting.write(contentsOf: payload.utf8Data)
        try pipe.fileHandleForWriting.close()
        #expect(tail.text == String(payload.suffix(80)))
        #expect(tail.text == String(payload.suffix(80)))
    }
    let pipe = Pipe()
    let tail = try PipeTail(pipe.fileHandleForReading, limit: 8)
    let process = Child.make("/bin/sh", ["-c", "/usr/bin/head -c 700000 /dev/zero >&2; printf 'finished' >&2"])
    process.standardError = pipe
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    try process.run()
    defer { if process.isRunning { Child.stop(process) } }
    try #require(done.wait(timeout: .now() + 8) == .success)
    #expect(tail.text == "finished")
}

@Test func scriptExecutionBoundaries() throws {
    let source = "value='持久变量'\r\nprintf '%s' \"$value\"\r\n\r\n/bin/sh -c 'exit 23'\r\nprintf 'later'"
    func run(_ stop: Bool, _ delay: Int = 0) throws -> JobOutput {
        let job = BatchResult.script(source, delay: delay, byLine: true, stopOnError: stop)
        return try Child.run("/bin/sh", ["-c", job], timeout: 4)
    }
    let stopped = try run(true, 12)
    #expect(stopped.code == 23 && stopped.text == "持久变量")
    let continued = try run(false)
    #expect(continued.code == 0 && continued.text == "持久变量later")
    let full = "for i in A B\ndo\nprintf '%s' \"$i\"\ndone"
    let raw = BatchResult.script(full, delay: 10, byLine: false, stopOnError: true)
    #expect(raw == full)
    #expect(try Child.run("/bin/sh", ["-c", raw]).checked().text == "AB")
}
