import AppKit
import Observation
import PurgeCore
import SwiftUI

enum Area: String, CaseIterable, Identifiable {
    case clean, apps, map, log
    var id: String { rawValue }
    var title: String {
        switch self { case .clean: "Aufräumen"; case .apps: "Ungenutzte Apps"; case .map: "Speicher ansehen"; case .log: "Verlauf" }
    }
    var symbol: String {
        switch self { case .clean: "sparkles"; case .apps: "square.grid.2x2"; case .map: "chart.pie"; case .log: "clock" }
    }
}

/// What a confirmation dialog is about. It holds the exact entries, so the run
/// cannot drift from what was on screen.
enum Job {
    case clean([CleanItem])
    case uninstall([UninstallPlan])
    case trash([BigFile])

    var confirmed: [(path: String, bytes: Int64)] {
        switch self {
        case .clean(let l): l.map { ($0.path, $0.bytes) }
        case .uninstall(let p): p.filter { $0.refusal == nil }.flatMap { $0.removed.map { ($0.path, $0.bytes) } }
        case .trash(let f): f.map { ($0.path, $0.bytes) }
        }
    }
}

struct Report {
    var mode: RunMode
    var toTrash: Bool
    var results: [RemovalResult] = []
    var freeBefore: Int64 = 0
    var freeAfter: Int64 = 0
    var error: String?
    var cancelled = false
    var good: [RemovalResult] { results.filter { $0.status == .removed || $0.status == .would } }
    var bad: [RemovalResult] { results.filter { $0.status == .skipped || $0.status == .failed } }
    var bytes: Int64 { good.reduce(0) { $0 + $1.bytes } }
}

enum Stage {
    case confirm(Job)
    case planning
    case running(title: String, done: Int, total: Int)
    case report(Report)
}

@MainActor @Observable
final class AppModel {
    let engine: Engine?
    var area: Area = .clean
    /// Always starts in preview; live mode is never remembered.
    var mode: RunMode = .preview
    var space: VolumeSpace? = VolumeSpace.current()
    var stage: Stage?
    var progressText = ""

    var items: [CleanItem] = []
    var categories: [PurgeCore.Category] = []
    var selected: Set<String> = []
    var expanded: Set<String> = []
    var scanning = false
    var scannedAt: Date?
    var scanNotes: [String] = []
    /// Sources whose last search did not finish. Their empty rows are not "clean".
    var unfinished: Set<ItemSource> = []

    var apps: [InstalledApp] = []
    var appsLoading = false
    var appsLoaded = false
    var appsError: String?
    var appSelection: Set<String> = []
    var query = ""
    var onlyUnused = true

    var scan: DiskScanResult?
    /// Where the map is: a folder, or the small entries of one (level above 0).
    struct Place: Equatable {
        let node: DiskNode
        var level = 0
        static func == (a: Place, b: Place) -> Bool { a.node === b.node && a.level == b.level }
        var id: String { "\(node.path)#\(level)" }
    }
    var trail: [Place] = []
    var folder: DiskNode? {
        get { trail.last?.node }
        set { trail = newValue.map { [Place(node: $0)] } ?? [] }
    }
    var slice: MapSlice? { trail.last.map { MapSlice(of: $0.node, level: $0.level) } }
    func openFolder(_ n: DiskNode) { if n.isDirectory, !n.children.isEmpty { trail.append(Place(node: n)) } }
    func openRest() { if let p = trail.last, (slice?.hidden ?? 0) > 0 { trail.append(Place(node: p.node, level: p.level + 1)) } }
    func goBack() { if trail.count > 1 { trail.removeLast() } }
    var mapping = false
    var mapFiles = 0 { didSet { mapTick = Date() } }
    var mapTick = Date()
    var mapError: String?
    var fileSelection: Set<String> = []
    var hiddenFiles: Set<String> = []
    var mapVersion = 0

    var history: [HistoryEntry] = []
    var historyError: String?
    var hasFullDiskAccess = AppModel.checkFullDiskAccess()

    private var job: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var mapTask: Task<Void, Never>?

    init(engine: Engine?) { self.engine = engine }

    static var coreVersion = Bundle.main.object(forInfoDictionaryKey: "PurgeCoreVersion") as? String ?? ""

