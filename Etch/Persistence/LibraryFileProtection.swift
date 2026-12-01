import Foundation
import OSLog

// Library files stay readable while the iPad is locked after its first unlock, so sync on wake and live writing can
// read them. Files copied in from other apps (Documents/Inbox, imported PDFs) arrive as .complete instead.
enum LibraryFileProtection {
    static let protection: FileProtectionType = .completeUntilFirstUserAuthentication
    static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    static let migratedKey = "EtchLibraryFileProtectionMigrated"

    static func apply(to url: URL, fileManager: FileManager = .default) throws {
        try fileManager.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
    }

    // Sets the library's class on every file under `folders` that has a stricter one. Returns how many changed.
    static func relax(folders: [URL], fileManager: FileManager = .default, logger: Logger) -> (changed: Int, failed: Int) {
        var changed = 0
        var failed = 0
        for folder in folders where fileManager.fileExists(atPath: folder.path) {
            guard let files = fileManager.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            for case let url as URL in files {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                do {
                    let current = try fileManager.attributesOfItem(atPath: url.path)[.protectionKey] as? FileProtectionType
                    guard current == .complete || current == .completeUnlessOpen else { continue }
                    try apply(to: url, fileManager: fileManager)
                    changed += 1
                } catch {
                    failed += 1
                    logger.error("Couldn't set the protection of \(url.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
                }
            }
        }
        return (changed, failed)
    }

    // EPERM under a no-permission read is data protection: the file's class keeps it locked until the iPad unlocks.
    static func isLockedByProtection(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain { return error.code == Int(EPERM) }
        guard error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoPermissionError else { return false }
        guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(EPERM)
    }

    static func logReadFailure(_ error: Error, url: URL, logger: Logger) {
        guard isLockedByProtection(error) else { return }
        let protection = (try? FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey] as? FileProtectionType)?.rawValue ?? "unknown"
        logger.error("Couldn't read \(url.lastPathComponent, privacy: .public) while the device is locked: its data protection is \(protection, privacy: .public)")
        EventLog.shared.record("file.locked", ["file": url.lastPathComponent, "protection": protection])
    }
}
