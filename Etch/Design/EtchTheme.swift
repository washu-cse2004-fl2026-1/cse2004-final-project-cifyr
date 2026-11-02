import SwiftUI
import UIKit

enum EtchTheme {
    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 24
        static let xl: CGFloat = 32
        static let xxl: CGFloat = 48
    }

    enum Radius {
        static let control: CGFloat = 10
        static let panel: CGFloat = 16
        static let card: CGFloat = 18
    }

    enum Elevation {
        static let cardColor = Color.black.opacity(0.07)
        static let cardRadius: CGFloat = 12
        static let cardY: CGFloat = 5
        static let floatingColor = Color.black.opacity(0.13)
        static let floatingRadius: CGFloat = 24
        static let floatingY: CGFloat = 10
    }

    static let canvas = adaptive(
        light: RGB(0.969, 0.961, 0.945),
        dark: RGB(0.086, 0.082, 0.102)
    )
    static let shell = adaptive(
        light: RGB(0.902, 0.898, 0.957),
        dark: RGB(0.116, 0.106, 0.145)
    )
    static let panel = adaptive(
        light: RGB(0.992, 0.988, 0.976),
        dark: RGB(0.137, 0.125, 0.157)
    )
    static let elevatedPanel = adaptive(
        light: RGB(1.0, 0.998, 0.992),
        dark: RGB(0.169, 0.157, 0.188)
    )
    static let ink = adaptive(
        light: RGB(0.137, 0.129, 0.157),
        dark: RGB(0.961, 0.949, 0.969)
    )
    static let muted = adaptive(
        light: RGB(0.357, 0.341, 0.392),
        dark: RGB(0.731, 0.698, 0.757)
    )
    static let line = adaptive(
        light: RGB(0.824, 0.808, 0.847),
        dark: RGB(0.263, 0.239, 0.290)
    )
    static let accent = adaptive(
        light: RGB(0.353, 0.329, 0.690),
        dark: RGB(0.529, 0.502, 0.890)
    )
    static let accentFill = adaptive(
        light: RGB(0.353, 0.329, 0.690),
        dark: RGB(0.353, 0.329, 0.690)
    )
    static let onAccent = Color.white
    static let accentSoft = adaptive(
        light: RGB(0.890, 0.878, 0.973),
        dark: RGB(0.188, 0.173, 0.294)
    )
    static let destructive = adaptive(
        light: RGB(0.610, 0.216, 0.192),
        dark: RGB(0.890, 0.431, 0.400)
    )
    static let selection = adaptive(
        light: RGB(0.200, 0.500, 0.580),
        dark: RGB(0.380, 0.680, 0.760)
    )
    static let moss = adaptive(
        light: RGB(0.255, 0.365, 0.302),
        dark: RGB(0.224, 0.341, 0.278)
    )
    static let plum = adaptive(
        light: RGB(0.345, 0.235, 0.337),
        dark: RGB(0.302, 0.204, 0.294)
    )

    static func coverColor(_ style: CoverStyle) -> Color {
        switch style {
        case .clay:
            adaptive(light: RGB(0.588, 0.267, 0.235), dark: RGB(0.475, 0.204, 0.180))
        case .moss:
            moss
        case .ink:
            adaptive(light: RGB(0.137, 0.145, 0.161), dark: RGB(0.102, 0.110, 0.125))
        case .sand:
            adaptive(light: RGB(0.475, 0.373, 0.251), dark: RGB(0.392, 0.298, 0.196))
        case .plum:
            plum
        }
    }

    private struct RGB {
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat

        init(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
    }

    private static func adaptive(light: RGB, dark: RGB) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark.uiColor : light.uiColor
        })
    }
}

struct EtchCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(EtchTheme.panel)
            .clipShape(RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous)
                    .stroke(EtchTheme.line, lineWidth: 1)
            }
            .shadow(
                color: EtchTheme.Elevation.cardColor,
                radius: EtchTheme.Elevation.cardRadius,
                y: EtchTheme.Elevation.cardY
            )
    }
}

extension View {
    func etchCard() -> some View { modifier(EtchCardModifier()) }
}

struct EtchIconButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(selected ? EtchTheme.onAccent : EtchTheme.ink)
            .frame(width: 44, height: 44)
            .background(
                selected
                    ? EtchTheme.accentFill
                    : EtchTheme.elevatedPanel.opacity(configuration.isPressed ? 0.72 : 0.94)
            )
            .clipShape(Circle())
            .overlay { Circle().stroke(EtchTheme.line) }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
    }
}

// Buttons inside the tool rail: no circle of their own, a soft fill when pressed or showing an open menu.
struct RailButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(EtchTheme.ink.opacity(isEnabled ? 1 : 0.3))
            .frame(width: 48, height: 48)
            .background(
                (configuration.isPressed || selected) ? EtchTheme.accentSoft : Color.clear,
                in: Circle()
            )
            .contentShape(Circle())
    }
}
