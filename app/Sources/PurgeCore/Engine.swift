import CoreServices
import Foundation

/// Typed calls into the Mole core. Every removal takes the exact entries the
/// user saw; the engine checks each one again and refuses anything that changed.
public final class Engine: Sendable {
    public let client: EngineClient
    public init(client: EngineClient) { self.client = client }

    private final class Collector<T>: @unchecked Sendable {
        private let lock = NSLock(); private var list: [T] = []
        func add(_ x: T) { lock.lock(); list.append(x); lock.unlock() }
        func change(_ f: (inout [T]) -> Void) { lock.lock(); f(&list); lock.unlock() }
        var all: [T] { lock.lock(); defer { lock.unlock() }; return list }
    }
    public typealias Progress = @Sendable (String) -> Void

    public func scan(_ source: ItemSource, progress: @escaping Progress) async throws -> (items: [CleanItem], notes: [String]) {
        let items = Collector<CleanItem>(), notes = Collector<String>()
        try await client.run("scan-" + Self.verb(source)) { r in
            switch r.type {
            case "progress": progress(r[0])
            case "note": notes.add(r[0])
            case "item" where r.fields.count == 8 && r[2].hasPrefix("/"):
                items.add(CleanItem(source: ItemSource(rawValue: r[0]) ?? source, section: r[1], path: r[2], bytes: max(0, Int64(r[3]) ?? 0),
                                    sizeKnown: r[4] == "1", identity: r[5],
                                    blocked: r[5].isEmpty && r[6].isEmpty ? "Konnte nicht eindeutig erkannt werden" : r[6].isEmpty ? nil : r[6], note: r[7]))
            default: break
            }
        }
        return (items.all, notes.all)
    }

    public func remove(_ items: [CleanItem], source: ItemSource, mode: RunMode, progress: @escaping Progress,
                       onResult: @escaping @Sendable (RemovalResult) -> Void) async throws {
        let ok = items.filter { $0.blocked == nil && $0.source == source && !$0.identity.isEmpty }
        guard !ok.isEmpty else { return }
        try await client.run("remove-" + Self.verb(source), mode: mode, request: ok.flatMap { [$0.path, $0.identity] }) {
            Self.forward($0, progress, onResult)
        }
    }

    public func apps(progress: @escaping Progress) async throws -> [InstalledApp] {
        let apps = Collector<InstalledApp>()
        try await client.run("list-apps") { r in
            if r.type == "progress" { progress(r[0]) }
            guard r.type == "app", r.fields.count == 6, r[0].hasPrefix("/") else { return }
            let used = Self.spotlightDates(r[0])
            apps.add(InstalledApp(path: r[0], name: r[1], bundleID: r[2], source: r[3], caskName: r[4], bytes: max(0, Int64(r[5]) ?? 0),
                                  lastUsed: used.last, added: used.added))
        }
        return apps.all
    }

    public func uninstallPlans(_ apps: [InstalledApp], progress: @escaping Progress) async throws -> [UninstallPlan] {
        let plans = Collector<UninstallPlan>()
        try await client.run("plan-uninstall", request: apps.map(\.path)) { r in
            switch r.type {
            case "progress": progress(r[0])
            case "plan" where r.fields.count == 6:
                plans.add(UninstallPlan(appPath: r[0], name: r[1], running: r[2] == "1", refusal: r[3].isEmpty ? nil : r[3],
                                        identity: r[4], note: r[5]))
            case "entry" where r.fields.count == 5:
                guard let kind = UninstallPlan.Entry.Kind(rawValue: r[1]) else { return }
                plans.change { list in
                    guard let i = list.firstIndex(where: { $0.appPath == r[0] }) else { return }
                    list[i].entries.append(.init(kind: kind, path: r[2], bytes: max(0, Int64(r[3]) ?? 0), identity: r[4]))
                }
            default: break
            }
        }
        return plans.all
    }

