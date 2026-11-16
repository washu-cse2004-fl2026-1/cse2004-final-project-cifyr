import SwiftUI

// The binder's edges around the page: where you are (top left) and the index tab hanging from the top edge (centre).
// Each is a finger target; the Pencil writes past them. The dog-ear back to Quick Notes is its own view so it can
// stay above the index.
struct BinderMarks: View {
    let section: String?
    let title: String
    let indexOpen: Bool
    let onOpenIndex: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            // The title gets the space left of the tab, so long names aren't cut while the bar sits empty.
            GeometryReader { proxy in
                HStack(alignment: .top, spacing: 0) {
                    // The index sheet covers this corner; a half-hidden title behind its torn edge reads as clutter.
                    whereYouAre
                        .frame(maxWidth: max(160, proxy.size.width / 2 - 70), alignment: .leading)
                        .opacity(indexOpen ? 0 : 1)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 52)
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
                    .font(Font.graphiteLabel(size: 17))
                    .foregroundStyle(GraphitePalette.graphiteSoft)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.9)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title). Open the notebook index")
        .accessibilityIdentifier("binder-title")
    }

    // A paper tab hanging from the top edge with a torn bottom; tap it to open the index.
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
        .frame(minWidth: 96, minHeight: 44, alignment: .top)
        .contentShape(Rectangle())
        // A tap only: pulling down from the top edge is the system's swipe, and it wins on a device.
        .onTapGesture(perform: onOpenIndex)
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

// The page's top-right corner folded down toward the reader. Away from Quick Notes it leads there; on Quick Notes
// it leads back to the notebook you just left, so the corner toggles between the two in one tap.
struct BinderDogEar: View {
    let isQuickNotes: Bool
    let returnTitle: String?
    let action: () -> Void

    private var label: String? { isQuickNotes ? returnTitle.map { "back to \($0)" } : "quick notes" }

    var body: some View {
        // Nothing to go back to from a fresh Quick Notes, so there's no corner at all rather than a dead one.
        if let label {
            Button(action: action) {
                VStack(alignment: .trailing, spacing: 4) {
                    DogEarCorner()
                        .frame(width: 46, height: 46)
                    // On a scrap of paper, so it stays readable over a PDF's printed margin.
                    Text(label)
                        .font(Font.graphiteLabel(size: 15))
                        .foregroundStyle(GraphitePalette.graphiteSoft)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 220, alignment: .trailing)
                        .padding(.horizontal, 5)
                        .background(GraphitePalette.sheet.opacity(0.92), in: RoundedRectangle(cornerRadius: 3))
                        .padding(.trailing, 10)
                }
                .frame(minWidth: 72, minHeight: 60, alignment: .topTrailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isQuickNotes ? "Back to \(returnTitle ?? "the last notebook")" : "Back to Quick Notes")
            .accessibilityIdentifier("binder-quick-notes")
        }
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
            // Rounded system digits: the hand-lettered "1" is a bare stroke that reads as "I".
            Text("\(position) / \(pageIDs.count)")
                .font(.system(size: 15, design: .rounded).monospacedDigit())
                .foregroundStyle(GraphitePalette.graphiteSoft)
            GraphiteSketchView(seed: "page-ruler", ink: .graphiteSoft) { pen, size in
                pen.line(0, size.height - 1, size.width, size.height - 1.5, width: 1, roughness: 0.3)
                let x = size.width * CGFloat(position - 1) / CGFloat(max(pageIDs.count - 1, 1))
                pen.line(x, 0, x, size.height, width: 1.3, roughness: 0.2)
            }
            .frame(width: 70, height: 7)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(GraphitePalette.sheet.opacity(0.92), in: RoundedRectangle(cornerRadius: 4))
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func position(of pageID: UUID?, in pageIDs: [UUID]) -> Int {
        (pageIDs.firstIndex { $0 == (pageID ?? pageIDs.first) } ?? 0) + 1
    }
}
