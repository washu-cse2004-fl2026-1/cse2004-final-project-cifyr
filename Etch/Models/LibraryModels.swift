import CoreGraphics
import Foundation

struct LibrarySnapshot: Codable, Equatable, Sendable {
    var version = 1
    var folders: [NotebookFolder] = []
    var notebooks: [Notebook] = []
}

extension LibrarySnapshot {
    // "School / Biology" for nested folders, so same-named folders can be told apart. Guards against parent cycles.
    func folderPath(_ folderID: UUID) -> String {
        var names: [String] = []
        var current = folders.first { $0.id == folderID }
        var seen: Set<UUID> = []
        while let folder = current, seen.insert(folder.id).inserted {
            names.insert(folder.name, at: 0)
            current = folder.parentID.flatMap { parent in folders.first { $0.id == parent } }
        }
        return names.joined(separator: " / ")
    }

    // The ink a notebook's name is lettered in: its folder's, or the nearest enclosing folder's that has one.
    // Nil means the plain graphite every name had before folders took a color.
    func ink(forFolder folderID: UUID?) -> InkNamedColor? {
        var current = folderID.flatMap { id in folders.first { $0.id == id } }
        var seen: Set<UUID> = []
        while let folder = current, seen.insert(folder.id).inserted {
            if let ink = folder.ink { return ink }
            current = folder.parentID.flatMap { parent in folders.first { $0.id == parent } }
        }
        return nil
    }
}

struct NotebookFolder: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var parentID: UUID?
    let createdAt: Date
    // An InkColorCatalog key such as "red". Optional, so folders saved before colors existed decode without one.
    var inkKey: String? = nil

    // The inks a folder can take: the island's few first (so colors chosen before keep their place), then calm inks dark
    // enough to letter names in on cream paper. Saved keys are catalog names, so a key outside this list still reads.
    static let inkChoices: [InkNamedColor] = ShapeFill.inks
        + ["teal", "dark slate blue", "purple", "burgundy", "sienna", "dark olive green"].compactMap(InkColorCatalog.color(named:))

    // A key that no longer names a color reads as no color rather than failing the whole library.
    var ink: InkNamedColor? { inkKey.flatMap(InkColorCatalog.color(named:)) }
}

struct Notebook: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var folderID: UUID?
    var kind: NotebookKind
    var layoutMode: NotebookLayoutMode
    var pages: [NotePage]
    var sourcePDFFile: String?
    var isQuickNote: Bool
    let createdAt: Date
    var updatedAt: Date
    var lastOpenedAt: Date?
    // Shared with other accounts by its owner: synced, so the owner's other iPads and the people it's shared with merge
    // its pages stroke by stroke instead of making conflicted copies.
    var isShared = false
    // Set on this iPad only, for a notebook someone else shared here; never uploaded.
    var sharedFrom: SharedOrigin?

    // Notebooks saved before the spine color was dropped still carry a "cover" key; it isn't a key here, so it's skipped.
    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case folderID
        case kind
        case layoutMode
        case pages
        case sourcePDFFile
        case isQuickNote
        case createdAt
        case updatedAt
        case lastOpenedAt
        case isShared
        case sharedFrom
    }

    init(
        id: UUID,
        name: String,
        folderID: UUID?,
        kind: NotebookKind,
        layoutMode: NotebookLayoutMode,
        pages: [NotePage],
        sourcePDFFile: String?,
        isQuickNote: Bool,
        createdAt: Date,
        updatedAt: Date,
        lastOpenedAt: Date?
    ) {
        self.id = id
        self.name = name
        self.folderID = folderID
        self.kind = kind
        self.layoutMode = layoutMode
        self.pages = pages
        self.sourcePDFFile = sourcePDFFile
        self.isQuickNote = isQuickNote
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastOpenedAt = lastOpenedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        folderID = try container.decodeIfPresent(UUID.self, forKey: .folderID)
        kind = try container.decode(NotebookKind.self, forKey: .kind)
        layoutMode = try container.decodeIfPresent(NotebookLayoutMode.self, forKey: .layoutMode) ?? .pages
        pages = try container.decode([NotePage].self, forKey: .pages)
        sourcePDFFile = try container.decodeIfPresent(String.self, forKey: .sourcePDFFile)
        isQuickNote = try container.decode(Bool.self, forKey: .isQuickNote)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        lastOpenedAt = try container.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        isShared = try container.decodeIfPresent(Bool.self, forKey: .isShared) ?? false
        sharedFrom = try container.decodeIfPresent(SharedOrigin.self, forKey: .sharedFrom)
    }

    var canEdit: Bool { sharedFrom?.role != .view }
}

