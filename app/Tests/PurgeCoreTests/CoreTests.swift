import CoreGraphics
import Foundation
import Testing
@testable import PurgeCore

@Suite struct FormatTests {
    @Test func bytes() {
        #expect(Format.bytes(0) == "0 B")
        #expect(Format.bytes(33_300_000_000) == "33,3 GB")
        #expect(Format.bytes(994_662_584_320) == "994,7 GB")
        #expect(Format.bytes(999_999_999) == "1,0 GB")
        #expect(Format.bytes(-5) == "0 B")
    }
    @Test func tildeOnlyForRealPrefix() {
        #expect(Format.tilde("/Users/a/x", home: "/Users/a") == "~/x")
        #expect(Format.tilde("/Users/ab/x", home: "/Users/a") == "/Users/ab/x")
    }
}

@Suite struct TreemapTests {
    @Test func areasMatchWeightsAndStayInside() {
        let w: [Double] = [214, 168, 131, 58, 47, 39, 0]
        let r = CGRect(x: 0, y: 0, width: 900, height: 420)
        let out = Treemap.layout(w, in: r)
        #expect(out.count == w.count)
        let total = w.reduce(0, +)
        for (rect, weight) in zip(out, w) {
            #expect(abs(Double(rect.width * rect.height) - weight / total * 900 * 420) < 1)
            if weight > 0 { #expect(r.insetBy(dx: -0.01, dy: -0.01).contains(rect)) }
        }
        for i in 0..<6 { for j in (i + 1)..<6 {
            let x = out[i].intersection(out[j]); #expect(x.isNull || x.width * x.height < 0.5)
        } }
    }
}

@Suite struct MapSliceTests {
    private func folder(_ sizes: [Int64], loose: Int64 = 0) -> DiskNode {
        let f = DiskNode(name: "f", path: "/f", isDirectory: true)
        f.children = sizes.enumerated().map { DiskNode(name: "\($0)", path: "/f/\($0)", isDirectory: true, bytes: $1) }
        f.bytes = sizes.reduce(0, +) + loose
        return f
    }
    @Test func everyEntryIsReachableThroughTheRest() {
        for f in [folder([2200, 2100, 1400, 1000] + Array(repeating: 350, count: 133), loose: 40), folder(Array(repeating: 1, count: 500)), folder([900, 0, 0])] {
            var seen = Set<String>(), level = 0
            while true {
                let s = MapSlice(of: f, level: level)
                #expect(!s.shown.isEmpty && seen.isDisjoint(with: s.shown.map(\.path)))
                seen.formUnion(s.shown.map(\.path))
                if s.hidden == 0 { break }
                #expect(s.restBytes >= 0 && MapSlice(of: f, level: level + 1).bytes == s.restBytes)
                level += 1
            }
            #expect(seen.count == f.children.count && level < 40)
        }
    }
    @Test func emptyFolder() { #expect(MapSlice(of: folder([]), level: 3).entries.isEmpty) }
}

@Suite struct ScannerTests {
    @Test func countsHardLinksOnceAndDoesNotFollowSymlinks() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("purge-scan-\(UUID().uuidString)")
        let outside = fm.temporaryDirectory.appendingPathComponent("purge-out-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir); try? fm.removeItem(at: outside) }
        try fm.createDirectory(at: dir.appendingPathComponent("a/b"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let mb = Data(repeating: 7, count: 2_000_000)
        try mb.write(to: dir.appendingPathComponent("a/b/one\nzwei.bin"))
        try mb.write(to: outside.appendingPathComponent("big.bin"))
        try fm.linkItem(at: dir.appendingPathComponent("a/b/one\nzwei.bin"), to: dir.appendingPathComponent("a/link.bin"))
        try fm.createSymbolicLink(at: dir.appendingPathComponent("s"), withDestinationURL: outside)
        let r = try #require(DiskScanner.scan(root: dir.path))
        #expect(r.root.bytes >= 2_000_000 && r.root.bytes < 2_200_000)
        #expect(r.root.children.first?.name == "a")
        #expect(r.unreadable == 0)
        let a = try #require(r.root.children.first)
        #expect(a.bytes >= 2_000_000)
    }
    @Test func trashedFileMovesBetweenFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("purge-scan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let deep = dir.appendingPathComponent("a/b/c/d/e/f/g/h")
        for d in [deep, dir.appendingPathComponent(".Trash/x")] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let file = deep.appendingPathComponent("film.mov")
        try Data(repeating: 1, count: 3_000_000).write(to: file)
        let r = try #require(DiskScanner.scan(root: dir.path))
        let a = try #require(r.root.children.first { $0.name == "a" }), trash = try #require(r.root.children.first { $0.name == ".Trash" })
        let before = (r.root.bytes, a.bytes, trash.bytes)
        DiskScanner.moveToTrash(path: file.path, bytes: 3_000_320, in: r.root)
        #expect(r.root.bytes == before.0 && a.bytes == before.1 - 3_000_320 && trash.bytes == before.2 + 3_000_320)
    }
    @Test func cancels() {
        #expect(DiskScanner.scan(root: "/usr/share", isCancelled: { true }) == nil)
    }
}
