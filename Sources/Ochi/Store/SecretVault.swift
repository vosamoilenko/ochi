import Foundation
import Security

protocol SecretVaulting: Sendable {
    func store(_ plaintext: String, for id: UUID) async throws -> String
    func read(_ ref: String) async throws -> String?
    func remove(_ ref: String) async throws
    func removeAll() async throws
    func count() async throws -> Int
    func entries() async throws -> [VaultEntry]
}

struct VaultEntry: Sendable, Equatable, Identifiable {
    var ref: String
    var createdAt: Date

    var id: String { ref }
}

enum VaultError: Error, CustomStringConvertible {
    case unexpectedStatus(OSStatus)
    case encodingFailed
    case decodingFailed
    case unexpectedResult

    var description: String {
        switch self {
        case let .unexpectedStatus(status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            return "Keychain operation failed with status \(status): \(message)"
        case .encodingFailed:
            return "The secret could not be encoded as UTF-8."
        case .decodingFailed:
            return "The stored secret is not valid UTF-8."
        case .unexpectedResult:
            return "The Keychain returned an unexpected result."
        }
    }
}

actor SecretVault: SecretVaulting {
    static let service = "com.ochi.vault"

    init() {}

    func store(_ plaintext: String, for id: UUID) async throws -> String {
        guard let data = plaintext.data(using: .utf8) else { throw VaultError.encodingFailed }

        // The account is not the clip id: a fresh reference stops a stale row resolving to a credential copied again after deletion.
        let ref = UUID().uuidString
        var query = serviceQuery
        query[kSecAttrAccount as String] = ref
        query[kSecAttrLabel as String] = id.uuidString
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = data

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.unexpectedStatus(status) }
        return ref
    }

    func read(_ ref: String) async throws -> String? {
        var query = serviceQuery
        query[kSecAttrAccount as String] = ref
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultError.unexpectedStatus(status) }
        guard let data = result as? Data else { throw VaultError.unexpectedResult }
        guard let plaintext = String(data: data, encoding: .utf8) else {
            throw VaultError.decodingFailed
        }
        return plaintext
    }

    func remove(_ ref: String) async throws {
        var query = serviceQuery
        query[kSecAttrAccount as String] = ref

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VaultError.unexpectedStatus(status)
        }
    }

    func removeAll() async throws {
        let status = SecItemDelete(serviceQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VaultError.unexpectedStatus(status)
        }
    }

    func count() async throws -> Int {
        var query = serviceQuery
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return 0 }
        guard status == errSecSuccess else { throw VaultError.unexpectedStatus(status) }
        guard let items = result as? [Any] else { throw VaultError.unexpectedResult }
        return items.count
    }

    /// `kSecReturnData` is deliberately not set, so listing never reads credential plaintext.
    func entries() async throws -> [VaultEntry] {
        var query = serviceQuery
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw VaultError.unexpectedStatus(status) }
        guard let items = result as? [[String: Any]] else { throw VaultError.unexpectedResult }

        return items.compactMap { attributes -> VaultEntry? in
            guard let ref = attributes[kSecAttrAccount as String] as? String else { return nil }
            return VaultEntry(
                ref: ref,
                createdAt: attributes[kSecAttrCreationDate as String] as? Date ?? .distantPast
            )
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    /// Synchronization is stated on every operation instead of relying on a Keychain default that could sync items to iCloud.
    private var serviceQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrSynchronizable as String: false
        ]
    }
}
