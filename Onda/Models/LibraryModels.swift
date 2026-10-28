import CoreGraphics
import Foundation

struct LibrarySnapshot: Codable, Equatable, Sendable {
    var version = 1
    var folders: [NotebookFolder] = []
    var notebooks: [Notebook] = []
}

struct NotebookFolder: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var parentID: UUID?
    let createdAt: Date
}

struct Notebook: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var folderID: UUID?
    var kind: NotebookKind
    var cover: CoverStyle
    var pages: [NotePage]
    var sourcePDFFile: String?
    var isQuickNote: Bool
    let createdAt: Date
    var updatedAt: Date
    var lastOpenedAt: Date?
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
}

struct PageSize: Codable, Equatable, Sendable {
    var width: Double
    var height: Double

    static let portrait = PageSize(width: 1536, height: 2048)
    static let landscape = PageSize(width: 2048, height: 1536)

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

enum CoverStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case clay
    case moss
    case ink
    case sand
    case plum

    var id: String { rawValue }
}

extension Notebook {
    static func make(
        name: String,
        folderID: UUID? = nil,
        paper: PaperStyle = .blank,
        cover: CoverStyle = .clay,
        isQuickNote: Bool = false,
        now: Date = .now
    ) -> Notebook {
        Notebook(
            id: UUID(),
            name: name,
            folderID: folderID,
            kind: .notebook,
            cover: cover,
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

