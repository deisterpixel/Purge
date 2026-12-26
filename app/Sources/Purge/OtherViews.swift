import PurgeCore
import SwiftUI

struct PageHead<Action: View>: View {
    var title: String
    var text: String
    @ViewBuilder var action: Action
    var body: some View {
        HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.head(34)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text(text).font(.ui(16)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            action.fixedSize()
        }
    }
}

struct AppsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let shown = model.shownApps, picked = model.pickedApps
        let sum = picked.reduce(0) { $0 + $1.bytes }
        PageHead(title: "Apps, die du kaum nutzt", text: "Legt die App samt zugehöriger Dateien in den Papierkorb. Deine persönlichen Daten bleiben liegen.") {
            Button { model.planUninstall() } label: {
                Label(picked.isEmpty ? "Keine App ausgewählt" : model.mode == .preview ? "\(Format.bytes(sum)) in der Vorschau" : "\(Format.bytes(sum)) in den Papierkorb",
                      systemImage: model.mode == .preview ? "eye" : "trash")
            }.buttonStyle(CoralButton(height: 52)).disabled(picked.isEmpty)
        }
        .task { model.loadApps() }
        HStack(spacing: 20) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("App suchen", text: $model.query).textFieldStyle(.plain).font(.ui(15))
            }
            .padding(.horizontal, 14).frame(height: 44)
            .background(Theme.panel, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2) }
            Toggle(isOn: $model.onlyUnused) { Text("Nur seit 6 Monaten ungenutzte") }.toggleStyle(Check()).fixedSize()
        }
        if model.appsLoading {
            HStack(spacing: 12) { ProgressView().controlSize(.small); Text("Apps werden gesucht. Beim ersten Mal kann das eine Minute dauern.").foregroundStyle(Theme.muted) }
        } else if let e = model.appsError {
            Banner(symbol: "exclamationmark.triangle", text: e) { Button("Erneut versuchen") { model.loadApps(force: true) }.buttonStyle(QuietButton()) }
        } else if shown.isEmpty {
            Text(model.apps.isEmpty ? "Keine Apps gefunden." : "Keine passende App gefunden. Ändere die Suche oder zeige alle Apps an.").foregroundStyle(Theme.muted)
        } else {
            let top = max(1, shown.first?.bytes ?? 1)
            let unknown = shown.filter { $0.lastUsed == nil }.count
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("\(Format.plural(shown.count, "App", "Apps")), zusammen \(Format.bytes(shown.reduce(0) { $0 + $1.bytes }))\(unknown > 0 ? ", \(unknown) ohne Nutzungsdaten" : "")").font(.mono(13)).foregroundStyle(Theme.muted)
                    Spacer()
                    Text("Quelle").frame(width: 100, alignment: .leading)
                    Text("Zuletzt benutzt").frame(width: 150, alignment: .leading)
                    Text("Größe").frame(width: 100, alignment: .trailing)
                }
                .font(.ui(13, .semibold)).padding(.vertical, 8)
                Rectangle().fill(Theme.line3).frame(height: 2)
                LazyVStack(spacing: 0) { ForEach(shown) { AppRow(app: $0, top: top) } }
            }
        }
    }
}

private struct AppRow: View {
    @Environment(AppModel.self) private var model
    var app: InstalledApp
    var top: Int64
    var body: some View {
        let on = model.appSelection.contains(app.id)
        let old = app.lastUsed != nil && app.unused(months: 12)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Toggle(isOn: Binding(get: { on }, set: { v in if v { model.appSelection.insert(app.id) } else { model.appSelection.remove(app.id) } })) {
                    HStack(spacing: 14) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 42, height: 42).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name).font(.ui(15, .semibold)).lineLimit(1)
                            Text(app.bundleID).font(.mono(12)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                    }
                }.toggleStyle(Check())
                Text(app.source).font(.mono(13)).foregroundStyle(Theme.muted).frame(width: 100, alignment: .leading)
                Text(Format.lastUsed(app.lastUsed)).font(.ui(14, .medium)).foregroundStyle(old ? Theme.warnFg : Color(hex: 0xe2d0f1))
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(old ? Theme.warnBg : app.unused(months: 6) ? Theme.hover : .clear, in: .rect(cornerRadius: 6))
                    .frame(width: 150, alignment: .leading)
                VStack(alignment: .trailing, spacing: 6) {
                    Text(app.bytes > 0 ? Format.bytes(app.bytes) : "offen").font(.mono(14, .bold))
                    SegBar(fraction: Double(app.bytes) / Double(top), color: on ? Theme.coral : Theme.faint)
                }.frame(width: 100)
            }
            .padding(.vertical, 9)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

