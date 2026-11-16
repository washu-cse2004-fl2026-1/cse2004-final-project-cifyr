import CoreGraphics
import OSLog
import SwiftUI
import UIKit

let graphiteLogger = Logger(subsystem: "com.cadenwarren.etch", category: "graphite")

/// Tokens from the Etch Graphite prototype's :root. Light only: the look is drawing paper.
enum GraphitePalette {
    static let paper = Color(graphiteHex: 0xF8F9F9)
    /// The grey gap between pages (prototype --paper-gap).
    static let paperShade = Color(graphiteHex: 0xE8EBEC)
    /// Torn pad sheets, the island fill, the dog-ear face.
    static let sheet = Color(graphiteHex: 0xFBFCFC)
    static let graphite = Color(graphiteHex: 0x3A3A3A)
    static let graphiteSoft = Color(graphiteHex: 0x505357)
    // Dark enough for 4.5:1 on grained paper (it renders near #F1F2F2), so it can carry text, not only rules.
    static let faint = Color(graphiteHex: 0x666B70)
    /// Blue Col-Erase pencil: circling the active row, the chosen option.
    static let pencilBlue = Color(graphiteHex: 0x3E5F8C)
    static let pencilRed = Color(graphiteHex: 0x9A4431)
    /// Half-erased words; draw at `eraserGhostOpacity`.
    static let eraserGhost = Color(graphiteHex: 0x5F6266)
    static let eraserGhostOpacity: Double = 0.09
    /// Wash over the page while the switcher is open.
    static let wash = Color(red: 240 / 255, green: 242 / 255, blue: 243 / 255).opacity(0.52)
    static let tape = Color(graphiteHex: 0xD9D4C4)
    static let tapeOpacity: Double = 0.55
    /// Underside of the sheet's folded corner.
    static let fold = Color(graphiteHex: 0xE6E8EA)
    /// Underside of the dog-ear fold.
    static let dogEarFold = Color(graphiteHex: 0xE3E5E6)
    /// Printed PDF text and small printed labels.
    static let printed = Color(graphiteHex: 0x4D5258)
    static let printedLabel = Color(graphiteHex: 0x6E737A)
}

