import UIKit

struct InkNamedColor: Hashable, Sendable {
    // Lowercase with no spaces, e.g. "forestgreen"; the lookup and storage key.
    let key: String
    let name: String
    let red: Double
    let green: Double
    let blue: Double

    var title: String { name.prefix(1).uppercased() + name.dropFirst() }
    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }

    // The three palette inks are softer than their CSS namesakes so they read well on cream paper.
    static let black = InkNamedColor(key: "black", name: "black", red: 0.07, green: 0.07, blue: 0.07)
    static let red = InkNamedColor(key: "red", name: "red", red: 0.76, green: 0.18, blue: 0.16)
    static let blue = InkNamedColor(key: "blue", name: "blue", red: 0.12, green: 0.33, blue: 0.72)
    static let palette: [InkNamedColor] = [.black, .red, .blue]
}

// In an extension, so the memberwise initializer the named colors use stays.
extension InkNamedColor {
    // Any ink chosen in the color picker: keyed by its hex value ("#2a7f62"), so it saves and restores exactly, and
    // named after the closest named color so the status pill and VoiceOver still have a word for it.
    init(custom color: UIColor) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        if !color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            // A color outside RGB (a pattern, say) has no ink to give; black is what the pen would draw anyway.
            (red, green, blue) = (0, 0, 0)
        }
        // Rounded to bytes, so the ink matches what its hex key restores next launch.
        let bytes = [red, green, blue].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        let (r, g, b) = (Double(bytes[0]) / 255, Double(bytes[1]) / 255, Double(bytes[2]) / 255)
        self.init(key: String(format: "#%02x%02x%02x", bytes[0], bytes[1], bytes[2]),
                  name: InkColorCatalog.nearestName(red: r, green: g, blue: b), red: r, green: g, blue: b)
    }

    // Nil unless `hex` is "#" and six hex digits.
    init?(hex: String) {
        let digits = hex.lowercased()
        guard digits.count == 7, digits.hasPrefix("#"), let value = UInt32(digits.dropFirst(), radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xFF) / 255, green = Double((value >> 8) & 0xFF) / 255, blue = Double(value & 0xFF) / 255
        self.init(key: digits, name: InkColorCatalog.nearestName(red: red, green: green, blue: blue), red: red, green: green, blue: blue)
    }

    var isCustom: Bool { key.hasPrefix("#") }
}

enum InkColorCatalog {
    static func color(named text: String) -> InkNamedColor? {
        if let custom = InkNamedColor(hex: text.trimmingCharacters(in: .whitespaces)) { return custom }
        let key = text.lowercased()
            .replacingOccurrences(of: "grey", with: "gray")
            .filter { $0.isLetter }
        return colors[key]
    }

    static var allKeys: [String] { Array(colors.keys) }

    // The named color nearest in RGB; aliases sharing a value (navy, navy blue) resolve to the shorter name.
    static func nearestName(red: Double, green: Double, blue: Double) -> String {
        let nearest = colors.values.min { lhs, rhs in
            let left = distance(lhs, red, green, blue), right = distance(rhs, red, green, blue)
            if left != right { return left < right }
            return lhs.name.count != rhs.name.count ? lhs.name.count < rhs.name.count : lhs.name < rhs.name
        }
        return nearest?.name ?? "ink"
    }

    private static func distance(_ color: InkNamedColor, _ red: Double, _ green: Double, _ blue: Double) -> Double {
        let dr = color.red - red, dg = color.green - green, db = color.blue - blue
        return dr * dr + dg * dg + db * db
    }
    static var allNames: [String] { colors.values.map(\.name) }

