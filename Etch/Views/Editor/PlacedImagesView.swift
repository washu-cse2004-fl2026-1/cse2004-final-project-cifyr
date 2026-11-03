import OSLog
import UIKit

// Captured pictures on a page, between the paper and the ink. Frames are page points; files decode off the main thread.
final class PlacedImagesView: UIView {
    private var views: [UUID: UIImageView] = [:]
    private var loading: [UUID: Task<Void, Never>] = [:]
    private static let cache = NSCache<NSString, UIImage>()
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "images")

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Frames a drag shows before the move is saved; while set they win over the saved ones.
    private var liveFrames: [UUID: CGRect] = [:]

    func setLiveFrames(_ frames: [UUID: CGRect]) {
        liveFrames = frames
        for (id, frame) in frames { views[id]?.frame = frame }
    }

    func update(_ images: [PageImage], urls: [String: URL]) {
        let ids = Set(images.map(\.id))
        for (id, view) in views where !ids.contains(id) {
            view.removeFromSuperview()
            views[id] = nil
            loading.removeValue(forKey: id)?.cancel()
        }
        for (index, image) in images.enumerated() {
            let view = views[image.id] ?? makeView(for: image.id)
            let frame = liveFrames[image.id] ?? image.frame
            if view.frame != frame { view.frame = frame }
            if subviews.firstIndex(of: view) != index { insertSubview(view, at: index) }
            guard view.image == nil, loading[image.id] == nil, let url = urls[image.filename] else { continue }
            load(url, filename: image.filename, into: view, id: image.id)
        }
    }

    private func makeView(for id: UUID) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleToFill
        view.accessibilityIgnoresInvertColors = true
        addSubview(view)
        views[id] = view
        return view
    }

    private func load(_ url: URL, filename: String, into view: UIImageView, id: UUID) {
        if let cached = Self.cache.object(forKey: filename as NSString) {
            view.image = cached
            return
        }
        loading[id] = Task { [weak self, weak view] in
            // An image taken off the page stops decoding instead of finishing for nothing.
            let decode = Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard !Task.isCancelled else { return nil }
                return UIImage(contentsOfFile: url.path)?.preparingForDisplay()
            }
            let image = await withTaskCancellationHandler { await decode.value } onCancel: { decode.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.loading[id] = nil
            guard let image else {
                Self.logger.error("Placed image \(filename, privacy: .public) could not be read from \(url.path, privacy: .public)")
                return
            }
            Self.cache.setObject(image, forKey: filename as NSString)
            view?.image = image
        }
    }
}
