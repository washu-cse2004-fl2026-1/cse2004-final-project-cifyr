import PencilKit
import SwiftUI
import UniformTypeIdentifiers

struct NotebookEditorView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    let notebookID: UUID

    @StateObject private var canvasHandle = CanvasHandle()
    @State private var pageID: UUID?
    @State private var drawing = PKDrawing()
    @State private var assetURL: URL?
    @State private var tool = DrawingToolKind.pen
    @State private var toolbarCollapsed = false
    @State private var toolbarOffset = CGSize.zero
    @State private var showingPages = false
    @State private var showingChrome = true
    @State private var importingImage = false
    @State private var shareURL: URL?
    @State private var isExporting = false
    @State private var exportError: AppError?
    @AppStorage("favoriteColorIndex") private var colorIndex = 0
    @AppStorage("penWidth") private var penWidth = 7.0
    @AppStorage("fingerDrawing") private var fingerDrawing = false

    private let favoriteColors: [UIColor] = [
        UIColor(red: 0.10, green: 0.10, blue: 0.095, alpha: 1),
        UIColor(red: 0.69, green: 0.31, blue: 0.27, alpha: 1),
        UIColor(red: 0.12, green: 0.33, blue: 0.62, alpha: 1),
        UIColor(red: 0.19, green: 0.42, blue: 0.31, alpha: 1)
    ]

    var body: some View {
        ZStack {
            if let page = selectedPage {
                PencilCanvasView(
                    page: page,
                    assetURL: assetURL,
                    drawing: drawing,
                    configuration: DrawingToolConfiguration(
                        kind: tool,
                        color: favoriteColors[colorIndex % favoriteColors.count],
                        width: penWidth,
                        fingerDrawing: fingerDrawing
                    ),
                    handle: canvasHandle
                ) { updatedDrawing in
                    drawing = updatedDrawing
                    store.scheduleDrawingSave(notebookID: notebookID, pageID: page.id, drawing: updatedDrawing)
                }
                .ignoresSafeArea()
            } else {
                ProgressView("Opening page")
            }

            if showingChrome {
                editorHeader
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.move(edge: .top).combined(with: .opacity))

                DrawingToolbar(
                    tool: $tool,
                    colorIndex: $colorIndex,
                    width: $penWidth,
                    fingerDrawing: $fingerDrawing,
                    collapsed: $toolbarCollapsed,
                    favoriteColors: favoriteColors,
                    canvasHandle: canvasHandle
                )
                .offset(toolbarOffset)
                .gesture(
                    DragGesture()
                        .onChanged { toolbarOffset = $0.translation }
                        .onEnded { _ in
                            withAnimation(.snappy) {
                                toolbarOffset.width = min(max(toolbarOffset.width, -280), 280)
                                toolbarOffset.height = min(max(toolbarOffset.height, -220), 220)
                            }
                        }
                )
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 25)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Button {
                    withAnimation(.snappy) { showingChrome = true }
                } label: {
                    Image(systemName: "eye")
                }
                .buttonStyle(OndaIconButtonStyle())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(18)
            }

            if isExporting {
                ProgressView("Preparing export")
                    .padding(.horizontal, 24)
                    .frame(height: 58)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .task { await prepareInitialPage() }
        .task(id: pageID) { await loadSelectedPage() }
        .sheet(isPresented: $showingPages) {
            PageOrganizerSheet(notebookID: notebookID, selectedPageID: $pageID, currentDrawing: drawing)
        }
        .sheet(item: $shareURL) { url in ShareSheet(items: [url]) }
        .fileImporter(isPresented: $importingImage, allowedContentTypes: [.image]) { result in
            Task {
                switch result {
                case .success(let url):
                    if let newPage = await store.importImage(from: url, into: notebookID) {
                        await switchPage(to: newPage)
                    }
                case .failure(let error):
                    exportError = AppError(title: "Image import failed", message: error.localizedDescription)
                }
            }
        }
        .alert(item: $exportError) { error in
            Alert(title: Text(error.title), message: Text(error.message), dismissButton: .default(Text("OK")))
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { return }
            Task { await flushCurrentPage() }
        }
    }

    private var editorHeader: some View {
        HStack(spacing: 12) {
            Button {
                Task {
                    await flushCurrentPage()
                    store.closeNotebook()
                }
            } label: { Image(systemName: "chevron.left") }
                .buttonStyle(OndaIconButtonStyle())

            Button { showingPages = true } label: {
                HStack(spacing: 9) {
                    Image(systemName: "rectangle.stack")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(notebook?.name ?? "Notebook")
                            .font(.system(size: 14, weight: .semibold))
                        if let page = selectedPage {
                            Text("Page \(page.order + 1) of \(notebook?.pages.count ?? 0)")
                                .font(.caption2)
                                .foregroundStyle(OndaTheme.muted)
                        }
                    }
                }
                .foregroundStyle(OndaTheme.ink)
                .padding(.horizontal, 16)
                .frame(height: 46)
                .background(Color.white.opacity(0.84), in: Capsule())
                .overlay { Capsule().stroke(OndaTheme.line) }
            }
            .buttonStyle(.plain)

            Spacer()

            Button { canvasHandle.resetZoom() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(OndaIconButtonStyle())
                .accessibilityLabel("Fit page")

            Menu {
                Toggle("Draw with Finger", isOn: $fingerDrawing)
                Menu("Paper") {
                    ForEach(PaperStyle.allCases) { paper in
                        Button {
                            guard let pageID else { return }
                            Task { await store.updatePagePaper(notebookID: notebookID, pageID: pageID, paper: paper) }
                        } label: { Label(paper.title, systemImage: paper.symbol) }
                    }
                }
                Button { importingImage = true } label: { Label("Add Image as Page", systemImage: "photo") }
                Divider()
                Button { Task { await exportPagePNG() } } label: { Label("Export Page as PNG", systemImage: "photo.badge.arrow.down") }
                Button { Task { await exportNotebookPDF() } } label: { Label("Export Notebook as PDF", systemImage: "doc.badge.arrow.up") }
            } label: { Image(systemName: "ellipsis") }
                .buttonStyle(OndaIconButtonStyle())

            Button {
                withAnimation(.snappy) { showingChrome = false }
            } label: { Image(systemName: "eye.slash") }
                .buttonStyle(OndaIconButtonStyle())
                .accessibilityLabel("Hide controls")
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
    }

    private var notebook: Notebook? {
        store.library.notebooks.first { $0.id == notebookID }
    }

    private var selectedPage: NotePage? {
        guard let pageID else { return nil }
        return notebook?.pages.first { $0.id == pageID }
    }

    private func prepareInitialPage() async {
        if pageID == nil { pageID = notebook?.pages.sorted(by: { $0.order < $1.order }).first?.id }
    }

    private func loadSelectedPage() async {
        guard let page = selectedPage else { return }
        drawing = await store.loadDrawing(notebookID: notebookID, pageID: page.id)
        if let asset = page.backgroundAsset {
            assetURL = await store.assetURL(notebookID: notebookID, asset: asset)
        } else {
            assetURL = nil
        }
    }

    private func switchPage(to newPageID: UUID) async {
        await flushCurrentPage()
        pageID = newPageID
    }

    private func flushCurrentPage() async {
        guard let pageID else { return }
        await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: drawing)
    }

    private func exportPagePNG() async {
        guard let notebook, let page = selectedPage else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            await flushCurrentPage()
            shareURL = try await ExportService.pagePNG(notebook: notebook, page: page, drawing: drawing, store: store)
        } catch {
            exportError = AppError(title: "PNG export failed", message: error.localizedDescription)
        }
    }

    private func exportNotebookPDF() async {
        guard let notebook else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            await flushCurrentPage()
            shareURL = try await ExportService.notebookPDF(notebook: notebook, store: store)
        } catch {
            exportError = AppError(title: "PDF export failed", message: error.localizedDescription)
        }
    }
}

