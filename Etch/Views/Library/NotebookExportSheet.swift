import OSLog
import PencilKit
import SwiftUI

// Which pages to export and how. Page numbers count from 1, like the page labels.
struct NotebookExportOptions: Equatable {
    enum Scope: Hashable {
        case all
        case current
        case range
    }

    enum Format: Hashable {
        case pdf
        case png
    }

    let pageCount: Int
    let currentPage: Int?
    var scope = Scope.all
    var format = Format.pdf
    private(set) var from = 1
    private(set) var to: Int

    init(pageCount: Int, currentPage: Int?) {
        self.pageCount = max(pageCount, 1)
        self.currentPage = currentPage.map { min(max($0, 1), max(pageCount, 1)) }
        to = self.pageCount
    }

    // From and To keep each other in order, so the range never runs backwards.
    mutating func setFrom(_ page: Int) {
        from = min(max(page, 1), pageCount)
        to = max(to, from)
    }

    mutating func setTo(_ page: Int) {
        to = min(max(page, 1), pageCount)
        from = min(from, to)
    }

    var pageNumbers: ClosedRange<Int> {
        switch scope {
        case .all: 1...pageCount
        case .current: (currentPage ?? 1)...(currentPage ?? 1)
        case .range: from...to
        }
    }

    // A picture only makes sense for one page; anything longer is a PDF.
    var allowsPNG: Bool { pageNumbers.count == 1 }
    var effectiveFormat: Format { allowsPNG ? format : .pdf }

    var summary: String {
        let numbers = pageNumbers
        if numbers.count == 1 { return "Page \(numbers.lowerBound)" }
        if numbers.count == pageCount { return "All \(pageCount) pages" }
        return "Pages \(numbers.lowerBound)–\(numbers.upperBound), \(numbers.count) pages"
    }
}

// Export from the sidebar or the editor: choose the pages and the format, then hand the file to the share sheet.
struct NotebookExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    let notebook: Notebook
    // Saves ink still waiting in the editor so the export matches what's on screen.
    let prepare: () async -> Void
    @State private var options: NotebookExportOptions
    @State private var isExporting = false
    @State private var sharedFile: URL?
    @State private var failure: AppError?
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "export")

    init(notebook: Notebook, currentPageID: UUID?, prepare: @escaping () async -> Void = {}) {
        self.notebook = notebook
        self.prepare = prepare
        let ordered = notebook.pages.sorted { $0.order < $1.order }
        let current = currentPageID.flatMap { id in ordered.firstIndex { $0.id == id } }.map { $0 + 1 }
        _options = State(initialValue: NotebookExportOptions(pageCount: ordered.count, currentPage: current))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "doc.badge.arrow.up")
                            .font(.system(size: 24, weight: .regular))
                            .foregroundStyle(EtchTheme.accent)
                            .frame(width: 48, height: 58)
                            .background(EtchTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(notebook.name)
                                .font(.headline)
                                .foregroundStyle(EtchTheme.ink)
                                .lineLimit(1)
                            Text(options.pageCount == 1 ? "1 page" : "\(options.pageCount) pages")
                                .font(.subheadline)
                                .foregroundStyle(EtchTheme.muted)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(EtchTheme.elevatedPanel)

                if options.pageCount > 1 {
                    pagesSection
                }

                Section {
                    if options.allowsPNG {
                        Picker("Format", selection: $options.format) {
                            Text("PDF").tag(NotebookExportOptions.Format.pdf)
                            Text("PNG").tag(NotebookExportOptions.Format.png)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("export-format")
                    } else {
                        LabeledContent("Format", value: "PDF")
                    }
                } header: {
                    Text("Format")
                } footer: {
                    if !options.allowsPNG { Text("Pick a single page to export it as a PNG picture.") }
                }
                .listRowBackground(EtchTheme.elevatedPanel)
            }
            .scrollContentBackground(.hidden)
            .background(EtchTheme.canvas)
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export", action: export)
                        .disabled(isExporting)
                        .accessibilityIdentifier("export-confirm")
                }
            }
            .overlay {
                if isExporting {
                    ProgressView("Preparing \(options.pageNumbers.count == 1 ? "1 page" : "\(options.pageNumbers.count) pages")")
                        .padding(24)
                        .etchFloatingCard()
                }
            }
            // Sharing is the last step: once the share sheet closes, so does the export.
            .sheet(isPresented: Binding(get: { sharedFile != nil }, set: { if !$0 { sharedFile = nil } }), onDismiss: { dismiss() }) {
                if let sharedFile { ShareSheet(items: [sharedFile]) }
            }
            .alert(item: $failure) { error in
                Alert(title: Text(error.title), message: Text(error.message), dismissButton: .default(Text("OK")))
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(isExporting)
        .accessibilityIdentifier("export-sheet")
    }

    private var pagesSection: some View {
        Section {
            Picker("Pages", selection: $options.scope) {
                Text("All").tag(NotebookExportOptions.Scope.all)
                if options.currentPage != nil {
                    Text("Current page").tag(NotebookExportOptions.Scope.current)
                }
                Text("Range").tag(NotebookExportOptions.Scope.range)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("export-scope")

            if options.scope == .range {
                Stepper(
                    "From page \(options.from)",
                    value: Binding(get: { options.from }, set: { options.setFrom($0) }),
                    in: 1...options.pageCount
                )
                .accessibilityIdentifier("export-from")
                Stepper(
                    "To page \(options.to)",
                    value: Binding(get: { options.to }, set: { options.setTo($0) }),
                    in: 1...options.pageCount
                )
                .accessibilityIdentifier("export-to")
            }
        } header: {
            Text("Pages")
        } footer: {
            Text(options.summary)
        }
        .listRowBackground(EtchTheme.elevatedPanel)
    }

    private func export() {
        guard !isExporting else { return }
        isExporting = true
        let chosen = options
        Task {
            defer { isExporting = false }
            await prepare()
            // The store's copy has the ink and pages just saved; the one handed to the sheet may be older.
            let latest = store.library.notebooks.first { $0.id == notebook.id } ?? notebook
            logger.info("Export of \(latest.id.uuidString, privacy: .public): pages \(chosen.pageNumbers.lowerBound)-\(chosen.pageNumbers.upperBound) as \(chosen.effectiveFormat == .png ? "PNG" : "PDF", privacy: .public)")
            do {
                switch chosen.effectiveFormat {
                case .pdf:
                    sharedFile = try await ExportService.notebookPDF(notebook: latest, pageNumbers: chosen.pageNumbers, store: store)
                case .png:
                    guard let page = ExportService.pages(of: latest, numbers: chosen.pageNumbers).first else {
                        throw ExportError.missingPage
                    }
                    let drawing = await store.loadDrawing(notebookID: latest.id, pageID: page.id)
                    sharedFile = try await ExportService.pagePNG(notebook: latest, page: page, drawing: drawing, store: store)
                }
            } catch {
                logger.error("Export of \(latest.id.uuidString, privacy: .public) pages \(chosen.pageNumbers.lowerBound)-\(chosen.pageNumbers.upperBound) failed: \(String(reflecting: error), privacy: .public)")
                failure = AppError(
                    title: chosen.effectiveFormat == .png ? "PNG export failed" : "PDF export failed",
                    message: error.localizedDescription
                )
            }
        }
    }
}
