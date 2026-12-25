import Foundation
import Testing
@testable import PurgeCore

private final class Box: @unchecked Sendable {
    private let lock = NSLock(); private var r: [EngineRecord] = []
    func add(_ x: EngineRecord) { lock.lock(); r.append(x); lock.unlock() }
    var all: [EngineRecord] { lock.lock(); defer { lock.unlock() }; return r }
}

@Suite struct EngineClientTests {
    private func client(_ body: String) throws -> (EngineClient, URL) {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(UUID().uuidString).sh")
        try body.write(to: f, atomically: true, encoding: .utf8)
        return (EngineClient(script: f), f)
    }

    @Test func parserSplitsAnywhereAndKeepsNewlines() throws {
        let raw = Data("item\u{0}2\u{0}/a b\nc ü\u{0}12\u{0}end\u{0}1\u{0}ok\u{0}".utf8)
        for cut in 0...raw.count {
            var p = RecordParser()
            let r = try p.feed(raw.prefix(cut)) + p.feed(Data(raw.dropFirst(cut)))
            #expect(r == [EngineRecord("item", ["/a b\nc ü", "12"]), EngineRecord("end", ["ok"])])
            #expect(p.isAtBoundary)
        }
    }
    @Test func parserRefusesInvalidUTF8AndBadCounts() {
        var p = RecordParser()
        #expect(throws: EngineProtocolError.notUTF8) { try p.feed(Data([0xff, 0xfe, 0])) }
        var q = RecordParser()
        #expect(throws: EngineProtocolError.malformed) { try q.feed(Data("item\u{0}x\u{0}".utf8)) }
    }
    @Test func deliversRequestAndRecords() async throws {
        let (c, f) = try client(#"while IFS= read -r -d '' p; do printf 'item\0%s\0%s\0%s\0' 2 "$p" "$2"; done < "$3"; printf 'end\0001\000ok\000'"#)
        defer { try? FileManager.default.removeItem(at: f) }
        let box = Box()
        try await c.run("x", mode: .live, request: ["/a\nb", "/ü"]) { box.add($0) }
        #expect(box.all == [EngineRecord("item", ["/a\nb", "live"]), EngineRecord("item", ["/ü", "live"])])
    }
    @Test func missingEndIsNeverSuccess() async throws {
        let (c, f) = try client(#"printf 'item\0001\000a\000'; exit 0"#)
        defer { try? FileManager.default.removeItem(at: f) }
        await #expect(throws: EngineFailure.self) { try await c.run("x") { _ in } }
    }
    @Test func nonzeroExitAfterOkIsAFailure() async throws {
        let (c, f) = try client(#"printf 'end\0001\000ok\000'; exit 3"#)
        defer { try? FileManager.default.removeItem(at: f) }
        await #expect(throws: EngineFailure.self) { try await c.run("x") { _ in } }
    }
    @Test func environmentIsClean() async throws {
        setenv("MOLE_PURGE_YES", "1", 1)
        defer { unsetenv("MOLE_PURGE_YES") }
        let (c, f) = try client(#"printf 'v\0001\000%s\000' "${MOLE_PURGE_YES:-leer}"; printf 'end\0001\000ok\000'"#)
        defer { try? FileManager.default.removeItem(at: f) }
        let box = Box()
        try await c.run("x") { box.add($0) }
        #expect(box.all.first?[0] == "leer")
    }
    @Test func backgroundChildDoesNotHangTheApp() async throws {
        let (c, f) = try client(#"sleep 20 & printf 'end\0001\000ok\000'"#)
        defer { try? FileManager.default.removeItem(at: f) }
        let t = Date()
        try await c.run("x") { _ in }
        #expect(Date().timeIntervalSince(t) < 5)
    }
    @Test func cancelBeforeTheStartNeverRunsTheScript() async throws {
        let mark = FileManager.default.temporaryDirectory.appendingPathComponent("ran-\(UUID().uuidString)")
        let (c, f) = try client("touch '\(mark.path)'")
        defer { try? FileManager.default.removeItem(at: f); try? FileManager.default.removeItem(at: mark) }
        let t = Task { while !Task.isCancelled { await Task.yield() }; try await c.run("x", mode: .live) { _ in } }
        t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
        #expect(!FileManager.default.fileExists(atPath: mark.path))
    }
    @Test func historyLeavesOutPreviews() throws {
        let json = #"{"sessions":[{"command":"clean","started_at":"2026-12-25 10:00:00","items":2,"size":"15.2MB"},{"command":"clean-dry-run","started_at":"2026-12-25 11:00:00","items":9,"size":"1GB"}]}"#
        let h = try Engine.parseHistory(Data(json.utf8))
        #expect(h.map(\.command) == ["mo clean"] && h.first?.bytes == 15_200_000)
    }
    @Test func cancelStopsTheScript() async throws {
        let (c, f) = try client(#"trap 'exit 143' TERM; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do sleep 0.5; done; printf 'end\0001\000ok\000'"#)
        defer { try? FileManager.default.removeItem(at: f) }
        let t = Task { try await c.run("x") { _ in } }
        try await Task.sleep(for: .milliseconds(300))
        t.cancel()
        let s = Date()
        await #expect(throws: CancellationError.self) { try await t.value }
        #expect(Date().timeIntervalSince(s) < 4)
    }
}
