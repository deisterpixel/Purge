import PurgeCore
import SwiftUI

struct StageSheet: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch model.stage {
            case .confirm(let job): ConfirmView(job: job)
            case .planning:
                Text("Plan wird erstellt").font(.ui(24, .bold))
                HStack(spacing: 12) { ProgressView().controlSize(.small); Text(model.progressText).font(.mono(13)).foregroundStyle(Theme.muted) }
                HStack { Spacer(); Button("Abbrechen") { model.cancelJob() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction) }
            case .running(let title, let done, let total):
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.ui(24, .bold)); Spacer()
                    Text("\(Format.count(done)) / \(Format.count(total))").font(.mono(18, .bold)).foregroundStyle(Theme.coral)
                }
                SegBar(fraction: Double(done) / Double(max(1, total)), color: Theme.coral, height: 16, segment: 8)
                Text(done >= total ? "Alles bearbeitet, der Bericht wird erstellt" : model.progressText).font(.mono(13)).foregroundStyle(Theme.muted).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                HStack { Spacer(); Button("Anhalten") { model.cancelJob() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction) }
            case .report(let r): ReportView(report: r)
            case nil: EmptyView()
            }
        }
        .padding(28).frame(width: 580)
        .background(Theme.raised).foregroundStyle(Theme.text).font(.ui(15))
        .preferredColorScheme(.dark).interactiveDismissDisabled()
    }
}

private struct PathRow: View {
    var path: String, right: String, note = "", dim = false
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 12) {
                Text(Format.tilde(path)).lineLimit(1).truncationMode(.middle).help(path)
                Spacer(minLength: 0)
                Text(right).fontWeight(.bold).fixedSize()
            }
            if !note.isEmpty { Text(note).font(.ui(12)).foregroundStyle(Theme.warnFg) }
        }
        .font(.mono(12)).foregroundStyle(dim ? Theme.muted : Theme.text).padding(.vertical, 3)
    }
}

private struct PathBox<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        ScrollView { LazyVStack(alignment: .leading, spacing: 0) { content }.padding(14) }
            .frame(height: 260).background(Theme.sidebar, in: .rect(cornerRadius: 10))
    }
}

private struct ConfirmView: View {
    @Environment(AppModel.self) private var model
    var job: Job

    private var bytes: Int64 {
        switch job {
        case .clean(let l): l.reduce(0) { $0 + $1.bytes }
        case .uninstall(let p): p.filter { !$0.running }.reduce(0) { $0 + $1.bytes }
        case .trash(let f): f.reduce(0) { $0 + $1.bytes }
        case .found(let p, let f, _): p.filter { !$0.running }.reduce(0) { $0 + $1.bytes } + f.reduce(0) { $0 + $1.bytes }
        }
    }
    private var nothing: Bool {
        if case .uninstall(let p) = job { return p.allSatisfy { $0.refusal != nil || $0.running } }
        if case .found(let p, let f, _) = job { return f.isEmpty && p.allSatisfy { $0.refusal != nil || $0.running } }
        return false
    }
    /// Finder cannot put apps back by itself.
    private var movesApps: Bool { switch job { case .uninstall, .found: true; default: false } }
    private var permanent: Bool { if case .clean = job { return true }; return false }
    private var title: String {
        if model.mode == .preview { return "Vorschau für \(Format.bytes(bytes))" }
        return permanent ? "\(Format.bytes(bytes)) endgültig löschen?" : "\(Format.bytes(bytes)) in den Papierkorb legen?"
    }
    private var text: String {
        if model.mode == .preview { return "Purge prüft jede Datei noch einmal und zeigt, was gelöscht würde. Es wird nichts entfernt." }
        if movesApps { return "Danach liegt alles im Papierkorb. Zum Wiederherstellen ziehst du es von dort an den alten Ort zurück. Platz wird erst frei, wenn du den Papierkorb leerst." }
        return permanent ? "Diese Dateien landen nicht im Papierkorb und lassen sich nicht zurückholen. Zwischenspeicher werden mit ihrem aktuellen Inhalt gelöscht, alles andere nur, wenn es seit der Suche unverändert ist."
            : "Du kannst sie im Finder zurücklegen. Platz wird erst frei, wenn du den Papierkorb leerst."
    }

