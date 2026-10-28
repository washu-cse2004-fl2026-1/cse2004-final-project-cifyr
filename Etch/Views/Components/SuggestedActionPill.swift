import SwiftUI

struct SuggestedActionPill: View {
    let suggestion: EtchSuggestion
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: suggestion.intent.symbol)
                    .font(.system(size: 13, weight: .semibold))
                VStack(alignment: .leading, spacing: 1) {
                    Text(suggestion.intent.title)
                        .font(.subheadline.weight(.semibold))
                    Text(suggestion.reason)
                        .font(.caption2)
                        .foregroundStyle(EtchTheme.muted)
                }
                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(EtchTheme.muted)
            }
            .foregroundStyle(EtchTheme.ink)
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .frame(minHeight: 48)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay { Capsule().stroke(EtchTheme.line) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Suggested: \(suggestion.intent.title)")
        .accessibilityHint(suggestion.reason)
    }
}
