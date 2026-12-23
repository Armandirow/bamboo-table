import BambooCore
import Foundation
import Testing
@testable import BambooKit

private func keys(_ names: String...) -> [Data] { names.map { Data($0.utf8) } }

/// "label(count)[children]" for folders, the label for keys.
private func shape(_ nodes: [KeyNode]) -> String {
    nodes.map { node in
        node.children.map { "\(node.label)(\(node.count))[\(shape($0))]" } ?? node.label
    }.joined(separator: " ")
}

@Test func keysBecomeFolders() {
    let tree = keyTree(keys("session", "cache:user:2", "cache:user:1"))
    #expect(shape(tree) == "cache(2)[user(2)[1 2]] session")
    #expect(tree[0].children?[0].children?[0].key == Data("cache:user:1".utf8))
}

@Test func aKeyThatIsAlsoAFolderShowsTwice() {
    let tree = keyTree(keys("a", "a:b"))
    #expect(shape(tree) == "a(1)[b] a")
    #expect(Set(tree.map(\.id)).count == 2)
}

@Test func binaryKeyNamesStillShow() {
    let tree = keyTree([Data([0xff]), Data([0xfe])])
    #expect(tree.count == 2)
    #expect(Set(tree.map(\.id)).count == 2)
}

@Test func jsonIsIndentedAsWritten() {
    #expect(indentedJSON(#"{"b":12345678901234567890,"a":"x,{y} \" z","c":[],"d":[1, 2]}"#) == """
    {
      "b": 12345678901234567890,
      "a": "x,{y} \\" z",
      "c": [],
      "d": [
        1,
        2
      ]
    }
    """)
}

@Test func plainTextIsNotJSON() {
    for text in ["hello", "12", "\"a\"", "{broken", ""] { #expect(indentedJSON(text) == nil, "\(text)") }
}

@Test func aJobCopiesAsValidJSON() throws {
    var detail = FakeRedis.detail("7")
    detail.progress = FakeRedis.plain("half way")
    let data = Data(copyJSON(detail).utf8)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["id"] as? String == "7")
    #expect((object["data"] as? [String: Any])?["to"] as? String == "ana@example.com")
    #expect(object["progress"] as? String == "half way")
    #expect(object["attempts"] as? Int == 3)
    #expect(object["created"] as? String == "1970-01-01T00:00:01Z")
    #expect(object["returnValue"] == nil)
}

@Test func aValueCopiesAsItsTextOrJSON() throws {
    #expect(copyText(FakeRedis.text("plain / value")) == "plain / value")
    let hash = KeyDetail(typeName: "hash", ttlMs: nil, size: 1,
                         value: .fields(fields: [RedisField(name: FakeRedis.plain("a"), value: FakeRedis.plain("1/2"))]),
                         more: false)
    #expect(copyText(hash) == "{\n  \"a\": \"1/2\"\n}")
}