    static func bundledEngine() -> Engine? {
        let env = ProcessInfo.processInfo.environment
        #if DEBUG
        if let p = env["PURGE_ENGINE"] { return Engine(client: EngineClient(script: URL(fileURLWithPath: p))) }
        #endif
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("engine/app/engine/purge-engine.sh"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return Engine(client: EngineClient(script: url))
    }

    /// The TCC database is readable only with Full Disk Access. Opening it never prompts.
    static func checkFullDiskAccess() -> Bool {
        let fd = open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { close(fd); return true }
        return false
    }

    func refreshSystem() {
        space = VolumeSpace.current()
        hasFullDiskAccess = Self.checkFullDiskAccess()
    }

    // MARK: Clean

    var total: Int64 { categories.reduce(0) { $0 + $1.bytes } }
    var reclaimable: Int64 { categories.flatMap(\.deletable).reduce(0) { $0 + $1.bytes } }
    var picked: [CleanItem] { categories.flatMap(\.deletable).filter { selected.contains($0.id) } }
    var pickedBytes: Int64 { picked.reduce(0) { $0 + $1.bytes } }

    func startScan() {
        guard let engine, !scanning else { return }
        scanning = true; scanNotes = []; items = []; categories = []; selected = []; progressText = "Suche beginnt"
        unfinished = [.clean, .trash, .installer, .project]
        scanTask = Task {
            let tell: Engine.Progress = { t in Task { @MainActor in self.progressText = t } }
            // One after the other: parallel scans would fight for the same disk and process checks.
            for (source, name) in [(ItemSource.clean, "Caches und Reste"), (.trash, "Papierkorb"), (.installer, "Installationsdateien"), (.project, "Projekte")] {
                if Task.isCancelled { break }
                progressText = name
                do {
                    let r = try await engine.scan(source, progress: tell)
                    items += r.items
                    scanNotes += r.notes
                    if !(source == .trash && !hasFullDiskAccess) { unfinished.remove(source) }
                } catch is CancellationError {
                    break
                } catch { scanNotes.append("\(name): \(error.localizedDescription)") }
                rebuild(preselect: true)
            }
            if Task.isCancelled { scanNotes.append("Suche abgebrochen. Die Liste ist unvollständig.") }
            scanning = false; scannedAt = Date(); refreshSystem()
        }
    }

    func cancelScan() { scanTask?.cancel() }

    func rebuild(preselect: Bool) {
        let known = Set(categories.flatMap(\.items).map(\.id))
        categories = PurgeCore.Category.build(items)
        let now = categories.flatMap(\.deletable)
        if preselect {
            for c in categories where c.info.preselected {
                for i in c.deletable where !known.contains(i.id) { selected.insert(i.id) }
            }
        }
        selected.formIntersection(now.map(\.id))
    }

    func isOn(_ c: PurgeCore.Category) -> (all: Bool, some: Bool) {
        let d = c.deletable
        let n = d.count { selected.contains($0.id) }
        return (!d.isEmpty && n == d.count, n > 0 && n < d.count)
    }
    func set(_ c: PurgeCore.Category, _ on: Bool) {
        let ids = c.deletable.map(\.id)
        if on { selected.formUnion(ids) } else { selected.subtract(ids) }
    }

    // MARK: Apps

    func loadApps(force: Bool = false) {
        guard let engine, !appsLoading, force || !appsLoaded else { return }
        appsLoading = true; appsError = nil
        Task {
            do { apps = try await engine.apps { _ in }; appsLoaded = true } catch { appsError = error.localizedDescription }
            appSelection.formIntersection(apps.map(\.id))
            appsLoading = false
        }
    }
    var shownApps: [InstalledApp] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return apps.filter { (!onlyUnused || $0.unused(months: 6)) && (q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || $0.bundleID.localizedCaseInsensitiveContains(q)) }
            .sorted { $0.bytes > $1.bytes }
    }
    /// Only visible rows count: a hidden tick must never remove an app.
    var pickedApps: [InstalledApp] { shownApps.filter { appSelection.contains($0.id) } }

    func planUninstall() {
        guard let engine, !pickedApps.isEmpty else { return }
        let list = pickedApps
        stage = .planning; progressText = "Zugehörige Dateien werden gesucht"
        job = Task {
            do {
                let plans = Self.markRunning(try await engine.uninstallPlans(list) { t in Task { @MainActor in self.progressText = t } })
                guard !Task.isCancelled else { stage = nil; return }

                stage = plans.isEmpty ? .report(Report(mode: mode, toTrash: true, error: "Mole hat für diese Auswahl keinen Plan erstellt.")) : .confirm(.uninstall(plans))
            } catch is CancellationError { stage = nil } catch {
                stage = .report(Report(mode: mode, toTrash: true, error: error.localizedDescription))
            }
        }
    }

