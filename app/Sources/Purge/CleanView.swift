import PurgeCore
import SwiftUI

struct CleanView: View {
    @Environment(AppModel.self) private var model

    private var headline: String {
        if model.scanning { return "Dein Mac wird geprüft" }
        if model.scannedAt == nil { return "Finde heraus, was weg kann" }
        return model.reclaimable > 0 ? "Du kannst bis zu \(Format.bytes(model.reclaimable)) freigeben" : model.unfinished.isEmpty ? "Hier ist alles aufgeräumt" : "Die Suche ist unvollständig"
    }
    private var subline: String {
        if model.scanning { return model.progressText }
        if model.scannedAt == nil { return "Die Suche liest nur. Gelöscht wird dabei nichts." }
        if model.pickedBytes > 0, let s = model.space { return "Mit deiner Auswahl hast du danach etwa \(Format.bytes(s.free + model.pickedBytes)) frei." }
        if model.reclaimable == 0, !model.unfinished.isEmpty { return "Was fehlt, steht unten bei den Hinweisen. Prüfe danach noch einmal." }
        return model.reclaimable > 0 ? "Wähle unten aus, was weg kann." : "Mehr Platz findest du bei ungenutzten Apps und großen Dateien."
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text(headline).font(.head(38)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text(subline).font(.ui(16)).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
            if model.scannedAt == nil && !model.scanning {
                Button { model.startScan() } label: { Label("Mac prüfen", systemImage: "magnifyingglass") }
                    .buttonStyle(CoralButton(height: 56)).disabled(model.engine == nil)
            } else {
                Button { model.stage = .confirm(.clean(model.picked)) } label: {
                    Label(model.picked.isEmpty ? "Nichts ausgewählt" : model.mode == .preview ? "\(Format.bytes(model.pickedBytes)) in der Vorschau" : "\(Format.bytes(model.pickedBytes)) löschen",
                          systemImage: model.mode == .preview ? "eye" : "sparkles")
                }
                .buttonStyle(CoralButton(height: 56)).disabled(model.picked.isEmpty || model.scanning)
                .fixedSize()
            }
        }
        if !model.hasFullDiskAccess {
            Banner(symbol: "lock", text: "Ohne Festplattenvollzugriff findet Purge nicht alles, zum Beispiel den Papierkorb und manche App-Caches. Bei der Suche fragt Mole auch Werkzeuge wie npm oder Go nach ihren Ordnern.") {
                Button("Einstellungen öffnen") { model.openPrivacySettings() }.buttonStyle(QuietButton()).fixedSize()
            }
        }
        SectorPanel()
        if model.scannedAt != nil || !model.categories.isEmpty {
            group("Kann weg", "Wird bei Bedarf neu angelegt", model.categories.filter { $0.info.preselected })
            group("Erst ansehen", "Nicht vorausgewählt, weil es deine eigenen Dateien betreffen kann", model.categories.filter { !$0.info.preselected })
        }
        if !model.scanNotes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Hinweise zur Suche").font(.ui(14, .semibold))
                ForEach(Array(model.scanNotes.enumerated()), id: \.offset) { Text($0.element).font(.ui(13)).foregroundStyle(Theme.muted) }
            }.padding(.horizontal, 8)
        }
    }

    @ViewBuilder private func group(_ title: String, _ note: String, _ list: [PurgeCore.Category]) -> some View {
        let ids = list.flatMap(\.deletable)
        let all = !ids.isEmpty && ids.allSatisfy { model.selected.contains($0.id) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.ui(20, .bold)).accessibilityAddTraits(.isHeader)
                    Text(note).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button(all ? "Alle abwählen" : "Alle auswählen") { list.forEach { model.set($0, !all) } }
                    .buttonStyle(QuietButton(bordered: false)).disabled(ids.isEmpty)
            }
            .padding(.horizontal, 8).padding(.bottom, 8)
            ForEach(list) { CategoryRow(category: $0, top: max(1, model.categories.map(\.bytes).max() ?? 1)) }
        }
    }
}

struct SectorPanel: View {
    @Environment(AppModel.self) private var model
    private let columns = 40, rows = 8

