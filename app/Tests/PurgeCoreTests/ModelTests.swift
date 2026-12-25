import Foundation
import Testing
@testable import PurgeCore

@Suite struct ModelTests {
    private func item(_ p: String, _ b: Int64 = 10, section: String = "App caches", blocked: String? = nil) -> CleanItem {
        CleanItem(source: .clean, section: section, path: p, bytes: b, blocked: blocked)
    }
    @Test func nestedRowsFoldIntoTheParent() {
        let r = Category.withoutNested([item("/h/a/b"), item("/h/a", 50), item("/h/ab", 5), item("/h/a/b/c")])
        #expect(r.map(\.path) == ["/h/a", "/h/ab"])
    }
    @Test func parentOfABlockedRowIsBlocked() {
        let r = Category.withoutNested([item("/h/a"), item("/h/a/x/y", blocked: "nein")])
        #expect(r.count == 1 && r[0].blocked != nil)
    }
    @Test func blockedWinsOverDuplicate() {
        for list in [[item("/h/a"), item("/h/a", blocked: "nein")], [item("/h/a", blocked: "nein"), item("/h/a")]] {
            #expect(Category.withoutNested(list).first?.blocked == "nein")
        }
    }
    @Test func userFilesAreNeverPreselected() {
        let own = ["proj", "dmg", "trash", "left", "other"]
        #expect(CategoryInfo.all.filter { own.contains($0.id) }.allSatisfy { !$0.preselected })
        #expect(CategoryInfo.id(for: item("/h/.Trash/x", section: "User essentials"), home: "/h") == "trash")
        #expect(CategoryInfo.id(for: item("/h/Downloads/x", section: "User essentials"), home: "/h") == "other")
        #expect(CategoryInfo.id(for: item("/h/x", section: "Etwas Neues"), home: "/h") == "other")
        #expect(CategoryInfo.id(for: item("/h/.lesshst", section: "Apps & utilities"), home: "/h") == "other")
    }
    @Test func removedFolderTakesItsHiddenRowsAlong() {
        let left = CleanItem.without(["/h/dist"], in: [item("/h/dist"), item("/h/dist/a/.DS_Store"), item("/h/dist2")])
        #expect(left.map(\.path) == ["/h/dist2"])
    }
    @Test func stoppedRunReportsWhatIsGone() {
        let done = RemovalResult(path: "/usr/bin", status: .removed, bytes: 1)
        let r = RemovalResult.completed([done], confirmed: [("/usr/bin", 1), ("/usr/lib", 2), ("/gibt/es/nicht", 3)])
        #expect(r.map(\.status) == [.removed, .skipped, .removed] && r[2].bytes == 3)
    }
    @Test func unknownLastUseIsNotUnused() {
        let now = Date()
        func app(_ used: Date?, _ added: Date?) -> InstalledApp { InstalledApp(path: "/A.app", name: "A", bundleID: "a", source: "Web", bytes: 1, lastUsed: used, added: added) }
        let old = now.addingTimeInterval(-300 * 86400), fresh = now.addingTimeInterval(-86400)
        #expect(app(old, old).unused(months: 6, now: now))
        #expect(!app(fresh, old).unused(months: 6, now: now))
        #expect(!app(nil, nil).unused(months: 6, now: now))
        #expect(!app(nil, fresh).unused(months: 6, now: now))
        #expect(app(nil, old).unused(months: 6, now: now))
    }
}