    /// Mole misses apps with a shared runtime such as Electron, so ask macOS too.
    private static func markRunning(_ plans: [UninstallPlan]) -> [UninstallPlan] {
        let open = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.resolvingSymlinksInPath().path })
        return plans.map { p in
            var p = p
            if open.contains(URL(fileURLWithPath: p.appPath).resolvingSymlinksInPath().path) { p.running = true }
            return p
        }
    }

    // MARK: Map

    func startMap() {
        guard !mapping else { return }
        mapping = true; mapFiles = 0; mapError = nil
        let home = NSHomeDirectory()
        mapTask = Task {
            let r = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) { [flag = CancelFlag.shared(new: true)] in
                    DiskScanner.scan(root: home, isCancelled: { flag.isSet }) { n, _ in Task { @MainActor in self.mapFiles = n } }
                }.value
            } onCancel: { CancelFlag.shared(new: false).set() }
            if let r { scan = r; folder = r.root; fileSelection = []; hiddenFiles = []; mapVersion += 1 } else if !Task.isCancelled { mapError = "Dein Benutzerordner konnte nicht gelesen werden." }
            mapping = false
        }
    }
    func cancelMap() { mapTask?.cancel() }
    /// The largest files of the place on screen. Only these can be picked, so a
    /// tick in another folder never joins a removal unseen.
    var bigFiles: [BigFile] {
        guard let p = trail.last else { return [] }
        let base = p.node.path + "/", level = p.level
        let inside = level > 0 ? Set((slice?.entries ?? []).map(\.name)) : []
        return Array((scan?.biggest ?? []).lazy.filter { f in
            f.path.hasPrefix(base) && !self.hiddenFiles.contains(f.id)
                && (level == 0 || inside.contains(String(f.path.dropFirst(base.count).prefix { $0 != "/" })))
        }.prefix(20))
    }
    var pickedFiles: [BigFile] { bigFiles.filter { fileSelection.contains($0.id) } }

    // MARK: History

    func loadHistory() {
        guard let engine else { return }
        Task { do { history = try await engine.history(); historyError = nil } catch { historyError = error.localizedDescription } }
    }

    // MARK: Run

    func run(_ jobToRun: Job) {
        guard let engine else { return }
        let mode = self.mode
        let count: Int, toTrash: Bool
        switch jobToRun {
        case .clean(let l): count = l.count; toTrash = false
        case .uninstall(let p): count = p.filter { $0.refusal == nil && !$0.running }.reduce(0) { $0 + $1.removed.count }; toTrash = true
        case .trash(let f): count = f.count; toTrash = true
        }
        var report = Report(mode: mode, toTrash: toTrash, freeBefore: VolumeSpace.current()?.free ?? 0)
        let title = mode == .preview ? "Vorschau läuft" : toTrash ? "Wird in den Papierkorb gelegt" : "Wird aufgeräumt"
        progressText = "Jede Datei wird noch einmal geprüft"
        stage = .running(title: title, done: 0, total: count)
        let box = ResultBox()
        job = Task {
            let tell: Engine.Progress = { t in Task { @MainActor in self.progressText = t } }
            let got: @Sendable (RemovalResult) -> Void = { r in
                let n = box.add(r)
                Task { @MainActor in
                    if case .running(let t, let d, let c) = self.stage, n > d { self.stage = .running(title: t, done: n, total: c) }
                }
            }
            do {
                switch jobToRun {
                case .clean(let list):
                    for s in [ItemSource.clean, .installer, .project, .trash] {
                        try await engine.remove(list, source: s, mode: mode, progress: tell, onResult: got)
                    }
                case .uninstall(let plans): try await engine.uninstall(Self.markRunning(plans), mode: mode, progress: tell, onResult: got)
                case .trash(let files): try await engine.trash(files, mode: mode, onResult: got)
                }
            } catch is CancellationError { report.cancelled = true } catch { report.error = error.localizedDescription }
            report.results = box.all
            if mode == .live, report.cancelled || report.error != nil {
                report.results = RemovalResult.completed(report.results, confirmed: jobToRun.confirmed)
            }
            report.freeAfter = VolumeSpace.current()?.free ?? report.freeBefore
            if mode == .live { settle(jobToRun, report) }
            refreshSystem()
            stage = .report(report)
        }
    }

    /// Drops only what the engine confirmed as removed from the lists on screen.
    private func settle(_ j: Job, _ report: Report) {
        let gone = Set(report.results.filter { $0.status == .removed }.map(\.path))
        switch j {
        case .clean:
            items = CleanItem.without(gone, in: items)
            rebuild(preselect: false)
        case .uninstall:
            apps.removeAll { gone.contains($0.path) }
            appSelection.subtract(gone)
        case .trash(let files):
            hiddenFiles.formUnion(gone); fileSelection.subtract(gone)
            if let root = scan?.root { for f in files where gone.contains(f.path) { DiskScanner.moveToTrash(path: f.path, bytes: f.bytes, in: root) } }
            mapVersion += 1
        }
        loadHistory()
    }

    func cancelJob() { job?.cancel() }

    func openTrash() { NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")) }
    func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}

final class ResultBox: @unchecked Sendable {
    private let lock = NSLock(); private var list: [RemovalResult] = []
    func add(_ r: RemovalResult) -> Int { lock.lock(); defer { lock.unlock() }; list.append(r); return list.count }
    var all: [RemovalResult] { lock.lock(); defer { lock.unlock() }; return list }
}

final class CancelFlag: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current = CancelFlag()
    private var value = false
    static func shared(new: Bool) -> CancelFlag { lock.lock(); defer { lock.unlock() }; if new { current = CancelFlag() }; return current }
    func set() { Self.lock.lock(); value = true; Self.lock.unlock() }
    var isSet: Bool { Self.lock.lock(); defer { Self.lock.unlock() }; return value }
}
