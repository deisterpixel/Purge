import Darwin
import Foundation

/// One record from the engine. On the wire: type NUL count NUL field… NUL, so a
/// path may contain spaces, newlines or any other byte except NUL.
public struct EngineRecord: Equatable, Sendable {
    public let type: String
    public let fields: [String]
    public init(_ type: String, _ fields: [String]) { self.type = type; self.fields = fields }
    public subscript(_ i: Int) -> String { i < fields.count ? fields[i] : "" }
}

public enum EngineProtocolError: Error, Equatable {
    case malformed
    case notUTF8
}

public struct RecordParser {
    private var buffer = Data()
    private var pending: [String] = []
    private var expected: Int?

    public init() {}

    public mutating func feed(_ data: Data) throws -> [EngineRecord] {
        buffer.append(data)
        var out: [EngineRecord] = []
        var start = buffer.startIndex
        while let nul = buffer[start...].firstIndex(of: 0) {
            // A lossy decode could turn one path into another, so refuse instead.
            guard let s = String(validatingUTF8Bytes: buffer[start..<nul]) else { throw EngineProtocolError.notUTF8 }
            start = buffer.index(after: nul)
            pending.append(s)
            if pending.count == 2 {
                guard let n = Int(s), (0...64).contains(n) else { throw EngineProtocolError.malformed }
                expected = n
            }
            if let n = expected, pending.count == n + 2 {
                out.append(EngineRecord(pending[0], Array(pending[2...])))
                pending = []; expected = nil
            }
        }
        buffer.removeSubrange(buffer.startIndex..<start)
        return out
    }

    public var isAtBoundary: Bool { buffer.isEmpty && pending.isEmpty }
}

extension String {
    init?(validatingUTF8Bytes bytes: Data) {
        guard let s = String(data: bytes, encoding: .utf8), Data(s.utf8) == bytes else { return nil }
        self = s
    }
}

public enum RunMode: String, Sendable {
    /// Same code path as `live`, with every removal turned into a report.
    case preview
    case live
}

public struct EngineFailure: LocalizedError, Equatable {
    public let message: String
    public let log: String
    public init(_ message: String, log: String = "") { self.message = message; self.log = log }
    public var errorDescription: String? { message }
}

/// Runs `purge-engine.sh`. The child gets a clean environment, so nothing a user
/// exported in a shell or launchd can switch off one of Mole's guards.
public final class EngineClient: Sendable {
    public let script: URL
    public let environment: [String: String]

    public init(script: URL, home: String = NSHomeDirectory(), extra: [String: String] = [:]) {
        self.script = script
        var env = [
            "HOME": home,
            "USER": NSUserName(), "LOGNAME": NSUserName(),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "TMPDIR": NSTemporaryDirectory(),
            "TERM": "dumb", "NO_COLOR": "1", "LANG": "en_US.UTF-8",
        ]
        env.merge(extra) { _, new in new }
        environment = env
    }

    /// Calls `onRecord` in order. Throws unless the engine ends with `end ok`.
    public func run(_ command: String, mode: RunMode = .preview, request: [String] = [],
                    onRecord: @escaping @Sendable (EngineRecord) -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("purge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        var body = Data()
        for r in request {
            guard !r.utf8.contains(0) else { throw EngineFailure("Ungültiger Pfad in der Auswahl.") }
            body.append(contentsOf: r.utf8); body.append(0)
        }
        let requestFile = dir.appendingPathComponent("request")
        try body.write(to: requestFile, options: .withoutOverwriting)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["--noprofile", "--norc", script.path, command, mode.rawValue, requestFile.path]
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let sink = Sink(onRecord: onRecord)

        let launch = Launch(process: process, marker: dir.appendingPathComponent("cancel"))
        let exited = Flag()
        let readers = DispatchGroup()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in exited.set() }
                do { try launch.start() } catch {
                    process.terminationHandler = nil
                    done.resume(throwing: error)
                    return
                }
                Self.drain(out.fileHandleForReading, until: exited, in: readers) { sink.take($0) }
                Self.drain(err.fileHandleForReading, until: exited, in: readers) { sink.log($0) }
                readers.notify(queue: .global()) { process.waitUntilExit(); done.resume() }
            }
        } onCancel: {
            launch.cancel()
        }
        try Task.checkCancellation()
        try sink.finish(exit: process.terminationStatus)
    }

    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var parser = RecordParser()
        private var failure: Error?
        private var ended: EngineRecord?
        private var tail = Data()
        private let onRecord: @Sendable (EngineRecord) -> Void

        init(onRecord: @escaping @Sendable (EngineRecord) -> Void) { self.onRecord = onRecord }

        func take(_ d: Data) {
            lock.lock(); defer { lock.unlock() }
            guard failure == nil else { return }
            do {
                for r in try parser.feed(d) {
                    if ended != nil { failure = EngineProtocolError.malformed; return }
                    if r.type == "end" { ended = r } else { onRecord(r) }
                }
            } catch { failure = error }
        }

        func log(_ d: Data) {
            lock.lock(); defer { lock.unlock() }
            tail.append(d)
            if tail.count > 32_768 { tail.removeFirst(tail.count - 32_768) }
        }

        func finish(exit: Int32) throws {
            lock.lock(); defer { lock.unlock() }
            let text = String(decoding: tail, as: UTF8.self)
            if failure != nil || !parser.isAtBoundary {
                throw EngineFailure("Die Antwort des Mole-Kerns war unlesbar. Es wurde nicht weitergemacht.", log: text)
            }
            guard let ended else { throw EngineFailure("Der Mole-Kern wurde vorzeitig beendet (Code \(exit)).", log: text) }
            guard ended[0] == "ok", exit == 0 else {
                throw EngineFailure(ended[1].isEmpty ? "Der Mole-Kern meldet einen Fehler (Code \(exit))." : ended[1], log: text)
            }
        }
    }
}

/// Start and cancel under one lock: a stop that arrives before the script runs
/// must keep it from starting at all, or a whole live batch would go through.
private final class Launch: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process, marker: URL
    private var cancelled = false, started = false
    init(process: Process, marker: URL) { self.process = process; self.marker = marker }

    func start() throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw CancellationError() }
        try process.run()
        started = true
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        // The engine looks for this file before every removal.
        try? Data().write(to: marker)
        if started, process.isRunning { process.terminate() }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

private extension EngineClient {
    /// One reader per pipe keeps chunks in order. It ends at EOF, or once the
    /// script has exited and the pipe is empty: a stray background child may
    /// hold the pipe open and must not hang the app.
    static func drain(_ handle: FileHandle, until exited: Flag, in group: DispatchGroup, _ body: @escaping (Data) -> Void) {
        group.enter()
        Thread.detachNewThread {
            defer { group.leave() }
            let fd = handle.fileDescriptor
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                let done = exited.isSet
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&p, 1, done ? 0 : 100)
                if ready == 0 { if done { return }; continue }
                if ready < 0 { if errno == EINTR { continue }; return }
                let n = Darwin.read(fd, &chunk, chunk.count)
                if n > 0 { body(Data(chunk[0..<n])) } else if n == 0 || errno != EINTR { return }
            }
        }
    }
}
