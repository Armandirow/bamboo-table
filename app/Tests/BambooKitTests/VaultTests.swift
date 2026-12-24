import Foundation
import Synchronization
import Testing
@testable import BambooKit

/// A real Secure Enclave key, which asks nothing, and a stand-in for the fingerprint.
private final class Finger: Sendable {
    let asked = Mutex(0)
    let refuses = Mutex(false)

    func vault(_ url: URL, legacy: SecretStore? = nil) -> VaultSecretStore {
        VaultSecretStore(url: url, legacy: legacy, protection: .privateKeyUsage) { _, _ in
            self.asked.withLock { $0 += 1 }
            if self.refuses.withLock({ $0 }) { throw VaultError.locked("Canceled.") }
        }
    }
}

private func vaultURL() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "vault-\(UUID().uuidString)/passwords.vault")
}

@Test func theVaultAsksOncePerLaunch() throws {
    let (finger, url, a, b) = (Finger(), vaultURL(), UUID(), UUID())
    let first = finger.vault(url)
    try first.setSecret("hunter2", for: a)
    try first.setSecret("pässword 🔑", for: b)
    let next = finger.vault(url)
    #expect(finger.asked.withLock { $0 } == 0)
    #expect(try next.secret(for: a) == "hunter2")
    #expect(try next.secret(for: b) == "pässword 🔑")
    #expect(finger.asked.withLock { $0 } == 1)
}

@Test func theFileTellsNothing() throws {
    let (url, id) = (vaultURL(), UUID())
    try Finger().vault(url).setSecret("hunter2", for: id)
    let data = try Data(contentsOf: url)
    #expect(data.range(of: Data("hunter2".utf8)) == nil)
    #expect(data.range(of: Data(Data("hunter2".utf8).base64EncodedString().utf8)) == nil)
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
}

@Test func aRefusedFingerCanTryAgain() throws {
    let (finger, url, id) = (Finger(), vaultURL(), UUID())
    try finger.vault(url).setSecret("pw", for: id)
    let vault = finger.vault(url)
    finger.refuses.withLock { $0 = true }
    #expect(throws: VaultError.self) { try vault.secret(for: id) }
    #expect(throws: VaultError.self) { try vault.prepareToStore() }
    finger.refuses.withLock { $0 = false }
    #expect(try vault.secret(for: id) == "pw")
}

@Test func aMissingPasswordAsksNothing() throws {
    let (finger, url) = (Finger(), vaultURL())
    #expect(try finger.vault(url).secret(for: UUID()) == nil)
    try finger.vault(url).setSecret("pw", for: UUID())
    #expect(try finger.vault(url).secret(for: UUID()) == nil)
    #expect(finger.asked.withLock { $0 } == 0)
}

@Test func keychainPasswordsMoveOnceAndStayThere() throws {
    let (finger, url, id) = (Finger(), vaultURL(), UUID())
    let keychain = InMemorySecretStore()
    try keychain.setSecret("old", for: id)
    #expect(try finger.vault(url, legacy: keychain).secret(for: id) == "old")
    #expect(try keychain.secret(for: id) == "old")
    // From now on the Keychain is not read for it.
    try keychain.setSecret("stale", for: id)
    #expect(try finger.vault(url, legacy: keychain).secret(for: id) == "old")
}

@Test func aRemovedPasswordDoesNotComeBack() throws {
    let (finger, url, id) = (Finger(), vaultURL(), UUID())
    let keychain = InMemorySecretStore()
    try keychain.setSecret("old", for: id)
    let vault = finger.vault(url, legacy: keychain)
    _ = try vault.secret(for: id)
    try vault.setSecret(nil, for: id)
    #expect(try vault.secret(for: id) == nil)
    #expect(try finger.vault(url, legacy: keychain).secret(for: id) == nil)
}

/// Such as a file brought from another Mac.
@Test func anUnusableVaultIsKeptAsideWhenAPasswordIsTyped() throws {
    let (finger, url, id) = (Finger(), vaultURL(), UUID())
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("not a vault".utf8).write(to: url)
    let vault = finger.vault(url)
    #expect(throws: VaultError.self) { try vault.secret(for: id) }
    #expect(try Data(contentsOf: url) == Data("not a vault".utf8))
    try vault.prepareToStore()
    try vault.setSecret("new", for: id)
    #expect(try finger.vault(url).secret(for: id) == "new")
    let files = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
    #expect(files.count == 2)
}

@Test func aPasswordCannotBeMovedToAnotherConnection() throws {
    let (finger, url, a, b) = (Finger(), vaultURL(), UUID(), UUID())
    try finger.vault(url).setSecret("pw", for: a)
    let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: a.uuidString, with: b.uuidString)
    try Data(text.utf8).write(to: url)
    #expect(throws: VaultError.self) { try finger.vault(url).secret(for: b) }
}

@Test func manyRequestsAtOnceAskOnceAndLoseNothing() async throws {
    let (finger, url) = (Finger(), vaultURL())
    let ids = (0 ..< 20).map { _ in UUID() }
    try finger.vault(url).setSecret("first", for: UUID())
    let vault = finger.vault(url)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for id in ids { group.addTask { try vault.setSecret(id.uuidString, for: id) } }
        try await group.waitForAll()
    }
    for id in ids { #expect(try vault.secret(for: id) == id.uuidString) }
    #expect(finger.asked.withLock { $0 } == 1)
}

/// Refuses until told otherwise.
private final class LockedStore: SecretStore {
    let locked = Mutex(true)
    let onMain = Mutex(false)
    func secret(for id: UUID) throws -> String? {
        if Thread.isMainThread { onMain.withLock { $0 = true } }
        if locked.withLock({ $0 }) { throw VaultError.locked("Canceled.") }
        return "pw"
    }
    func setSecret(_ secret: String?, for id: UUID) throws {}
}

@Test @MainActor func aLockedPasswordStopsTheTabAndReconnectAsksAgain() async throws {
    let (fake, secrets) = (FakeRedis(), LockedStore())
    let model = AppModel(store: temporaryStore(), secrets: secrets, redis: fake.connector)
    let group = model.firstConnectionDraft().groupID
    model.save(Connection(groupID: group, name: "c", engine: .redis, host: "h", port: 1), password: nil)
    var tab = UUID()
    model.mutate { tab = $0.openTab($0.connections[0].id)! }
    let session = try #require(model.redisSession(for: tab))
    await session.connect()
    #expect(model.link(tab) == .failed)
    #expect(fake.data.withLock { $0.connects } == 0)
    secrets.locked.withLock { $0 = false }
    await session.reconnect()
    #expect(model.link(tab) == .open)
    #expect(fake.data.withLock { $0.configs.last?.password } == "pw")
    #expect(!secrets.onMain.withLock { $0 })
}
