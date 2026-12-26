import AppKit
import SwiftUI
import Testing
@testable import Purge
@testable import PurgeCore

/// The whole app against the real engine, in the sandboxed throwaway home that
/// scripts/test-app-flow.sh prepares. Skipped without it.
private let box = ProcessInfo.processInfo.environment["PURGE_FLOW_BOX"]

@MainActor @Suite(.enabled(if: box != nil), .serialized) struct FlowTests {
    private let fm = FileManager.default

    private func shot(_ view: some View, _ model: AppModel, _ name: String, _ size: CGSize) throws {
        let host = NSHostingView(rootView: view.environment(model).preferredColorScheme(.dark))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(box!)/shots/\(name).png"))
    }
    private func wait(_ what: String, _ seconds: Double = 90, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() { try #require(Date() < end, "timeout: \(what)"); try await Task.sleep(for: .milliseconds(100)) }
    }
    private func report(_ m: AppModel) -> Report? { if case .report(let r) = m.stage { r } else { nil } }

    @Test func previewThenLive() async throws {
        let home = box! + "/home", window = CGSize(width: 1240, height: 1500), sheet = CGSize(width: 580, height: 620)
        try #require(NSHomeDirectory() == home)
        let m = AppModel(engine: Engine(client: EngineClient(script: URL(fileURLWithPath: box! + "/boxed-engine.sh"), home: home)))
        #expect(m.mode == .preview)
        m.startScan()
        try await wait("scan") { !m.scanning }
        #expect(m.unfinished.subtracting([.trash]).isEmpty, "\(m.scanNotes)")
        m.expanded = ["apps", "trash"]
        try shot(RootView(), m, "1-aufraeumen", window)
        let own = m.items.filter { $0.path.hasPrefix(home) && ["trash", "dmg"].contains(CategoryInfo.id(for: $0, home: home)) }
        #expect(own.count == 3 && own.allSatisfy { !m.selected.contains($0.id) }, "own files are never preselected")

        // Only the two trash items and one cache, everything else unticked.
        let cache = home + "/Library/Caches/org.demo.eins", other = home + "/Library/Caches/org.demo.zwei"
        #expect(m.items.contains { $0.path == cache }, "\(m.items.map(\.path))")
        let trash = [home + "/.Trash/Alt", home + "/.Trash/b.bin"]
        m.selected = Set(trash + [cache])
        #expect(Set(m.picked.map(\.path)) == Set(trash + [cache]))
        m.stage = .confirm(.clean(m.picked))
        try shot(StageSheet(), m, "2-dialog-vorschau", sheet)
        m.run(.clean(m.picked))
        try await wait("preview") { report(m) != nil }
        #expect(report(m)?.good.count == 3 && report(m)?.error == nil)
        #expect((trash + [cache]).allSatisfy { fm.fileExists(atPath: $0) }, "a preview changes nothing")
        try shot(StageSheet(), m, "3-bericht-vorschau", sheet)

        // Something new lands in a trashed folder before the user confirms.
        try await Task.sleep(for: .seconds(1.1))
        try Data([1]).write(to: URL(fileURLWithPath: trash[0] + "/neu.txt"))
        m.stage = nil; m.mode = .live
        m.stage = .confirm(.clean(m.picked))
        try shot(StageSheet(), m, "4-dialog-loeschen", sheet)
        m.run(.clean(m.picked))
        try await wait("live") { report(m) != nil }
        try shot(StageSheet(), m, "5-bericht-loeschen", sheet)
        #expect(!fm.fileExists(atPath: cache) && !fm.fileExists(atPath: trash[1]))
        #expect(fm.fileExists(atPath: trash[0] + "/neu.txt") && fm.fileExists(atPath: other + "/c"))
        #expect(Set(m.items.map(\.path)).isDisjoint(with: [cache, trash[1]]))

        m.stage = nil; m.mode = .preview; m.area = .map
        m.startMap()
        try await wait("map") { !m.mapping }
        try shot(RootView(), m, "6-speicher", CGSize(width: 1240, height: 1500))
        let many = DiskNode(name: "www", path: home + "/www", isDirectory: true)
        for i in 0..<137 {
            let mb: Int = i < 4 ? 2_200 - i * 300 : 420 - i * 2
            let path = home + "/www/projekt-\(i)"
            let inner = DiskNode(name: "x", path: path + "/x", isDirectory: true)
            many.children.append(DiskNode(name: "projekt-\(i)", path: path, isDirectory: true, bytes: Int64(mb) * 1_000_000, fileCount: 900, children: [inner]))
        }
        many.bytes = many.children.reduce(0) { $0 + $1.bytes }; many.fileCount = 123_300
        let root = m.trail
        m.openFolder(many)
        try shot(RootView(), m, "8-www", CGSize(width: 1240, height: 1500))
        m.openRest()
        #expect(m.trail.last?.level == 1 && m.bigFiles.isEmpty)
        try shot(RootView(), m, "9-sonstiges", CGSize(width: 1240, height: 1500))
        m.goBack(); m.goBack()
        #expect(m.trail == root && m.bigFiles.count == 4)
        m.openFolder(try #require(m.folder?.children.first { $0.name == "Movies" }))
        #expect(m.bigFiles.map(\.name) == ["Urlaub.mov", "Interview.mov"], "only files of the open folder")
        m.goBack()
        m.area = .log
        try await wait("history", 15) { !m.history.isEmpty || m.historyError != nil }
        #expect(m.historyError == nil, "\(m.historyError ?? "")")
        #expect(m.history.count == 2 || m.history.count == 1, "\(m.history)")
        try shot(RootView(), m, "7-verlauf", CGSize(width: 1240, height: 700))

        // Search by name: a folder that was never an app, previewed, then moved.
        m.stage = nil; m.mode = .preview; m.area = .find
        try shot(RootView(), m, "10-suche-leer", CGSize(width: 1240, height: 800))
        m.findText = "stable diffusion"
        m.startFind()
        try await wait("find") { m.findReady }
        let comfy = home + "/DEV/LLM/ComfyUI", support = home + "/Library/Application Support/ComfyUI"
        #expect(m.foundItems.map(\.path) == [comfy, support], "\(m.foundItems)")
        #expect(m.findPicked.isEmpty, "nothing is ticked for the user")
        m.findPicked = [comfy]
        try shot(RootView(), m, "11-suche", CGSize(width: 1240, height: 800))
        m.planFound()
        guard case .confirm(let job) = m.stage else { Issue.record("no dialog"); return }
        try shot(StageSheet(), m, "12-dialog-suche", sheet)
        m.run(job)
        try await wait("find preview") { report(m) != nil }
        #expect(report(m)?.good.map(\.path) == [comfy] && fm.fileExists(atPath: comfy), "\(String(describing: report(m)))")
        m.stage = nil; m.mode = .live
        m.run(job)
        try await wait("find live") { report(m) != nil }
        #expect(report(m)?.good.map(\.path) == [comfy], "\(String(describing: report(m)))")
        #expect(!fm.fileExists(atPath: comfy) && fm.fileExists(atPath: home + "/.Trash/ComfyUI/models/sd.safetensors") && fm.fileExists(atPath: support + "/state.db"))
        #expect(m.foundItems.map(\.path) == [support])
        try shot(StageSheet(), m, "13-bericht-suche", sheet)
    }
}

/// Which ticked items go, and which wait, when an app is part of the same job.
@MainActor @Suite struct FoundSortTests {
    private func plan(running: Bool = false, refusal: String? = nil) -> UninstallPlan {
        UninstallPlan(appPath: "/h/Applications/SD/Bee.app", name: "Bee", entries: [
            .init(kind: .app, path: "/h/Applications/SD/Bee.app", bytes: 1), .init(kind: .leftover, path: "/h/Library/Caches/bee", bytes: 1),
            .init(kind: .personal, path: "/h/Library/Application Support/Bee", bytes: 1)], running: running, refusal: refusal, identity: "i")
    }
    private func item(_ p: String) -> FoundItem { FoundItem(path: p, kind: .folder, bytes: 1) }

    @Test func splits() {
        let personal = item("/h/Library/Application Support/Bee"), cache = item("/h/Library/Caches/bee/x"), parent = item("/h/Applications/SD"), other = item("/h/DEV/Bee")
        let all = [personal, cache, parent, other]
        let ok = AppModel.sort(all, with: [plan()])
        #expect(ok.go == [personal, other] && ok.held.map(\.id) == [parent.path], "the cache goes with the app")
        for p in [plan(running: true), plan(refusal: "nein")] {
            let s = AppModel.sort(all, with: [p])
            #expect(s.go == [other] && s.held.count == 3, "an app that stays keeps its data")
        }
    }
}
