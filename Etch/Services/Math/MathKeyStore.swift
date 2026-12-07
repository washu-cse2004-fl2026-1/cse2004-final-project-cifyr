import Foundation
import OSLog
import Security

enum MathKeyStoreError: Error, Equatable, LocalizedError {
    case emptyKey
    case unreadableItem
    case keychain(operation: String, status: OSStatus)

    var errorDescription: String? {
        switch self {
        case .emptyKey: "The key is empty."
        case .unreadableItem: "The saved key isn't readable text."
        case .keychain(let operation, let status):
            "Keychain \(operation) failed with OSStatus \(status): "
                + ((SecCopyErrorMessageString(status, nil) as String?) ?? "no message")
        }
    }
}

// Keeps one of the writer's secrets (the Anthropic or Gemini key, the Ollama token, the Etch session) in the iOS
// Keychain, one item per service. Nothing here logs the secret itself.
struct MathKeyStore: Sendable {
    static let defaultService = "com.cadenwarren.etch.anthropic"
    // Posted after a save or delete, so readers built with the old secret are dropped.
    static let didChange = Notification.Name("MathKeyStore.didChange")
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-key")

    let service: String
    let account: String

    init(service: String = MathKeyStore.defaultService, account: String = "api-key") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func save(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MathKeyStoreError.emptyKey }
        Self.logger.info("Saving a secret (\(trimmed.count) characters) to service \(service, privacy: .public)")
        let data = Data(trimmed.utf8)
        // This-device-only keeps the key out of iCloud Keychain and device backups; after-first-unlock lets a read
        // started just before the iPad locks still finish.
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            Self.logger.info("Replaced the secret saved in \(service, privacy: .public)")
        case errSecItemNotFound:
            let addStatus = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                Self.logger.error("SecItemAdd failed: OSStatus \(addStatus)")
                throw MathKeyStoreError.keychain(operation: "add", status: addStatus)
            }
            Self.logger.info("Added a secret to \(service, privacy: .public)")
        default:
            Self.logger.error("SecItemUpdate failed: OSStatus \(updateStatus)")
            throw MathKeyStoreError.keychain(operation: "update", status: updateStatus)
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil, userInfo: ["service": service])
    }

    func load() throws -> String? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
                Self.logger.error("The secret saved in \(service, privacy: .public) isn't UTF-8 data")
                throw MathKeyStoreError.unreadableItem
            }
            Self.logger.debug("Loaded the secret in \(service, privacy: .public) (\(key.count) characters)")
            return key
        case errSecItemNotFound:
            Self.logger.debug("No secret saved in service \(service, privacy: .public)")
            return nil
        default:
            Self.logger.error("SecItemCopyMatching failed: OSStatus \(status)")
            throw MathKeyStoreError.keychain(operation: "load", status: status)
        }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            Self.logger.error("SecItemDelete failed: OSStatus \(status)")
            throw MathKeyStoreError.keychain(operation: "delete", status: status)
        }
        Self.logger.info("Deleted the secret in \(service, privacy: .public) (\(status == errSecSuccess ? "was saved" : "none saved", privacy: .public))")
        NotificationCenter.default.post(name: Self.didChange, object: nil, userInfo: ["service": service])
    }

    func hasKey() throws -> Bool {
        var lookup = query
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(lookup as CFDictionary, nil)
        switch status {
        case errSecSuccess: return true
        case errSecItemNotFound: return false
        default:
            Self.logger.error("Keychain lookup failed: OSStatus \(status)")
            throw MathKeyStoreError.keychain(operation: "lookup", status: status)
        }
    }
}
