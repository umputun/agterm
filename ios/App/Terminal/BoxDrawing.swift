import CoreGraphics

/// BoxDrawing draws the box-drawing characters agents use for tables and frames as lines that meet at the cell edges;
/// a font's glyphs for them leave gaps between cells. Characters not listed are drawn as text.
enum BoxDrawing {
    /// Arms are the lines from the cell's center to its edges, each 0 for none, 1 light or 2 heavy.
    struct Arms: Equatable {
        var up = 0
        var down = 0
        var left = 0
        var right = 0
        /// arc rounds a corner of two light arms.
        var arc = false
    }

    static func arms(_ scalar: Unicode.Scalar) -> Arms? {
        table[scalar.value]
    }

    private static func arms(_ weight: Int, _ up: Bool, _ down: Bool, _ left: Bool, _ right: Bool, arc: Bool = false) -> Arms {
        Arms(up: up ? weight : 0, down: down ? weight : 0, left: left ? weight : 0, right: right ? weight : 0, arc: arc)
    }

    private static let table: [UInt32: Arms] = {
        var table: [UInt32: Arms] = [:]
        // each shape's light and heavy code points, and the arms it has: up, down, left, right
        let shapes: [(points: (UInt32, UInt32), arms: String)] = [
            ((0x2500, 0x2501), "--lr"), ((0x2502, 0x2503), "ud--"), ((0x250C, 0x250F), "-d-r"), ((0x2510, 0x2513), "-dl-"),
            ((0x2514, 0x2517), "u--r"), ((0x2518, 0x251B), "u-l-"), ((0x251C, 0x2523), "ud-r"), ((0x2524, 0x252B), "udl-"),
            ((0x252C, 0x2533), "-dlr"), ((0x2534, 0x253B), "u-lr"), ((0x253C, 0x254B), "udlr"), ((0x2574, 0x2578), "--l-"),
            ((0x2575, 0x2579), "u---"), ((0x2576, 0x257A), "---r"), ((0x2577, 0x257B), "-d--"),
        ]
        for shape in shapes {
            let has = Array(shape.arms).map { $0 != "-" }
            table[shape.points.0] = arms(1, has[0], has[1], has[2], has[3])
            table[shape.points.1] = arms(2, has[0], has[1], has[2], has[3])
        }
        table[0x256D] = arms(1, false, true, false, true, arc: true)
        table[0x256E] = arms(1, false, true, true, false, arc: true)
        table[0x256F] = arms(1, true, false, true, false, arc: true)
        table[0x2570] = arms(1, true, false, false, true, arc: true)
        return table
    }()

    /// draw fills the arms inside `cell` as pixel-aligned bars with no anti-aliasing, so a line shares exact edges with
    /// its neighbors and shows no gap; `cell` must already sit on device pixels.
    static func draw(_ arms: Arms, in cell: CGRect, color: CGColor, scale: CGFloat, context: CGContext) {
        func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded(.down) / scale }
        context.saveGState()
        defer { context.restoreGState() }
        let light = max(1 / scale, snap(1))
        let center = CGPoint(x: snap(cell.midX - light / 2), y: snap(cell.midY - light / 2))
        if arms.arc {
            let middle = CGPoint(x: center.x + light / 2, y: center.y + light / 2)
            let ends = [arms.up > 0 ? CGPoint(x: middle.x, y: cell.minY) : nil, arms.down > 0 ? CGPoint(x: middle.x, y: cell.maxY) : nil,
                        arms.left > 0 ? CGPoint(x: cell.minX, y: middle.y) : nil, arms.right > 0 ? CGPoint(x: cell.maxX, y: middle.y) : nil]
            let found = ends.compactMap { $0 }
            guard found.count == 2 else { return }
            context.setStrokeColor(color)
            context.setLineWidth(light)
            context.move(to: found[0])
            context.addQuadCurve(to: found[1], control: middle)
            context.strokePath()
            return
        }
        context.setShouldAntialias(false)
        context.setFillColor(color)
        for (weight, bar) in bars(arms, cell: cell, center: center, light: light) where weight > 0 {
            context.fill(bar)
        }
    }

    private static func bars(_ arms: Arms, cell: CGRect, center: CGPoint, light: CGFloat) -> [(Int, CGRect)] {
        func width(_ weight: Int) -> CGFloat { CGFloat(weight) * light }
        let thick = width(max(arms.up, arms.down, arms.left, arms.right))
        return [
            (arms.left, CGRect(x: cell.minX, y: center.y, width: center.x + thick - cell.minX, height: width(arms.left))),
            (arms.right, CGRect(x: center.x, y: center.y, width: cell.maxX - center.x, height: width(arms.right))),
            (arms.up, CGRect(x: center.x, y: cell.minY, width: width(arms.up), height: center.y + thick - cell.minY)),
            (arms.down, CGRect(x: center.x, y: center.y, width: width(arms.down), height: cell.maxY - center.y)),
        ]
    }
}
