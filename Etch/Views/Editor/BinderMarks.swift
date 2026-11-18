import SwiftUI

// Where you are, top left: tapping it opens the index too. A finger target; the Pencil writes past it.
struct BinderMarks: View {
    let section: String?
    let title: String
    let indexOpen: Bool
    let onOpenIndex: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            // The title runs up to the dog-ear, so long names aren't cut while the bar sits empty.
            GeometryReader { proxy in
                HStack(alignment: .top, spacing: 0) {
                    // The index sheet covers this corner; a half-hidden title behind its torn edge reads as clutter.
                    whereYouAre
                        .frame(maxWidth: max(160, proxy.size.width - 140), alignment: .leading)
                        .opacity(indexOpen ? 0 : 1)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 52)
            .padding(.top, 8)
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
}

// The page's top-right corner folded down toward the reader: lifting it opens the binder's index, on every page.
// It sits above the index, so the same corner closes it again.
struct BinderDogEar: View {
    let indexOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // The folded corner alone says notebooks, and lifting it again closes the index: no label either way.
            DogEarCorner()
                .frame(width: 46, height: 46)
                .frame(minWidth: 72, minHeight: 60, alignment: .topTrailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(indexOpen ? "Close the notebook index" : "Notebooks")
        .accessibilityIdentifier("binder-dog-ear")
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
