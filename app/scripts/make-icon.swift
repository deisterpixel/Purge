// Draws the Purge mark (same grid as LogoMark in Theme.swift) as an .iconset.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
func color(_ v: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
}
let rows = ["XXX.", "X..X", "X..X", "XXX.", "X...", "X..O"]
func png(_ px: Int) -> Data {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // macOS icons keep a margin of about 10 percent around the tile.
    let m = CGFloat(px) * 0.1, u = (CGFloat(px) - 2 * m) / 512
    c.translateBy(x: m, y: CGFloat(px) - m); c.scaleBy(x: u, y: -u)
    func rr(_ r: CGRect, _ k: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) }
    c.addPath(rr(CGRect(x: 0, y: 0, width: 512, height: 512), 114)); c.setFillColor(color(0x1b0c20)); c.fillPath()
    c.addPath(rr(CGRect(x: 5, y: 5, width: 502, height: 502), 110)); c.setStrokeColor(color(0x5b4266)); c.setLineWidth(10); c.strokePath()
    for (r, row) in rows.enumerated() {
        for (i, ch) in row.enumerated() {
            let x = 129 + CGFloat(i) * 66, y = 63 + CGFloat(r) * 66
            if ch == "." {
                c.addPath(rr(CGRect(x: x + 3, y: y + 3, width: 50, height: 50), 6)); c.setLineWidth(6); c.strokePath()
            } else {
                c.addPath(rr(CGRect(x: x, y: y, width: 56, height: 56), 8)); c.setFillColor(color(ch == "O" ? 0xff6240 : 0xdcc8ef)); c.fillPath()
            }
        }
    }
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try png(s).write(to: out.appendingPathComponent("icon_\(s)x\(s).png"))
    try png(s * 2).write(to: out.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