    var body: some View {
        if let s = model.space {
            let n = columns * rows
            let per = Double(s.total) / Double(n)
            let sel = min(model.pickedBytes, s.total - s.free)
            let nFree = Int((Double(s.free) / per).rounded())
            let nSel = sel > 0 ? max(1, Int((Double(sel) / per).rounded())) : 0
            let nUsed = max(0, n - nFree - nSel)
            Panel {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Sektorkarte, 1 Kästchen ≈ \(Format.bytes(Int64(per)))").font(.mono(12))
                        if let d = model.scannedAt {
                            TimelineView(.periodic(from: .now, by: 30)) { _ in Text("geprüft \(Format.ago(d))").font(.mono(12)) }
                        }
                        Spacer()
                        if model.scanning {
                            ProgressView().controlSize(.small)
                            Button("Abbrechen") { model.cancelScan() }.buttonStyle(QuietButton())
                        } else {
                            Button { model.startScan() } label: { Label("Neu prüfen", systemImage: "arrow.clockwise") }
                                .buttonStyle(QuietButton()).disabled(model.engine == nil)
                        }
                    }
                    .foregroundStyle(Theme.muted)
                    Canvas { ctx, size in
                        let gap: CGFloat = 4, w = (size.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
                        for i in 0..<n {
                            let r = CGRect(x: CGFloat(i % columns) * (w + gap), y: CGFloat(i / columns) * (w + gap), width: w, height: w)
                            if i < nUsed { ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(Theme.usedShades[(i * 7 + (i >> 3) * 3) % 5])) }
                            else if i < nUsed + nSel { ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(Theme.coral)) }
                            else { ctx.stroke(Path(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2), with: .color(Theme.line2)) }
                        }
                    }
                    .aspectRatio(CGFloat(columns) / CGFloat(rows), contentMode: .fit)
                    .accessibilityElement()
                    .accessibilityLabel("Festplatte: \(Format.bytes(s.total - s.free)) belegt, \(Format.bytes(sel)) ausgewählt, \(Format.bytes(s.free)) frei")
                    HStack(spacing: 0) {
                        stat("Bleibt belegt", s.total - s.free - sel, s.total, Theme.lilac, fill: Theme.usedShades[1], stroke: .clear)
                        stat("Ausgewählt", sel, s.total, Theme.coral, fill: Theme.coral, stroke: .clear)
                        stat("Jetzt frei", s.free, s.total, Theme.text, fill: .clear, stroke: Theme.line3)
                        stat("Frei danach", s.free + sel, s.total, Theme.text, fill: .clear, stroke: Theme.coral)
                    }
                }
            }
        }
    }
    private func stat(_ label: String, _ v: Int64, _ total: Int64, _ fg: Color, fill: Color, stroke: Color) -> some View {
        HStack(spacing: 14) {
            Rectangle().fill(Theme.line).frame(width: 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: 2).fill(fill).strokeBorder(stroke).frame(width: 10, height: 10)
                    Text(label).font(.ui(13)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Text(Format.bytes(v)).font(.mono(21, .bold)).foregroundStyle(fg).lineLimit(1).minimumScaleFactor(0.7)
                Text(Format.percent(v, of: total)).font(.mono(12)).foregroundStyle(Theme.muted)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct CategoryRow: View {
    @Environment(AppModel.self) private var model
    var category: PurgeCore.Category
    var top: Int64

    var body: some View {
        let c = category, state = model.isOn(c), empty = c.items.isEmpty
        let open = model.expanded.contains(c.id) && !empty
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 14) {
                Toggle(isOn: Binding(get: { state.all }, set: { _ in model.set(c, !state.all) })) {
                    HStack(spacing: 14) {
                        IconTile(symbol: c.info.symbol, on: state.all || state.some, dim: empty)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 10) {
                                Text(c.info.title).font(.ui(15, .semibold))
                                Text(c.info.command).font(.mono(12)).foregroundStyle(Theme.lilac)
                                    .padding(.horizontal, 7).padding(.vertical, 1)
                                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.line) }
                            }
                            Text(c.info.why).font(.ui(14)).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .toggleStyle(Check(mixed: state.some)).disabled(c.deletable.isEmpty)
                VStack(alignment: .trailing, spacing: 6) {
                    Text(empty ? (model.scanning ? "…" : model.unfinished.contains(c.info.source) ? "nicht geprüft" : "sauber") : Format.bytes(c.bytes)).font(.mono(empty ? 13 : 15, .bold)).lineLimit(1).fixedSize().foregroundStyle(empty ? Theme.faint : Theme.text)
                    SegBar(fraction: Double(c.bytes) / Double(top), color: state.all || state.some ? Theme.coral : Theme.faint)
                }
                .frame(width: 112)
                Button { if open { model.expanded.remove(c.id) } else { model.expanded.insert(c.id) } } label: {
                    Image(systemName: "chevron.down").rotationEffect(.degrees(open ? 180 : 0)).frame(width: 40, height: 40).contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(empty).opacity(empty ? 0.3 : 1)
                .accessibilityLabel("\(c.info.title): Details").accessibilityValue(open ? "geöffnet" : "geschlossen")
            }
            .padding(.horizontal, 8).padding(.vertical, 12)
            if open { ItemList(category: c).padding(.horizontal, 8).padding(.bottom, 14) }
        }
    }
}

struct ItemList: View {
    @Environment(AppModel.self) private var model
    var category: PurgeCore.Category
    @State private var limit = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("$").foregroundStyle(Theme.coral)
                Text("\(category.info.command) --dry-run").foregroundStyle(Theme.muted)
                Spacer()
                Text(Format.plural(category.items.count, "Eintrag", "Einträge")).foregroundStyle(Theme.muted)
            }
            .padding(.bottom, 6)
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(category.items.prefix(limit)) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        if item.blocked == nil {
                            Toggle(isOn: Binding(get: { model.selected.contains(item.id) }, set: { on in
                                if on { model.selected.insert(item.id) } else { model.selected.remove(item.id) }
                            })) { label(item) }.toggleStyle(Check())
                        } else {
                            Image(systemName: "lock").frame(width: 22).foregroundStyle(Theme.line3).accessibilityLabel("Wird behalten")
                            label(item)
                        }
                        Text(item.sizeKnown ? Format.bytes(item.bytes) : "Größe offen").font(.mono(13, .bold))
                    }
                    .frame(minHeight: 34)
                    .contextMenu {
                        Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
                        Button("Pfad kopieren") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.path, forType: .string) }
                    }
                }
            }
            if category.items.count > limit {
                Button("\(Format.count(category.items.count - limit)) weitere zeigen") { limit += 200 }.buttonStyle(QuietButton(bordered: false))
            }
        }
        .font(.mono(13))
        .padding(16).background(Theme.sidebar, in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line) }
    }
    private func label(_ i: CleanItem) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(Format.tilde(i.path)).lineLimit(1).truncationMode(.middle).help(i.path)
            if let b = i.blocked { Text(b).font(.ui(12)).foregroundStyle(Theme.muted) }
            else if !i.note.isEmpty { Text(i.note).font(.ui(12)).foregroundStyle(Theme.warnFg) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
