import GhosttyVt

/// ContrastFloor keeps text readable when a program chose its colors for another background.
enum ContrastFloor {
    /// ratio is WCAG AAA for body text.
    private static let ratio = 7.0

    /// raise returns `color`, or when it does not read on `background` the nearest shade of it that does. On a mid gray,
    /// where no shade reaches the ratio, that is black or white.
    /// Every channel moves by the same amount, so a near-white keeps its faint tint instead of turning vivid.
    static func raise(_ color: UInt32, on background: UInt32) -> UInt32 {
        guard contrast(color, background) < ratio else { return color }
        let darken = contrast(0, background) > contrast(0xffffff, background)
        var (fails, passes) = (0, 255)
        while passes - fails > 1 {
            let middle = (fails + passes) / 2
            if contrast(shift(color, by: darken ? -middle : middle), background) < ratio { fails = middle } else { passes = middle }
        }
        return shift(color, by: darken ? -passes : passes)
    }

    private static func shift(_ color: UInt32, by amount: Int) -> UInt32 {
        [16, 8, 0].reduce(0) { $0 | UInt32(min(max(Int(color >> $1 & 0xff) + amount, 0), 255)) << $1 }
    }

    private static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        var (first, second) = (rgb(first), rgb(second))
        return ghostty_color_contrast(&first, &second)
    }

    private static func rgb(_ color: UInt32) -> GhosttyColorRgb {
        GhosttyColorRgb(r: UInt8(color >> 16 & 0xff), g: UInt8(color >> 8 & 0xff), b: UInt8(color & 0xff))
    }
}
