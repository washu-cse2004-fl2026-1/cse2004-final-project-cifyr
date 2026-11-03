import SwiftUI

// Asked once, before anything else: which side the rail belongs on.
struct HandQuestionView: View {
    let onPick: (WritingHand) -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.08)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Text("Which hand do you write with?")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(EtchTheme.ink)
                    Text("Your tools and undo go under your other hand, out of the way of your writing.")
                        .font(.subheadline)
                        .foregroundStyle(EtchTheme.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    ForEach(WritingHand.allCases) { hand in
                        Button {
                            onPick(hand)
                        } label: {
                            VStack(spacing: 10) {
                                Image(systemName: "hand.raised")
                                    .font(.system(size: 30, weight: .regular))
                                    .scaleEffect(x: hand == .left ? -1 : 1, y: 1)
                                Text(hand.title)
                                    .font(.headline)
                            }
                            .foregroundStyle(EtchTheme.ink)
                            .frame(maxWidth: .infinity, minHeight: 104)
                            .background(EtchTheme.elevatedPanel, in: RoundedRectangle(cornerRadius: EtchTheme.Radius.panel, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: EtchTheme.Radius.panel, style: .continuous).stroke(EtchTheme.line) }
                            .contentShape(RoundedRectangle(cornerRadius: EtchTheme.Radius.panel, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(hand == .left ? "hand-left" : "hand-right")
                    }
                }
                Text("Change it anytime: tool button, then ···")
                    .font(.caption)
                    .foregroundStyle(EtchTheme.muted)
            }
            .padding(24)
            .frame(maxWidth: 440)
            .etchFloatingCard()
            .padding(.horizontal, 24)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("hand-question")
        }
    }
}
