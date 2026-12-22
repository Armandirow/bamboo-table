import Testing
import BambooCore

@Test func rustCoreAnswers() { #expect(!coreVersion().isEmpty) }

@Test func asyncErrorsCrossTheBridge() async {
    await #expect(throws: CoreError.self) {
        _ = try await checkEndpoint(host: "", port: 3306, timeoutMs: 100)
    }
}
