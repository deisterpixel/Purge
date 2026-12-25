import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

enum Theme {
    static let bg = Color(hex: 0x170a1b)
    static let sidebar = Color(hex: 0x120716)
    static let panel = Color(hex: 0x1b0c20)
    static let raised = Color(hex: 0x221027)
    static let hover = Color(hex: 0x2c1633)
    static let line = Color(hex: 0x3a2343)
    static let line2 = Color(hex: 0x5b4266)
    static let line3 = Color(hex: 0x7d6689)
    static let text = Color(hex: 0xf4ecf8)
    static let muted = Color(hex: 0xb9a3c6)
    static let faint = Color(hex: 0x9a86a6)
    static let lilac = Color(hex: 0xc9a8e6)
    static let coral = Color(hex: 0xff6240)
    static let warnBg = Color(hex: 0x4a1d14)
    static let warnFg = Color(hex: 0xffb4a1)
    static let usedShades: [Color] = [0x6b4a7c, 0x7b5a8d, 0x5c3d6c, 0x6b4a7c, 0x84649a].map(Color.init(hex:))
    static let mapShades: [(Color, Color)] = [
        (Color(hex: 0xeadcf8), bg), (Color(hex: 0xc9a8e6), bg), (Color(hex: 0xa57fc9), bg),
        (Color(hex: 0x6f4690), .white), (Color(hex: 0x553069), .white), (Color(hex: 0x3f2150), .white),
    ]
}

extension Font {
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    static func head(_ size: CGFloat) -> Font { .system(size: size, weight: .bold).width(.expanded) }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight, design: .monospaced) }
}

/// The Purge mark: a P made of sectors, the coral one is being erased.
struct LogoMark: View {
    static let rows = ["XXX.", "X..X", "X..X", "XXX.", "X...", "X..O"]
    var body: some View {
        Canvas { ctx, size in
            let u = size.width / 512
            let tile = Path(roundedRect: CGRect(x: 6 * u, y: 6 * u, width: 500 * u, height: 500 * u), cornerRadius: 110 * u, style: .continuous)
            ctx.fill(tile, with: .color(Theme.panel))
            ctx.stroke(tile, with: .color(Theme.line2), lineWidth: 12 * u)
            for (r, row) in Self.rows.enumerated() {
                for (c, ch) in row.enumerated() {
                    let x = (129 + CGFloat(c) * 66) * u, y = (63 + CGFloat(r) * 66) * u
                    if ch == "." {
                        ctx.stroke(Path(roundedRect: CGRect(x: x + 3 * u, y: y + 3 * u, width: 50 * u, height: 50 * u), cornerRadius: 6 * u),
                                   with: .color(Theme.line2), lineWidth: 6 * u)
                    } else {
                        ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: 56 * u, height: 56 * u), cornerRadius: 8 * u),
                                 with: .color(ch == "O" ? Theme.coral : Color(hex: 0xdcc8ef)))
                    }
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

struct Wordmark: View {
    var size: CGFloat = 26
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.1) {
            Text("purge").font(.system(size: size, weight: .bold)).tracking(-0.03 * size)
            RoundedRectangle(cornerRadius: size * 0.06).fill(Theme.coral)
                .frame(width: size * 0.42, height: size * 0.72)
                .accessibilityHidden(true)
        }
        .foregroundStyle(Theme.text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Purge")
    }
}

struct CoralButton: ButtonStyle {
    var height: CGFloat = 48
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(height > 52 ? 17 : 15, .bold))
            .foregroundStyle(enabled ? Theme.bg : Theme.faint)
            .padding(.horizontal, 20).frame(minHeight: height)
            .background(enabled ? (hover ? Color(hex: 0xff8266) : Theme.coral) : Theme.hover, in: .rect(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(.rect)
            .onHover { hover = $0 }
    }
}

struct QuietButton: ButtonStyle {
    var bordered = true
    var height: CGFloat = 40
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(14, .semibold))
            .foregroundStyle(enabled ? (bordered ? Theme.text : Theme.lilac) : Theme.faint)
            .padding(.horizontal, 14).frame(minHeight: height)
            .background(hover && enabled ? Theme.hover : .clear, in: .rect(cornerRadius: 10))
            .overlay { if bordered { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2) } }
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(.rect)
            .onHover { hover = $0 }
    }
}

struct Check: ToggleStyle {
    var mixed = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(configuration.isOn || mixed ? Theme.coral : Theme.bg)
                    .strokeBorder(configuration.isOn || mixed ? Theme.coral : Theme.line3, lineWidth: 2)
                    .frame(width: 22, height: 22)
                    .overlay {
                        if configuration.isOn || mixed {
                            Image(systemName: mixed ? "minus" : "checkmark").font(.system(size: 12, weight: .black)).foregroundStyle(Theme.bg)
                        }
                    }
                configuration.label
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(mixed ? "Teilweise ausgewählt" : configuration.isOn ? "Ausgewählt" : "Nicht ausgewählt")
    }
}

/// Segmented bar used for sizes and progress.
struct SegBar: View {
    var fraction: Double
    var color: Color = Theme.faint
    var height: CGFloat = 6
    var segment: CGFloat = 5
    var body: some View {
        Canvas { ctx, size in
            let step = segment + 2
            let n = max(1, Int(size.width / step))
            let f = min(1, max(0, fraction))
            let on = f > 0 ? max(1, Int((Double(n) * f).rounded())) : 0
            for i in 0..<n {
                ctx.fill(Path(CGRect(x: CGFloat(i) * step, y: 0, width: segment, height: size.height)), with: .color(i < on ? color : Theme.line))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct IconTile: View {
    var symbol: String
    var on = false
    var dim = false
    var body: some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .medium))
            .foregroundStyle(on ? Theme.bg : dim ? Theme.line3 : Theme.lilac)
            .frame(width: 42, height: 42)
            .background(on ? Theme.coral : Theme.raised, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Theme.coral : Theme.line) }
            .accessibilityHidden(true)
    }
}

struct Panel<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        content.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line) }
    }
}
