import BambooCore
import Testing
@testable import BambooKit

private func col(_ name: String, _ type: String = "var_string") -> ResultColumn {
    ResultColumn(name: name, typeName: type, source: nil)
}
private func t(_ value: String, cut: Bool = false) -> Cell { .text(value: value, truncated: cut) }
private let columns = [col("id", "long"), col("email"), col("deleted_at")]
private let rows: [[Cell]] = [[t("42"), t("ana@example.com"), .null], [t("43"), t(""), t("2026-12-01")]]

@Test func chatIsAFencedPaddedTable() {
    #expect(copyText(.chat, columns: columns, rows: rows).text == """
    ```
    | id | email           | deleted_at |
    |----|-----------------|------------|
    | 42 | ana@example.com | NULL       |
    | 43 |                 | 2026-12-01 |
    ```
    """)
}

@Test func chatSurvivesAwkwardValues() {
    let text = copyText(.chat, columns: [col("a")], rows: [[t("x|y\nz ``` w")]]).text
    #expect(text.hasPrefix("````\n") && text.hasSuffix("\n````"))
    #expect(text.contains(#"x\|y\nz ``` w"#))
}

@Test func jsonKeepsDigitsNullsAndRepeatedNames() {
    let text = copyText(.json, columns: [col("id", "longlong"), col("id"), col("n", "newdecimal"), col("z", "long")],
                        rows: [[t("9007199254740993"), .null, t("1.50"), t("007")]]).text
    #expect(text == """
    [
      {"id": 9007199254740993, "id_2": null, "n": 1.50, "z": "007"}
    ]
    """)
}

@Test func csvTellsNullFromEmpty() {
    let text = copyText(.csv, columns: [col("a"), col("b"), col("c")],
                        rows: [[.null, t(""), t("say \"hi\", ok\nbye")]]).text
    #expect(text == "a,b,c\n,\"\",\"say \"\"hi\"\", ok\nbye\"")
}

@Test func binaryAndCutValuesAreFlagged() {
    let blob = copyText(.csv, columns: [col("b", "blob")], rows: [[.binary(bytes: 3)]])
    #expect(blob.text == "b\n\"<binary, 3 bytes>\"" && blob.incomplete)
    #expect(copyText(.json, columns: [col("b")], rows: [[.binary(bytes: 3)]]).text.contains(#""b": null"#))
    #expect(copyText(.chat, columns: [col("a")], rows: [[t("x", cut: true)]]).incomplete)
    #expect(!copyText(.chat, columns: columns, rows: rows).incomplete)
}
