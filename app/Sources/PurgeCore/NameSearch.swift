import Darwin
import Foundation

/// What to look for. Matching ignores case, accents, spaces and punctuation.
public struct NameQuery: Equatable, Sendable {
    public let text: String
    public let tokens: [String]
    /// Programs that also count, shown to the user.
    public let related: [String]
    /// Loose model files are worth a look, even without the name in them.
    public let findsModels: Bool
    public static let minimum = 3

    /// "Stable Diffusion" is a model. What people install is one of these.
    private static let programs: [(String, [String])] = [
        ("stablediffusion", ["ComfyUI", "AUTOMATIC1111", "SD WebUI", "InvokeAI", "Fooocus", "DiffusionBee", "Draw Things", "Stability Matrix", "SwarmUI"]),
        // Its default folder is called stable-diffusion-webui.
        ("automatic1111", ["Stable Diffusion WebUI"]), ("a1111", ["Stable Diffusion WebUI"]), ("sdwebui", ["Stable Diffusion WebUI"]),
    ]

    public init?(_ text: String) {
        let own = Self.normal(text)
        guard own.count >= Self.minimum else { return nil }
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        related = Self.programs.filter { own.contains($0.0) }.flatMap(\.1)
        findsModels = own.contains("stablediffusion")
        tokens = [own] + related.map(Self.normal)
    }

    static func normal(_ s: String) -> String {
        String(s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")).unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    public func matches(_ name: String) -> Bool {
        let whole = Self.normal(name)
        return tokens.contains { t in
            guard whole.contains(t) else { return false }
            // A short word inside a longer one is nearly always chance ("vlc" is fine, "art" in "Start" is not).
            if t.count > 4 || whole.hasPrefix(t) { return true }
            return name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { Self.normal(String($0)) == t }
        }
    }
}

public struct FoundItem: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case folder, file, app, model }
    public let path: String
    public let kind: Kind
    public let bytes: Int64
    public let fileCount: Int
    /// Newest change of any file in it.
    public let modified: Date
    /// device:inode:mtime@start of the search@number of entries; the engine refuses the item if it changed.
    public let identity: String
    public let notes: [String]
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public init(path: String, kind: Kind, bytes: Int64, fileCount: Int = 1, modified: Date = Date(), identity: String = "", notes: [String] = []) {
        self.path = path; self.kind = kind; self.bytes = bytes; self.fileCount = fileCount
        self.modified = modified; self.identity = identity; self.notes = notes
    }
}

public struct NameSearchResult: Sendable {
    public let items: [FoundItem]
    /// Matches beyond the limit, so the page can say that something is missing.
    public let more: Int
    /// Matching names that only point elsewhere: path and target. Purge does not follow them.
    public let pointers: [(path: String, target: String)]
    public let unreadable: Int
}

/// Read-only walk of the home folder for names. A matching folder counts as a
/// whole; nothing inside it is listed on its own.
public enum NameSearch {
    static let limit = 200
    static let looseFileMinimum: Int64 = 1_000_000
    static let modelMinimum: Int64 = 300_000_000
    static let foreignModel = "KI-Modell ohne passenden Namen. Kann zu einem anderen Programm gehören"
    static let modelTypes: Set<String> = ["safetensors", "ckpt"]

    /// Contents of other things. A name in there never stands for a program.
    private static let closedNames: Set<String> = ["node_modules", ".git", "site-packages", ".venv", "venv", "DerivedData", "PackageCache", ".Trash"]
    private static let closedTypes: Set<String> = ["app", "photoslibrary", "musiclibrary", "tvlibrary", "xcodeproj", "framework"]
    /// Package manager stores are "Aufräumen" material: a hole in them breaks installs.
    private static let closedPaths: Set<String> = [
        ".cache/uv", ".cache/pip", ".npm", ".pnpm-store", ".bun", ".cargo/registry", ".rustup", "go/pkg", ".gradle", ".m2", ".ssh", ".gnupg", ".aws", ".kube",
        "Library/Caches/pip", "Library/Caches/uv", "Library/Caches/Homebrew", "Library/pnpm", "Library/Caches/pnpm", "Library/Logs/mole",
        "Library/Accounts", "Library/Calendars", "Library/CloudStorage", "Library/Contacts", "Library/Cookies", "Library/Keychains", "Library/Mail",
        "Library/HomeKit", "Library/Reminders", "Library/IdentityServices", "Library/Passes", "Library/Sharing", "Library/Biome", "Library/PersonalizationPortrait",
        "Library/Finance", "Library/Trial", "Library/Preferences/ByHost", "Library/Application Support/MobileSync", "Library/Application Support/AddressBook",
        "Library/Application Support/CallHistoryDB", "Library/Application Support/CallHistoryTransactions", "Library/Application Support/Knowledge",
        "Library/Application Support/CloudDocs", "Library/Application Support/iCloud", ".claude", ".codex", ".gemini", ".grok",
        "Library/Messages", "Library/Mobile Documents", "Library/Photos", "Library/Safari", "Library/Suggestions", "Library/Metadata",
    ]
    /// Containers of other things: search inside, never offer them as a hit.
    private static let containers: Set<String> = [
        "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Sites", ".cache", ".config", ".local", ".local/bin", ".local/lib", ".local/share", ".local/state",
    ]

