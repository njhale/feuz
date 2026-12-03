import Foundation

enum Palette {
    static let colors: [(name: String, hex: String)] = [
        ("blue", "#4d8dff"),
        ("pink", "#ff4fa3"),
        ("green", "#2fd27a"),
        ("orange", "#ff9640"),
        ("purple", "#a96bff"),
        ("cyan", "#2cd5f0"),
        ("yellow", "#ffd23f"),
        ("red", "#ff5a5f"),
        ("mint", "#3ee6c1"),
        ("indigo", "#6a6cff"),
        ("gray", "#9aa3b2"),
    ]

    // normalize returns a palette name or "#rrggbb" for user input, or nil if it isn't a color.
    // Bare hex needs all six digits; three-digit shorthand needs the "#" so words like "fed" aren't colors.
    static func normalize(_ input: String) -> String? {
        let s = input.trimmingCharacters(in: .whitespaces).lowercased()
        if let named = colors.first(where: { $0.name == s || ($0.name == "gray" && s == "grey") }) {
            return named.name
        }
        let hasHash = s.hasPrefix("#")
        var digits = hasHash ? String(s.dropFirst()) : s
        guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        switch digits.count {
        case 3 where hasHash: digits = digits.map { "\($0)\($0)" }.joined()
        case 6: break
        default: return nil
        }
        return "#" + digits
    }

    // hex resolves a stored color to "#rrggbb", falling back to the first palette color.
    static func hex(_ color: String) -> String {
        if let named = colors.first(where: { $0.name == color }) {
            return named.hex
        }
        return normalize(color).flatMap { $0.hasPrefix("#") ? $0 : nil } ?? colors[0].hex
    }

    static func rgb(_ color: String) -> (r: Double, g: Double, b: Double) {
        let digits = hex(color).dropFirst()
        let value = UInt32(digits, radix: 16) ?? 0
        return (Double(value >> 16 & 0xff) / 255, Double(value >> 8 & 0xff) / 255, Double(value & 0xff) / 255)
    }

    // hex(hue:) returns the "#rrggbb" color at a point on the New Timer color slider, from 0 to 1 around
    // the color wheel.
    // Colors come from OKLCH at a fixed lightness and chroma, so every hue looks equally bright and the
    // white labels read on all of them. Where a hue at that chroma falls outside sRGB, the chroma is
    // lowered until it fits.
    static func hex(hue: Double) -> String {
        let angle = hue * 2 * .pi
        var chroma = 0.18
        var rgb = oklabToLinearSRGB(l: 0.68, a: chroma * cos(angle), b: chroma * sin(angle))
        while chroma > 0, !(rgb.r >= 0 && rgb.r <= 1 && rgb.g >= 0 && rgb.g <= 1 && rgb.b >= 0 && rgb.b <= 1) {
            chroma -= 0.004
            rgb = oklabToLinearSRGB(l: 0.68, a: chroma * cos(angle), b: chroma * sin(angle))
        }
        func channel(_ linear: Double) -> Int {
            let c = min(1, max(0, linear))
            let encoded = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
            return Int((encoded * 255).rounded())
        }
        return String(format: "#%02x%02x%02x", channel(rgb.r), channel(rgb.g), channel(rgb.b))
    }

    // oklabToLinearSRGB is Björn Ottosson's OKLab to linear sRGB conversion.
    private static func oklabToLinearSRGB(l: Double, a: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let l1 = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m1 = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s1 = pow(l - 0.0894841775 * a - 1.2914855480 * b, 3)
        return (
            4.0767416621 * l1 - 3.3077115913 * m1 + 0.2309699292 * s1,
            -1.2684380046 * l1 + 2.6097574011 * m1 - 0.3413193965 * s1,
            -0.0041960863 * l1 - 0.7034186147 * m1 + 1.7076147010 * s1
        )
    }

    // autoPick chooses a color for a new bar and returns the cursor for the next pick.
    // It walks the palette from the cursor, skipping colors already on screen, and only repeats one
    // when they're all taken. Gray, the last entry, is never picked automatically.
    static func autoPick(cursor: Int, used: Set<String>) -> (color: String, cursor: Int) {
        let count = colors.count - 1
        for step in 0..<count {
            let i = (cursor + step) % count
            if !used.contains(colors[i].name) {
                return (colors[i].name, i + 1)
            }
        }
        let i = cursor % count
        return (colors[i].name, i + 1)
    }
}
