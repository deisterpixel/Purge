import PurgeCore
import SwiftUI

/// Finds a program by name, with everything that belongs to it: the app, its
/// files, and folders that were never a Mac app, such as ComfyUI.
struct FindView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var typing: Bool

    var body: some View {
        @Bindable var model = model
        let picked = model.pickedFoundItems.count + model.pickedFoundApps.count
        let sum = model.pickedFoundBytes
        PageHead(title: "Programme restlos entfernen", text: "Findet Apps, Ordner, Modelle und Einstellungen über den Namen. Alles wandert in den Papierkorb.") {
            Button { model.planFound() } label: {
                Label(picked == 0 ? "Nichts ausgewählt" : model.mode == .preview ? "\(Format.bytes(sum)) in der Vorschau" : "\(Format.bytes(sum)) in den Papierkorb",
                      systemImage: model.mode == .preview ? "eye" : "trash")
            }.buttonStyle(CoralButton(height: 52)).disabled(picked == 0 || !model.findReady)
        }
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("Name, zum Beispiel Stable Diffusion", text: $model.findText).textFieldStyle(.plain).font(.ui(15)).focused($typing).onSubmit { model.startFind() }
            }
            .padding(.horizontal, 14).frame(height: 44)
            .background(Theme.panel, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2) }
            Button("Suchen") { model.startFind() }.buttonStyle(QuietButton(height: 44)).disabled(model.finding || NameQuery(model.findText) == nil)
        }
        .onAppear { typing = true }

        if model.finding {
            Panel {
                HStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Dein Benutzerordner wird durchsucht. Das kann ein bis zwei Minuten dauern.")
                        Text(Format.tilde(model.findProgress)).font(.mono(12)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Abbrechen") { model.cancelFind() }.buttonStyle(QuietButton())
                }
            }
        } else if let e = model.findError {
            Banner(symbol: "exclamationmark.triangle", text: e)
        } else if let q = model.findQuery, let r = model.findResult {
            results(q, r)
        } else {
            Text("Gib den Namen ein, auch von Programmen ohne eigene App. Die Suche liest nur und verändert nichts.").foregroundStyle(Theme.muted)
        }
    }

    @ViewBuilder private func results(_ q: NameQuery, _ r: NameSearchResult) -> some View {
        let apps = model.foundApps, items = model.foundItems
        VStack(alignment: .leading, spacing: 6) {
            Text("\(Format.plural(apps.count + items.count, "Fund", "Funde")) für „\(q.text)“").font(.ui(20, .bold)).accessibilityAddTraits(.isHeader)
            if !q.related.isEmpty { Text("Auch gesucht: \(q.related.joined(separator: ", ")) und einzelne große Modell-Dateien.").font(.ui(13)).foregroundStyle(Theme.muted) }
            Text("Purge vergleicht nur Namen. Sieh dir jeden Fund an, bevor du ihn anhakst.").font(.ui(13)).foregroundStyle(Theme.muted)
            if model.appsLoading { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Installierte Apps werden noch gesucht. Danach kannst du entfernen.").font(.ui(13)).foregroundStyle(Theme.muted) } }
            ForEach(r.pointers, id: \.path) { Text("\(Format.tilde($0.path)) ist nur eine Verknüpfung auf \(Format.tilde($0.target)). Purge folgt ihr nicht.").font(.ui(13)).foregroundStyle(Theme.warnFg).fixedSize(horizontal: false, vertical: true) }
            if let e = model.appsError { Text("Installierte Apps fehlen hier: \(e)").font(.ui(13)).foregroundStyle(Theme.warnFg) }
            if r.unreadable > 0 { Text("\(Format.plural(r.unreadable, "Ordner war", "Ordner waren")) nicht lesbar.\(model.hasFullDiskAccess ? "" : " Mit Festplattenvollzugriff sieht Purge mehr.")").font(.ui(13)).foregroundStyle(Theme.muted) }
            if r.more > 0 { Text("Es gibt \(Format.count(r.more)) weitere, kleinere Funde. Suche genauer, um sie zu sehen.").font(.ui(13)).foregroundStyle(Theme.warnFg) }
        }
        if apps.isEmpty && items.isEmpty && model.appsLoading {
        } else if apps.isEmpty && items.isEmpty {
            Text("Nichts gefunden. Versuche den Namen des Ordners oder des Herstellers.").foregroundStyle(Theme.muted)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(apps) { a in
                    FoundRow(id: a.id, title: a.name, kind: "Installierte App", path: a.path, bytes: a.bytes, detail: "zuletzt benutzt \(Format.lastUsed(a.lastUsed))",
                             notes: ["Zugehörige Dateien siehst du im nächsten Schritt"], icon: { Image(nsImage: NSWorkspace.shared.icon(forFile: a.path)).resizable() })
                }
                ForEach(items) { i in
                    FoundRow(id: i.id, title: i.name, kind: kind(i), path: i.path, bytes: i.bytes,
                             detail: i.kind == .folder ? "\(Format.plural(i.fileCount, "Datei", "Dateien")), geändert \(Format.lastUsed(i.modified))" : "geändert \(Format.lastUsed(i.modified))",
                             notes: i.notes + (i.kind == .app ? ["Steht nicht in der Liste installierter Apps. Zugehörige Dateien musst du einzeln anhaken"] : []), icon: { Image(nsImage: NSWorkspace.shared.icon(forFile: i.path)).resizable() })
                }
            }
        }
    }
    private func kind(_ i: FoundItem) -> String {
        switch i.kind { case .folder: "Ordner"; case .file: "Datei"; case .app: "App"; case .model: "KI-Modell" }
    }
}

private struct FoundRow<Icon: View>: View {
    @Environment(AppModel.self) private var model
    var id: String, title: String, kind: String, path: String, bytes: Int64, detail: String, notes: [String]
    @ViewBuilder var icon: Icon
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 12) {
                Toggle(isOn: Binding(get: { model.findPicked.contains(id) }, set: { v in if v { model.findPicked.insert(id) } else { model.findPicked.remove(id) } })) {
                    HStack(spacing: 14) {
                        icon.frame(width: 38, height: 38).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(title).font(.ui(15, .semibold)).lineLimit(1).truncationMode(.middle)
                                Text(kind).font(.mono(11)).foregroundStyle(Theme.muted).padding(.horizontal, 6).padding(.vertical, 1)
                                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line2) }.fixedSize()
                            }
                            Text(Format.tilde(path)).font(.mono(12)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle).help(path)
                            Text(detail).font(.ui(13)).foregroundStyle(Theme.muted)
                            ForEach(notes, id: \.self) { Text($0).font(.ui(13)).foregroundStyle(Theme.warnFg).fixedSize(horizontal: false, vertical: true) }
                        }
                        Spacer(minLength: 0)
                    }
                }.toggleStyle(Check())
                Text(bytes > 0 ? Format.bytes(bytes) : "offen").font(.mono(15, .bold)).fixedSize()
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: { Image(systemName: "arrow.up.forward.square").frame(width: 36, height: 36) }
                    .buttonStyle(.plain).foregroundStyle(Theme.lilac).help("Im Finder zeigen").accessibilityLabel("\(title) im Finder zeigen")
            }.padding(.horizontal, 8).padding(.vertical, 10)
        }
    }
}