struct MapView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Wo dein Speicher steckt").font(.head(34)).accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                if model.trail.count > 1 {
                    Button { model.goBack() } label: { Label("Zurück", systemImage: "arrow.left") }.buttonStyle(QuietButton()).keyboardShortcut("[", modifiers: .command)
                }
                if let f = model.folder, let s = model.scan, let slice = model.slice, let place = model.trail.last {
                    Text(Format.tilde(f.path) + (place.level > 0 ? " › Sonstiges" : "")).font(.mono(14)).lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 10).padding(.vertical, 5).overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line) }
                    Text(place.level > 0 ? "\(Format.bytes(slice.bytes)) von \(Format.bytes(f.bytes)), \(Format.plural(slice.entries.count, "Eintrag", "Einträge"))"
                        : "\(Format.bytes(f.bytes)), \(Format.count(f.fileCount)) Dateien, Scan \(Format.number(s.seconds, digits: 1)) s").font(.mono(13)).foregroundStyle(Theme.muted)
                    Spacer()
                    Button { model.startMap() } label: { Label("Neu einlesen", systemImage: "arrow.clockwise") }.buttonStyle(QuietButton()).disabled(model.mapping)
                } else {
                    Text("Liest deinen Benutzerordner ein. Es wird nichts verändert.").foregroundStyle(Theme.muted)
                }
            }
        }
        if model.mapping {
            Panel {
                HStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(Format.count(model.mapFiles)) Dateien gelesen").font(.mono(14))
                        // Opening a protected folder blocks until the user has answered macOS.
                        TimelineView(.periodic(from: .now, by: 1)) { t in
                            if t.date.timeIntervalSince(model.mapTick) > 4 {
                                Text("Es geht gerade nicht weiter. Falls macOS nach dem Zugriff auf einen Ordner fragt, beantworte das Fenster bitte.")
                                    .font(.ui(13)).foregroundStyle(Theme.warnFg).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    Spacer()
                    Button("Abbrechen") { model.cancelMap() }.buttonStyle(QuietButton())
                }
            }
        } else if let place = model.trail.last, let slice = model.slice {
            Tiles(slice: slice).frame(height: 430).clipShape(.rect(cornerRadius: 12)).id("\(place.id)#\(model.mapVersion)")
            if let s = model.scan, s.unreadable > 0 {
                Text("\(Format.plural(s.unreadable, "Ordner war", "Ordner waren")) nicht lesbar und \(s.unreadable == 1 ? "fehlt" : "fehlen") hier.\(model.hasFullDiskAccess ? "" : " Mit Festplattenvollzugriff sieht Purge mehr.")")
                    .font(.ui(13)).foregroundStyle(Theme.muted)
            }
            Contents(slice: slice).id(place.id)
            files
        } else {
            if let e = model.mapError { Banner(symbol: "exclamationmark.triangle", text: e) }
            Panel {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Der Scan zeigt jeden Ordner als Fläche. Je größer die Fläche, desto mehr Platz belegt er.").foregroundStyle(Theme.muted)
                    Button { model.startMap() } label: { Label("Speicher einlesen", systemImage: "chart.pie") }.buttonStyle(CoralButton())
                }
            }
        }
    }

    @ViewBuilder private var files: some View {
        let picked = model.pickedFiles
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Größte einzelne Dateien").font(.ui(20, .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.stage = .confirm(.trash(picked)) } label: {
                    let sum = Format.bytes(picked.reduce(0) { $0 + $1.bytes })
                    Label(picked.isEmpty ? "Keine Datei ausgewählt" : model.mode == .preview ? "\(sum) in der Vorschau" : "\(sum) in den Papierkorb",
                          systemImage: model.mode == .preview ? "eye" : "trash")
                }.buttonStyle(CoralButton()).disabled(picked.isEmpty)
            }.padding(.horizontal, 8).padding(.bottom, 12)
            if model.bigFiles.isEmpty { Text("Hier ist keine einzelne Datei über 50 MB.").foregroundStyle(Theme.muted).padding(.horizontal, 8) }
            ForEach(model.bigFiles) { f in
                let on = model.fileSelection.contains(f.id)
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack {
                    Toggle(isOn: Binding(get: { on }, set: { v in if v { model.fileSelection.insert(f.id) } else { model.fileSelection.remove(f.id) } })) {
                        HStack(spacing: 14) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: f.path)).resizable().frame(width: 36, height: 36).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.name).font(.ui(15, .semibold)).lineLimit(1).truncationMode(.middle)
                                Text("\(Format.tilde((f.path as NSString).deletingLastPathComponent)), geändert \(Format.lastUsed(f.modified))")
                                    .font(.ui(13)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                        }
                    }.toggleStyle(Check())
                    Text(Format.bytes(f.bytes)).font(.mono(15, .bold))
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)]) } label: { Image(systemName: "arrow.up.forward.square").frame(width: 36, height: 36) }
                        .buttonStyle(.plain).foregroundStyle(Theme.lilac).help("Im Finder zeigen").accessibilityLabel("\(f.name) im Finder zeigen")
                }.padding(.horizontal, 8).padding(.vertical, 10)
            }
        }
    }
}

