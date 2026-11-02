import SwiftUI

// The quick menu a user summons by drawing a bar (or circling "menu"); every pick goes through the session's undo history.
struct InkMenuView: View {
    @ObservedObject var tools: InkToolState
    let currentPaper: PaperStyle?
    let showsNewPage: Bool
    let onAction: (InkGestureSemanticAction) -> Void
    let onMore: () -> Void
    var onGuide: () -> Void = {}

    // Ten 44 pt items, two dividers and the padding; placement uses it to keep the menu clear of the rail.
    static let size = CGSize(width: 480, height: 120)
    // Fine pen first; 3.5 is the default.
    private static let widths: [CGFloat] = [2, 3.5, 6, 12]

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                tool(.pen, symbol: "pencil.tip", label: "Pen")
                tool(.marker, symbol: "highlighter", label: "Highlighter")
                tool(.eraser, symbol: "eraser", label: "Eraser")
                divider
                ForEach(InkNamedColor.palette, id: \.self) { color in
                    item(label: color.title, selected: tools.inkColor == color && tools.tool != .eraser) {
                        Circle()
                            .fill(Color(uiColor: color.uiColor))
                            .frame(width: 20, height: 20)
                    } action: {
                        onAction(.color(color))
                    }
                }
                divider
                ForEach(Self.widths, id: \.self) { width in
                    item(label: "\(Self.format(width)) point", selected: tools.penWidth == Double(width)) {
                        // Drawn in the current ink, so the dot previews the line.
                        Circle()
                            .fill(Color(uiColor: tools.color))
                            .frame(width: 4 + width * 1.3, height: 4 + width * 1.3)
                    } action: {
                        onAction(.width(width))
                    }
                }
            }
            HStack(spacing: 2) {
                ForEach(PaperStyle.allCases) { paper in
                    item(label: "\(paper.title) paper", selected: currentPaper == paper) {
                        Image(systemName: paper.symbol)
                    } action: {
                        onAction(.paper(Self.gesturePaper(paper)))
                    }
                }
                divider
                // Undo and redo live on the rail, always in reach; Paste shows only when there's ink to paste.
                if UIPasteboard.general.contains(pasteboardTypes: [InkGestureSession.inkPasteboardType]) {
                    symbolItem("doc.on.clipboard", label: "Paste") { onAction(.paste) }
                }
                if showsNewPage {
                    symbolItem("plus.rectangle.portrait", label: "New page") { onAction(.newPage) }
                }
                divider
                symbolItem("questionmark", label: "Gestures", action: onGuide)
                symbolItem("ellipsis", label: "More settings", action: onMore)
            }
        }
        .padding(8)
        .etchFloatingCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ink-menu")
    }

    private var divider: some View {
        Rectangle()
            .fill(EtchTheme.line)
            .frame(width: 1, height: 24)
            .padding(.horizontal, 5)
    }

    private func tool(_ tool: InkGestureTool, symbol: String, label: String) -> some View {
        let kind: DrawingToolKind = switch tool {
        case .pen: .pen
        case .eraser: .eraser
        case .marker: .highlighter
        }
        return item(label: label, selected: tools.tool == kind) {
            Image(systemName: symbol)
        } action: {
            onAction(.tool(tool))
        }
    }

    private func symbolItem(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        item(label: label, selected: false) {
            Image(systemName: symbol)
        } action: {
            action()
        }
    }

    private func item<Content: View>(
        label: String,
        selected: Bool,
        @ViewBuilder content: () -> Content,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            content()
                // The menu may be laid out right to left for lefties; its icons keep their own direction.
                .environment(\.layoutDirection, .leftToRight)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(EtchTheme.ink)
                .frame(width: 44, height: 44)
                .background {
                    if selected {
                        Circle().fill(EtchTheme.accentSoft)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(InkMenuButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private static func format(_ width: CGFloat) -> String {
        width.rounded() == width ? "\(Int(width))" : String(format: "%.1f", width)
    }

    private static func gesturePaper(_ paper: PaperStyle) -> InkGesturePaper {
        switch paper {
        case .blank: .blank
        case .ruled: .ruled
        case .grid: .grid
        case .dotted: .dotted
        }
    }
}

private struct InkMenuButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.snappy(duration: 0.12), value: configuration.isPressed)
    }
}
