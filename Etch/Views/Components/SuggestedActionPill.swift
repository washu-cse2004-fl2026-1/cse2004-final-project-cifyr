import SwiftUI

struct SuggestedActionPill: View {
    let suggestion: EtchSuggestion
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: EtchTheme.Space.sm) {
                Image(systemName: suggestion.intent.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(EtchTheme.accent)
                    .frame(width: 30, height: 30)
                    .background(EtchTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(suggestion.intent.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(EtchTheme.ink)
                        .lineLimit(1)
                    Text(suggestion.reason)
                        .font(.caption2)
                        .foregroundStyle(EtchTheme.muted)
                        .lineLimit(1)
                }
                .frame(maxWidth: 220, alignment: .leading)
                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(EtchTheme.muted)
            }
            .padding(.horizontal, EtchTheme.Space.sm)
            .frame(minHeight: 52)
            .background(EtchTheme.elevatedPanel, in: RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous)
                    .stroke(EtchTheme.line)
            }
            .contentShape(RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous))
        }
        .buttonStyle(EtchSuggestedActionStyle())
        .accessibilityLabel("Suggested: \(suggestion.intent.title)")
        .accessibilityHint(suggestion.reason)
    }
}

private struct EtchSuggestedActionStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.76 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.15), value: configuration.isPressed)
    }
}