    var body: some View {
        Image(systemName: model.mode == .preview ? "eye" : "exclamationmark.triangle").font(.system(size: 22))
            .foregroundStyle(model.mode == .preview ? Theme.bg : Theme.warnFg).frame(width: 50, height: 50)
            .background(model.mode == .preview ? Theme.lilac : Theme.warnBg, in: .rect(cornerRadius: 10)).accessibilityHidden(true)
        Text(title).font(.ui(26, .bold)).fixedSize(horizontal: false, vertical: true)
        Text(text).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        PathBox {
            switch job {
            case .clean(let l):
                ForEach(l) { PathRow(path: $0.path, right: $0.sizeKnown ? Format.bytes($0.bytes) : "Größe offen", note: $0.note) }
            case .trash(let f):
                ForEach(f) { PathRow(path: $0.path, right: Format.bytes($0.bytes)) }
            case .uninstall(let plans): planRows(plans)
            case .found(let plans, let items, let held):
                planRows(plans, also: items.map(\.path))
                if !plans.isEmpty, !items.isEmpty { Text("Weitere Funde").font(.ui(14, .bold)).padding(.top, 10) }
                ForEach(items) { PathRow(path: $0.path, right: Format.bytes($0.bytes), note: $0.notes.joined(separator: ". ")) }
                if !held.isEmpty { Text("Bleibt vorerst liegen").font(.ui(14, .bold)).padding(.top, 10) }
                ForEach(held) { PathRow(path: $0.item.path, right: "bleibt", note: $0.reason, dim: true) }
            }
        }
        HStack {
            Spacer()
            Button("Abbrechen") { model.stage = nil }.buttonStyle(QuietButton(height: 46)).keyboardShortcut(.cancelAction)
            // No default key in live mode: Return must not delete by accident.
            Button(model.mode == .preview ? "Vorschau starten" : permanent ? "Endgültig löschen" : "In den Papierkorb") { model.run(job) }
                .buttonStyle(CoralButton(height: 46)).disabled(nothing)
        }
    }
    /// `also`: ticked on its own, so it must not be shown as staying.
    private func planRows(_ plans: [UninstallPlan], also: [String] = []) -> some View {
        ForEach(plans) { p in
            Text(p.name).font(.ui(14, .bold)).padding(.top, 6)
            if let r = p.refusal { Text(r).font(.ui(13)).foregroundStyle(Theme.warnFg).fixedSize(horizontal: false, vertical: true) }
            else if p.running { Text("Die App läuft noch. Beende sie und versuche es erneut.").font(.ui(13)).foregroundStyle(Theme.warnFg) }
            else if !p.note.isEmpty { Text(p.note).font(.ui(13)).foregroundStyle(Theme.muted) }
            ForEach(Array(p.entries.filter { e in e.kind == .app || e.kind == .leftover || !also.contains { e.path == $0 || e.path.hasPrefix($0 + "/") } }.enumerated()), id: \.offset) { _, e in
                let goes = e.kind == .app || e.kind == .leftover
                PathRow(path: e.path, right: goes ? (e.bytes > 0 ? Format.bytes(e.bytes) : "Größe offen") : e.kind == .system ? "braucht Admin" : "bleibt", dim: !goes || p.refusal != nil)
            }
        }
    }
}

private struct ReportView: View {
    @Environment(AppModel.self) private var model
    var report: Report

    private var title: String {
        if report.error != nil { return report.good.isEmpty ? "Das hat nicht geklappt" : "Nur teilweise erledigt" }
        if report.cancelled { return "Angehalten" }
        if report.good.isEmpty { return report.mode == .preview ? "Nichts würde entfernt" : "Nichts wurde entfernt" }
        if report.mode == .preview { return "\(Format.bytes(report.bytes)) würden \(report.toTrash ? "in den Papierkorb wandern" : "gelöscht")" }
        return report.toTrash ? "\(Format.bytes(report.bytes)) liegen im Papierkorb" : "\(Format.bytes(report.bytes)) entfernt"
    }
    private var text: String {
        if let e = report.error { return e }
        if report.cancelled { return report.mode == .preview ? "Es wurde nichts verändert." : "Was schon entfernt wurde, steht unten. Der Rest liegt noch da." }
        if report.good.isEmpty { return "Die Gründe stehen unten bei jedem Eintrag." }
        if report.mode == .preview { return "Das war nur die Vorschau, es wurde nichts verändert. Zum Löschen stellst du links auf „Löschen“ um." }
        if report.toTrash { return "Platz wird erst frei, wenn du den Papierkorb leerst." }
        return "Freier Speicher: vorher \(Format.bytes(report.freeBefore)), jetzt \(Format.bytes(report.freeAfter)). macOS gibt manchen Platz verzögert frei."
    }
    var body: some View {
        let ok = report.error == nil && !report.cancelled && !report.good.isEmpty
        Image(systemName: !ok ? "exclamationmark.triangle" : report.mode == .preview ? "eye" : "checkmark").font(.system(size: 22, weight: .bold))
            .foregroundStyle(ok ? Theme.bg : Theme.warnFg).frame(width: 50, height: 50)
            .background(ok ? Theme.lilac : Theme.warnBg, in: .rect(cornerRadius: 10)).accessibilityHidden(true)
        Text(title).font(.ui(26, .bold)).fixedSize(horizontal: false, vertical: true)
        Text(text).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        if !report.results.isEmpty {
            PathBox {
                if !report.bad.isEmpty {
                    Text("\(Format.plural(report.bad.count, "Eintrag bleibt", "Einträge bleiben")) liegen").font(.ui(13, .bold)).padding(.bottom, 4)
                    ForEach(report.bad) { PathRow(path: $0.path, right: $0.status == .failed ? "Fehler" : "behalten", note: $0.reason) }
                }
                if !report.good.isEmpty {
                    Text(report.mode == .preview ? "Würde entfernt" : "Entfernt").font(.ui(13, .bold)).padding(.top, report.bad.isEmpty ? 0 : 12).padding(.bottom, 4)
                    ForEach(report.good) { PathRow(path: $0.path, right: $0.bytes > 0 || !report.toTrash ? Format.bytes($0.bytes) : "Größe offen", note: $0.reason) }
                }
            }
        }
        HStack {
            if report.toTrash && report.mode == .live && !report.good.isEmpty {
                Button("Papierkorb öffnen") { model.openTrash() }.buttonStyle(QuietButton(height: 46))
            }
            Spacer()
            Button("Fertig") { model.stage = nil }.buttonStyle(CoralButton(height: 46)).keyboardShortcut(.defaultAction)
        }
    }
}
