#if DEBUG
import SwiftUI

/// Every Graphite piece on one sheet of paper. Launch with ETCH_GRAPHITE_GALLERY=1 to see it.
struct GraphiteGallery: View {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["ETCH_GRAPHITE_GALLERY"] == "1" }

    @State private var activeRow = 0
    @State private var wobble: CGFloat = 1

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                palette
                shapes
                labels
                HStack(alignment: .top, spacing: 40) {
                    VStack(alignment: .leading, spacing: 26) {
                        island
                        icons
                    }
                    .frame(width: 420, alignment: .leading)
                    switcher
                        .frame(width: 440)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 48)
            .padding(.vertical, 36)
        }
        .foregroundStyle(GraphitePalette.graphite)
        .graphitePaper()
        .environment(\.graphiteWobble, wobble)
        .task {
            graphiteLogger.info("Graphite gallery shown; font available: \(GraphiteFont.isAvailable)")
            // ETCH_GRAPHITE_GALLERY_ROW pins the circled row, so a screenshot shows a finished loop.
            if let pinned = ProcessInfo.processInfo.environment["ETCH_GRAPHITE_GALLERY_ROW"].flatMap(Int.init) {
                activeRow = min(max(pinned, 0), SwitcherRow.samples.count - 1)
                return
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.4))
                activeRow = (activeRow + 1) % SwitcherRow.samples.count
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("graphite kit")
                .font(.graphiteLabel(size: 30))
                .graphiteUnderline(seed: "gallery-title")
            HStack(spacing: 12) {
                Text("wobble \(wobble, specifier: "%.2f")").font(.graphiteSmall).foregroundStyle(GraphitePalette.graphiteSoft)
                Slider(value: $wobble, in: 0...2.5).frame(width: 220).tint(GraphitePalette.graphiteSoft)
            }
        }
    }

    private var palette: some View {
        section("palette") {
            HStack(spacing: 14) {
                swatch("paper", GraphitePalette.paper)
                swatch("shade", GraphitePalette.paperShade)
                swatch("sheet", GraphitePalette.sheet)
                swatch("graphite", GraphitePalette.graphite)
                swatch("soft", GraphitePalette.graphiteSoft)
                swatch("faint", GraphitePalette.faint)
                swatch("blue", GraphitePalette.pencilBlue)
                swatch("ghost", GraphitePalette.eraserGhost)
            }
        }
    }

    private func swatch(_ name: String, _ color: Color) -> some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 6).fill(color)
                .frame(width: 40, height: 30)
                .graphiteOutline(seed: "swatch:" + name, cornerRadius: 6, lineWidth: 1.1)
            Text(name).font(.graphiteLabel(size: 13)).foregroundStyle(GraphitePalette.graphiteSoft)
        }
    }

    private var shapes: some View {
        section("shapes") {
            HStack(alignment: .center, spacing: 22) {
                SketchRoundedRect(cornerRadius: 12, seed: "g:rr").frame(width: 92, height: 60)
                SketchCapsule(seed: "g:cap").frame(width: 110, height: 44)
                SketchCircle(seed: "g:circle").frame(width: 56, height: 56)
                SketchLine(seed: "g:line", lineWidth: 1.4, roughness: 1).frame(width: 90, height: 10)
                GraphiteStroke(.polyline([UnitPoint(x: 0.5, y: 0), UnitPoint(x: 1, y: 1), UnitPoint(x: 0, y: 1)],
                                         closed: true), seed: "g:tri", lineWidth: 1.4, roughness: 0.5)
                    .frame(width: 54, height: 46)
                GraphiteStroke(.path(SendablePath(Self.wave)), seed: "g:wave", lineWidth: 1.5)
                    .frame(width: 90, height: 40)
            }
            HStack(spacing: 22) {
                ForEach([0.0, 1.0, 2.5], id: \.self) { w in
                    VStack(spacing: 6) {
                        SketchRoundedRect(cornerRadius: 10, seed: "g:w").frame(width: 92, height: 40)
                            .environment(\.graphiteWobble, w)
                        Text("wobble \(w, specifier: "%.1f")").font(.graphiteLabel(size: 13))
                            .foregroundStyle(GraphitePalette.graphiteSoft)
                    }
                }
                GraphiteCircleMark(isDrawn: true, seed: "g:loop").frame(width: 120, height: 44)
            }
        }
    }

    private static let wave: CGPath = {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 20))
        path.addCurve(to: CGPoint(x: 45, y: 20), control1: CGPoint(x: 15, y: -5), control2: CGPoint(x: 30, y: -5))
        path.addCurve(to: CGPoint(x: 90, y: 20), control1: CGPoint(x: 60, y: 45), control2: CGPoint(x: 75, y: 45))
        return path
    }()

    private var labels: some View {
        section("labels") {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                Text("Quick Notes").font(.graphiteLabel(size: 21))
                Text("Midterm 2 Question Bank").font(.graphiteLabel(size: 19))
                Text("MEC · 12 pp").font(.graphiteSmall).foregroundStyle(GraphitePalette.graphiteSoft)
            }
            HStack(spacing: 24) {
                Text("new notebook").font(.graphiteLabel(size: 17))
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .graphiteOutline(seed: "g:button", cornerRadius: 10)
                Text("fingers draw").font(.graphiteLabel(size: 17))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .graphiteCircled(true, seed: "g:chosen")
                Text("underlined").font(.graphiteLabel(size: 17)).graphiteUnderline(seed: "g:ul")
            }
        }
    }

    private var island: some View {
        section("island") {
            HStack(spacing: 2) {
                GraphiteIcon(.notebooks).frame(width: 52, height: 52)
                SketchLine(from: .top, to: .bottom, seed: "g:sep", lineWidth: 1, roughness: 0.4)
                    .frame(width: 2, height: 30)
                GraphiteIcon(.pencil, accent: .pencilBlue).frame(width: 52, height: 52)
                GraphiteIcon(.undo).frame(width: 52, height: 52)
            }
            .padding(.horizontal, 12)
            .frame(height: 60)
            .background(Capsule().fill(GraphitePalette.sheet.opacity(0.93)).padding(5))
            .overlay { SketchCapsule(seed: "island").padding(5) }
        }
    }

    private var icons: some View {
        section("icons") {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(78), spacing: 6), count: 5), alignment: .leading, spacing: 10) {
                ForEach(GraphiteIconName.allCases, id: \.self) { name in
                    VStack(spacing: 2) {
                        GraphiteIcon(name, size: name.viewBox == 30 ? 30 : 26,
                                     accent: name == .highlighter ? .pencilBlue : nil)
                            .frame(width: 44, height: 44)
                        Text(name.rawValue).font(.graphiteLabel(size: 12)).foregroundStyle(GraphitePalette.graphiteSoft)
                    }
                }
            }
        }
    }

    private var switcher: some View {
        GraphiteSheet(seed: "sheet") {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    GraphiteIcon(.search, size: 26)
                    Text("find a notebook").font(.graphiteLabel(size: 22)).foregroundStyle(GraphitePalette.faint)
                    Spacer()
                }
                .frame(height: 54)
                .overlay(alignment: .bottom) {
                    SketchLine(from: UnitPoint(x: 0, y: 0.5), to: UnitPoint(x: 1, y: 0.4), seed: "ul", lineWidth: 1.3,
                               roughness: 0.6).frame(height: 10).offset(y: 3)
                }
                ForEach(Array(SwitcherRow.samples.enumerated()), id: \.offset) { index, row in
                    if let label = row.sectionLabel { sectionLabel(label, seed: "lab\(index)") }
                    HStack(spacing: 12) {
                        GraphiteIcon(row.icon, size: 26)
                        Text(row.name).font(.graphiteLabel(size: index == 0 ? 21 : 19)).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(row.meta).font(.graphiteSmall).foregroundStyle(GraphitePalette.graphiteSoft)
                    }
                    .padding(.leading, 6).padding(.trailing, 22)
                    .frame(minHeight: 46)
                    .graphiteCircled(activeRow == index, seed: "loop\(index)")
                }
                SketchLine(seed: "hint", lineWidth: 0.8, roughness: 0.3).frame(height: 6).padding(.top, 10)
                HStack(spacing: 16) {
                    Text("arrows move").font(.graphiteSmall)
                    Text("enter opens").font(.graphiteSmall)
                    Text("Q quick notes").font(.graphiteSmall)
                }
                .foregroundStyle(GraphitePalette.graphiteSoft)
                .padding(.top, 6)
            }
        }
        .padding(.top, 20)
    }

    private func sectionLabel(_ text: String, seed: String) -> some View {
        HStack(spacing: 10) {
            Text(text).font(.graphiteSmall).foregroundStyle(GraphitePalette.graphiteSoft)
            SketchLine(seed: seed, lineWidth: 0.9, roughness: 0.3).frame(height: 6)
        }
        .padding(.top, 14).padding(.bottom, 2).padding(.horizontal, 4)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionLabel(title, seed: "section:" + title)
            content()
        }
    }
}

private struct SwitcherRow {
    let name: String
    let meta: String
    let icon: GraphiteIconName
    let sectionLabel: String?

    static let samples: [SwitcherRow] = [
        SwitcherRow(name: "Quick Notes", meta: "open · Q", icon: .dogEar, sectionLabel: nil),
        SwitcherRow(name: "Midterm 2 Question Bank", meta: "MEC · 12 pp", icon: .page, sectionLabel: "recent"),
        SwitcherRow(name: "[Lecture] Ortho/Least Squares", meta: "MTX canvas", icon: .canvas, sectionLabel: nil),
        SwitcherRow(name: "exam2_2025_student", meta: "ACCT · pdf · 15 pp", icon: .pdf, sectionLabel: nil),
        SwitcherRow(name: "MEC", meta: "2 notebooks", icon: .folder, sectionLabel: "sections"),
        SwitcherRow(name: "MTX", meta: "2 notebooks", icon: .folder, sectionLabel: nil),
        SwitcherRow(name: "new notebook", meta: "", icon: .plus, sectionLabel: nil),
    ]
}
#endif
