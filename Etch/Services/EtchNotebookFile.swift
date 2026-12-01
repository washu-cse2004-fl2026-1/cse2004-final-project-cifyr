import Foundation
import UniformTypeIdentifiers

extension UTType {
    // Declared in Config/Etch-Info.plist (UTExportedTypeDeclarations), with the .etch extension.
    static let etchNotebook = UTType(exportedAs: "com.cadenwarren.etch.notebook")
}

enum EtchNotebookFileError: LocalizedError, Equatable {
    case wrongMagic
    case unsupportedVersion(UInt16)
    case truncated(String)
    case missingEntry(String)
    case duplicateEntry(String)
    case badEntryName(String)
    case trailingBytes(Int)
    case unreadableManifest(String)
    case unreadableDrawing(String)
    case missingFile(String)

    var errorDescription: String? {
        switch self {
        case .wrongMagic:
            "This isn't an Etch notebook file."
        case .unsupportedVersion(let version):
            "This notebook was saved by a newer Etch (file version \(version)). Update Etch, then open it again."
        case .truncated(let part):
            "The notebook file is cut short (\(part)). It may not have finished copying."
        case .missingEntry(let name):
            "The notebook file is missing \(name)."
        case .duplicateEntry(let name):
            "The notebook file holds \(name) twice."
        case .badEntryName(let name):
            "The notebook file holds an entry Etch can't place: \(name)."
        case .trailingBytes(let count):
            "The notebook file has \(count) bytes after its last entry, so its contents can't be trusted."
        case .unreadableManifest(let detail):
            "The notebook's description doesn't read: \(detail)"
        case .unreadableDrawing(let name):
            "The ink in \(name) doesn't read."
        case .missingFile(let name):
            "\(name) isn't on this device yet, so the notebook can't be saved whole. Try again once it has synced."
        }
    }
}

// What a .etch file says about its notebook. The notebook is stored as the library stores it; `section` lets an
// import find the section it came from, by id on the same binder and by name on another.
struct EtchNotebookManifest: Codable, Equatable, Sendable {
    struct Section: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
        var path: String
    }

    var exportedAt: Date
    var appVersion: String?
    var notebook: Notebook
    var section: Section?
}

// One notebook in one file, written and read here so no archive library is needed (iOS has no public unzip).
// Version 1, every integer little-endian:
//   "ETCHNOTE"                 8 bytes of magic
//   version                    UInt16
//   entry count                UInt32
//   entries, each:
//     name length              UInt16, then the name in UTF-8
//     data length              UInt64, then the data
// and nothing after the last entry. Entries are "manifest.json" (EtchNotebookManifest, JSON), one
// "drawings/<page id>.drawing" per page with ink (PKDrawing data) and one "assets/<filename>" per PDF, background or
// placed picture the pages use, under the names the pages give them.
enum EtchNotebookFile {
    static let magic = Data("ETCHNOTE".utf8)
    static let version: UInt16 = 1
    static let fileExtension = "etch"
    static let manifestName = "manifest.json"
    static let maxNameLength = 1024

    struct Entry: Equatable, Sendable {
        var name: String
        var data: Data
    }

    static func drawingName(_ pageID: UUID) -> String { "drawings/\(pageID.uuidString).drawing" }
    static func assetName(_ filename: String) -> String { "assets/\(filename)" }

    // Every asset the notebook's pages point at, once each, in page order.
    static func assetFilenames(of notebook: Notebook) -> [String] {
        var names: [String] = []
        func add(_ name: String?) {
            guard let name, !names.contains(name) else { return }
            names.append(name)
        }
        add(notebook.sourcePDFFile)
        for page in notebook.pages.sorted(by: { $0.order < $1.order }) {
            add(page.backgroundAsset?.filename)
            page.images.forEach { add($0.filename) }
        }
        return names
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        // Seconds since 2001, exactly as Date holds them; the library's ISO 8601 dates drop fractions of a second.
        encoder.dateEncodingStrategy = .deferredToDate
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        return decoder
    }

    static func encode(_ entries: [Entry]) throws -> Data {
        var data = magic
        append(version, to: &data)
        append(UInt32(entries.count), to: &data)
        for entry in entries {
            let name = Data(entry.name.utf8)
            guard !name.isEmpty, name.count <= maxNameLength else { throw EtchNotebookFileError.badEntryName(entry.name) }
            append(UInt16(name.count), to: &data)
            data.append(name)
            append(UInt64(entry.data.count), to: &data)
            data.append(entry.data)
        }
        return data
    }

    // Checks the whole file before anything is used: the magic, the version, every length against what's left, and
    // that the manifest is there.
    static func decode(_ data: Data) throws -> [Entry] {
        var reader = Reader(data: data)
        guard let head = reader.bytes(magic.count), head == magic else { throw EtchNotebookFileError.wrongMagic }
        guard let fileVersion: UInt16 = reader.integer() else { throw EtchNotebookFileError.truncated("header") }
        guard fileVersion == version else { throw EtchNotebookFileError.unsupportedVersion(fileVersion) }
        guard let count: UInt32 = reader.integer() else { throw EtchNotebookFileError.truncated("header") }
        var entries: [Entry] = []
        var seen: Set<String> = []
        for index in 0..<Int(count) {
            guard let nameLength: UInt16 = reader.integer() else { throw EtchNotebookFileError.truncated("entry \(index + 1) of \(count)") }
            guard nameLength > 0, Int(nameLength) <= maxNameLength else { throw EtchNotebookFileError.badEntryName("entry \(index + 1) has a name \(nameLength) bytes long") }
            guard let nameBytes = reader.bytes(Int(nameLength)) else { throw EtchNotebookFileError.truncated("entry \(index + 1) of \(count)") }
            guard let name = String(data: nameBytes, encoding: .utf8) else { throw EtchNotebookFileError.badEntryName("entry \(index + 1) isn't UTF-8") }
            guard let length: UInt64 = reader.integer() else { throw EtchNotebookFileError.truncated(name) }
            guard length <= UInt64(reader.remaining), let body = reader.bytes(Int(length)) else { throw EtchNotebookFileError.truncated(name) }
            guard seen.insert(name).inserted else { throw EtchNotebookFileError.duplicateEntry(name) }
            entries.append(Entry(name: name, data: body))
        }
        // Left over bytes mean the counts are wrong, so nothing in the file can be trusted.
        guard reader.remaining == 0 else { throw EtchNotebookFileError.trailingBytes(reader.remaining) }
        guard seen.contains(manifestName) else { throw EtchNotebookFileError.missingEntry(manifestName) }
        return entries
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private struct Reader {
        let data: Data
        var offset: Int

        init(data: Data) {
            self.data = data
            offset = data.startIndex
        }

        var remaining: Int { data.endIndex - offset }

        mutating func bytes(_ count: Int) -> Data? {
            guard count >= 0, count <= remaining else { return nil }
            defer { offset += count }
            return data[offset..<(offset + count)]
        }

        mutating func integer<T: FixedWidthInteger>() -> T? {
            guard let raw = bytes(MemoryLayout<T>.size) else { return nil }
            var value: T = 0
            for (shift, byte) in raw.enumerated() { value |= T(byte) << (shift * 8) }
            return value
        }
    }
}