    public func uninstall(_ plans: [UninstallPlan], mode: RunMode, progress: @escaping Progress,
                          onResult: @escaping @Sendable (RemovalResult) -> Void) async throws {
        let ok = plans.filter { $0.refusal == nil && !$0.running && !$0.identity.isEmpty }
        for p in plans where p.refusal == nil && !ok.contains(p) {
            p.removed.forEach { onResult(RemovalResult(path: $0.path, status: .skipped, bytes: 0, reason: p.running ? "Die App läuft noch" : "Konnte nicht eindeutig erkannt werden")) }
        }
        guard !ok.isEmpty else { return }
        let request = ok.flatMap { p in ["app", p.appPath, p.identity] + p.removed.flatMap { ["entry", $0.path, $0.identity.isEmpty ? "none" : $0.identity] } }
        try await client.run("uninstall", mode: mode, request: request) { Self.forward($0, progress, onResult) }
    }

    public func trash(_ files: [BigFile], mode: RunMode, onResult: @escaping @Sendable (RemovalResult) -> Void) async throws {
        try await client.run("trash", mode: mode, request: files.flatMap { [$0.path, "\($0.device):\($0.inode):\(Int(floor($0.modified.timeIntervalSince1970)))"] }) {
            Self.forward($0, { _ in }, onResult)
        }
    }

    /// Folders and files from the name search. The engine applies its own, stricter gates.
    public func trashFound(_ items: [FoundItem], mode: RunMode, progress: @escaping Progress, onResult: @escaping @Sendable (RemovalResult) -> Void) async throws {
        guard !items.isEmpty else { return }
        try await client.run("trash-found", mode: mode, request: items.flatMap { [$0.path, $0.identity] }) { Self.forward($0, progress, onResult) }
    }

    public func history() async throws -> [HistoryEntry] {
        let list = Collector<HistoryEntry>(), json = Collector<String>()
        try await client.run("history") { r in
            if r.type == "json" { json.add(r[0]) }
        }
        try Self.parseHistory(Data(json.all.joined().utf8)).forEach(list.add)
        return list.all.sorted { $0.when > $1.when }
    }

    /// Mole's own `history --json`. Dry runs are not history and are left out.
    static func parseHistory(_ json: Data) throws -> [HistoryEntry] {
        struct Root: Decodable { let sessions: [Session] }
        struct Session: Decodable { let command: String; let run_id: String?; let started_at: String; let items: Int?; let size: String?; let actions: [String: Int]? }
        guard let root = try? JSONDecoder().decode(Root.self, from: json) else { throw EngineFailure("Der Verlauf ist nicht lesbar.") }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return root.sessions.enumerated().compactMap { i, s in
            let n = max(s.items ?? 0, (s.actions?["removed"] ?? 0) + (s.actions?["trashed"] ?? 0))
            guard !s.command.hasSuffix("-dry-run"), n > 0, let when = f.date(from: s.started_at) else { return nil }
            return HistoryEntry(id: "\(s.run_id ?? "")#\(i)", when: when, command: "mo " + s.command,
                                what: Format.plural(n, "Eintrag", "Einträge"), bytes: bytes(fromMole: s.size ?? ""))
        }
    }

    /// "15.2MB" as Mole prints it (decimal units, English point).
    static func bytes(fromMole s: String) -> Int64 {
        let number = s.prefix { $0.isNumber || $0 == "." }
        guard let v = Double(number) else { return 0 }
        let unit: Double = switch s.dropFirst(number.count).trimmingCharacters(in: .whitespaces).uppercased().first {
        case "K": 1e3
        case "M": 1e6
        case "G": 1e9
        case "T": 1e12
        default: 1
        }
        return Int64(v * unit)
    }

    private static func verb(_ s: ItemSource) -> String {
        switch s { case .clean: "clean"; case .trash: "trashcan"; case .project: "purge"; case .installer: "installer" }
    }

    private static func forward(_ r: EngineRecord, _ progress: Progress, _ onResult: (RemovalResult) -> Void) {
        if r.type == "progress" { progress(r[0]) }
        if r.type == "result", r.fields.count == 4, let s = RemovalResult.Status(rawValue: r[1]) {
            onResult(RemovalResult(path: r[0], status: s, bytes: max(0, Int64(r[2]) ?? 0), reason: r[3]))
        }
    }

    static func spotlightDates(_ path: String) -> (last: Date?, added: Date?) {
        guard let item = MDItemCreate(nil, path as CFString) else { return (nil, nil) }
        return (MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date, MDItemCopyAttribute(item, "kMDItemDateAdded" as CFString) as? Date)
    }
}
