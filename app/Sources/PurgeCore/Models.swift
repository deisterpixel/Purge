import Foundation

public enum ItemSource: String, Sendable { case clean, project, installer, trash }

/// One thing Mole would remove. `path` is the exact path and the identity.
public struct CleanItem: Identifiable, Equatable, Sendable {
    public let source: ItemSource
    public let section: String
    public let path: String
    public let bytes: Int64
    public let sizeKnown: Bool
    /// Opaque identity from the scan. The engine refuses the item if it changed.
    public let identity: String
    /// Set when Purge lists the item but must not delete it itself.
    public let blocked: String?
    public let note: String
    public var id: String { path }

    public init(source: ItemSource, section: String, path: String, bytes: Int64, sizeKnown: Bool = true,
                identity: String = "", blocked: String? = nil, note: String = "") {
        self.source = source; self.section = section; self.path = path; self.bytes = bytes
        self.sizeKnown = sizeKnown; self.identity = identity; self.blocked = blocked; self.note = note
    }
}

public struct CategoryInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let why: String
    public let symbol: String
    public let command: String
    /// Only rebuildable data and leftovers start ticked, never the user's own files.
    public let preselected: Bool

    public var source: ItemSource {
        switch id { case "proj": .project; case "dmg": .installer; case "trash": .trash; default: .clean }
    }

    public static let all: [CategoryInfo] = [
        .init(id: "apps", title: "App-Zwischenspeicher", why: "Daten, die Apps bei Bedarf neu laden", symbol: "shippingbox", command: "mo clean", preselected: true),
        .init(id: "web", title: "Browser-Caches", why: "Lesezeichen und Passwörter bleiben erhalten", symbol: "globe", command: "mo clean", preselected: true),
        .init(id: "dev", title: "Entwickler-Caches", why: "Werkzeuge laden oder bauen sie neu", symbol: "chevron.left.forwardslash.chevron.right", command: "mo clean", preselected: true),
        .init(id: "logs", title: "Protokolle und temporäre Dateien", why: "Alte Fehlerberichte und Zwischenstände", symbol: "doc.text", command: "mo clean", preselected: true),
        .init(id: "left", title: "Reste gelöschter Apps", why: "Mole findet die zugehörige App nicht mehr", symbol: "xmark.square", command: "mo clean", preselected: false),
        .init(id: "proj", title: "Projekt-Abhängigkeiten", why: "node_modules und Builds in deinen Projekten", symbol: "folder", command: "mo purge", preselected: false),
        .init(id: "dmg", title: "Installationsdateien", why: "DMG- und PKG-Dateien, zum Beispiel aus Downloads", symbol: "arrow.down.to.line", command: "mo installer", preselected: false),
        .init(id: "trash", title: "Papierkorb", why: "Alles, was du bereits weggeworfen hast", symbol: "trash", command: "mo clean", preselected: false),
        .init(id: "other", title: "Weitere Funde", why: "Gerätedateien, Backups und Sonstiges", symbol: "externaldrive", command: "mo clean", preselected: false),
    ]

    public static func id(for item: CleanItem, home: String = NSHomeDirectory()) -> String {
        switch item.source {
        case .project: return "proj"
        case .installer: return "dmg"
        case .trash: return "trash"
        case .clean: break
        }
        // Loose files in the home folder, such as ~/.lesshst, can hold a history.
        if (item.path as NSString).deletingLastPathComponent == home { return "other" }
        if item.path == home + "/.Trash" || item.path.hasPrefix(home + "/.Trash/") { return "trash" }
        switch item.section {
        case "Browsers": return "web"
        case "Developer tools": return "dev"
        case "App leftovers": return "left"
        case "App caches", "Cloud & Office", "Apps & utilities", "Virtualization", "Application Support": return "apps"
        case "User essentials":
            let p = item.path
            if p.contains("/Library/Logs") || p.contains("/DiagnosticReports") || p.contains("/tmp") || p.hasSuffix(".log") { return "logs" }
            // Unknown user files stay unticked until the user has looked.
            return p.hasPrefix(home + "/Library/Caches/") || p.contains("/Caches/") ? "apps" : "other"
        default: return "other"
        }
    }
}

public struct Category: Identifiable, Equatable, Sendable {
    public let info: CategoryInfo
    public let items: [CleanItem]
    public var id: String { info.id }
    public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    public var deletable: [CleanItem] { items.filter { $0.blocked == nil } }

    public static func build(_ items: [CleanItem], home: String = NSHomeDirectory()) -> [Category] {
        let grouped = Dictionary(grouping: withoutNested(items)) { CategoryInfo.id(for: $0, home: home) }
        return CategoryInfo.all.map { info in
            Category(info: info, items: (grouped[info.id] ?? []).sorted { ($0.bytes, $1.path) > ($1.bytes, $0.path) })
        }
    }

