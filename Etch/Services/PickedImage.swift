import ImageIO
import OSLog
import UIKit

// A photo chosen to go on a page: upright, no larger than a page needs, and stored as JPEG unless it has see-through
// parts. A 12 MP photo kept whole is tens of megabytes on disk and in every sync.
enum PickedImage {
    struct Prepared: Equatable, Sendable {
        let data: Data
        let fileExtension: String
        let pixelSize: CGSize
    }

    static let longestSide: CGFloat = 2400
    // How large a placed picture starts, in page points; a finger pinch makes it bigger.
    static let placedSide: CGFloat = 640
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "editor")

    // Nil when the data isn't a picture UIKit can read.
    nonisolated static func prepare(_ data: Data) -> Prepared? {
        // ImageIO shrinks while it decodes, and turns the picture upright: a 48 MP photo decoded whole first took
        // about 190 MB, enough for the system to end the app on a 3 GB iPad.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width >= 1, image.height >= 1 else {
            logger.error("Picked image of \(data.count) bytes could not be decoded")
            return nil
        }
        let size = CGSize(width: image.width, height: image.height)
        let hasAlpha = switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast: true
        default: false
        }
        let upright = UIImage(cgImage: image)
        let encoded = hasAlpha ? upright.pngData() : upright.jpegData(compressionQuality: 0.86)
        guard let encoded else {
            logger.error("Picked image \(Int(size.width))x\(Int(size.height)) could not be encoded")
            return nil
        }
        logger.info("Prepared a picked image: \(data.count) bytes in, \(Int(size.width))x\(Int(size.height)) \(hasAlpha ? "png" : "jpg", privacy: .public) of \(encoded.count) bytes")
        return Prepared(data: encoded, fileExtension: hasAlpha ? "png" : "jpg", pixelSize: size)
    }

    // Where a picture asked for at `area` goes: its top-left at the area's, its longest side `placedSide` (or less on a
    // small page), kept whole on the page.
    nonisolated static func frame(for pixelSize: CGSize, at area: CGRect, on page: CGSize?, side: CGFloat = placedSide) -> CGRect {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return CGRect(origin: area.origin, size: .zero) }
        // A canvas has no page edge: the picture stays at the word, wherever that is.
        guard let page else {
            let scale = side / max(pixelSize.width, pixelSize.height)
            return CGRect(origin: area.origin, size: CGSize(width: (pixelSize.width * scale).rounded(), height: (pixelSize.height * scale).rounded()))
        }
        let longest = min(side, page.width * 0.9, page.height * 0.9)
        let scale = longest / max(pixelSize.width, pixelSize.height)
        let size = CGSize(width: (pixelSize.width * scale).rounded(), height: (pixelSize.height * scale).rounded())
        let x = min(max(area.minX, 0), max(0, page.width - size.width))
        let y = min(max(area.minY, 0), max(0, page.height - size.height))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    #if DEBUG
    // UI tests can't reach into the system photo picker; -EtchStubPhotoPick YES hands over this instead.
    static func stubPhoto() -> Data {
        let size = CGSize(width: 1200, height: 800)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.55, green: 0.72, blue: 0.86, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.30, green: 0.52, blue: 0.33, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 520, width: size.width, height: 280))
            UIColor(red: 0.95, green: 0.78, blue: 0.25, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 880, y: 110, width: 180, height: 180))
        }
        return image.jpegData(compressionQuality: 0.9) ?? Data()
    }
    #endif
}
