import Foundation
import Testing
@testable import PurgeCore

@Suite struct NameSearchTests {
    private func q(_ s: String) -> NameQuery { NameQuery(s)! }
    @Test func matching() throws {
        #expect(NameQuery("ab") == nil && NameQuery(" .-/ ") == nil)
        let sd = try #require(NameQuery("Stable  diffusion"))
        for n in ["ComfyUI", "comfyui-output", "stable-diffusion-webui", "Stable_Diffusion", "models--stabilityai--stable-diffusion-xl", "sd-webui", "com.liuliu.draw-things", "InvokeAI"] { #expect(sd.matches(n), "\(n)") }
        for n in ["Diffusion", "Stable", "comfy", "Diffusion-Profile-Node.md"] { #expect(!sd.matches(n), "\(n)") }
        let vlc = try #require(NameQuery("VLC"))
        #expect(vlc.matches("org.videolan.vlc") && vlc.matches("VLC.app") && vlc.matches("vlcrc") && !vlc.matches("chevlcx"))
        #expect(!sd.related.isEmpty && vlc.related.isEmpty && !vlc.findsModels)
        #expect(q("Übersicht").matches("Ubersicht"))
    }

    @Test func reviewedCases() throws {
        for s in ["AUTOMATIC1111", "SD WebUI", "a1111"] { #expect(q(s).matches("stable-diffusion-webui") && !q(s).findsModels) }
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path + "/ns-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: home) }
        func put(_ p: String, _ size: Int = 5000) throws {
            let u = URL(fileURLWithPath: home + "/" + p)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: size).write(to: u)
        }
        try put("x/stable-diffusion/ComfyUI/output/a.png"); try put("x/stable-diffusion/ComfyUI/.git/HEAD")
        try put(".diffusionbee/images/a.png")
        try put("a/SwarmUI/m", 5_000_000)
        try fm.createDirectory(atPath: home + "/b/SwarmUI", withIntermediateDirectories: true)
        try fm.linkItem(atPath: home + "/a/SwarmUI/m", toPath: home + "/b/SwarmUI/m")
        try put("real/f"); try fm.createSymbolicLink(atPath: home + "/InvokeAI", withDestinationPath: "real")
        let hub = ".cache/huggingface/hub/models--"
        try put(hub + "x--sdxl/blobs/abc", 310_000_000); try put(hub + "x--tiny/m.safetensors"); try put(hub + "x--whisper/blobs/abc", 310_000_000)
        try fm.createDirectory(atPath: home + "/" + hub + "x--sdxl/snapshots/1", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home + "/" + hub + "x--sdxl/snapshots/1/m.safetensors", withDestinationPath: "../../blobs/abc")
        try put("Library/Application Support/MobileSync/Backup/ComfyUI/f")
        let r = try #require(NameSearch.run(q("stable diffusion"), home: home))
        let got = Dictionary(uniqueKeysWithValues: r.items.map { (String($0.path.dropFirst(home.count + 1)), $0) })
        #expect(Set(got.keys) == ["x/stable-diffusion", ".diffusionbee", "a/SwarmUI", "b/SwarmUI", hub + "x--sdxl"])
        #expect(got["x/stable-diffusion"]?.notes.count == 2)
        #expect(got[".diffusionbee"]?.notes.contains { $0.contains("1 erzeugtes Bild") } == true)
        #expect(got["a/SwarmUI"]!.bytes >= 5_000_000 && got["b/SwarmUI"]!.bytes >= 5_000_000)
        #expect(got[hub + "x--sdxl"]?.kind == .model)
        #expect(r.pointers.map(\.path) == [home + "/InvokeAI"] && r.pointers.first?.target == home + "/real")
    }

    @Test func findsWholeProgramsAndNothingElse() throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path + "/ns-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: home) }
        func put(_ p: String, _ size: Int = 5000) throws {
            let u = URL(fileURLWithPath: home + "/" + p)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: size).write(to: u)
        }
        try put("DEV/LLM/ComfyUI/models/a.safetensors", 400_000)
        try put("DEV/LLM/ComfyUI/comfyui_version.py")
        try put("DEV/LLM/ComfyUI/output/1.png"); try put("DEV/LLM/ComfyUI/output/x/2.PNG")
        try put("DEV/LLM/ComfyUI/.git/HEAD")
        try put("Modelle/gross.bin")
        try fm.createSymbolicLink(atPath: home + "/DEV/LLM/ComfyUI/models/extern", withDestinationPath: home + "/Modelle")
        try put("Library/Application Support/ComfyUI/config.json")
        try put("Library/Preferences/org.comfyui.desktop.plist")
        try put("Library/Containers/com.apple.comfyui/x")
        try put("Documents/comfyui-notiz.txt")                     // small and loose
        try put("Documents/comfyui-video.mp4", 1_200_000)
        try put("www/x/node_modules/comfyui/index.js")
        try put(".cache/uv/wheels/comfyui-frontend/a")
        try put(".Trash/ComfyUI/a")
        try put("Pictures/P.photoslibrary/comfyui/a")
        let before = try fm.subpathsOfDirectory(atPath: home).sorted()
        let r = try #require(NameSearch.run(q("Stable Diffusion"), home: home))
        #expect(try fm.subpathsOfDirectory(atPath: home).sorted() == before)
        let got = Dictionary(uniqueKeysWithValues: r.items.map { (String($0.path.dropFirst(home.count + 1)), $0) })
        #expect(Set(got.keys) == ["DEV/LLM/ComfyUI", "Library/Application Support/ComfyUI", "Library/Preferences/org.comfyui.desktop.plist", "Documents/comfyui-video.mp4"])
        let c = try #require(got["DEV/LLM/ComfyUI"])
        #expect(c.kind == .folder && c.bytes >= 400_000 && c.bytes < 700_000 && c.fileCount == 6)
        #expect(c.notes.count == 3, "\(c.notes)")
        #expect(c.notes[0].contains("2 erzeugte Bilder") && c.notes[2].contains("~/Modelle"))
        #expect(c.identity.hasSuffix("@11"), "\(c.identity)")
        // A standard folder is searched but never a hit itself.
        #expect(try #require(NameSearch.run(q("documents"), home: home)).items.isEmpty)
        #expect(NameSearch.run(q("comfyui"), home: home, isCancelled: { true }) == nil)
    }
}
