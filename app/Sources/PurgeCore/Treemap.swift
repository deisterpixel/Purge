import CoreGraphics

public enum Treemap {
    /// Squarified layout. `weights` must be sorted descending; returns one rect per weight.
    public static func layout(_ weights: [Double], in rect: CGRect) -> [CGRect] {
        let total = weights.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else {
            return weights.map { _ in .zero }
        }
        let scale = Double(rect.width * rect.height) / total
        let areas = weights.map { $0 * scale }
        var out: [CGRect] = []
        var free = rect
        var i = 0
        while i < areas.count {
            let side = Double(min(free.width, free.height))
            guard side > 0, areas[i] > 0 else { out.append(.zero); i += 1; continue }
            var row = [areas[i]]
            var j = i + 1
            while j < areas.count, areas[j] > 0, worst(row + [areas[j]], side) <= worst(row, side) {
                row.append(areas[j]); j += 1
            }
            let thickness = CGFloat(row.reduce(0, +) / side)
            var offset: CGFloat = 0
            for a in row {
                let length = CGFloat(a) / thickness
                if free.width >= free.height {
                    out.append(CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length))
                } else {
                    out.append(CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness))
                }
                offset += length
            }
            if free.width >= free.height {
                free = CGRect(x: free.minX + thickness, y: free.minY, width: max(0, free.width - thickness), height: free.height)
            } else {
                free = CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: max(0, free.height - thickness))
            }
            i = j
        }
        return out
    }

    private static func worst(_ row: [Double], _ side: Double) -> Double {
        let s = row.reduce(0, +), mx = row.max() ?? 0, mn = row.min() ?? 0
        guard s > 0, mn > 0 else { return .infinity }
        return max(side * side * mx / (s * s), s * s / (side * side * mn))
    }
}
