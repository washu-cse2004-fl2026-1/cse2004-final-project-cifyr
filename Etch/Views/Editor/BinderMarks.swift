import SwiftUI

// The binder's edges around the page: where you are (top left) and the index tab hanging from the top edge (centre).
// Each is a finger target; the Pencil writes past them. The dog-ear back to Quick Notes is its own view so it can
// stay above the index.
struct BinderMarks: View {
    let section: String?
    let title: String
    let indexOpen: Bool
    let onOpenIndex: () -> Void
    @State private var pull: CGFloat = 0

    var body: some View {
        ZStack(alignment: .top) {
            HStack(alignment: .top, spacing: 0) {
                // The index sheet covers this corner; a half-hidden title behind its torn edge reads as clutter.
                whereYouAre
                    .opacity(indexOpen ? 0 : 1)
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            indexTab
                .opacity(indexOpen ? 0 : 1)
        }
        .padding(.horizontal, 6)
    }

    private var whereYouAre: some View {
        Button(action: onOpenIndex) {
            HStack(spacing: 8) {
                if let section {
                    Text(section)
                        .font(.graphiteSmall)
                        .foregroundStyle(GraphitePalette.faint)
                }
                Text(title)
                    .font(Font.graphiteLabel(size: 16))
                    .foregroundStyle(GraphitePalette.graphiteSoft)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .frame(maxWidth: 300, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title). Open the notebook index")
        .accessibilityIdentifier("binder-title")
    }

    // A paper tab hanging from the top edge with a torn bottom; tap it, or pull it down, to open the index.
    private var indexTab: some View {
        VStack(spacing: 0) {
            Text("notebooks")
                .font(Font.graphiteLabel(size: 15))
                .foregroundStyle(GraphitePalette.graphiteSoft)
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .background {
                    ZStack {
                        IndexTabShape().fill(GraphitePalette.sheet)
                        IndexTabShape().stroke(GraphitePalette.graphiteSoft.opacity(0.85),
                                               style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                    }
                }
            // The grip: two short pencil lines under the tab, like the prototype's pull marks.
            GraphiteSketchView(seed: "tab-grip", ink: .graphiteSoft) { pen, size in
                let mid = size.width / 2
                pen.line(mid - 11, 2, mid + 11, 1.5, width: 1.2, roughness: 0.3)
                pen.line(mid - 7, 6, mid + 7, 6, width: 1.2, roughness: 0.3)
            }
            .frame(width: 40, height: 9)
            .padding(.top, 3)
        }
        .offset(y: min(pull, 24))
        .frame(minWidth: 96, minHeight: 44, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpenIndex)
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { pull = max(0, $0.translation.height) }
                .onEnded { value in
                    withAnimation(.snappy(duration: 0.2)) { pull = 0 }
                    if value.translation.height > 30 { onOpenIndex() }
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Notebooks")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpenIndex() }
        .accessibilityIdentifier("binder-tab")
    }
}

// Sides from the top edge down, and a torn bottom edge with seeded jitter so it looks the same every launch.
private struct IndexTabShape: Shape {
    func path(in rect: CGRect) -> Path {
        var rng = SketchRNG("index-tab-tear")
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 1, y: rect.minY - 2))
        path.addLine(to: CGPoint(x: rect.minX + 2, y: rect.maxY - 3))
        var x = rect.minX + 2
        while x < rect.maxX - 2 {
            x = min(rect.maxX - 2, x + 9)
            path.addLine(to: CGPoint(x: x, y: rect.maxY - 3 + (rng.unit() - 0.5) * 4.8))
        }
        path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.minY - 2))
        return path
    }
}

// The page's top-right corner folded down toward the reader. It always leads back to Quick Notes.
struct BinderDogEar: View {
    let isQuickNotes: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .trailing, spacing: 4) {
                DogEarCorner()
                    .frame(width: isQuickNotes ? 26 : 46, height: isQuickNotes ? 26 : 46)
                if !isQuickNotes {
                    Text("quick notes")
                        .font(Font.graphiteLabel(size: 13))
                        .foregroundStyle(GraphitePalette.graphiteSoft)
                        .padding(.trailing, 14)
                }
            }
            .frame(minWidth: 72, minHeight: 60, alignment: .topTrailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isQuickNotes)
        .accessibilityLabel(isQuickNotes ? "Quick Notes is open" : "Back to Quick Notes")
        .accessibilityIdentifier("binder-quick-notes")
    }
}

// The missing corner shows the desk; the flap of paper folded over it carries two hatch lines and a pencil outline.
private struct DogEarCorner: View {
    var body: some View {
        ZStack {
            CornerGap().fill(GraphitePalette.paperShade)
            Flap().fill(GraphitePalette.sheet)
            GraphiteSketchView(seed: "dog-ear") { pen, size in
                let w = size.width, h = size.height
                pen.poly([CGPoint(x: 0, y: 0), CGPoint(x: w * 0.17, y: h * 0.87), CGPoint(x: w, y: h)], closed: true,
                         width: 1.3, roughness: 0.4)
                pen.line(w * 0.22, h * 0.5, w * 0.5, h * 0.82, width: 0.8, roughness: 0.3)
                pen.line(w * 0.26, h * 0.68, w * 0.42, h * 0.86, width: 0.8, roughness: 0.3)
            }
        }
        .accessibilityHidden(true)
    }

    private struct CornerGap: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: rect.origin)
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.closeSubpath()
            }
        }
    }

    private struct Flap: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: rect.origin)
                path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.17, y: rect.minY + rect.height * 0.87))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.closeSubpath()
            }
        }
    }
}

// Where you are in a long notebook, quietly: "3 / 17" over a short pencil ruler with a tick for this page.
// Watches the active page on its own so pages scrolling past never re-render the editor.
struct PagePositionMark: View {
    @ObservedObject var activePage: ActivePageState
    let pageIDs: [UUID]

    var body: some View {
        let position = Self.position(of: activePage.id, in: pageIDs)
        VStack(alignment: .trailing, spacing: 2) {
            Text("\(position) / \(pageIDs.count)")
                .font(Font.graphiteLabel(size: 13))
                .monospacedDigit()
                .foregroundStyle(GraphitePalette.graphiteSoft)
            GraphiteSketchView(seed: "page-ruler", ink: .faint) { pen, size in
                pen.line(0, size.height - 1, size.width, size.height - 1.5, width: 1, roughness: 0.3)
                let x = size.width * CGFloat(position - 1) / CGFloat(max(pageIDs.count - 1, 1))
                pen.line(x, 0, x, size.height, width: 1.3, roughness: 0.2)
            }
            .frame(width: 70, height: 7)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func position(of pageID: UUID?, in pageIDs: [UUID]) -> Int {
        (pageIDs.firstIndex { $0 == (pageID ?? pageIDs.first) } ?? 0) + 1
    }
}
