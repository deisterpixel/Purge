import Darwin
import Foundation

public final class DiskNode: Identifiable, @unchecked Sendable {
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public internal(set) var bytes: Int64
    public internal(set) var fileCount: Int
    public internal(set) var children: [DiskNode]
    public weak var parent: DiskNode?
    public var id: String { path }

    init(name: String, path: String, isDirectory: Bool, bytes: Int64 = 0, fileCount: Int = 0, children: [DiskNode] = []) {
        self.name = name; self.path = path; self.isDirectory = isDirectory
        self.bytes = bytes; self.fileCount = fileCount; self.children = children
    }
}

public struct BigFile: Identifiable, Sendable, Equatable {
    public let path: String
    public let bytes: Int64
    public let modified: Date
    public let device: UInt64
    public let inode: UInt64
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
}

public struct DiskScanResult: Sendable {
    public let root: DiskNode
    public let biggest: [BigFile]
    public let unreadable: Int
    public let seconds: Double
}

/// What the map shows of a folder. Entries too small for a tile of their own are
/// summed up as "Sonstiges"; opening that shows them alone, one `level` deeper.
/// Computed on demand, so it follows a file that moved to the Trash.
public struct MapSlice {
    /// Everything at this level, largest first.
    public let entries: [DiskNode]
    public let shown: ArraySlice<DiskNode>
    public let bytes: Int64
    public var hidden: Int { entries.count - shown.count }
    public var restBytes: Int64 { bytes - shown.reduce(0) { $0 + $1.bytes } }

    public init(of folder: DiskNode, level: Int = 0) {
        var slice = MapSlice(folder.children.sorted { $0.bytes > $1.bytes }, folder.bytes)
        for _ in 0..<max(0, level) where slice.hidden > 0 { slice = MapSlice(Array(slice.entries.dropFirst(slice.shown.count)), slice.restBytes) }
        self = slice
    }
    private init(_ entries: [DiskNode], _ bytes: Int64) {
        self.entries = entries; self.bytes = bytes
        // Many small folders of equal size must not all end up in the rest.
        let enough = entries.prefix(40).prefix { $0.bytes >= max(1, bytes / 120) }.count
        shown = entries.prefix(max(enough, 12))
    }
}

/// Read-only walk of one folder on one volume. Counts allocated blocks, counts a
/// hard-linked file once, never follows symlinks and never enters another volume.
public enum DiskScanner {
    static let keepDepth = 6
    static let bigFileLimit = 2000 // enough to list the large files of any one folder
    static let bigFileMinimum: Int64 = 50_000_000

