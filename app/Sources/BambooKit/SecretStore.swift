import Foundation
import Security
import Synchronization

public protocol SecretStore: Sendable {
    func secret(for id: UUID) throws -> String?
    /// Passing nil removes the secret.
    func setSecret(_ secret: String?, for id: UUID) throws
    /// Asks the user whatever storing a password takes. May wait for them.
    func prepareToStore() throws
}

extension SecretStore {
    public func prepareToStore() throws {}
}

public struct KeychainError: LocalizedError {
    public let status: OSStatus
    public var errorDescription: String? {
        SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
    }
}

public struct KeychainSecretStore: SecretStore {
    private let service: String

    public init(service: String = "dev.bambootable.app") { self.service = service }

    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString]
    }

    public func secret(for id: UUID) throws -> String? {
        var query = query(id)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    public func setSecret(_ secret: String?, for id: UUID) throws {
        guard let secret else {
            let status = SecItemDelete(query(id) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let value = [kSecValueData as String: Data(secret.utf8)]
        var status = SecItemUpdate(query(id) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(id).merging(value) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

public final class InMemorySecretStore: SecretStore {
    private let values = Mutex<[UUID: String]>([:])

    public init() {}

    public func secret(for id: UUID) throws -> String? { values.withLock { $0[id] } }
    public func setSecret(_ secret: String?, for id: UUID) throws { values.withLock { $0[id] = secret } }
}