private struct DrawingToolbar: View {
    @Binding var tool: DrawingToolKind
    @Binding var colorIndex: Int
    @Binding var width: Double
    @Binding var fingerDrawing: Bool
    @Binding var collapsed: Bool
    let favoriteColors: [UIColor]
    @ObservedObject var canvasHandle: CanvasHandle

    var body: some View {
        HStack(spacing: 7) {
            Button { withAnimation(.snappy) { collapsed.toggle() } } label: {
                Image(systemName: collapsed ? "paintbrush.pointed.fill" : "chevron.down")
            }
            .buttonStyle(OndaIconButtonStyle(selected: collapsed))

            if !collapsed {
                Divider().frame(height: 28).padding(.horizontal, 3)
                ForEach(DrawingToolKind.allCases) { item in
                    Button { tool = item } label: { Image(systemName: item.symbol) }
                        .buttonStyle(OndaIconButtonStyle(selected: tool == item))
                        .accessibilityLabel(item.title)
                }

                Divider().frame(height: 28).padding(.horizontal, 3)

                Button {
                    colorIndex = (colorIndex + 1) % favoriteColors.count
                    if tool == .eraser || tool == .lasso { tool = .pen }
                } label: {
                    Circle()
                        .fill(Color(uiColor: favoriteColors[colorIndex % favoriteColors.count]))
                        .frame(width: 28, height: 28)
                        .overlay { Circle().stroke(.white, lineWidth: 3) }
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.82), in: Circle())
                        .overlay { Circle().stroke(OndaTheme.line) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cycle favorite color")

                HStack(spacing: 6) {
                    ForEach(favoriteColors.indices, id: \.self) { index in
                        Button {
                            colorIndex = index
                            if tool == .eraser || tool == .lasso { tool = .pen }
                        } label: {
                            Circle()
                                .fill(Color(uiColor: favoriteColors[index]))
                                .frame(width: colorIndex == index ? 22 : 17, height: colorIndex == index ? 22 : 17)
                                .overlay { Circle().stroke(.white, lineWidth: colorIndex == index ? 2.5 : 1.5) }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)

                Menu {
                    Picker("Stroke width", selection: $width) {
                        Text("Fine").tag(3.0)
                        Text("Regular").tag(7.0)
                        Text("Bold").tag(13.0)
                    }
                } label: {
                    ZStack {
                        Circle().fill(OndaTheme.ink).frame(width: min(width + 5, 22), height: min(width + 5, 22))
                    }
                    .frame(width: 44, height: 44)
                    .background(Color.white.opacity(0.82), in: Circle())
                    .overlay { Circle().stroke(OndaTheme.line) }
                }

                Divider().frame(height: 28).padding(.horizontal, 3)
                Button { canvasHandle.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(OndaIconButtonStyle())
                    .accessibilityLabel("Undo")
                Button { canvasHandle.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .buttonStyle(OndaIconButtonStyle())
                    .accessibilityLabel("Redo")
            }
        }
        .padding(8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().stroke(Color.white.opacity(0.6)) }
        .shadow(color: .black.opacity(0.16), radius: 22, y: 9)
    }
}

private struct PageOrganizerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    let notebookID: UUID
    @Binding var selectedPageID: UUID?
    let currentDrawing: PKDrawing

    private var notebook: Notebook? { store.library.notebooks.first { $0.id == notebookID } }

    var body: some View {
        NavigationStack {
            List {
                ForEach(notebook?.pages.sorted(by: { $0.order < $1.order }) ?? []) { page in
                    Button {
                        Task {
                            if let selectedPageID {
                                await store.saveDrawingImmediately(notebookID: notebookID, pageID: selectedPageID, drawing: currentDrawing)
                            }
                            self.selectedPageID = page.id
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 14) {
                            PageMiniature(paper: page.paper, selected: page.id == selectedPageID)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(page.title).font(.headline)
                                Text(page.updatedAt, format: .relative(presentation: .named))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if page.id == selectedPageID { Image(systemName: "checkmark.circle.fill").foregroundStyle(OndaTheme.accent) }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .onMove { source, destination in
                    Task { await store.reorderPages(notebookID: notebookID, from: source, to: destination) }
                }
            }
            .navigationTitle("Pages")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task {
                            if let selectedPageID {
                                await store.saveDrawingImmediately(
                                    notebookID: notebookID,
                                    pageID: selectedPageID,
                                    drawing: currentDrawing
                                )
                            }
                            if let newPage = await store.addPage(to: notebookID) {
                                selectedPageID = newPage
                                dismiss()
                            }
                        }
                    } label: { Label("New Page", systemImage: "plus") }
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct PageMiniature: View {
    let paper: PaperStyle
    let selected: Bool

    var body: some View {
        ZStack {
            Color(red: 0.992, green: 0.978, blue: 0.941)
            Image(systemName: paper.symbol)
                .font(.title3)
                .foregroundStyle(OndaTheme.muted.opacity(0.55))
        }
        .frame(width: 48, height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).stroke(selected ? OndaTheme.accent : OndaTheme.line, lineWidth: selected ? 2 : 1) }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
