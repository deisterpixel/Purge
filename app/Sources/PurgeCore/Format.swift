import Foundation

/// Sizes use decimal units, like Finder and Mole.
public enum Format {
    private static let german = Locale(identifier: "de_DE")

    public static func bytes(_ value: Int64) -> String {
        let v = Double(max(0, value))
        switch v {
        case 999_950_000_000...: return number(v / 1e12, digits: 2) + " TB"
        case 999_950_000...: return number(v / 1e9, digits: 1) + " GB"
        case 999_500...: return number(v / 1e6, digits: 0) + " MB"
        case 1_000...: return number(v / 1e3, digits: 0) + " KB"
        default: return "\(max(0, value)) B"
        }
    }

    public static func number(_ v: Double, digits: Int) -> String {
        v.formatted(.number.precision(.fractionLength(digits)).locale(german))
    }

    public static func percent(_ part: Int64, of total: Int64) -> String {
        guard total > 0 else { return "0,0 %" }
        return number(Double(part) / Double(total) * 100, digits: 1) + " %"
    }

    public static func count(_ v: Int) -> String {
        v.formatted(.number.locale(german))
    }

    public static func plural(_ n: Int, _ one: String, _ many: String) -> String {
        "\(count(n)) \(n == 1 ? one : many)"
    }

    /// "~/Library/…" for display only. Never feed the result back into a file operation.
    public static func tilde(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    public static func date(_ d: Date) -> String {
        d.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(german))
    }

    public static func lastUsed(_ d: Date?, now: Date = Date()) -> String {
        guard let d else { return "nicht erfasst" }
        let cal = Calendar(identifier: .gregorian)
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "heute" }
        if days == 1 { return "gestern" }
        if days < 14 { return "vor \(days) Tagen" }
        let months = cal.dateComponents([.month], from: d, to: now).month ?? 0
        if months < 2 { return "vor \(days / 7) Wochen" }
        if months < 24 { return "vor \(months) Monaten" }
        return "vor \(months / 12) Jahren"
    }

    public static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(d))
        if s < 60 { return "gerade eben" }
        if s < 3600 { return s / 60 == 1 ? "vor 1 Minute" : "vor \(s / 60) Minuten" }
        return s / 3600 == 1 ? "vor 1 Stunde" : "vor \(s / 3600) Stunden"
    }
}