/// Everything in the current place as a list, including what is too small for the map.
private struct Contents: View {
    @Environment(AppModel.self) private var model
    var slice: MapSlice
    @State private var all = false
    private let limit = 15

    var body: some View {
        let loose = slice.bytes - slice.entries.reduce(0) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Inhalt nach Größe").font(.ui(20, .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(Format.plural(slice.entries.count, "Eintrag", "Einträge")).font(.mono(13)).foregroundStyle(Theme.muted)
            }.padding(.horizontal, 8).padding(.bottom, 12)
            LazyVStack(spacing: 0) {
                ForEach(all ? slice.entries[...] : slice.entries.prefix(limit)) { row($0) }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            if slice.entries.count > limit {
                Button(all ? "Weniger zeigen" : "Alle \(Format.count(slice.entries.count)) zeigen") { all.toggle() }
                    .buttonStyle(QuietButton()).padding(.top, 14).padding(.horizontal, 8)
            }
            if loose > slice.bytes / 200 {
                Text("Dazu kommen \(Format.bytes(loose)) in einzelnen kleinen Dateien direkt in diesem Ordner.")
                    .font(.ui(13)).foregroundStyle(Theme.muted).padding(.top, 12).padding(.horizontal, 8)
            }
        }
    }
    private func row(_ n: DiskNode) -> some View {
        let canOpen = n.isDirectory && !n.children.isEmpty
        return VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 14) {
                Button { model.openFolder(n) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: n.isDirectory ? "folder" : "doc").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.lilac).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(n.name).font(.ui(15, .semibold)).lineLimit(1).truncationMode(.middle)
                            if n.isDirectory { Text(Format.plural(n.fileCount, "Datei", "Dateien")).font(.ui(13)).foregroundStyle(Theme.muted) }
                        }
                        Spacer(minLength: 12)
                        SegBar(fraction: Double(n.bytes) / Double(max(1, slice.entries.first?.bytes ?? 1)), color: Theme.lilac).frame(width: 110)
                        Text(Format.bytes(n.bytes)).font(.mono(15, .bold)).frame(width: 90, alignment: .trailing)
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).opacity(canOpen ? 1 : 0)
                    }.contentShape(.rect)
                }
                .buttonStyle(.plain).allowsHitTesting(canOpen)
                .accessibilityLabel("\(n.name), \(Format.bytes(n.bytes))")
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: n.path)]) } label: { Image(systemName: "arrow.up.forward.square").frame(width: 36, height: 36) }
                    .buttonStyle(.plain).foregroundStyle(Theme.lilac).help("Im Finder zeigen").accessibilityLabel("\(n.name) im Finder zeigen")
            }.padding(.horizontal, 8).padding(.vertical, 6)
        }
    }
}

private struct Tiles: View {
    @Environment(AppModel.self) private var model
    var slice: MapSlice
    private struct Tile: Identifiable { let id: String; let name: String; let bytes: Int64; let node: DiskNode? }

