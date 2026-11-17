#if DEBUG
import OSLog
import SwiftUI

/// ETCH_INKBLOT_DEMO=1 shows the inkblot over two stand-in pages; ETCH_INKBLOT_PROGRESS=<0...1> freezes it for
/// screenshots (ETCH_INKBLOT_SOLID=1 freezes the held, solid state), otherwise it loops every 2 s.
/// ETCH_INKBLOT_SWAP_DELAY=<s> makes the loop's page swap that slow, as a slow notebook open would.
/// ETCH_INKBLOT_SEED picks the noise.
enum InkblotDemo {
    static var isEnabled: Bool { ProcessInfo.processInfo.environment["ETCH_INKBLOT_DEMO"] == "1" }
    static var frozenProgress: Double? {
        ProcessInfo.processInfo.environment["ETCH_INKBLOT_PROGRESS"].flatMap(Double.init)
    }
    static var frozenSolidity: Double {
        ProcessInfo.processInfo.environment["ETCH_INKBLOT_SOLID"] == "1" ? 1 : 0
    }
    static var swapDelay: Double {
        ProcessInfo.processInfo.environment["ETCH_INKBLOT_SWAP_DELAY"].flatMap(Double.init) ?? 0.3
    }
    static var seed: Float {
        ProcessInfo.processInfo.environment["ETCH_INKBLOT_SEED"].flatMap(Float.init) ?? 7
    }
}

struct InkblotDemoView: View {
    @StateObject private var controller = InkblotTransitionController()
    @State private var showingNew = true
    @Environment(\.displayScale) private var displayScale
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "inkblot")

    var body: some View {
        GeometryReader { proxy in
            InkblotDemoPage(kind: showingNew ? .new : .old)
                .inkblotTransition(controller)
                .task(id: proxy.size) { await play(size: proxy.size) }
        }
        .ignoresSafeArea()
    }

    private func play(size: CGSize) async {
        guard size.width > 0, size.height > 0 else { return }
        let renderer = ImageRenderer(content: InkblotDemoPage(kind: .old).frame(width: size.width, height: size.height))
        renderer.scale = displayScale
        guard let old = renderer.uiImage else {
            logger.error("Inkblot demo could not render the old page at \(size.width)x\(size.height)")
            return
        }
        if let progress = InkblotDemo.frozenProgress {
            logger.debug("Inkblot demo frozen at \(progress)")
            controller.freeze(snapshot: old, progress: progress, seed: InkblotDemo.seed,
                              solidity: InkblotDemo.frozenSolidity)
            return
        }
        let delay = InkblotDemo.swapDelay
        logger.debug("Inkblot demo looping at \(size.width)x\(size.height), swap delay \(delay) s")
        while !Task.isCancelled {
            // Same order as the editor: freeze the old page, start the ink, swap underneath, release.
            showingNew = false
            try? await Task.sleep(for: .milliseconds(300))
            controller.cover(with: old)
            controller.reveal(waitingForSwap: true)
            try? await Task.sleep(for: .seconds(delay))
            showingNew = true
            controller.swapDone()
            try? await Task.sleep(for: .seconds(max(1.7, delay + 1.0)))
        }
    }
}

private struct InkblotDemoPage: View {
    enum Kind { case old, new }
    let kind: Kind

    private static let paper = Color(red: 0.957, green: 0.961, blue: 0.969)
    private static let paperNew = Color(red: 0.937, green: 0.945, blue: 0.957)
    private static let pencil = Color(red: 0.23, green: 0.235, blue: 0.245)
    private static let rule = Color(red: 0.80, green: 0.82, blue: 0.85)

    var body: some View {
        ZStack(alignment: .topLeading) {
            (kind == .old ? Self.paper : Self.paperNew)
            Canvas { context, size in
                switch kind {
                case .old:
                    var y: CGFloat = 140
                    while y < size.height {
                        context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                                       with: .color(Self.rule), lineWidth: 1)
                        y += 36
                    }
                    context.stroke(Path { $0.move(to: CGPoint(x: 96, y: 0)); $0.addLine(to: CGPoint(x: 96, y: size.height)) },
                                   with: .color(Color(red: 0.85, green: 0.70, blue: 0.70)), lineWidth: 1)
                case .new:
                    for x in stride(from: CGFloat(24), to: size.width, by: 28) {
                        for y in stride(from: CGFloat(24), to: size.height, by: 28) {
                            context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(Self.rule))
                        }
                    }
                    context.stroke(Path(ellipseIn: CGRect(x: size.width * 0.55, y: size.height * 0.35, width: 220, height: 220)),
                                   with: .color(Self.pencil), lineWidth: 2.5)
                    context.stroke(Path { $0.move(to: CGPoint(x: size.width * 0.5, y: size.height * 0.62)); $0.addCurve(to: CGPoint(x: size.width * 0.9, y: size.height * 0.58), control1: CGPoint(x: size.width * 0.6, y: size.height * 0.5), control2: CGPoint(x: size.width * 0.8, y: size.height * 0.72)) },
                                   with: .color(Self.pencil), lineWidth: 2.5)
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                Text(kind == .old ? "Organic Chemistry" : "Sketchbook")
                    .font(.system(size: 44, weight: .semibold, design: .serif))
                Text(kind == .old ? "Lecture 7 - nucleophilic substitution" : "Studies for the spring cover")
                    .font(.system(size: 22, design: .serif).italic())
                    .foregroundStyle(Self.pencil.opacity(0.7))
                ForEach(lines, id: \.self) { line in
                    Text(line).font(.system(size: 24, design: .serif))
                }
            }
            .foregroundStyle(Self.pencil)
            .padding(.leading, kind == .old ? 120 : 60)
            .padding(.top, 70)
        }
    }

    private var lines: [String] {
        switch kind {
        case .old:
            ["SN2: one step, backside attack, inversion", "rate = k[substrate][Nu]", "SN1: carbocation, racemic mix",
             "polar aprotic solvents favour SN2", "tertiary halides favour SN1 / E1", "leaving group: I > Br > Cl > F"]
        case .new:
            ["thumbnail 1 - horizon low", "thumbnail 2 - figure left third", "value: three greys only"]
        }
    }
}
#endif
