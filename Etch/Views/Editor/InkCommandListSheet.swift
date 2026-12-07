import SwiftUI

// What a circled "help" opens: every word that can be written and circled, then the gestures, on a scrap of the
// sketchbook's paper. The words come from the parser's own table (InkCommandGuide), so the list keeps up with it.
struct InkCommandListSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: EtchTheme.Space.lg) {
                    section("write a word, loop it, tap") {
                        ForEach(InkCommandGuide.commands) { entry in row(entry) }
                    }
                    section("words that take more") {
                        ForEach(InkCommandGuide.patterns) { entry in row(entry) }
                    }
                    section("gestures") {
                        ForEach(InkCommandGuide.gestures) { gesture in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(gesture.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(EtchTheme.ink)
                                Text(gesture.how)
                                    .font(.subheadline)
                                    .foregroundStyle(EtchTheme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .padding(EtchTheme.Space.xl)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .graphitePaper(color: GraphitePalette.sheet)
            .navigationTitle("What you can write")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("command-list-done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("command-list-sheet")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: EtchTheme.Space.md) {
            Text(title)
                .font(.graphiteLabel(size: 19))
                .foregroundStyle(GraphitePalette.graphiteSoft)
                .graphiteUnderline(seed: "commands-\(title)")
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func row(_ entry: InkCommandGuide.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EtchTheme.ink)
            WordFlow(spacing: 6) {
                ForEach(entry.words, id: \.self) { word in
                    Text(word)
                        .font(.graphiteLabel(size: 17, relativeTo: .subheadline))
                        .foregroundStyle(GraphitePalette.graphite)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .graphiteOutline(seed: "command-\(word)", cornerRadius: 10, lineWidth: 1.1, ink: .graphiteSoft)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.title): \(entry.words.joined(separator: ", "))")
    }
}

// Lays the words out left to right, wrapping onto a new line where the next one doesn't fit.
private struct WordFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
        var y: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