enum ShareRole: String, Codable, Sendable, CaseIterable {
    case edit
    case view
}

// Whose library a notebook shared with this account lives in, and what this account may do in it.
struct SharedOrigin: Codable, Equatable, Hashable, Sendable {
    var owner: String
    var ownerEmail: String?
    var role: ShareRole
}

struct NotePage: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var order: Int
    var paper: PaperStyle
    var size: PageSize
    var backgroundAsset: PageBackgroundAsset?
    let createdAt: Date
    var updatedAt: Date
    // Pictures placed on the page (captures), drawn above the paper and under the ink, in page points.
    var images: [PageImage] = []
}

// Pages saved before images existed have no "images" key.
extension NotePage {
    private enum StoredKeys: String, CodingKey {
        case id, title, order, paper, size, backgroundAsset, createdAt, updatedAt, images
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StoredKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        order = try container.decode(Int.self, forKey: .order)
        paper = try container.decode(PaperStyle.self, forKey: .paper)
        size = try container.decode(PageSize.self, forKey: .size)
        backgroundAsset = try container.decodeIfPresent(PageBackgroundAsset.self, forKey: .backgroundAsset)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        images = try container.decodeIfPresent([PageImage].self, forKey: .images) ?? []
    }
}

struct PageImage: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var filename: String
    var frame: CGRect
}

struct PageSize: Codable, Equatable, Sendable {
    var width: Double
    var height: Double

    static let portrait = PageSize(width: 1536, height: 2048)

    var cgSize: CGSize { CGSize(width: width, height: height) }
}

struct PageBackgroundAsset: Codable, Equatable, Sendable {
    var kind: AssetKind
    var filename: String
    var pageIndex: Int?
}

enum AssetKind: String, Codable, CaseIterable, Sendable {
    case pdf
    case image
}

enum NotebookKind: String, Codable, CaseIterable, Sendable {
    case notebook
    case pdf
}

enum NotebookLayoutMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case canvas
    case pages

    var id: String { rawValue }

    var title: String {
        switch self {
        case .canvas: "Canvas"
        case .pages: "Pages"
        }
    }

    var detail: String {
        switch self {
        case .canvas: "A borderless workspace that grows with your ideas."
        case .pages: "Portrait sheets that continue as you scroll."
        }
    }

    var symbol: String {
        switch self {
        case .canvas: "rectangle.expand.vertical"
        case .pages: "rectangle.stack"
        }
    }
}

enum PaperStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case blank
    case ruled
    case grid
    case dotted

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blank: "Blank"
        case .ruled: "Ruled"
        case .grid: "Grid"
        case .dotted: "Dotted"
        }
    }

    var symbol: String {
        switch self {
        case .blank: "rectangle"
        case .ruled: "line.3.horizontal"
        case .grid: "grid"
        case .dotted: "circle.grid.3x3"
        }
    }
}

extension Notebook {
    static func make(
        name: String,
        folderID: UUID? = nil,
        paper: PaperStyle = .blank,
        layoutMode: NotebookLayoutMode = .pages,
        isQuickNote: Bool = false,
        now: Date = .now
    ) -> Notebook {
        Notebook(
            id: UUID(),
            name: name,
            folderID: folderID,
            kind: .notebook,
            layoutMode: layoutMode,
            pages: [.make(order: 0, paper: paper, now: now)],
            sourcePDFFile: nil,
            isQuickNote: isQuickNote,
            createdAt: now,
            updatedAt: now,
            lastOpenedAt: nil
        )
    }
}

extension NotePage {
    static func make(
        order: Int,
        paper: PaperStyle = .blank,
        size: PageSize = .portrait,
        backgroundAsset: PageBackgroundAsset? = nil,
        now: Date = .now
    ) -> NotePage {
        NotePage(
            id: UUID(),
            title: "Page \(order + 1)",
            order: order,
            paper: paper,
            size: size,
            backgroundAsset: backgroundAsset,
            createdAt: now,
            updatedAt: now
        )
    }
}

// A notebook in Recently Deleted: what it was, and when it went. `entry` is its folder there.
struct DeletedNotebook: Codable, Equatable, Identifiable, Sendable {
    static let keptFor: TimeInterval = 30 * 24 * 60 * 60

    var notebook: Notebook
    var deletedAt: Date
    var entry: String

    var id: String { entry }

    func daysLeft(now: Date = .now) -> Int {
        max(0, Int((deletedAt.addingTimeInterval(Self.keptFor).timeIntervalSince(now) / 86_400).rounded(.up)))
    }
}
