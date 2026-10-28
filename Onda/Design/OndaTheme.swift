import SwiftUI

enum OndaTheme {
    static let canvas = Color(red: 0.973, green: 0.957, blue: 0.925)
    static let shell = Color(red: 0.925, green: 0.902, blue: 0.855)
    static let panel = Color(red: 0.992, green: 0.984, blue: 0.965)
    static let ink = Color(red: 0.105, green: 0.102, blue: 0.094)
    static let muted = Color(red: 0.40, green: 0.38, blue: 0.34)
    static let line = Color.black.opacity(0.09)
    static let accent = Color(red: 0.694, green: 0.306, blue: 0.267)
    static let accentSoft = Color(red: 0.914, green: 0.745, blue: 0.682)
    static let moss = Color(red: 0.302, green: 0.396, blue: 0.329)
    static let plum = Color(red: 0.392, green: 0.286, blue: 0.357)

    static func coverColor(_ style: CoverStyle) -> Color {
        switch style {
        case .clay: accent
        case .moss: moss
        case .ink: Color(red: 0.17, green: 0.18, blue: 0.18)
        case .sand: Color(red: 0.60, green: 0.49, blue: 0.35)
        case .plum: plum
        }
    }
}

struct OndaCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(OndaTheme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(OndaTheme.line, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.06), radius: 16, y: 6)
    }
}

extension View {
    func ondaCard() -> some View { modifier(OndaCardModifier()) }
}

struct OndaIconButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(selected ? Color.white : OndaTheme.ink)
            .frame(width: 44, height: 44)
            .background(selected ? OndaTheme.ink : Color.white.opacity(configuration.isPressed ? 0.5 : 0.82))
            .clipShape(Circle())
            .overlay { Circle().stroke(OndaTheme.line) }
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

