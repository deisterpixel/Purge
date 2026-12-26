import PurgeCore
import SwiftUI

@main
struct PurgeApp: App {
    @State private var model = AppModel(engine: AppModel.bundledEngine())

    var body: some Scene {
        Window("Purge", id: "main") {
            RootView().environment(model)
                .frame(minWidth: 900, minHeight: 620)
                .preferredColorScheme(.dark)
                .tint(Theme.coral)
        }
        .defaultSize(width: 1240, height: 880)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .help) {
                ForEach([("Hinweise und Quellen", "NOTICE"), ("Lizenz (GPL-3.0, ohne Gewährleistung)", "LICENSE")], id: \.1) { title, file in
                    Button(title) { if let u = Bundle.main.url(forResource: file, withExtension: "txt") { NSWorkspace.shared.open(u) } }
                }
            }
            CommandMenu("Prüfen") {
                Button("Neu prüfen") { model.startScan() }.keyboardShortcut("r").disabled(model.scanning || model.stage != nil)
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: 270)
            Rectangle().fill(Theme.line).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if model.engine == nil {
                        Banner(symbol: "exclamationmark.triangle", text: "Der Mole-Kern fehlt in dieser App. Baue sie mit app/scripts/build-app.sh neu.")
                    }
                    switch model.area {
                    case .clean: CleanView()
                    case .apps: AppsView()
                    case .find: FindView()
                    case .map: MapView()
                    case .log: LogView()
                    }
                }
                .padding(.horizontal, 44).padding(.top, 52).padding(.bottom, 44)
                .frame(maxWidth: 1180, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .id(model.area)
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.text)
        .font(.ui(15))
        .ignoresSafeArea()
        .sheet(isPresented: Binding(get: { model.stage != nil }, set: { _ in })) { StageSheet().environment(model) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshSystem() }
    }
}

struct Banner<Actions: View>: View {
    var symbol: String
    var text: String
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(Theme.coral).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            actions
        }
        .padding(14)
        .background(Color(hex: 0x2a1016), in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.coral.opacity(0.7)) }
    }
}
extension Banner where Actions == EmptyView {
    init(symbol: String, text: String) { self.init(symbol: symbol, text: text) { EmptyView() } }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                LogoMark().frame(width: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Wordmark()
                    Text("Mole-Kern \(AppModel.coreVersion)").font(.mono(12)).foregroundStyle(Theme.muted)
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 20)

            ForEach(Area.allCases) { a in NavRow(area: a) }

            Spacer(minLength: 20)
            ModeSwitch()
            DiskCard().padding(.top, 10)
            Text("Basiert auf dem Open-Source-Projekt Mole (GPL-3.0), ohne Verbindung zu dessen Machern.")
                .font(.ui(12)).foregroundStyle(Theme.muted).padding(.horizontal, 8).padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.top, 54).padding(.bottom, 20)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
    }
}

private struct NavRow: View {
    @Environment(AppModel.self) private var model
    var area: Area
    @State private var hover = false

    private var meta: String {
        switch area {
        case .clean: model.reclaimable > 0 ? Format.bytes(model.reclaimable) : ""
        case .apps: model.appsLoaded ? Format.bytes(model.apps.filter { $0.unused(months: 6) }.reduce(0) { $0 + $1.bytes }) : ""
        default: ""
        }
    }
    var body: some View {
        let on = model.area == area
        Button { model.area = area } label: {
            HStack(spacing: 0) {
                Image(systemName: area.symbol).font(.system(size: 16, weight: .medium)).frame(width: 20).padding(.trailing, 12)
                Text(area.title).font(.ui(15, on ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 6)
                Text(meta).font(.mono(12)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(on ? Theme.bg : Theme.text)
            .padding(.horizontal, 12).frame(height: 44)
            .background(on ? Theme.lilac : hover ? Theme.hover : .clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct ModeSwitch: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                segment("Vorschau", "eye", .preview)
                segment("Löschen", "bolt.fill", .live)
            }
            .padding(4).background(Theme.bg, in: .rect(cornerRadius: 10))
            .accessibilityElement(children: .contain).accessibilityLabel("Betriebsart")
            Text(model.mode == .preview ? "Purge zeigt nur, was gelöscht würde. Es wird nichts entfernt." : "Purge löscht wirklich, aber erst nach deiner Bestätigung.")
                .font(.ui(12)).foregroundStyle(model.mode == .preview ? Theme.muted : Theme.warnFg)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(Theme.panel, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(model.mode == .preview ? Theme.line : Theme.coral) }
    }
    private func segment(_ title: String, _ symbol: String, _ m: RunMode) -> some View {
        let on = model.mode == m
        return Button { model.mode = m } label: {
            Label(title, systemImage: symbol).font(.ui(13, .semibold)).lineLimit(1)
                .foregroundStyle(on ? Theme.bg : Theme.muted)
                .frame(maxWidth: .infinity).frame(height: 32)
                .background(on ? (m == .live ? Theme.coral : Theme.lilac) : .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct DiskCard: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let s = model.space {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Label(s.name, systemImage: "internaldrive").font(.ui(14, .semibold)).lineLimit(1) }
                SegBar(fraction: Double(s.total - s.free) / Double(max(1, s.total)), color: Theme.lilac, height: 10, segment: 4)
                Text("\(Format.bytes(s.free)) frei von \(Format.bytes(s.total))").font(.mono(12)).foregroundStyle(Theme.muted)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line) }
            .accessibilityElement(children: .combine)
        }
    }
}
