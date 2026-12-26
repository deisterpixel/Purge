import AppKit
import SwiftUI
import Testing
@testable import Purge
@testable import PurgeCore

/// Renders the README pictures from the real views with made-up data.
/// Run it with scripts/make-readme-art.sh. Skipped without PURGE_ART.
private let out = ProcessInfo.processInfo.environment["PURGE_ART"]

@MainActor @Suite(.enabled(if: out != nil), .serialized) struct ReadmeArt {
    private let gb: Int64 = 1_000_000_000

    private func bitmap(_ view: some View, _ model: AppModel, _ size: CGSize) throws -> NSImage {
        let host = NSHostingView(rootView: view.environment(model).preferredColorScheme(.dark))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: size); image.addRepresentation(rep)
        return image
    }
    private func save(_ view: some View, _ name: String, jpeg: Bool = false) throws {
        let r = ImageRenderer(content: view); r.scale = 2
        let rep = NSBitmapImageRep(cgImage: try #require(r.cgImage))
        let data = try #require(jpeg ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) : rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: out!).appendingPathComponent(name))
    }

    private func sample() -> AppModel {
        let m = AppModel(engine: Engine(client: EngineClient(script: URL(fileURLWithPath: "/dev/null"))))
        let h = NSHomeDirectory() // shown as ~
        func c(_ section: String, _ path: String, _ size: Double, _ source: ItemSource = .clean) -> CleanItem {
            CleanItem(source: source, section: section, path: h + path, bytes: Int64(size * Double(gb)))
        }
        AppModel.coreVersion = "1.78.0"
        m.space = VolumeSpace(name: "Macintosh HD", total: 494 * gb, free: 61 * gb)
        m.hasFullDiskAccess = true
        m.scannedAt = Date()
        m.items = [
            c("App caches", "/Library/Caches/com.example.music", 6.4), c("App caches", "/Library/Caches/com.example.chat", 3.1),
            c("Browsers", "/Library/Caches/Browser", 5.2),
            c("Developer tools", "/.npm/_cacache", 11.8), c("Developer tools", "/Library/Developer/Xcode/DerivedData", 24.6), c("Developer tools", "/.cache/uv", 4.3),
            c("User essentials", "/Library/Logs/DiagnosticReports", 1.2),
            c("App leftovers", "/Library/Caches/com.example.removed", 0.8),
            c("Projekte", "/Projects/website/node_modules", 2.9, .project), c("Projekte", "/Projects/shop/node_modules", 3.6, .project),
            c("Installationsdateien", "/Downloads/Installer.dmg", 1.7, .installer),
            c("Papierkorb", "/.Trash/Old videos", 9.5, .trash),
        ]
        m.rebuild(preselect: true)
        return m
    }

    @Test func pictures() throws {
        let m = sample()
        let window = try bitmap(RootView(), m, CGSize(width: 1240, height: 1010))
        let dev = m.picked.filter { $0.section == "Developer tools" }.sorted { $0.bytes > $1.bytes }
        m.stage = .report(Report(mode: .preview, toTrash: false, results: dev.map { RemovalResult(path: $0.path, status: .would, bytes: $0.bytes) },
                                 freeBefore: 61 * gb, freeAfter: 61 * gb))
        let sheet = try bitmap(StageSheet().frame(maxHeight: .infinity).background(Theme.raised), m, CGSize(width: 580, height: 560))
        try save(Hero(window: window, sheet: sheet), "hero.jpg", jpeg: true)
        try save(Logo(dark: true), "logo-dark.png")
        try save(Logo(dark: false), "logo-light.png")

        m.stage = nil; m.area = .map
        let now = Date(), h = NSHomeDirectory()
        let root = DiskNode(name: "~", path: h, isDirectory: true)
        for (name, size, files) in [("Movies", 118.0, 412), ("Library", 74, 210_400), ("Pictures", 52, 18_300), ("Projects", 31, 96_200), ("Downloads", 19, 640), ("Documents", 12, 5_100)] {
            let n = DiskNode(name: name, path: h + "/" + name, isDirectory: true)
            n.parent = root
            n.bytes = Int64(size * Double(gb)); n.fileCount = files
            n.children = [DiskNode(name: "x", path: n.path + "/x", isDirectory: true)] // empty folders look disabled
            root.children.append(n); root.bytes += n.bytes; root.fileCount += files
        }
        let files = [("Movies/Holiday.mov", 21.4, 420.0), ("Movies/Interview raw.mov", 14.8, 310), ("Downloads/Backup.zip", 8.2, 700)].map {
            BigFile(path: h + "/" + $0.0, bytes: Int64($0.1 * Double(gb)), modified: now.addingTimeInterval(-$0.2 * 86400), device: 0, inode: 0)
        }
        m.scan = DiskScanResult(root: root, biggest: files, unreadable: 0, seconds: 6.2)
        m.folder = root
        let map = try bitmap(RootView(), m, CGSize(width: 1240, height: 1060))
        try save(Framed(image: map, width: 1000).padding(60), "map.png")
    }
}

/// App picture with the round corners and window buttons macOS adds.
private struct Framed: View {
    var image: NSImage, width: CGFloat, buttons = true
    var body: some View {
        let s = width / image.size.width
        Image(nsImage: image).resizable().interpolation(.high).frame(width: width, height: image.size.height * s)
            .overlay(alignment: .topLeading) {
                if buttons {
                    HStack(spacing: 8 * s) {
                        ForEach([0xff5f57, 0xfebc2e, 0x28c840] as [UInt32], id: \.self) { Circle().fill(Color(hex: $0)).frame(width: 13 * s) }
                    }.padding(16 * s)
                }
            }
            .clipShape(.rect(cornerRadius: 16 * s))
            .overlay { RoundedRectangle(cornerRadius: 16 * s).strokeBorder(Theme.line2, lineWidth: 1) }
            .shadow(color: .black.opacity(0.55), radius: 30, y: 18)
    }
}

private struct Hero: View {
    var window: NSImage, sheet: NSImage
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x4a2a5e), Color(hex: 0x241030), Color(hex: 0x120716)], startPoint: .topLeading, endPoint: .bottomTrailing)
            // The sector map from the app, large: what is used, what goes, what is free.
            Canvas { ctx, size in
                let step: CGFloat = 80
                for y in 0..<9 {
                    for x in 0..<15 {
                        let r = CGRect(x: CGFloat(x) * step + 5, y: CGFloat(y) * step + 5, width: 70, height: 70)
                        let box = Path(roundedRect: r, cornerRadius: 10), d = x + y
                        if d < 13 {
                            ctx.fill(box, with: .color(Theme.usedShades[(x * 3 + y * 5) % 5].opacity(0.5)))
                        } else if d < 16 {
                            ctx.fill(box, with: .color(Theme.coral))
                        } else {
                            ctx.stroke(box, with: .color(Theme.line3.opacity(0.7)), lineWidth: 2)
                        }
                    }
                }
            }
            Framed(image: window, width: 800).offset(x: -90, y: 0)
            Framed(image: sheet, width: 420, buttons: false).offset(x: 335, y: 110)
        }
        .frame(width: 1200, height: 720)
    }
}

private struct Logo: View {
    var dark: Bool
    var body: some View {
        HStack(spacing: 26) {
            LogoMark().frame(width: 124)
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text("purge").font(.system(size: 108, weight: .bold)).tracking(-3.2).foregroundStyle(dark ? Theme.text : Theme.bg)
                RoundedRectangle(cornerRadius: 6).fill(Color(hex: dark ? 0xff6240 : 0xe0431f)).frame(width: 44, height: 77)
            }
        }
        .padding(8)
    }
}