    private static func isContainer(_ rel: String) -> Bool {
        containers.contains(rel) || (rel.hasPrefix("Library/") && !rel.dropFirst(8).contains("/"))
    }
    private static func isSystem(_ rel: String, _ name: String) -> Bool {
        rel.hasPrefix("Library/") && (name.hasPrefix("com.apple.") || name.contains(".com.apple."))
    }

    public static func run(_ query: NameQuery, home: String = NSHomeDirectory(), now: Date = Date(),
                           isCancelled: @Sendable () -> Bool = { false },
                           progress: @Sendable (Int, String) -> Void = { _, _ in }) -> NameSearchResult? {
        guard let rootC = strdup(home) else { return nil }
        defer { free(rootC) }
        var argv: [UnsafeMutablePointer<CChar>?] = [rootC, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(fts) }
        let started = Int(now.timeIntervalSince1970)

        struct FileID: Hashable { let dev: Int32; let ino: UInt64 }
        /// The matching folder the walk is in right now.
        struct Open {
            let path: String, level: Int, kind: FoundItem.Kind, identity: String
            var bytes: Int64 = 0, files = 0, newest = 0, pictures = 0, links: [String] = []
            var isGit = false, entries = 1
            /// Offered only if a model turns up in it (Hugging Face cache).
            var onlyWithModel = false, hasModel = false
            var linked = Set<FileID>()
        }
        var open: Open?
        var pointers: [(path: String, target: String)] = []
        var found: [FoundItem] = []
        var unreadable = 0, seen = 0
        let pictureTypes: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "mp4", "webm"]

        func identity(_ st: stat) -> String { "\(st.st_dev):\(st.st_ino):\(st.st_mtimespec.tv_sec)@\(started)" }
        func close(_ o: Open) {
            if o.onlyWithModel, !o.hasModel || o.bytes < modelMinimum { return }
            let rel = String(o.path.dropFirst(home.count + 1))
            var notes: [String] = []
            if rel.hasPrefix("Library/"), !rel.hasPrefix("Library/Caches/"), !rel.hasPrefix("Library/Logs/") { notes.append("Kann persönliche Daten und Einstellungen enthalten") }
            if rel.hasPrefix("."), !rel.hasPrefix(".cache/") { notes.append("Kann Einstellungen und Anmeldungen enthalten") }
            if o.onlyWithModel { notes.append(foreignModel) }
            if o.pictures > 0 { notes.append("Enthält \(Format.plural(o.pictures, "erzeugtes Bild oder Video", "erzeugte Bilder oder Videos")) ") }
            if o.isGit { notes.append("Projekt mit Git-Verlauf. Eigene Änderungen wandern mit") }
            if let l = o.links.first { notes.append("Verweist auf \(Format.tilde(l, home: home))\(o.links.count > 1 ? " und \(Format.plural(o.links.count - 1, "weiteren Ort", "weitere Orte"))" : ""). Das wird damit nicht entfernt") }
            found.append(FoundItem(path: o.path, kind: o.kind, bytes: o.bytes, fileCount: o.files,
                                   modified: Date(timeIntervalSince1970: TimeInterval(o.newest > 0 ? o.newest : started)), identity: "\(o.identity)@\(o.entries)", notes: notes))
        }

