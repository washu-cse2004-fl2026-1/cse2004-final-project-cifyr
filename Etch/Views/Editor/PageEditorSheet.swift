import OSLog
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// Every page of the open notebook as a sheet of paper on the desk: drag one to reorder it; with one chosen, add a page
// after it, change its paper, put a picture behind it, add a PDF's pages after it, or delete it (one undo brings it
// back). Tapping the chosen page again goes to it.
struct PageEditorSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notebookID: UUID
    let startPageID: UUID?
    // The editor's delete: recorded as one undo step and refused for the only page. True when the page went.
    let onDelete: (UUID) async -> Bool
    let onUndo: () -> Void
    let onGoTo: (UUID) -> Void

    @State private var selectedID: UUID?
    @State private var thumbnails: [UUID: UIImage] = [:]
    @State private var thumbnailKeys: [UUID: String] = [:]
    @State private var dropTarget: UUID?
    @State private var choosingPhoto = false
    @State private var photoItem: PhotosPickerItem?
    @State private var choosingPDF = false
    // What the last change did, and how to take it back when it can be.
    @State private var note: EditNote?
    @State private var working: String?
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "page-editor")

    private var notebook: Notebook? { store.library.notebooks.first { $0.id == notebookID } }
    private var pages: [NotePage] { notebook?.pages.sorted { $0.order < $1.order } ?? [] }
    private var selectedIndex: Int? { pages.firstIndex { $0.id == selectedID } }

    // Redrawn when anything a thumbnail shows changes.
    private func thumbnailKey(_ page: NotePage) -> String {
        "\(page.updatedAt.timeIntervalSinceReferenceDate)-\(page.paper.rawValue)-\(page.backgroundAsset?.filename ?? "")-\(page.backgroundAsset?.pageIndex ?? -1)-\(page.size.width)x\(page.size.height)-\(page.images.count)"
    }

    private var thumbnailsKey: String { pages.map { "\($0.id)\(thumbnailKey($0))" }.joined(separator: "|") }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 180), spacing: 26)], spacing: 26) {
                    ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                        cell(page, index: index)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
            }
            .scrollIndicators(.hidden)
            if let note { noteLine(note) }
            actions
        }
        .graphitePaper(color: GraphitePalette.sheet)
        .overlay {
            if let working {
                ProgressView(working)
                    .padding(24)
                    .etchFloatingCard()
            }
        }
        .task(id: thumbnailsKey) { await drawThumbnails() }
        .onAppear {
            selectedID = startPageID.flatMap { id in pages.contains { $0.id == id } ? id : nil } ?? pages.first?.id
            logger.info("Page editor opened on notebook \(notebookID.uuidString, privacy: .public) with \(pages.count) pages")
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            Task { await setBackground(from: item) }
        }
        .fileImporter(isPresented: $choosingPDF, allowedContentTypes: [.pdf]) { result in
            switch result {
            case .success(let url): Task { await insertPDF(url) }
            case .failure(let error):
                logger.error("PDF picker failed in the page editor: \(String(reflecting: error), privacy: .public)")
                store.presentedError = AppError(title: "PDF import failed", message: error.localizedDescription)
            }
        }
        .presentationSizing(.page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("page-editor")
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("pages")
                .font(.graphiteLabel(size: 32))
                .foregroundStyle(GraphitePalette.graphite)
                .graphiteUnderline(seed: "page-editor-title", ink: .graphiteSoft)
            Text(notebook?.name ?? "")
                .font(.graphiteLabel(size: 19))
                .foregroundStyle(GraphitePalette.graphiteSoft)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 12)
            Text("drag to reorder · tap twice to open")
                .font(.graphiteSmall)
                .foregroundStyle(GraphitePalette.faint)
                .lineLimit(1)
            Button { dismiss() } label: {
                Text("done")
                    .font(.graphiteLabel(size: 20))
                    .foregroundStyle(GraphitePalette.pencilBlue)
                    .frame(minWidth: 64, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Done")
            .accessibilityIdentifier("page-editor-done")
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) {
            SketchLine(seed: "page-editor-rule", lineWidth: 0.8, ink: .faint, roughness: 0.3).frame(height: 6)
        }
    }

    private func cell(_ page: NotePage, index: Int) -> some View {
        let isSelected = page.id == selectedID
        let aspect = page.size.width / max(page.size.height, 1)
        return VStack(spacing: 8) {
            ZStack {
                Group {
                    if let image = thumbnails[page.id] {
                        Image(uiImage: image).resizable()
                    } else {
                        Color(uiColor: PaperBackgroundView.paperColor)
                    }
                }
                .aspectRatio(aspect, contentMode: .fit)
                .overlay { Rectangle().stroke(GraphitePalette.graphiteSoft.opacity(0.35), lineWidth: 1) }
                .background(alignment: .bottomTrailing) {
                    // A sheet on the desk, with a pencil-weight edge under it as on the page itself.
                    Rectangle().fill(GraphitePalette.graphite.opacity(0.16)).offset(x: 1.5, y: 2.5)
                }
            }
            .frame(width: 140, height: 186, alignment: .bottom)
            HStack(spacing: 6) {
                Text("\(index + 1)")
                    .font(.graphiteLabel(size: 18))
                    .foregroundStyle(GraphitePalette.graphite)
                Text(kind(of: page))
                    .font(.graphiteSmall)
                    .foregroundStyle(GraphitePalette.faint)
                    .lineLimit(1)
            }
        }
        .padding(10)
        .background {
            if dropTarget == page.id {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(GraphitePalette.wash)
            }
        }
        .graphiteCircled(isSelected, seed: "page-editor-\(page.id.uuidString)")
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected {
                open(page.id)
            } else {
                withAnimation(GraphiteMotion.motion(GraphiteMotion.quick, reduceMotion: reduceMotion)) { selectedID = page.id }
            }
        }
        .draggable(page.id.uuidString) {
            Group {
                if let image = thumbnails[page.id] { Image(uiImage: image).resizable().aspectRatio(aspect, contentMode: .fit) }
            }
            .frame(width: 110)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let moving = UUID(uuidString: raw), moving != page.id,
                  let target = pages.firstIndex(where: { $0.id == page.id }) else { return false }
            selectedID = moving
            Task { await move(moving, to: target) }
            return true
        } isTargeted: { targeted in
            dropTarget = targeted ? page.id : (dropTarget == page.id ? nil : dropTarget)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(index + 1)")
        .accessibilityValue(kind(of: page))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("page-editor-page")
        .accessibilityAction(named: "Move earlier") { Task { await move(page.id, to: index - 1) } }
        .accessibilityAction(named: "Move later") { Task { await move(page.id, to: index + 1) } }
    }

    private func kind(of page: NotePage) -> String {
        switch page.backgroundAsset?.kind {
        case .pdf: "pdf"
        case .image: "picture"
        case nil: page.paper.title.lowercased()
        }
    }

    struct EditNote {
        let text: String
        var undo: (@MainActor () async -> Void)?
    }

    private func noteLine(_ note: EditNote) -> some View {
        HStack(spacing: 14) {
            Text(note.text)
                .font(.graphiteLabel(size: 17))
                .foregroundStyle(GraphitePalette.graphiteSoft)
            if let undo = note.undo {
                Button {
                    self.note = nil
                    Task { await undo() }
                } label: {
                    Text("undo")
                        .font(.graphiteLabel(size: 17))
                        .foregroundStyle(GraphitePalette.pencilBlue)
                        .graphiteUnderline(seed: "page-editor-undo", ink: .pencilBlue)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("page-editor-undo")
            }
        }
        .padding(.bottom, 4)
        .transition(.graphiteSketch(from: .leading, seed: "page-editor-note"))
    }

    // One row of glyphs for the chosen page, each lettered underneath like the island's names.
    private var actions: some View {
        let index = selectedIndex
        return HStack(spacing: 2) {
            action("open", id: "page-editor-goto", enabled: index != nil) { GraphiteIcon(.page, size: 24, seed: "pe-open") } perform: {
                if let selectedID { open(selectedID) }
            }
            action("earlier", id: "page-editor-earlier", enabled: (index ?? 0) > 0) { GraphiteIcon(.back, size: 22, seed: "pe-earlier") } perform: {
                guard let selectedID, let index else { return }
                Task { await move(selectedID, to: index - 1) }
            }
            action("later", id: "page-editor-later", enabled: index.map { $0 < pages.count - 1 } ?? false) {
                GraphiteIcon(.back, size: 22, seed: "pe-later").scaleEffect(x: -1)
            } perform: {
                guard let selectedID, let index else { return }
                Task { await move(selectedID, to: index + 1) }
            }
            divider
            action("add page", id: "page-editor-add", enabled: true) { GraphiteIcon(.plus, size: 24, seed: "pe-add") } perform: {
                Task { await addPage(after: index) }
            }
            paperMenu(enabled: index != nil)
            action("picture", id: "page-editor-picture", enabled: index != nil) { pictureGlyph } perform: { choosePicture() }
            if let page = index.map({ pages[$0] }), page.backgroundAsset != nil {
                action("plain", id: "page-editor-plain", enabled: true) { GraphiteIcon(.page, size: 22, ink: .faint, seed: "pe-plain") } perform: {
                    Task { await clearBackground(page.id) }
                }
            }
            action("pdf pages", id: "page-editor-pdf", enabled: true) { GraphiteIcon(.pdf, size: 24, seed: "pe-pdf") } perform: { choosePDF() }
            divider
            action("delete", id: "page-editor-delete", enabled: index != nil && pages.count > 1) {
                GraphiteIcon(.trash, size: 24, ink: .pencilRed, seed: "pe-delete")
            } perform: {
                guard let selectedID else { return }
                Task { await delete(selectedID) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .etchFloating(Capsule(), seed: "page-editor-actions")
        .padding(.bottom, 22)
        .padding(.top, 8)
    }

    private var divider: some View {
        SketchLine(from: .top, to: .bottom, seed: "pe-divider", lineWidth: 1, ink: .faint, roughness: 0.4)
            .frame(width: 8, height: 34)
            .accessibilityHidden(true)
    }

    private var pictureGlyph: some View {
        GraphiteSketchView(seed: "pe-picture") { pen, size in
            let w = size.width, h = size.height
            pen.poly([CGPoint(x: w * 0.12, y: h * 0.2), CGPoint(x: w * 0.88, y: h * 0.2), CGPoint(x: w * 0.88, y: h * 0.82),
                      CGPoint(x: w * 0.12, y: h * 0.82)], closed: true, width: 1.6, roughness: 0.5)
            pen.poly([CGPoint(x: w * 0.18, y: h * 0.76), CGPoint(x: w * 0.42, y: h * 0.44), CGPoint(x: w * 0.58, y: h * 0.64),
                      CGPoint(x: w * 0.68, y: h * 0.52), CGPoint(x: w * 0.82, y: h * 0.76)], closed: false, width: 1.3, roughness: 0.4)
            pen.loop(center: CGPoint(x: w * 0.7, y: h * 0.34), rx: w * 0.06, ry: w * 0.06, width: 1.2)
        }
        .frame(width: 26, height: 26)
    }

    private func action<Glyph: View>(_ title: String, id: String, enabled: Bool, @ViewBuilder glyph: () -> Glyph,
                                     perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 2) {
                glyph().frame(height: 30)
                Text(title).font(.graphiteLabel(size: 13)).foregroundStyle(GraphitePalette.graphiteSoft).lineLimit(1)
            }
            .frame(minWidth: 62, minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled || working != nil)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title.prefix(1).uppercased() + title.dropFirst())
        .accessibilityIdentifier(id)
    }

    private func paperMenu(enabled: Bool) -> some View {
        Menu {
            ForEach(PaperStyle.allCases) { paper in
                Button {
                    guard let selectedID else { return }
                    Task { await setPaper(paper, on: selectedID) }
                } label: {
                    let current = selectedIndex.map { pages[$0].paper == paper } ?? false
                    Label(paper.title, systemImage: current ? "checkmark" : paper.symbol)
                }
                .accessibilityIdentifier("page-editor-paper-\(paper.rawValue)")
            }
        } label: {
            VStack(spacing: 2) {
                GraphiteSketchView(seed: "pe-paper") { pen, size in
                    let w = size.width, h = size.height
                    pen.poly([CGPoint(x: w * 0.22, y: h * 0.1), CGPoint(x: w * 0.78, y: h * 0.1), CGPoint(x: w * 0.78, y: h * 0.9),
                              CGPoint(x: w * 0.22, y: h * 0.9)], closed: true, width: 1.5, roughness: 0.5)
                    for row in 1...3 {
                        let y = h * (0.1 + 0.2 * CGFloat(row))
                        pen.line(CGPoint(x: w * 0.3, y: y), CGPoint(x: w * 0.7, y: y), width: 1, roughness: 0.3)
                    }
                }
                .frame(width: 26, height: 26)
                .frame(height: 30)
                Text("paper").font(.graphiteLabel(size: 13)).foregroundStyle(GraphitePalette.graphiteSoft)
            }
            .frame(minWidth: 62, minHeight: 56)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .disabled(!enabled || working != nil)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel("Paper")
        .accessibilityIdentifier("page-editor-paper")
    }

    // MARK: Behaviour

    private func open(_ pageID: UUID) {
        logger.info("Page editor goes to page \(pageID.uuidString, privacy: .public)")
        onGoTo(pageID)
        dismiss()
    }

    private func move(_ pageID: UUID, to index: Int) async {
        guard index >= 0, index < pages.count, let from = pages.firstIndex(where: { $0.id == pageID }), from != index else { return }
        await store.movePage(notebookID: notebookID, pageID: pageID, to: index)
        // Asked for on the iPad: a reorder can be taken back, like a delete.
        show("Moved to page \(index + 1)") { [notebookID, store, logger] in
            logger.info("Page editor undoes moving \(pageID.uuidString, privacy: .public) back to \(from + 1)")
            await store.movePage(notebookID: notebookID, pageID: pageID, to: from)
        }
    }

    private func addPage(after index: Int?) async {
        let position = (index ?? pages.count - 1) + 1
        guard let id = await store.insertPage(into: notebookID, at: position) else { return }
        selectedID = id
        show("Added page \(position + 1)")
    }

    private func setPaper(_ paper: PaperStyle, on pageID: UUID) async {
        logger.info("Page editor sets \(paper.rawValue, privacy: .public) paper on \(pageID.uuidString, privacy: .public)")
        let old = pages.first { $0.id == pageID }?.paper
        await store.updatePagePaper(notebookID: notebookID, pageID: pageID, paper: paper)
        guard let old, old != paper else { show("\(paper.title) paper"); return }
        show("\(paper.title) paper") { [notebookID, store, logger] in
            logger.info("Page editor undoes the paper change on \(pageID.uuidString, privacy: .public): back to \(old.rawValue, privacy: .public)")
            await store.updatePagePaper(notebookID: notebookID, pageID: pageID, paper: old)
        }
    }

    // A PDF slide or picture taken off by a slip is otherwise gone from the page for good, so it can be put back.
    private func clearBackground(_ pageID: UUID) async {
        guard let page = pages.first(where: { $0.id == pageID }), let old = page.backgroundAsset else { return }
        await store.clearPageBackground(notebookID: notebookID, pageID: pageID)
        show("Plain paper again", undo: restoringBackground(old, size: page.size, on: pageID))
    }

    private func restoringBackground(_ asset: PageBackgroundAsset?, size: PageSize, on pageID: UUID) -> @MainActor () async -> Void {
        { [notebookID, store, logger] in
            logger.info("Page editor puts \(asset?.filename ?? "plain paper", privacy: .public) back on \(pageID.uuidString, privacy: .public)")
            await store.restorePageBackground(notebookID: notebookID, pageID: pageID, asset: asset, size: size)
        }
    }

    private func delete(_ pageID: UUID) async {
        let number = (pages.firstIndex { $0.id == pageID } ?? 0) + 1
        let next = pages.firstIndex { $0.id == pageID }.flatMap { index in
            pages.indices.contains(index + 1) ? pages[index + 1].id : (index > 0 ? pages[index - 1].id : nil)
        }
        guard await onDelete(pageID) else { return }
        selectedID = next
        show("Page \(number) deleted") { [onUndo] in onUndo() }
    }

    private func choosePicture() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "EtchStubPhotoPick") {
            Task { await setBackground(data: PickedImage.stubPhoto()) }
            return
        }
        #endif
        choosingPhoto = true
    }

    private func choosePDF() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "EtchStubPDFPick"), let url = Self.stubPDF() {
            Task { await insertPDF(url) }
            return
        }
        #endif
        choosingPDF = true
    }

    private func setBackground(from item: PhotosPickerItem) async {
        working = "Reading the photo"
        defer { working = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                logger.error("Picked photo for a page background had no data")
                show("That photo couldn't be read")
                return
            }
            await setBackground(data: data)
        } catch {
            logger.error("Loading the picked photo failed: \(String(reflecting: error), privacy: .public)")
            show("That photo couldn't be read")
        }
    }

    private func setBackground(data: Data) async {
        guard let pageID = selectedID else { return }
        working = "Placing the picture"
        defer { working = nil }
        let prepared = await Task.detached(priority: .userInitiated) { PickedImage.prepare(data) }.value
        guard let prepared else {
            show("That photo couldn't be read")
            return
        }
        // What the picture replaces, a PDF slide say, and the page's shape before it took the picture's.
        guard let before = pages.first(where: { $0.id == pageID }) else { return }
        if await store.setPageBackgroundImage(notebookID: notebookID, pageID: pageID, imageData: prepared.data,
                                              fileExtension: prepared.fileExtension, pixelSize: prepared.pixelSize) {
            show("Picture behind the page", undo: restoringBackground(before.backgroundAsset, size: before.size, on: pageID))
        }
    }

    private func insertPDF(_ url: URL) async {
        let position = (selectedIndex ?? pages.count - 1) + 1
        working = "Adding \(url.deletingPathExtension().lastPathComponent)"
        defer { working = nil }
        let added = await store.insertPDFPages(from: url, into: notebookID, at: position)
        guard let first = added.first else { return }
        selectedID = first
        show(added.count == 1 ? "Added 1 pdf page" : "Added \(added.count) pdf pages")
    }

    private func show(_ text: String, undo: (@MainActor () async -> Void)? = nil) {
        withAnimation(GraphiteMotion.motion(GraphiteMotion.sketch, reduceMotion: reduceMotion)) { note = EditNote(text: text, undo: undo) }
    }

    // Small pictures of every page that changed, drawn one by one off the main thread.
    private func drawThumbnails() async {
        for page in pages where thumbnailKeys[page.id] != thumbnailKey(page) {
            if Task.isCancelled { return }
            let key = thumbnailKey(page)
            let drawing = await store.loadDrawing(notebookID: notebookID, pageID: page.id)
            let assetURL: URL? = if let asset = page.backgroundAsset { await store.assetURL(notebookID: notebookID, asset: asset) } else { nil }
            var urls: [String: URL] = [:]
            for image in page.images where urls[image.filename] == nil {
                urls[image.filename] = await store.imageURL(notebookID: notebookID, filename: image.filename)
            }
            let imageURLs = urls
            let image = await Task.detached(priority: .userInitiated) {
                ExportService.pageThumbnail(page: page, drawing: drawing, assetURL: assetURL, imageURLs: imageURLs)
            }.value
            if Task.isCancelled { return }
            thumbnails[page.id] = image
            thumbnailKeys[page.id] = key
        }
    }

    #if DEBUG
    // -EtchStubPDFPick YES stands in for the Files picker: a landscape slide and a tall receipt, two other shapes.
    static func stubPDF() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Mixed Sizes.pdf")
        do {
            try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 792, height: 612)).writePDF(to: url) { context in
                context.beginPage()
                ("Wide slide" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 48, weight: .bold)])
                context.beginPage(withBounds: CGRect(x: 0, y: 0, width: 300, height: 900), pageInfo: [:])
                ("Tall receipt" as NSString).draw(at: CGPoint(x: 24, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 28, weight: .bold)])
            }
            return url
        } catch {
            Logger(subsystem: "com.cadenwarren.etch", category: "page-editor").error("Could not write the stub PDF: \(String(reflecting: error), privacy: .public)")
            return nil
        }
    }
    #endif
}
