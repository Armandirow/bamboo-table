import BambooCore
import Foundation
import Testing
@testable import BambooKit

private func redisDraft() -> ConnectionDraft {
    var draft = ConnectionDraft(groupID: UUID())
    draft.setEngine(.redis)
    draft.name = "cache"
    draft.host = "h"
    return draft
}

@Test func redisDraftKeepsPrefixAndDatabase() throws {
    var draft = redisDraft()
    #expect(draft.port == "6379")
    #expect(try #require(draft.connection()).queuePrefix == nil)
    draft.queuePrefix = " jobs "
    draft.database = "3"
    let connection = try #require(draft.connection())
    #expect(connection.queuePrefix == "jobs")
    #expect(ConnectionDraft(connection).connection() == connection)
}

@Test func redisDatabaseMustBeANumber() {
    var draft = redisDraft()
    for bad in ["x", "-1"] {
        draft.database = bad
        #expect(draft.errors == ["Database must be a number."])
    }
    for good in ["", "3"] {
        draft.database = good
        #expect(draft.errors.isEmpty)
    }
}

@Test func oldWorkspaceWithoutPrefixLoads() throws {
    let json = """
    {"id":"11111111-1111-1111-1111-111111111111","groupID":"22222222-2222-2222-2222-222222222222",
     "name":"c","engine":"redis","host":"h","port":6379,"usesTLS":false}
    """
    #expect(try JSONDecoder().decode(Connection.self, from: Data(json.utf8)).queuePrefix == nil)
}

@Test func redisConfigDefaults() {
    var connection = Connection(groupID: UUID(), name: "c", engine: .redis, host: "h", port: 6380)
    var config = redisConfig(connection, password: "pw")
    #expect((config.user, config.database, config.port, config.password, config.tunnel == nil)
        == (nil, 0, 6380, "pw", true))
    connection.database = "3"
    connection.tunnel = SSHTunnel(host: "jump")
    config = redisConfig(connection, password: nil)
    #expect(config.database == 3)
    #expect(config.tunnel?.host == "jump")
}

@Test @MainActor func testingARedisConnectionLogsIn() async {
    let fake = FakeRedis()
    let model = AppModel(store: temporaryStore(), secrets: InMemorySecretStore(), redis: fake.connector)
    let connection = Connection(groupID: UUID(), name: "c", engine: .redis, host: "h", port: 6379)
    #expect(await model.testLogin(connection, password: "pw") == "Connected")
    #expect(fake.data.withLock { ($0.connects, $0.closes) } == (1, 1))
    fake.failure.withLock { $0 = .Auth(message: "wrong password") }
    #expect(await model.testLogin(connection, password: "no") == "wrong password")
}