        while let entry = fts_read(fts) {
            let e = entry.pointee
            seen += 1
            if seen % 2048 == 0 {
                if isCancelled() { return nil }
                progress(seen, String(cString: e.fts_path))
            }
            let level = Int(e.fts_level)
            switch Int32(e.fts_info) {
            case FTS_D:
                guard level > 0, let st = e.fts_statp?.pointee else { continue }
                let path = String(cString: e.fts_path), name = (path as NSString).lastPathComponent
                if let o = open {
                    open!.entries += 1
                    if name == ".git", !path.dropFirst(o.path.count).contains("/node_modules/"), !path.dropFirst(o.path.count).contains("/custom_nodes/") { open!.isGit = true }
                    continue
                }
                let rel = String(path.dropFirst(home.count + 1))
                if closedPaths.contains(rel) || closedNames.contains(name) || isSystem(rel, name) { fts_set(fts, entry, FTS_SKIP); continue }
                let type = (name as NSString).pathExtension.lowercased()
                if !isContainer(rel), type != "photoslibrary", type != "musiclibrary", type != "tvlibrary", query.matches(name) {
                    open = Open(path: path, level: level, kind: type == "app" ? .app : .folder, identity: identity(st))
                } else if query.findsModels, rel.hasPrefix(".cache/huggingface/hub/models--") {
                    open = Open(path: path, level: level, kind: .model, identity: identity(st), onlyWithModel: true)
                } else if closedTypes.contains(type) { fts_set(fts, entry, FTS_SKIP) }
            case FTS_DP, FTS_DNR:
                if Int32(e.fts_info) == FTS_DNR { unreadable += 1 }
                guard let o = open else { continue }
                if let st = e.fts_statp?.pointee { open!.bytes += Int64(st.st_blocks) * 512 }
                if level == o.level { close(open!); open = nil }
            case FTS_ERR, FTS_NS:
                unreadable += 1
            case FTS_DC, FTS_DOT:
                continue
            default:
                guard let st = e.fts_statp?.pointee else { continue }
                let size = Int64(st.st_blocks) * 512, regular = (st.st_mode & S_IFMT) == S_IFREG
                if let o = open {
                    let path = String(cString: e.fts_path), type = (path as NSString).pathExtension.lowercased()
                    if !path.hasSuffix("/.DS_Store") { open!.entries += 1 }
                    if st.st_nlink <= 1 || open!.linked.insert(FileID(dev: st.st_dev, ino: st.st_ino)).inserted { open!.bytes += size }
                    open!.files += 1
                    open!.newest = max(open!.newest, Int(st.st_mtimespec.tv_sec))
                    if modelTypes.contains(type) { open!.hasModel = true } // in the cache a link with this name points to the data
                    if regular {
                        if pictureTypes.contains(type) {
                            // The hit's own name counts too: ~/.diffusionbee/images.
                            let folder = (String(path.dropFirst((o.path as NSString).deletingLastPathComponent.count)) as NSString).deletingLastPathComponent.lowercased() + "/"
                            if ["/output/", "/outputs/", "/.diffusionbee/images/", "/data/images/"].contains(where: folder.contains), !folder.contains("/node_modules/") { open!.pictures += 1 }
                        }
                    } else if (st.st_mode & S_IFMT) == S_IFLNK, open!.links.count < 50, !path.dropFirst(o.path.count).contains("/bin/"),
                              let to = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
                        let target = URL(fileURLWithPath: to, relativeTo: URL(fileURLWithPath: (path as NSString).deletingLastPathComponent)).standardizedFileURL.path
                        if target.hasPrefix(home + "/") || target.hasPrefix("/Volumes/"), !target.hasPrefix(home + "/.local/share/uv/"), target != o.path, !target.hasPrefix(o.path + "/"),
                           !open!.links.contains(target), FileManager.default.fileExists(atPath: target) { open!.links.append(target) }
                    }
                    continue
                }
                if (st.st_mode & S_IFMT) == S_IFLNK, pointers.count < 20 {
                    let path = String(cString: e.fts_path)
                    if query.matches((path as NSString).lastPathComponent), let to = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
                        let base = URL(fileURLWithPath: (path as NSString).deletingLastPathComponent)
                        pointers.append((path, URL(fileURLWithPath: to, relativeTo: base).standardizedFileURL.path))
                    }
                }
                guard regular else { continue }
                let path = String(cString: e.fts_path), name = (path as NSString).lastPathComponent
                let rel = String(path.dropFirst(home.count + 1))
                let isModel = query.findsModels && size >= modelMinimum && modelTypes.contains((name as NSString).pathExtension.lowercased())
                // Settings files are tiny but belong to the program. Elsewhere only size makes a file worth a row.
                let settings = rel.hasPrefix("Library/") && rel.split(separator: "/").count == 3
                let named = (settings || size >= looseFileMinimum) && !isSystem(rel, name) && query.matches(name)
                guard named || isModel else { continue }
                found.append(FoundItem(path: path, kind: named ? .file : .model, bytes: size, modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
                                       identity: identity(st) + "@1", notes: named ? [] : [foreignModel]))
            }
        }
        if isCancelled() { return nil }
        found.sort { ($0.bytes, $1.path) > ($1.bytes, $0.path) }
        return NameSearchResult(items: Array(found.prefix(limit)), more: max(0, found.count - limit), pointers: pointers, unreadable: unreadable)
    }
}
