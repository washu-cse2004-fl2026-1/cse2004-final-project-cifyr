import OSLog
import SwiftUI

// The quick menu a user summons by drawing a bar (or circling "menu"); every pick goes through the session's undo history.
struct InkMenuView: View {
    @ObservedObject var tools: InkToolState
    let currentPaper: PaperStyle?
    let showsNewPage: Bool
    let onAction: (InkGestureSemanticAction) -> Void
    // Two columns beside an island docked on a side edge, two rows otherwise.
    var vertical = false
    // The most room the menu may take on screen, card included. Past it the menu scrolls instead of running off the
    // edge (a small iPad, or landscape beside a side-docked island).
    var limit = CGSize(width: CGFloat.infinity, height: .infinity)
    // The menu sits in the lower half of the screen, so a row's dropdown opens upward.
    var opensUp = false

    // What drops out of a menu control: the line widths, the papers, or (held +) the recent inks.
    enum Popout: Hashable {
        case width, paper, recents
    }

    @State private var contentSize: CGSize?
    @State private var pickingColor = false
    @State private var popout: Popout?
    // Where the + and the recent inks sit on screen, so a finger held on the + can slide onto one and let go.
    @State private var plusFrame = CGRect.zero
    @State private var recentFrames: [String: CGRect] = [:]
    @State private var litRecent: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Seven 44 pt items and a divider in the top row, two rows, and the padding; placement uses it to keep the menu clear
    // of the rail until it's measured.
    static let size = CGSize(width: 360, height: 120)
    // Fine pen first; 3.5 is the default.
    static let widths: [CGFloat] = [2, 3.5, 6, 12]
    // The card's padding around the items.
    static let inset: CGFloat = 8
    static let itemSize: CGFloat = 44
    static let itemSpacing: CGFloat = 2
    // A dropdown's padding around its items, and its gap from the control it drops from.
    static let popoutInset: CGFloat = 6
    static let popoutGap: CGFloat = 4
    static let recentPickerID = "recent-color-picker"
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "ink-menu")
    private static let glyphSize: CGFloat = 28

    var body: some View {
        let room = Self.scrollingRoom(content: contentSize, limit: limit)
        return ScrollView([.horizontal, .vertical]) {
            items
                .fixedSize()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0 }
        }
        .frame(width: room?.width, height: room?.height)
        // Until it's measured, the menu is as big as its items; a scroll view would otherwise fill the screen.
        .fixedSize(horizontal: room == nil, vertical: room == nil)
        .scrollDisabled(room == nil)
        // Clipped only while scrolling: a held item's name floats above the menu's top edge.
        .scrollClipDisabled(room == nil)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(room == nil ? .hidden : .automatic)
        .padding(Self.inset)
        .etchFloatingCard()
        // Outside the scroll view, so a dropdown reaching past the card is drawn whole and still takes taps.
        .overlayPreferenceValue(InkMenuPopoutAnchors.self) { anchors in
            GeometryReader { proxy in
                if let popout, let anchor = anchors[popout] {
                    let frame = Self.popoutFrame(popout, button: proxy[anchor], menu: CGRect(origin: .zero, size: proxy.size),
                                                 count: popoutCount(popout), vertical: vertical, opensUp: opensUp)
                    popoutCard(popout)
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ink-menu")
        // Pointing at the menu it came from.
        .background(InkColorPickerPresenter(isPresented: $pickingColor, initial: tools.color, onPick: commitPickedColor))
    }

    // The size the scroll view is held to, or nil when everything fits and it needn't scroll (or isn't measured yet).
    static func scrollingRoom(content: CGSize?, limit: CGSize) -> CGSize? {
        guard let content else { return nil }
        let room = CGSize(width: max(44, limit.width - 2 * inset), height: max(44, limit.height - 2 * inset))
        guard content.width > room.width + 0.5 || content.height > room.height + 0.5 else { return nil }
        return CGSize(width: min(content.width, room.width), height: min(content.height, room.height))
    }

    // Where a dropdown of `count` items sits, in the card's points. The widths and papers drop as a column: up or down
    // from a row, or outward beside an upright menu's far column. The recent inks are a row ending in a +: over the
    // menu's + from the row's end, or beside the + toward the middle of an upright menu. Direction comes from where
    // the control sits in the menu, so a menu mirrored for left-handers mirrors its dropdowns too.
    static func popoutFrame(_ popout: Popout, button: CGRect, menu: CGRect, count: Int, vertical: Bool, opensUp: Bool) -> CGRect {
        let run = CGFloat(count) * itemSize + CGFloat(max(0, count - 1)) * itemSpacing + 2 * popoutInset
        let across = itemSize + 2 * popoutInset
        let towardMaxX = button.midX >= menu.midX
        switch popout {
        case .width, .paper:
            let size = CGSize(width: across, height: run)
            if vertical {
                let x = towardMaxX ? button.maxX + popoutGap : button.minX - popoutGap - size.width
                return CGRect(origin: CGPoint(x: x, y: button.minY - popoutInset), size: size)
            }
            let y = opensUp ? button.minY - popoutGap - size.height : button.maxY + popoutGap
            return CGRect(origin: CGPoint(x: button.midX - size.width / 2, y: y), size: size)
        case .recents:
            let size = CGSize(width: run, height: across)
            if vertical {
                // Beside the + (first column), reaching over the second toward the page.
                let x = towardMaxX ? button.minX - popoutGap - size.width : button.maxX + popoutGap
                return CGRect(origin: CGPoint(x: x, y: button.midY - size.height / 2), size: size)
            }
            // The row's + lands on the menu's +, the inks running back along the row.
            let x = towardMaxX ? button.maxX + popoutInset - size.width : button.minX - popoutInset
            let y = opensUp ? button.minY - popoutGap - size.height : button.maxY + popoutGap
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }

    // The recent ink (or the row's +) under a finger, by the frames measured on screen.
    static func recentSlot(at point: CGPoint, frames: [String: CGRect]) -> String? {
        frames.first { $0.value.insetBy(dx: -itemSpacing, dy: -itemSpacing).contains(point) }?.key
    }

    private func popoutCount(_ popout: Popout) -> Int {
        switch popout {
        case .width: Self.widths.count
        case .paper: PaperStyle.allCases.count
        case .recents: tools.recentColors.count + 1
        }
    }

    // Tools and inks in one line, then the width and paper dropdowns and page actions; upright beside a side island,
    // two columns instead of two rows.
    private var items: some View {
        // Lines start at the same edge, beside the island, rather than centring the shorter one.
        let sections = vertical ? AnyLayout(HStackLayout(alignment: .top, spacing: 6))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        let line = vertical ? AnyLayout(VStackLayout(spacing: Self.itemSpacing)) : AnyLayout(HStackLayout(spacing: Self.itemSpacing))
        return sections {
            line {
                tool(.pen, icon: .pencil, label: "Pen")
                tool(.marker, icon: .highlighter, label: "Highlighter")
                tool(.eraser, icon: .eraser, label: "Eraser")
                divider(0)
                // The fixed inks, then the + for any other: it wears the newest of those, and holding it offers the rest.
                ForEach(InkNamedColor.palette, id: \.key) { color in
                    item(label: color.title, id: "color-\(color.key)", selected: tools.inkColor == color && tools.tool != .eraser) {
                        PencilSwatch(color: color.uiColor, seed: "menu-ink-\(color.key)", diameter: 22)
                    } action: {
                        onAction(.color(color))
                    }
                }
                moreColors
            }
            line {
                // Asked for on the iPad: one control for the line width and one for the paper, each showing what's
                // chosen and dropping out the choices.
                item(label: "Line width", id: "width-menu", value: "\(inkWidthLabel(CGFloat(tools.penWidth))) point",
                     selected: popout == .width, keepsPopout: true) {
                    DropdownFace {
                        PencilWidthStroke(color: tools.color, weight: PencilWidthStroke.weight(for: CGFloat(tools.penWidth)),
                                          seed: "menu-width-current")
                            .frame(width: 28, height: 20)
                    }
                } action: {
                    toggle(.width)
                }
                .anchorPreference(key: InkMenuPopoutAnchors.self, value: .bounds) { [.width: $0] }
                let paper = currentPaper ?? .blank
                item(label: "Paper", id: "paper-menu", value: currentPaper.map { "\($0.title) paper" } ?? "",
                     selected: popout == .paper, keepsPopout: true) {
                    DropdownFace {
                        ChromeGlyph(.paper(paper), size: 26, seed: "menu-paper-\(paper.rawValue)")
                    }
                } action: {
                    toggle(.paper)
                }
                .anchorPreference(key: InkMenuPopoutAnchors.self, value: .bounds) { [.paper: $0] }
                // Undo and redo live on the rail, always in reach; Paste shows only when there's ink to paste. Settings
                // and help are in the index's footer, not here.
                let canPaste = UIPasteboard.general.contains(pasteboardTypes: [InkGestureSession.inkPasteboardType])
                if canPaste || showsNewPage { divider(1) }
                if canPaste {
                    item(label: "Paste", id: "paste", selected: false) {
                        ChromeGlyph(.paste, size: Self.glyphSize, seed: "menu-paste")
                    } action: { onAction(.paste) }
                }
                if showsNewPage {
                    item(label: "New page", id: "new-page", selected: false) {
                        ChromeGlyph(.newPage, size: Self.glyphSize, seed: "menu-new-page")
                    } action: { onAction(.newPage) }
                    // Asked for on the iPad: the page editor from the menu, not only by circling "pages".
                    item(label: "Pages", id: "page-editor", selected: false) {
                        ChromeGlyph(.pages, size: Self.glyphSize, seed: "menu-pages")
                    } action: { onAction(.pages) }
                }
            }
        }
    }

    // A plain + until an ink is picked from the picker (or a color name written); then that ink with a + on it. A tap
    // always opens the picker; holding shows the recent inks to tap or slide onto.
    @ViewBuilder
    private var moreColors: some View {
        if let newest = tools.recentColors.first {
            let selected = tools.inkColor == newest && tools.tool != .eraser
            let tapped = {
                Self.logger.debug("Ink menu: More colors tapped, wearing \(newest.key, privacy: .public)")
                openPicker()
            }
            Button(action: tapped) {
                itemFace(id: "color-picker", selected: selected || popout == .recents) {
                    ZStack(alignment: .bottomTrailing) {
                        PencilSwatch(color: newest.uiColor, seed: "menu-ink-newest", diameter: 22)
                        PencilPlusSwatch(seed: "menu-ink-picker-badge", diameter: 10)
                            .background(GraphitePalette.sheet, in: Circle())
                            .offset(x: 4, y: 4)
                    }
                }
            }
            .buttonStyle(.plain)
            .allowsHitTesting(false)
            .overlay {
                HoldFanTouchArea(onPress: { _ in }, onTap: tapped, onOpen: openRecents, onMove: slideOverRecents,
                                 onRelease: releaseOverRecents, reportsWindowPoints: true)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { plusFrame = $0 }
            .anchorPreference(key: InkMenuPopoutAnchors.self, value: .bounds) { [.recents: $0] }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("More colors")
            .accessibilityValue(newest.title)
            .accessibilityIdentifier("color-picker")
            .accessibilityHint("Hold for recent colors")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction { tapped() }
            .accessibilityAction(named: Text("Recent colors")) { openRecents() }
        } else {
            item(label: "More colors", id: "color-picker", selected: false) {
                PencilPlusSwatch(seed: "menu-ink-picker", diameter: 22)
            } action: {
                openPicker()
            }
        }
    }

    @ViewBuilder
    private func popoutCard(_ popout: Popout) -> some View {
        let layout = popout == .recents ? AnyLayout(HStackLayout(spacing: Self.itemSpacing))
            : AnyLayout(VStackLayout(spacing: Self.itemSpacing))
        let edge: Edge = vertical ? .leading : (opensUp ? .bottom : .top)
        layout {
            switch popout {
            case .width:
                ForEach(Self.widths, id: \.self) { width in
                    item(label: "\(inkWidthLabel(width)) point", id: "width-\(width)", selected: tools.penWidth == Double(width)) {
                        // Drawn in the current ink, so the stroke previews the line.
                        PencilWidthStroke(color: tools.color, weight: PencilWidthStroke.weight(for: width), seed: "menu-width-\(width)")
                            .frame(width: 28, height: 22)
                    } action: {
                        onAction(.width(width))
                    }
                }
            case .paper:
                ForEach(PaperStyle.allCases) { paper in
                    item(label: "\(paper.title) paper", id: "paper-\(paper.rawValue)", selected: currentPaper == paper) {
                        ChromeGlyph(.paper(paper), size: Self.glyphSize, seed: "menu-paper-\(paper.rawValue)")
                    } action: {
                        onAction(.paper(Self.gesturePaper(paper)))
                    }
                }
            case .recents:
                ForEach(tools.recentColors, id: \.key) { color in
                    let id = "recent-color-\(color.key)"
                    item(label: color.title, id: id, selected: tools.inkColor == color && tools.tool != .eraser) {
                        PencilSwatch(color: color.uiColor, seed: "menu-recent-\(color.key)", diameter: 22)
                    } action: {
                        pickRecent(color, how: "tap")
                    }
                    .scaleEffect(litRecent == id ? 1.18 : 1)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { recentFrames[id] = $0 }
                }
                item(label: "New color", id: Self.recentPickerID, selected: false) {
                    PencilPlusSwatch(seed: "menu-recent-picker", diameter: 22)
                } action: {
                    openPicker()
                }
                .scaleEffect(litRecent == Self.recentPickerID ? 1.18 : 1)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { recentFrames[Self.recentPickerID] = $0 }
            }
        }
        .padding(Self.popoutInset)
        .etchFloating(RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous), seed: "menu-popout-\(popout)")
        .animation(GraphiteMotion.motion(GraphiteMotion.quick, reduceMotion: reduceMotion), value: litRecent)
        .graphiteSketchIn(from: edge, seed: "menu-popout-\(popout)")
        .transition(.asymmetric(insertion: .identity, removal: .graphiteSmudge))
        .id(popout)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ink-menu-\(popout)")
    }

    private func toggle(_ next: Popout) {
        let opening = popout != next
        Self.logger.debug("Ink menu \(String(describing: next), privacy: .public) dropdown \(opening ? "opened" : "closed", privacy: .public)")
        setPopout(opening ? next : nil)
    }

    private func setPopout(_ next: Popout?) {
        if next != .recents { litRecent = nil }
        withAnimation(GraphiteMotion.motion(GraphiteMotion.lift, reduceMotion: reduceMotion)) { popout = next }
    }

    private func openPicker() {
        setPopout(nil)
        pickingColor = true
    }

    private func openRecents() {
        Self.logger.debug("Recent inks opened from the +: \(tools.recentColors.map(\.key).joined(separator: ","), privacy: .public)")
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        recentFrames = [:]
        setPopout(.recents)
    }

    private func slideOverRecents(_ point: CGPoint) {
        let slot = Self.recentSlot(at: point, frames: recentFrames)
        guard slot != litRecent else { return }
        litRecent = slot
        if slot != nil { UISelectionFeedbackGenerator().selectionChanged() }
    }

    // Letting go on an ink picks it and on the row's + opens the picker; letting go on the + itself (a still hold)
    // leaves the row up to tap. Anywhere else closes it.
    private func releaseOverRecents(_ point: CGPoint?) {
        litRecent = nil
        guard let point else {
            Self.logger.debug("Recent inks hold cancelled")
            setPopout(nil)
            return
        }
        if let slot = Self.recentSlot(at: point, frames: recentFrames) {
            if slot == Self.recentPickerID {
                Self.logger.info("Slid to the recent inks' + to open the picker")
                openPicker()
            } else if let color = tools.recentColors.first(where: { "recent-color-\($0.key)" == slot }) {
                pickRecent(color, how: "slide")
            } else {
                Self.logger.error("Recent ink slot \(slot, privacy: .public) has no ink; closing the row")
                setPopout(nil)
            }
        } else if plusFrame.insetBy(dx: -12, dy: -12).contains(point) {
            Self.logger.debug("Recent inks left open after a still hold")
        } else {
            Self.logger.debug("Recent inks closed without a pick at \(point.debugDescription, privacy: .public)")
            setPopout(nil)
        }
    }

    private func pickRecent(_ color: InkNamedColor, how: String) {
        Self.logger.info("Picked recent ink \(color.key, privacy: .public) by \(how, privacy: .public)")
        setPopout(nil)
        onAction(.color(color))
    }

    // One undo step for the whole visit to the picker, however many colors were tried in it.
    private func commitPickedColor(_ color: UIColor?) {
        guard let color else {
            Self.logger.debug("Color picker closed without a pick")
            return
        }
        let ink = InkNamedColor(custom: color)
        Self.logger.info("Picked \(ink.key, privacy: .public) (\(ink.name, privacy: .public)) from the color picker")
        onAction(.color(ink))
    }

    private func divider(_ index: Int) -> some View {
        SketchLine(from: vertical ? .leading : .top, to: vertical ? .trailing : .bottom,
                   seed: "menu-divider-\(index)", lineWidth: 1, ink: .faint, roughness: 0.4)
            .frame(width: vertical ? 24 : 6, height: vertical ? 6 : 24)
            .padding(vertical ? .vertical : .horizontal, 3)
            .accessibilityHidden(true)
    }

    private func tool(_ tool: InkGestureTool, icon: GraphiteIconName, label: String) -> some View {
        let kind: DrawingToolKind = switch tool {
        case .pen: .pen
        case .eraser: .eraser
        case .marker: .highlighter
        }
        return item(label: label, id: "tool-\(kind.rawValue)", selected: tools.tool == kind) {
            GraphiteIcon(icon, size: Self.glyphSize, seed: "menu-tool-\(kind.rawValue)")
        } action: {
            onAction(.tool(tool))
        }
    }

    // A pick closes any open dropdown, except on the control that opens it.
    private func item<Content: View>(
        label: String,
        id: String,
        value: String? = nil,
        selected: Bool,
        keepsPopout: Bool = false,
        @ViewBuilder content: () -> Content,
        action: @escaping () -> Void
    ) -> some View {
        let tapped = {
            Self.logger.debug("Ink menu pick: \(label, privacy: .public) (was selected: \(selected))")
            if !keepsPopout, popout != nil { setPopout(nil) }
            action()
        }
        return Button(action: tapped) {
            itemFace(id: id, selected: selected, content: content)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "")
        .accessibilityIdentifier(id)
        // Icons only; holding one names it. The Pencil that drew the menu's bar can pick from it too.
        .namedOnHold(label, action: tapped)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func itemFace<Content: View>(id: String, selected: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            // The menu may be laid out right to left for lefties; its glyphs keep their own direction.
            .environment(\.layoutDirection, .leftToRight)
            .frame(width: Self.itemSize, height: Self.itemSize)
            // The chosen option is circled in blue pencil, as the switcher circles the open notebook.
            .overlay {
                GraphiteCircleMark(isDrawn: selected, seed: "menu-chosen-\(id)", lineWidth: 1.7)
                    .padding(-1)
            }
            .contentShape(Rectangle())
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

// The menu controls a dropdown drops from, so the dropdown can be laid out over the card, outside its scroll view.
struct InkMenuPopoutAnchors: PreferenceKey {
    static let defaultValue: [InkMenuView.Popout: Anchor<CGRect>] = [:]
    static func reduce(value: inout [InkMenuView.Popout: Anchor<CGRect>], nextValue: () -> [InkMenuView.Popout: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

// A dropdown control's glyph with a small pencil caret under it, so it reads as opening choices rather than picking.
private struct DropdownFace<Glyph: View>: View {
    @ViewBuilder let glyph: () -> Glyph

    var body: some View {
        VStack(spacing: 3) {
            glyph()
            GraphiteSketchView(seed: "menu-dropdown-caret", ink: .graphiteSoft) { pen, size in
                pen.poly([CGPoint(x: 0, y: 0), CGPoint(x: size.width / 2, y: size.height), CGPoint(x: size.width, y: 0)],
                         closed: false, width: 1.2, roughness: 0.3)
            }
            .frame(width: 8, height: 4)
        }
    }
}

// MARK: - Pencil swatches in any ink

extension GraphicsContext {
    /// Strokes passes in a flat colour, then knocks the graphite grain out of them so any ink reads as coloured pencil.
    func drawColoredPencil(_ passes: [SketchPass], color: Color, size: CGSize) {
        drawLayer { layer in
            for pass in passes where pass.points.count > 1 {
                var context = layer
                context.opacity *= pass.opacity
                context.stroke(pass.path, with: .color(color),
                               style: StrokeStyle(lineWidth: pass.width, lineCap: .round, lineJoin: .round))
            }
            var grain = layer
            grain.blendMode = .destinationIn
            grain.fill(Path(CGRect(origin: .zero, size: size)), with: GraphiteInk.graphite.shading)
        }
    }
}

/// A hollow pencil circle scribbled full in its ink: the menu's colours, the fan's inks, the fill choices.
struct PencilSwatch: View {
    var color: UIColor
    var seed: String
    var diameter: CGFloat
    /// How dense the scribble is; fills preview at ShapeFill.opacity.
    var fillOpacity: Double = 0.85

    var body: some View {
        let color = Color(uiColor: color), seed = seed, diameter = diameter, fillOpacity = fillOpacity
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            context.drawColoredPencil(Self.passes(center: center, radius: diameter / 2, seed: seed, fillOpacity: fillOpacity),
                                      color: color, size: size)
        }
        .frame(width: diameter + 8, height: diameter + 8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func passes(center: CGPoint, radius r: CGFloat, seed: String, fillOpacity: Double) -> [SketchPass] {
        var rng = SketchRNG(seed)
        // Back-and-forth hatching across the disc at a slant, one continuous scribble kept just inside the rim.
        let step = max(2.2, r / 4.2)
        let slant = -CGFloat.pi / 4 + rng.jitter(0.15)
        let ux = cos(slant), uy = sin(slant), vx = -uy, vy = ux
        var zig: [CGPoint] = []
        var offset = -r + step * 0.6
        var flip = false
        while offset < r - step * 0.4 {
            let half = (max(0, (r * 0.86) * (r * 0.86) - offset * offset)).squareRoot()
            let a = CGPoint(x: center.x + vx * offset - ux * half, y: center.y + vy * offset - uy * half)
            let b = CGPoint(x: center.x + vx * offset + ux * half, y: center.y + vy * offset + uy * half)
            zig += flip ? [b, a] : [a, b]
            flip.toggle()
            offset += step
        }
        let fill = GraphiteSketch.curve(zig, jitter: 0.5, wobble: 1, rng: &rng)
        let rim = GraphiteSketch.loop(center: center, rx: r, ry: r, wobble: 1.2, turns: 1.12, rng: &rng)
        return [
            SketchPass(points: fill, width: max(1.6, r / 5), opacity: fillOpacity),
            SketchPass(points: rim, width: 1.6, opacity: 0.95),
        ]
    }
}

/// An empty pencil circle with a plus in it: the swatch for "any other ink", beside the scribbled-full ones.
struct PencilPlusSwatch: View {
    var seed: String
    var diameter: CGFloat

    var body: some View {
        let r = diameter / 2
        GraphiteSketchView(seed: seed, ink: .graphiteSoft) { pen, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            pen.loop(center: c, rx: r, ry: r, turns: 1.12, width: 1.4)
            pen.line(c.x - r * 0.45, c.y, c.x + r * 0.45, c.y, width: 1.5, roughness: 0.3)
            pen.line(c.x, c.y - r * 0.45, c.x, c.y + r * 0.45, width: 1.5, roughness: 0.3)
        }
        .frame(width: diameter + 8, height: diameter + 8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Presents the system color picker as a popover from the view it sits behind, for any ink the menu doesn't show. The
/// picker reports each color tried; `onPick` gets the last one (or nil) once it closes, however it was closed. Presented
/// from UIKit: hosted inside a SwiftUI popover the picker, a remote view controller, draws blank.
struct InkColorPickerPresenter: UIViewRepresentable {
    @Binding var isPresented: Bool
    let initial: UIColor
    let onPick: (UIColor?) -> Void
    fileprivate static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "ink-menu")

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard isPresented, coordinator.picker == nil else { return }
        guard let host = Self.presenter(for: view) else {
            Self.logger.error("No view controller to present the color picker from; closing it")
            DispatchQueue.main.async { isPresented = false }
            return
        }
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.selectedColor = initial
        picker.delegate = coordinator
        picker.modalPresentationStyle = .popover
        picker.view.accessibilityIdentifier = "ink-color-picker"
        if let popover = picker.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = view.bounds
            popover.permittedArrowDirections = [.left, .right, .up, .down]
            popover.delegate = coordinator
        }
        coordinator.picker = picker
        coordinator.picked = nil
        Self.logger.debug("Presenting the color picker from \(String(describing: type(of: host)), privacy: .public)")
        host.present(picker, animated: true)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    // The front-most controller over the view's window, since the editor may already be presenting something.
    private static func presenter(for view: UIView) -> UIViewController? {
        var controller = view.window?.rootViewController
        while let presented = controller?.presentedViewController, !presented.isBeingDismissed { controller = presented }
        return controller
    }

    @MainActor
    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate, UIPopoverPresentationControllerDelegate {
        var parent: InkColorPickerPresenter
        var picker: UIColorPickerViewController?
        var picked: UIColor?
        init(parent: InkColorPickerPresenter) { self.parent = parent }

        func colorPickerViewController(_ picker: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
            picked = color
            if !continuously { InkColorPickerPresenter.logger.debug("Color picker selection \(color.description, privacy: .public)") }
        }

        // The picker's own close button.
        func colorPickerViewControllerDidFinish(_ picker: UIColorPickerViewController) {
            InkColorPickerPresenter.logger.debug("Color picker closed with its own button")
            if !picker.isBeingDismissed { picker.dismiss(animated: true) }
            finish()
        }

        // A tap outside the popover.
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            InkColorPickerPresenter.logger.debug("Color picker popover dismissed by a tap outside")
            finish()
        }

        private func finish() {
            guard picker != nil else {
                InkColorPickerPresenter.logger.debug("Color picker finish ignored: nothing presented")
                return
            }
            picker = nil
            let color = picked
            picked = nil
            parent.isPresented = false
            parent.onPick(color)
        }
    }
}

/// A short pencil stroke whose weight is the pen width it picks.
struct PencilWidthStroke: View {
    var color: UIColor
    var weight: CGFloat
    var seed: String

    /// Pen widths 2 to 12 pt as visible stroke weights that still fit a 44 pt button.
    static func weight(for width: CGFloat) -> CGFloat { min(9, 1.2 + width * 0.62) }

    var body: some View {
        let color = Color(uiColor: color), weight = weight, seed = seed
        Canvas { context, size in
            var rng = SketchRNG(seed)
            let inset = weight / 2 + 2
            let a = CGPoint(x: inset, y: size.height * 0.68), b = CGPoint(x: size.width - inset, y: size.height * 0.32)
            let points = GraphiteSketch.lineCurve(from: a, to: b, wobble: 0.6, rng: &rng)
            context.drawColoredPencil([SketchPass(points: points, width: weight, opacity: 0.95)], color: color, size: size)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Glyphs the icon kit lacks

/// Chrome glyphs drawn in the island icons' hand: a 30-unit box, 3x line wobble, weights 1.25x capped at 2.2.
struct ChromeGlyph: View {
    enum Kind: Sendable {
        case paper(PaperStyle), newPage, pages, paste, copy, duplicate, capture
    }

    var kind: Kind
    var size: CGFloat
    var ink: GraphiteInk = .graphite
    var seed: String

    init(_ kind: Kind, size: CGFloat = 28, ink: GraphiteInk = .graphite, seed: String) {
        self.kind = kind
        self.size = size
        self.ink = ink
        self.seed = seed
    }

    var body: some View {
        let kind = kind
        GraphiteSketchView(seed: "glyph:" + seed, ink: ink, lineBoost: GraphiteIcons.lineBoost) { pen, size in
            let k = size.width / 30
            Self.draw(kind, pen: &pen, k: k)
        }
        .frame(width: size, height: size)
    }

    // swiftlint:disable:next function_body_length
    private static func draw(_ kind: Kind, pen: inout SketchPen, k: CGFloat) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
        func w(_ width: CGFloat) -> CGFloat { min(2.2, width * 1.25) * k }
        func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ width: CGFloat, _ r: CGFloat) {
            pen.line(p(x1, y1), p(x2, y2), width: w(width), roughness: r)
        }
        func sheet(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ width: CGFloat = 1.4) {
            pen.poly([p(x0, y0), p(x1, y0), p(x1, y1), p(x0, y1)], closed: true, width: w(width), roughness: 0.4)
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat = 0.7) {
            pen.loop(center: p(x, y), rx: r * k, ry: r * k, turns: 2, width: w(1.3))
        }

        switch kind {
        case let .paper(style):
            sheet(8, 5, 22, 25)
            switch style {
            case .blank:
                break
            case .ruled:
                for y: CGFloat in [10.5, 14.5, 18.5] { line(10.5, y, 19.5, y, 0.9, 0.2) }
            case .grid:
                for x: CGFloat in [12.7, 17.3] { line(x, 6.5, x, 23.5, 0.8, 0.15) }
                for y: CGFloat in [10, 15, 20] { line(9.5, y, 20.5, y, 0.8, 0.15) }
            case .dotted:
                for y: CGFloat in [9.5, 13.5, 17.5, 21.5] {
                    for x: CGFloat in [11.5, 15, 18.5] { dot(x, y, 0.55) }
                }
            }
        case .newPage:
            pen.poly([p(7, 4), p(18, 4), p(23, 9), p(23, 26), p(7, 26)], closed: true, width: w(1.4), roughness: 0.4)
            pen.poly([p(18, 4), p(18, 9), p(23, 9)], closed: false, width: w(1), roughness: 0.2)
            line(15, 12, 15, 21, 1.5, 0.3)
            line(10.5, 16.5, 19.5, 16.5, 1.5, 0.3)
        case .pages:
            // Four page thumbnails, laid out as the page editor shows them.
            for (x, y): (CGFloat, CGFloat) in [(6, 5), (16.5, 5), (6, 17), (16.5, 17)] {
                pen.poly([p(x, y), p(x + 7.5, y), p(x + 7.5, y + 9.5), p(x, y + 9.5)], closed: true, width: w(1.2), roughness: 0.35)
            }
        case .paste:
            pen.poly([p(11, 6.5), p(7, 6.5), p(7, 27), p(23, 27), p(23, 6.5), p(19, 6.5)], closed: false, width: w(1.4), roughness: 0.4)
            pen.poly([p(11, 8.5), p(11, 4), p(19, 4), p(19, 8.5)], closed: true, width: w(1.2), roughness: 0.3)
            line(10.5, 14, 19.5, 14, 0.9, 0.2)
            line(10.5, 18, 19.5, 18, 0.9, 0.2)
            line(10.5, 22, 16.5, 22, 0.9, 0.2)
        case .copy:
            pen.poly([p(11, 8.5), p(11, 4), p(24, 4), p(24, 20), p(20, 20)], closed: false, width: w(1.2), roughness: 0.4)
            sheet(6, 9, 19, 26)
            line(9, 15, 16, 15, 0.9, 0.2)
            line(9, 19, 14, 19, 0.9, 0.2)
        case .duplicate:
            pen.poly([p(10, 9), p(10, 4.5), p(25, 4.5), p(25, 19.5), p(21, 19.5)], closed: false, width: w(1.2), roughness: 0.4)
            sheet(5, 10, 20, 25)
            line(12.5, 13.5, 12.5, 21.5, 1.4, 0.3)
            line(8.5, 17.5, 16.5, 17.5, 1.4, 0.3)
        case .capture:
            sheet(3, 6, 23, 21)
            pen.poly([p(5, 19), p(10, 12.5), p(13.5, 16), p(16.5, 13), p(21, 19)], closed: false, width: w(1.1), roughness: 0.3)
            pen.loop(center: p(17.5, 9.8), rx: 1.6 * k, ry: 1.6 * k, turns: 1.6, width: w(1.1))
            line(25.5, 20.5, 25.5, 28.5, 1.5, 0.3)
            line(21.5, 24.5, 29.5, 24.5, 1.5, 0.3)
        }
    }
}
