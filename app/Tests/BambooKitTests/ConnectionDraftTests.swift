import Foundation
import Testing
@testable import BambooKit

private func validDraft() -> ConnectionDraft {
    var draft = ConnectionDraft(groupID: UUID())
    draft.name = "shop"
    draft.host = "localhost"
    return draft
}

@Test func newDraftUsesDefaultPort() {
    #expect(validDraft().port == "3306")
    #expect(validDraft().connection()?.port == 3306)
}

@Test(arguments: ["", "0", "70000", "abc", "-1"])
func portMustBe1To65535(port: String) {
    var draft = validDraft()
    draft.port = port
    #expect(draft.connection() == nil)
    #expect(!draft.errors.isEmpty)
}

@Test func nameAndHostRequired() {
    var noName = validDraft(), noHost = validDraft()
    noName.name = "  "
    noHost.host = ""
    #expect(noName.connection() == nil)
    #expect(noHost.connection() == nil)
}

@Test func tunnelHostRequiredWhenEnabled() {
    var draft = validDraft()
    draft.usesTunnel = true
    #expect(draft.connection() == nil)
    draft.tunnelHost = "bastion"
    #expect(draft.connection()?.tunnel == SSHTunnel(host: "bastion"))
    draft.tunnelPort = "99999"
    #expect(draft.connection() == nil)
}

@Test func engineChangeKeepsCustomPort() {
    var draft = validDraft()
    draft.setEngine(.clickhouse)
    #expect(draft.port == "8123")
    draft.setTLS(true)
    #expect(draft.port == "8443")
    draft.port = "9999"
    draft.setEngine(.redis)
    #expect(draft.port == "9999")
}

@Test func whitespaceIsTrimmed() {
    var draft = validDraft()
    draft.name = " shop "
    draft.host = " db.local\n"
    draft.port = " 3307 "
    draft.user = "   "
    let connection = draft.connection()
    #expect(connection?.name == "shop")
    #expect(connection?.host == "db.local")
    #expect(connection?.port == 3307)
    #expect(connection?.user == nil)
}

@Test func editKeepsIDAndFields() {
    let original = Connection(groupID: UUID(), name: "a", engine: .redis, host: "h", port: 6380, user: "u",
                              database: "2", usesTLS: true, tunnel: SSHTunnel(host: "b", user: "me", port: 22))
    #expect(ConnectionDraft(original).connection() == original)
}
