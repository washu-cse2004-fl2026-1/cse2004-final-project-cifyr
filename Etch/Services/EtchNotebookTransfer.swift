import Foundation
import OSLog
import PencilKit

// Turns a notebook into .etch entries and back. Reading and writing the library is AppStore's; this only decides
// what goes in a file and what an imported one becomes.
enum EtchNotebookTransfer {
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "notebook-file")

    // What an import writes: the notebook as it goes into the library, its pages' ink by (new) page id, and its assets.
    struct Restored: Sendable {
        var notebook: Notebook
        var drawings: [UUID: Data]
        var assets: [String: Data]
        var keptIDs: Bool
    }

    static func manifest(for notebook: Notebook, in library: LibrarySnapshot, now: Date = .now) -> EtchNotebookManifest {
        let section = notebook.folderID.flatMap { id in library.folders.first { $0.id == id } }.map { folder in
            EtchNotebookManifest.Section(id: folder.id, name: folder.name, path: library.folderPath(folder.id))
        }
        return EtchNotebookManifest(
            exportedAt: now,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            notebook: notebook,
            section: section
        )
    }

    // `drawing` and `asset` read the notebook's files; nil means there's no such file. A page without ink has no
    // drawing and is left out, but every asset a page shows must be there, or the file would import with holes.
    static func entries(
        manifest: EtchNotebookManifest,
        drawing: @Sendable (UUID) async throws -> Data?,
        asset: @Sendable (String) async throws -> Data?
    ) async throws -> [EtchNotebookFile.Entry] {
        let notebook = manifest.notebook
        let manifestData: Data
        do {
            manifestData = try EtchNotebookFile.encoder().encode(manifest)
        } catch {
            throw EtchNotebookFileError.unreadableManifest(String(describing: error))
        }
        var entries = [EtchNotebookFile.Entry(name: EtchNotebookFile.manifestName, data: manifestData)]
        for page in notebook.pages.sorted(by: { $0.order < $1.order }) {
            guard let data = try await drawing(page.id) else { continue }
            entries.append(.init(name: EtchNotebookFile.drawingName(page.id), data: data))
        }
        for filename in EtchNotebookFile.assetFilenames(of: notebook) {
            guard let data = try await asset(filename) else {
                logger.error("Notebook \(notebook.id.uuidString, privacy: .public) points at asset \(filename, privacy: .public), which isn't on disk")
                throw EtchNotebookFileError.missingFile(filename)
            }
            entries.append(.init(name: EtchNotebookFile.assetName(filename), data: data))
        }
        logger.info("Packed notebook \(notebook.id.uuidString, privacy: .public): \(notebook.pages.count) pages, \(entries.count - 1) files")
        return entries
    }

    static func readManifest(_ entries: [EtchNotebookFile.Entry]) throws -> EtchNotebookManifest {
        guard let entry = entries.first(where: { $0.name == EtchNotebookFile.manifestName }) else {
            throw EtchNotebookFileError.missingEntry(EtchNotebookFile.manifestName)
        }
        do {
            return try EtchNotebookFile.decoder().decode(EtchNotebookManifest.self, from: entry.data)
        } catch {
            throw EtchNotebookFileError.unreadableManifest(String(describing: error))
        }
    }

    // `keepIDs` false gives the notebook, its pages and its pictures new ids, so a copy never lands on a notebook
    // that's already here. It goes in its old section when that's in `library` (by id, else by the same path), else
    // in Loose sheets. Every drawing is decoded first, so a damaged page fails the import rather than opening blank.
    static func restore(
        _ entries: [EtchNotebookFile.Entry],
        keepIDs: Bool,
        library: LibrarySnapshot,
        now: Date = .now
    ) throws -> Restored {
        let manifest = try readManifest(entries)
        let source = manifest.notebook
        var byName: [String: Data] = [:]
        for entry in entries { byName[entry.name] = entry.data }

        var assets: [String: Data] = [:]
        for filename in EtchNotebookFile.assetFilenames(of: source) {
            guard SyncPaths.isSafeFilename(filename) else { throw EtchNotebookFileError.badEntryName(EtchNotebookFile.assetName(filename)) }
            guard let data = byName[EtchNotebookFile.assetName(filename)] else {
                throw EtchNotebookFileError.missingEntry(EtchNotebookFile.assetName(filename))
            }
            assets[filename] = data
        }

        let notebookID = keepIDs ? source.id : UUID()
        var pageIDs: [UUID: UUID] = [:]
        var drawings: [UUID: Data] = [:]
        let pages = source.pages.map { page in
            let id = keepIDs ? page.id : UUID()
            pageIDs[page.id] = id
            return NotePage(
                id: id,
                title: page.title,
                order: page.order,
                paper: page.paper,
                size: page.size,
                backgroundAsset: page.backgroundAsset,
                createdAt: page.createdAt,
                updatedAt: page.updatedAt,
                images: page.images.map { PageImage(id: keepIDs ? $0.id : UUID(), filename: $0.filename, frame: $0.frame) }
            )
        }
        for page in source.pages {
            let name = EtchNotebookFile.drawingName(page.id)
            guard let data = byName[name], let newID = pageIDs[page.id] else { continue }
            do {
                _ = try PKDrawing(data: data)
            } catch {
                logger.error("Drawing \(name, privacy: .public) in an imported notebook doesn't decode: \(String(reflecting: error), privacy: .public)")
                throw EtchNotebookFileError.unreadableDrawing(name)
            }
            drawings[newID] = data
        }
        let known = Set(source.pages.map { EtchNotebookFile.drawingName($0.id) })
        let strays = entries.filter { $0.name.hasPrefix("drawings/") && !known.contains($0.name) }.count
        if strays > 0 { logger.notice("Ignored \(strays) drawings in the file that belong to no page of the notebook") }

        let notebook = Notebook(
            id: notebookID,
            name: source.name,
            folderID: section(for: manifest.section, in: library),
            kind: source.kind,
            layoutMode: source.layoutMode,
            pages: pages,
            sourcePDFFile: source.sourcePDFFile,
            // Imported as one of this binder's own notebooks: never a second Quick Notes, never someone else's.
            isQuickNote: false,
            createdAt: source.createdAt,
            updatedAt: now,
            lastOpenedAt: now,
            isShared: false,
            sharedFrom: nil
        )
        logger.info("Restoring notebook \(source.id.uuidString, privacy: .public) as \(notebookID.uuidString, privacy: .public) (\(keepIDs ? "same ids" : "new ids", privacy: .public)): \(pages.count) pages, \(drawings.count) with ink, \(assets.count) assets")
        return Restored(notebook: notebook, drawings: drawings, assets: assets, keptIDs: keepIDs)
    }

    static func section(for section: EtchNotebookManifest.Section?, in library: LibrarySnapshot) -> UUID? {
        guard let section else { return nil }
        if library.folders.contains(where: { $0.id == section.id }) { return section.id }
        // Another binder (a friend's, or this one after the section was remade): the same name in the same place.
        return library.folders.first { folder in
            library.folderPath(folder.id).compare(section.path, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }?.id
    }
}
