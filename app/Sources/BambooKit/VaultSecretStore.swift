import CryptoKit
import Foundation
import LocalAuthentication
import Security
import Synchronization

public enum VaultError: LocalizedError {
    /// The user did not unlock the passwords.
    case locked(String)
    /// The file is damaged, or belongs to another Mac.
    case unusable

    public var errorDescription: String? {
        switch self {
        case .locked(let reason): "Your saved passwords are locked. \(reason)"
        case .unusable: "The saved passwords cannot be opened on this Mac. Edit the connection and type its password again."
        }
    }
}

/// Passwords in an encrypted file. Its key opens with a key that never leaves the Secure Enclave and wants a
/// fingerprint, or the Mac's password; it then stays in memory until the app quits.
///
/// Unlike the Keychain, this does not care which build of the app is asking.
public final class VaultSecretStore: SecretStore {
    public typealias Authenticate = @Sendable (LAContext, SecAccessControl) throws -> Void

    private struct File: Codable {
        var version = 1
        /// The Secure Enclave's own encrypted form of its key, of use to this Mac only.
        let enclaveKey: Data
        let ephemeralKey: Data
        let sealedKey: Data
        var passwords: [String: Data] = [:]
    }

    private let url: URL
    private let legacy: SecretStore?
    private let protection: SecAccessControlCreateFlags
    private let authenticate: Authenticate
    private let key = Mutex<SymmetricKey?>(nil)
    /// Held while the user is asked, so that two requests ask once.
    private let asking = NSLock()
    /// Held while the file is read and written again.
    private let writing = NSLock()

    /// `legacy`: where passwords were kept before. They are copied from there when first needed.
    public init(url: URL, legacy: SecretStore?,
                protection: SecAccessControlCreateFlags = [.privateKeyUsage, .userPresence],
                authenticate: @escaping Authenticate = VaultSecretStore.askUser) {
        self.url = url
        self.legacy = legacy
        self.protection = protection
        self.authenticate = authenticate
    }

    public func secret(for id: UUID) throws -> String? {
        if let file = try load(), let sealed = file.passwords[id.uuidString] {
            let key = try unlock(file)
            guard let box = try? AES.GCM.SealedBox(combined: sealed),
                  let data = try? AES.GCM.open(box, using: key, authenticating: Data(id.uuidString.utf8))
            else { throw VaultError.unusable }
            return String(decoding: data, as: UTF8.self)
        }
        guard let old = try legacy?.secret(for: id) else { return nil }
        try store(old, for: id)
        return old
    }

    public func setSecret(_ secret: String?, for id: UUID) throws {
        if let secret { return try store(secret, for: id) }
        // First, or it would be copied again.
        try legacy?.setSecret(nil, for: id)
        try writing.withLock {
            guard var file = try load(), file.passwords.removeValue(forKey: id.uuidString) != nil else { return }
            try save(file)
        }
    }

    /// Asks the user if need be. A file that cannot be opened is kept aside, so that passwords can be typed again.
    public func prepareToStore() throws {
        do {
            if let file = try load() { _ = try unlock(file) }
        } catch VaultError.unusable {
            try writing.withLock {
                let stamp = Int(Date().timeIntervalSince1970 * 1000)
                try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("unusable-\(stamp)"))
                key.withLock { $0 = nil }
            }
        }
    }

    private func store(_ secret: String, for id: UUID) throws {
        let existing = try load()
        let opened = try existing.map(unlock)
        try writing.withLock {
            // Read again: another password may have been written while the user was asked.
            var file: File
            let key: SymmetricKey
            if let current = try load() {
                // Without its key, it was made just now by another copy of the app: not ours to replace.
                guard let known = opened ?? self.key.withLock({ $0 }) else { throw VaultError.locked("Try again.") }
                (file, key) = (current, known)
            } else {
                (file, key) = try create()
            }
            file.passwords[id.uuidString] = try AES.GCM.seal(Data(secret.utf8), using: key,
                                                             authenticating: Data(id.uuidString.utf8)).combined
            try save(file)
            self.key.withLock { $0 = key }
        }
    }

    // MARK: Keys

    /// A new file asks nothing: only opening one does.
    private func create() throws -> (File, SymmetricKey) {
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, protection, nil)
        else { throw VaultError.unusable }
        let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey)
        let key = SymmetricKey(size: .bits256)
        let sealed = try AES.GCM.seal(key.withUnsafeBytes { Data($0) },
                                      using: wrappingKey(shared, ephemeral.publicKey)).combined!
        return (File(enclaveKey: enclaveKey.dataRepresentation, ephemeralKey: ephemeral.publicKey.x963Representation,
                     sealedKey: sealed), key)
    }

    private func unlock(_ file: File) throws -> SymmetricKey {
        try asking.withLock {
            if let key = key.withLock({ $0 }) { return key }
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, protection, nil)
            else { throw VaultError.unusable }
            let context = LAContext()
            // Apart from using the key, so that a refusal is not taken for a bad file.
            try authenticate(context, access)
            do {
                let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: file.enclaveKey,
                                                                                authenticationContext: context)
                let ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: file.ephemeralKey)
                let shared = try enclaveKey.sharedSecretFromKeyAgreement(with: ephemeral)
                let data = try AES.GCM.open(AES.GCM.SealedBox(combined: file.sealedKey), using: wrappingKey(shared, ephemeral))
                let opened = SymmetricKey(data: data)
                key.withLock { $0 = opened }
                return opened
            } catch {
                throw VaultError.unusable
            }
        }
    }

    private func wrappingKey(_ shared: SharedSecret, _ ephemeral: P256.KeyAgreement.PublicKey) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral.x963Representation,
                                       sharedInfo: Data("dev.bambootable.vault.1".utf8), outputByteCount: 32)
    }

    /// Touch ID, or the Mac's password. Waits for the answer: not for the main thread.
    public static let askUser: Authenticate = { context, access in
        let answer = Mutex<Result<Void, any Error>>(.failure(VaultError.locked("")))
        let answered = DispatchSemaphore(value: 0)
        context.evaluateAccessControl(access, operation: .useKeyKeyExchange,
                                      localizedReason: "unlock your saved passwords") { allowed, error in
            answer.withLock { $0 = allowed ? .success(()) : .failure(VaultError.locked(error?.localizedDescription ?? "")) }
            answered.signal()
        }
        answered.wait()
        try answer.withLock { $0 }.get()
    }

    // MARK: File

    private func load() throws -> File? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1 else { throw VaultError.unusable }
        return file
    }

    private func save(_ file: File) throws {
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(file).write(to: url, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
