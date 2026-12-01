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