extension Color {
    init(graphiteHex hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// A pencil: its colour plus a grained texture so strokes read as graphite on tooth, not vector ink.
enum GraphiteInk: Hashable, Sendable, CaseIterable {
    case graphite, graphiteSoft, faint, pencilBlue, pencilRed

    var rgb: (r: Int, g: Int, b: Int) {
        switch self {
        case .graphite: (0x3A, 0x3A, 0x3A)
        case .graphiteSoft: (0x50, 0x53, 0x57)
        case .faint: (0x66, 0x6B, 0x70)
        case .pencilBlue: (0x3E, 0x5F, 0x8C)
        case .pencilRed: (0x9A, 0x44, 0x31)
        }
    }

    var color: Color { Color(red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255) }

    /// For Canvas drawing.
    var shading: GraphicsContext.Shading {
        guard let tile = GraphiteTexture.tile(for: self) else { return .color(color) }
        return .tiledImage(Image(decorative: tile, scale: GraphiteTexture.scale), origin: .zero,
                           sourceRect: CGRect(x: 0, y: 0, width: 1, height: 1), scale: 1)
    }

    /// For `Shape.stroke(_:style:)`.
    var paint: AnyShapeStyle {
        guard let tile = GraphiteTexture.tile(for: self) else { return AnyShapeStyle(color) }
        return AnyShapeStyle(ImagePaint(image: Image(decorative: tile, scale: GraphiteTexture.scale)))
    }
}

/// The prototype's `texture()`: per-pixel graphite density with a diagonal streak and specks of paper showing.
/// Colours and alpha are the prototype's at its default graphite dial (0.7): one pass reads mid grey and the
/// overlap of both passes lands near the #3A3A3A token.
enum GraphiteTexture {
    static let size = 128
    static let scale: CGFloat = 2

    private struct Tiles: @unchecked Sendable { let images: [GraphiteInk: CGImage] }

    private static let tiles: Tiles = {
        let start = Date()
        var images: [GraphiteInk: CGImage] = [:]
        for (index, ink) in GraphiteInk.allCases.enumerated() {
            if let image = make(ink: ink, seed: "ink:\(index)") {
                images[ink] = image
            } else {
                graphiteLogger.error("Graphite texture for \(String(describing: ink), privacy: .public) failed; strokes fall back to flat colour")
            }
        }
        graphiteLogger.info("Built \(images.count) graphite ink textures (\(size)px) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        return Tiles(images: images)
    }()

    static func tile(for ink: GraphiteInk) -> CGImage? { tiles.images[ink] }

    /// Texture colour and peak alpha per ink (prototype `updateTextures`, dark = 0.7).
    static func recipe(for ink: GraphiteInk) -> (r: UInt8, g: UInt8, b: UInt8, alpha: CGFloat) {
        switch ink {
        case .graphite: (54, 54, 56, 0.95)
        case .graphiteSoft: (80, 83, 87, 0.95)
        case .faint: (102, 107, 112, 0.95)
        case .pencilBlue: (62, 95, 140, 0.95)
        case .pencilRed: (154, 68, 49, 0.95)
        }
    }

    static func make(ink: GraphiteInk, seed: String) -> CGImage? {
        var rng = SketchRNG(seed)
        let (r, g, b, alpha) = recipe(for: ink)
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        for j in 0..<size {
            for i in 0..<size {
                let n = rng.unit()
                let streak = 0.5 + 0.5 * sin(CGFloat(i) * 0.9 + CGFloat(j) * 0.45 + rng.unit() * 1.2)
                // A light tooth only: chrome strokes are thin, and specks of paper showing through cost them their contrast.
                let a = alpha * (0.9 + 0.06 * n + 0.04 * streak)
                let p = (j * size + i) * 4
                // Premultiplied RGBA.
                bytes[p] = UInt8((CGFloat(r) * a).rounded())
                bytes[p + 1] = UInt8((CGFloat(g) * a).rounded())
                bytes[p + 2] = UInt8((CGFloat(b) * a).rounded())
                bytes[p + 3] = UInt8(min(255, (a * 255).rounded()))
            }
        }
        return GraphitePaper.image(fromPremultipliedRGBA: bytes, width: size, height: size)
    }
}

// MARK: - Type

enum GraphiteFont {
    static let postScriptName = "ArchitectsDaughter-Regular"

    /// Checked once; logs the outcome so a missing UIAppFonts entry shows up in Console.
    static let isAvailable: Bool = verifyRegistration()

    @discardableResult
    static func verifyRegistration() -> Bool {
        if let font = UIFont(name: postScriptName, size: 17) {
            graphiteLogger.info("Graphite label font loaded: \(font.fontName, privacy: .public) (family \(font.familyName, privacy: .public))")
            return true
        }
        let families = UIFont.familyNames.filter { $0.localizedCaseInsensitiveContains("architect") }
        graphiteLogger.error("Graphite label font \(postScriptName, privacy: .public) did not load; check UIAppFonts in Etch-Info.plist and the bundled ttf. Matching families: \(families, privacy: .public)")
        return false
    }
}

extension Font {
    /// Hand-lettered UI label (Architects Daughter), scaling with Dynamic Type; rounded system type if it is missing.
    static func graphiteLabel(size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font {
        GraphiteFont.isAvailable
            ? .custom(GraphiteFont.postScriptName, size: size, relativeTo: style)
            : .system(size: size, design: .rounded)
    }

    /// Row metadata and hints (the prototype's 14 px).
    static var graphiteSmall: Font { graphiteLabel(size: 16, relativeTo: .footnote) }
}