    public static func scan(root: String,
                            isCancelled: @Sendable () -> Bool = { false },
                            progress: @Sendable (Int, String) -> Void = { _, _ in }) -> DiskScanResult? {
        let started = Date()
        guard let rootC = strdup(root) else { return nil }
        defer { free(rootC) }
        var argv: [UnsafeMutablePointer<CChar>?] = [rootC, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(fts) }

        struct FileID: Hashable { let dev: Int32; let ino: UInt64 }
        var seenLinks = Set<FileID>()
        var biggest: [BigFile] = []
        var threshold = bigFileMinimum
        var unreadable = 0, files = 0
        let rootNode = DiskNode(name: (root as NSString).lastPathComponent, path: root, isDirectory: true)
        var stack: [DiskNode] = []

        while let entry = fts_read(fts) {
            let e = entry.pointee
            let info = Int32(e.fts_info)
            switch info {
            case FTS_D:
                let depth = Int(e.fts_level)
                if depth == 0 { stack = [rootNode]; continue }
                let path = String(cString: e.fts_path)
                let node = DiskNode(name: (path as NSString).lastPathComponent, path: path, isDirectory: true)
                stack.append(node)
            case FTS_DP, FTS_DNR:
                if info != FTS_DP { unreadable += 1 }
                // FTS_DNR replaces FTS_DP for a folder that could not be opened.
                if stack.count > 1 {
                    let node = stack.removeLast()
                    if let st = e.fts_statp { node.bytes += Int64(st.pointee.st_blocks) * 512 }
                    let parent = stack[stack.count - 1]
                    parent.bytes += node.bytes
                    parent.fileCount += node.fileCount
                    node.children.sort { $0.bytes > $1.bytes }
                    if stack.count > keepDepth { node.children = [] }
                    node.parent = parent
                    if stack.count <= keepDepth { parent.children.append(node) }
                }
            case FTS_ERR, FTS_NS:
                unreadable += 1
            case FTS_DC, FTS_DOT:
                continue
            default:
                guard let st = e.fts_statp?.pointee, let parent = stack.last else { continue }
                if st.st_nlink > 1, !seenLinks.insert(FileID(dev: st.st_dev, ino: st.st_ino)).inserted { continue }
                let size = Int64(st.st_blocks) * 512
                parent.bytes += size
                parent.fileCount += 1
                files += 1
                let isRegular = (st.st_mode & S_IFMT) == S_IFREG
                if stack.count <= keepDepth, size >= 1_000_000 {
                    let path = String(cString: e.fts_path)
                    let leaf = DiskNode(name: (path as NSString).lastPathComponent, path: path, isDirectory: false, bytes: size, fileCount: 1)
                    leaf.parent = parent
                    parent.children.append(leaf)
                }
                if isRegular, size >= threshold {
                    biggest.append(BigFile(path: String(cString: e.fts_path), bytes: size,
                                           modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
                                           device: UInt64(UInt32(bitPattern: st.st_dev)), inode: st.st_ino))
                    if biggest.count > bigFileLimit * 4 {
                        biggest.sort { $0.bytes > $1.bytes }
                        biggest.removeLast(biggest.count - bigFileLimit)
                        threshold = max(threshold, biggest.last?.bytes ?? threshold)
                    }
                }
                if files % 4096 == 0 {
                    if isCancelled() { return nil }
                    progress(files, String(cString: e.fts_path))
                }
            }
        }
        if isCancelled() { return nil }
        rootNode.children.sort { $0.bytes > $1.bytes }
        biggest.sort { $0.bytes > $1.bytes }
        return DiskScanResult(root: rootNode, biggest: Array(biggest.prefix(bigFileLimit)), unreadable: unreadable,
                              seconds: Date().timeIntervalSince(started))
    }

    /// A file went to the Trash: takes it out of its folder and adds it there, so
    /// the total stays right. Files below `keepDepth` have no node of their own.
    public static func moveToTrash(path: String, bytes: Int64, in root: DiskNode) {
        var deepest = root
        while let next = deepest.children.first(where: { $0.isDirectory && path.hasPrefix($0.path + "/") }) { deepest = next }
        deepest.children.removeAll { $0.path == path }
        add(-bytes, -1, to: deepest)
        if let trash = root.children.first(where: { $0.path == root.path + "/.Trash" }) { add(bytes, 1, to: trash) }
    }
    private static func add(_ bytes: Int64, _ files: Int, to node: DiskNode) {
        var up: DiskNode? = node
        while let u = up { u.bytes += bytes; u.fileCount += files; up = u.parent }
    }
}

public struct VolumeSpace: Equatable, Sendable {
    public let name: String
    public let total: Int64
    public let free: Int64

    public init(name: String, total: Int64, free: Int64) {
        self.name = name; self.total = total; self.free = free
    }

    /// Plain free blocks, the number `df` and Mole report. macOS shows a larger
    /// figure elsewhere because it counts purgeable data as free.
    public static func current(path: String = NSHomeDirectory()) -> VolumeSpace? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        let block = Int64(fs.f_bsize)
        let name = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "Macintosh HD"
        return VolumeSpace(name: name, total: Int64(fs.f_blocks) * block, free: Int64(fs.f_bavail) * block)
    }
}