    private var tiles: [Tile] {
        // Small entries are summed up so every tile stays readable and the total is honest.
        var t = slice.shown.filter { $0.bytes > 0 }.map { Tile(id: $0.path, name: $0.name, bytes: $0.bytes, node: $0) }
        let rest = slice.restBytes
        if rest > slice.bytes / 200 || (slice.hidden > 0 && rest > 0) {
            t.append(Tile(id: "rest", name: slice.hidden > 0 ? "Sonstiges (\(Format.count(slice.hidden)))" : "Kleine Dateien", bytes: rest, node: nil))
        }
        return t.sorted { $0.bytes > $1.bytes }
    }
    var body: some View {
        GeometryReader { geo in
            let list = tiles
            let rects = Treemap.layout(list.map { Double($0.bytes) }, in: CGRect(origin: .zero, size: geo.size))
            ForEach(Array(zip(list, rects).enumerated()), id: \.element.0.id) { i, pair in
                let (t, r) = pair, shade = Theme.mapShades[min(i, Theme.mapShades.count - 1)]
                let canOpen = t.node.map { $0.isDirectory && !$0.children.isEmpty } ?? (slice.hidden > 0)
                Button { if let n = t.node { model.openFolder(n) } else { model.openRest() } } label: {
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(shade.0)
                        if r.width > 74, r.height > 40 {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(t.name, systemImage: t.node == nil ? "square.stack.3d.up" : t.node?.isDirectory == false ? "doc" : "folder").font(.ui(13, .semibold)).lineLimit(1).truncationMode(.middle)
                                Text(Format.bytes(t.bytes)).font(.mono(r.width > 150 ? 18 : 12, .bold)).lineLimit(1).minimumScaleFactor(0.7)
                                if r.height > 84 { Text(Format.percent(t.bytes, of: slice.bytes)).font(.mono(12)) }
                            }.padding(10).foregroundStyle(shade.1)
                        } else if r.width > 46, r.height > 36 {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(t.name).font(.ui(10, .semibold)).lineLimit(1).truncationMode(.tail)
                                Text(Format.bytes(t.bytes)).font(.mono(9, .bold)).lineLimit(1).minimumScaleFactor(0.7)
                            }.padding(5).foregroundStyle(shade.1)
                        }
                    }
                    .frame(width: max(0, r.width - 3), height: max(0, r.height - 3)).clipped().contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(!canOpen)
                .help("\(t.name), \(Format.bytes(t.bytes))")
                .accessibilityLabel("\(t.name), \(Format.bytes(t.bytes))")
                .offset(x: r.minX, y: r.minY)
            }
        }
    }
}

struct LogView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let sum = model.history.reduce(0) { $0 + $1.bytes }
        PageHead(title: model.history.isEmpty ? "Noch nichts gelöscht" : "\(Format.bytes(sum)) bisher entfernt",
                 text: "Jede Löschung wird protokolliert, auch die aus dem Terminal. Vorschauen tauchen hier nicht auf.") { EmptyView() }
            .task { model.loadHistory() }
        if let e = model.historyError { Banner(symbol: "exclamationmark.triangle", text: e) }
        if !model.history.isEmpty {
            let top = max(1, model.history.map(\.bytes).max() ?? 1)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("Wann").frame(width: 230, alignment: .leading); Text("Befehl").frame(width: 110, alignment: .leading)
                    Text("Was"); Spacer(); Text("Entfernt")
                }.font(.ui(14, .semibold)).padding(.vertical, 10)
                Rectangle().fill(Theme.line3).frame(height: 2)
                LazyVStack(spacing: 0) {
                    ForEach(model.history) { h in
                        HStack(spacing: 12) {
                            Text(Format.date(h.when)).frame(width: 230, alignment: .leading)
                            Text(h.command).font(.mono(13)).foregroundStyle(Theme.lilac).frame(width: 110, alignment: .leading)
                            Text(h.what).lineLimit(2)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 6) {
                                Text(Format.bytes(h.bytes)).font(.mono(14, .bold))
                                SegBar(fraction: Double(h.bytes) / Double(top), color: Theme.lilac)
                            }.frame(width: 120)
                        }.padding(.vertical, 14).accessibilityElement(children: .combine)
                        Rectangle().fill(Theme.line).frame(height: 1)
                    }
                }
            }
        }
    }
}