    /// Drops rows that lie inside another row, so nothing counts twice and an
    /// unticked child can never disappear together with a ticked parent.
    /// A parent that holds a blocked row is itself blocked.
    public static func withoutNested(_ items: [CleanItem]) -> [CleanItem] {
        var byPath: [String: CleanItem] = [:]
        for i in items {
            // The same path twice: the blocked verdict wins.
            if let old = byPath[i.path], old.blocked != nil || i.blocked == nil { continue }
            byPath[i.path] = i
        }
        func ancestor(of path: String) -> String? {
            var p = path[...], top: String?
            while let slash = p.lastIndex(of: "/"), slash > p.startIndex {
                p = p[..<slash]
                if byPath[String(p)] != nil { top = String(p) }
            }
            return top
        }
        var holdsBlocked = Set<String>(), keep: [CleanItem] = []
        for i in byPath.values {
            if let top = ancestor(of: i.path) { if i.blocked != nil { holdsBlocked.insert(top) } } else { keep.append(i) }
        }
        return keep.map { i in
            guard i.blocked == nil, holdsBlocked.contains(i.path) else { return i }
            return CleanItem(source: i.source, section: i.section, path: i.path, bytes: i.bytes, sizeKnown: i.sizeKnown,
                             identity: i.identity, blocked: "Enthält Dateien, die Mole behält", note: i.note)
        }.sorted { $0.path < $1.path }
    }
}

public struct InstalledApp: Identifiable, Equatable, Sendable {
    public let path: String
    public let name: String
    public let bundleID: String
    public let source: String
    public let caskName: String
    public let bytes: Int64
    public let lastUsed: Date?
    public let added: Date?
    public var id: String { path }

    public init(path: String, name: String, bundleID: String, source: String, caskName: String = "", bytes: Int64, lastUsed: Date?, added: Date? = nil) {
        self.path = path; self.name = name; self.bundleID = bundleID; self.source = source
        self.caskName = caskName; self.bytes = bytes; self.lastUsed = lastUsed; self.added = added
    }

    /// Spotlight has no date for some apps that are in use. "Unknown" therefore
    /// counts as unused only when the app was also added long ago.
    public func unused(months: Int, now: Date = Date()) -> Bool {
        guard let limit = Calendar.current.date(byAdding: .month, value: -months, to: now) else { return false }
        if let lastUsed { return lastUsed < limit }
        if let added { return added < limit }
        return false
    }
}

public struct UninstallPlan: Identifiable, Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public enum Kind: String, Sendable { case app, leftover, personal, kept, system }
        public let kind: Kind
        public let path: String
        public let bytes: Int64
        /// Device, inode and time at plan time; the engine refuses a changed entry.
        public let identity: String
        public init(kind: Kind, path: String, bytes: Int64, identity: String = "") {
            self.kind = kind; self.path = path; self.bytes = bytes; self.identity = identity
        }
    }
    public let appPath: String
    public let name: String
    public var entries: [Entry]
    public var running: Bool
    public var refusal: String?
    /// Opaque identity of the bundle at plan time; the engine compares it again.
    public let identity: String
    public let note: String
    public var id: String { appPath }
    public var removed: [Entry] { entries.filter { $0.kind == .app || $0.kind == .leftover } }
    public var bytes: Int64 { refusal == nil ? removed.reduce(0) { $0 + $1.bytes } : 0 }
    public init(appPath: String, name: String, entries: [Entry] = [], running: Bool = false, refusal: String? = nil,
                identity: String = "", note: String = "") {
        self.identity = identity; self.note = note
        self.appPath = appPath; self.name = name; self.entries = entries; self.running = running; self.refusal = refusal
    }
}

public struct RemovalResult: Identifiable, Equatable, Sendable {
    public enum Status: String, Sendable { case removed, would, skipped, failed }
    public let path: String
    public let status: Status
    public let bytes: Int64
    public let reason: String
    public var id: String { path }
    public init(path: String, status: Status, bytes: Int64, reason: String = "") {
        self.path = path; self.status = status; self.bytes = bytes; self.reason = reason
    }
}

extension RemovalResult {
    /// After a stop or a crash the engine may not have reported everything. Look
    /// at the disk instead of guessing, so nothing that is gone goes unmentioned.
    public static func completed(_ results: [RemovalResult], confirmed: [(path: String, bytes: Int64)]) -> [RemovalResult] {
        let known = Set(results.map(\.path))
        return results + confirmed.filter { !known.contains($0.path) }.map { e in
            var st = stat()
            if lstat(e.path, &st) != 0, errno == ENOENT {
                return RemovalResult(path: e.path, status: .removed, bytes: e.bytes, reason: "Liegt nicht mehr dort, vom Kern nicht mehr bestätigt")
            }
            return RemovalResult(path: e.path, status: .skipped, bytes: 0, reason: "Nicht mehr bearbeitet")
        }
    }
}

extension CleanItem {
    /// Drops everything that was removed, including rows hidden inside a removed folder.
    public static func without(_ gone: Set<String>, in items: [CleanItem]) -> [CleanItem] {
        items.filter { i in
            var p = i.path[...]
            while true {
                if gone.contains(String(p)) { return false }
                guard let slash = p.lastIndex(of: "/"), slash > p.startIndex else { return true }
                p = p[..<slash]
            }
        }
    }
}

public struct HistoryEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let when: Date
    public let command: String
    public let what: String
    public let bytes: Int64
    public init(id: String, when: Date, command: String, what: String, bytes: Int64) {
        self.id = id; self.when = when; self.command = command; self.what = what; self.bytes = bytes
    }
}
