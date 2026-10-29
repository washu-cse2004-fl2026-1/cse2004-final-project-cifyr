import SwiftUI

// The quick menu a user summons by drawing a bar (or circling "menu"); every pick goes through the session's undo history.
struct InkMenuView: View {
    @ObservedObject var tools: InkToolState
    let currentPaper: PaperStyle?
    let showsNewPage: Bool
    let onAction: (InkGestureSemanticAction) -> Void
    let onMore: () -> Void

    static let size = CGSize(width: 500, height: 120)
    private static let widths: [CGFloat] = [2, 4, 7, 12]

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                tool(.pen, symbol: "pencil.tip", label: "Pen")
                tool(.marker, symbol: "highlighter", label: "Highlighter")
                tool(.eraser, symbol: "eraser", label: "Eraser")
                divider
                ForEach(InkGestureColor.allCases, id: \.self) { color in
                    let index = InkGestureColor.allCases.firstIndex(of: color) ?? 0
                    item(label: color.rawValue.capitalized, selected: tools.colorIndex == index && tools.tool != .eraser) {
                        Circle()
                            .fill(Color(uiColor: InkToolState.palette[index]))
                            .frame(width: 20, height: 20)
                    } action: {
                        onAction(.color(color))
                    }
                }
                divider
                ForEach(Self.widths, id: \.self) { width in
                    item(label: "\(Int(width)) point", selected: tools.penWidth == Double(width)) {
                        Circle()
                            .fill(EtchTheme.ink)
                            .frame(width: 4 + width * 1.1, height: 4 + width * 1.1)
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
                symbolItem("arrow.uturn.backward", label: "Undo") { onAction(.undo) }
                symbolItem("arrow.uturn.forward", label: "Redo") { onAction(.redo) }
                symbolItem("doc.on.clipboard", label: "Paste") { onAction(.paste) }
                if showsNewPage {
                    symbolItem("plus.rectangle.portrait", label: "New page") { onAction(.newPage) }
                }
                divider
                symbolItem("ellipsis", label: "More settings", action: onMore)
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(EtchTheme.line.opacity(0.8), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.12), radius: 22, y: 8)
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
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(EtchTheme.ink)
                .frame(width: 44, height: 44)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(EtchTheme.accentSoft)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(InkMenuButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