    private static let colors: [String: InkNamedColor] = {
        var table: [String: InkNamedColor] = [:]
        for entry in source.split(separator: ",") {
            let parts = entry.split(separator: ":")
            guard parts.count == 2, let value = UInt32(parts[1].trimmingCharacters(in: .whitespaces), radix: 16) else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let key = name.filter { $0.isLetter }
            table[key] = InkNamedColor(
                key: key,
                name: name,
                red: Double((value >> 16) & 0xFF) / 255,
                green: Double((value >> 8) & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255
            )
        }
        for color in InkNamedColor.palette { table[color.key] = color }
        return table
    }()

    // CSS named colors plus common names people write.
    private static let source = """
    alice blue:f0f8ff, antique white:faebd7, aqua:00ffff, aquamarine:7fffd4, azure:f0ffff, beige:f5f5dc, bisque:ffe4c4,
    blanched almond:ffebcd, blue violet:8a2be2, brown:a52a2a, burlywood:deb887, cadet blue:5f9ea0, chartreuse:7fff00,
    chocolate:d2691e, coral:ff7f50, cornflower blue:6495ed, cornsilk:fff8dc, crimson:dc143c, cyan:00ffff, dark blue:00008b,
    dark cyan:008b8b, dark goldenrod:b8860b, dark gray:a9a9a9, dark green:006400, dark khaki:bdb76b, dark magenta:8b008b,
    dark olive green:556b2f, dark orange:ff8c00, dark orchid:9932cc, dark red:8b0000, dark salmon:e9967a, dark sea green:8fbc8f,
    dark slate blue:483d8b, dark slate gray:2f4f4f, dark turquoise:00ced1, dark violet:9400d3, deep pink:ff1493,
    deep sky blue:00bfff, dim gray:696969, dodger blue:1e90ff, firebrick:b22222, floral white:fffaf0, forest green:228b22,
    fuchsia:ff00ff, gainsboro:dcdcdc, ghost white:f8f8ff, gold:ffd700, goldenrod:daa520, gray:808080, green:008000,
    green yellow:adff2f, honeydew:f0fff0, hot pink:ff69b4, indian red:cd5c5c, indigo:4b0082, ivory:fffff0, khaki:f0e68c,
    lavender:e6e6fa, lavender blush:fff0f5, lawn green:7cfc00, lemon chiffon:fffacd, light blue:add8e6, light coral:f08080,
    light cyan:e0ffff, light goldenrod yellow:fafad2, light gray:d3d3d3, light green:90ee90, light pink:ffb6c1,
    light salmon:ffa07a, light sea green:20b2aa, light sky blue:87cefa, light slate gray:778899, light steel blue:b0c4de,
    light yellow:ffffe0, lime:00ff00, lime green:32cd32, linen:faf0e6, magenta:ff00ff, maroon:800000,
    medium aquamarine:66cdaa, medium blue:0000cd, medium orchid:ba55d3, medium purple:9370db, medium sea green:3cb371,
    medium slate blue:7b68ee, medium spring green:00fa9a, medium turquoise:48d1cc, medium violet red:c71585,
    midnight blue:191970, mint cream:f5fffa, misty rose:ffe4e1, moccasin:ffe4b5, navajo white:ffdead, navy:000080,
    navy blue:000080, old lace:fdf5e6, olive:808000, olive drab:6b8e23, orange:ffa500, orange red:ff4500, orchid:da70d6,
    pale goldenrod:eee8aa, pale green:98fb98, pale turquoise:afeeee, pale violet red:db7093, papaya whip:ffefd5,
    peach puff:ffdab9, peru:cd853f, pink:ffc0cb, plum:dda0dd, powder blue:b0e0e6, purple:800080, rebecca purple:663399,
    rosy brown:bc8f8f, royal blue:4169e1, saddle brown:8b4513, salmon:fa8072, sandy brown:f4a460, sea green:2e8b57,
    seashell:fff5ee, sienna:a0522d, silver:c0c0c0, sky blue:87ceeb, slate blue:6a5acd, slate gray:708090, snow:fffafa,
    spring green:00ff7f, steel blue:4682b4, tan:d2b48c, teal:008080, thistle:d8bfd8, tomato:ff6347, turquoise:40e0d0,
    violet:ee82ee, wheat:f5deb3, white:ffffff, white smoke:f5f5f5, yellow:ffff00, yellow green:9acd32,
    amber:ffbf00, army green:4b5320, baby blue:89cff0, brick red:cb4154, burgundy:800020, charcoal:36454f, cobalt:0047ab,
    cream:fffdd0, emerald:50c878, hunter green:355e3b, jade:00a86b, kelly green:4cbb17, lilac:c8a2c8, mauve:e0b0ff,
    mint:3eb489, mustard:ffdb58, neon green:39ff14, periwinkle:ccccff, rose:ff007f, ruby:e0115f, sage:9caf88,
    sapphire:0f52ba, scarlet:ff2400, light purple:cbc3e3, dark purple:301934, dark pink:e75480, sea blue:006994
    """
}
