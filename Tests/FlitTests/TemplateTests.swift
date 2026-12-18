import Foundation
import Testing

@testable import Flit

@Test func componentEncoding() throws {
  let template = try Template(
    #"https://example.org/{argument name="q"}?x={argument name="q"}&lang={argument name="语言" default="zh" options=["zh","en"]}"#
  )
  #expect(template.arguments.count == 2)
  let url = try template.url(values: ["中 &/%"])
  let encoded = "%E4%B8%AD%20%26%2F%25"
  #expect(url.absoluteString == "https://example.org/" + encoded + "?x=" + encoded + "&lang=zh")
  #expect(throws: LinkError.self) { try template.url(values: ["test", "fr"]) }
  #expect(throws: LinkError.self) { try template.url(values: []) }
  let path = try Template(#"~/{{x}}/{argument name="file"}"#)
  #expect(try path.url(values: ["a b"]).path.hasSuffix("/{x}/a b"))
  #expect(try Template("spotify://track/abc").url(values: []).scheme == "spotify")
}

@Test func invalidTemplates() {
  for input in [
    #"https://{argument name="x"}/"#, #"https://example.org/?{argument name="x"}=1"#,
    #"https://example.org/{argument name="x" default="3" options=["1","2"]}"#,
    #"https://example.org/{argument name="x" options=["a",,"b"]}"#,
    #"https://example.org/{argument name="x" options=["a","b",]}"#,
    #"https://example.org/{argument name="x" options=["a","\u0061"]}"#,
    #"https://example.org/{argument name="x" options=["a","b"]"#,
    #"https://example.org/{argument name="a"}{argument name="b"}{argument name="c"}{argument name="d"}"#,
    "https://example.org/{broken}", "bad", "https://example.org/{argument",
  ] {
    #expect(throws: (any Error).self) { try Template(input) }
  }
}

@Test func largeTemplateOptionsKeepOrderAndRejectLateDuplicates() throws {
  let options = (0..<10_000).reversed().map { "value-\($0)" }
  func source(_ list: [String]) throws -> String {
    let json = String(decoding: try JSONEncoder().encode(list), as: UTF8.self)
    return #"https://example.org/?q={argument name="x" default="value-2" options=\#(json)}"#
  }
  let template = try Template(source(options))
  #expect(template.arguments.first?.options == options)
  #expect(try template.url(values: []).absoluteString == "https://example.org/?q=value-2")
  #expect(throws: LinkError.invalid) {
    try Template(source(options + ["value-1"]))
  }
}

@Test func importValidation() throws {
  var item = Quicklink()
  item.name = "Example"
  item.link = "https://example.org"
  item.hidden = true
  let archive = LinkArchive(items: [item])
  let copy = try JSONDecoder().decode(LinkArchive.self, from: JSONEncoder().encode(archive))
  #expect(copy.items == [item])
  let merged = try copy.merging(into: [item])
  #expect(merged.map(\.name) == ["Example", "Example 2"])
  #expect(throws: LinkError.self) { try LinkArchive(schemaVersion: 2, items: []).merging(into: []) }
  #expect(throws: LinkError.self) {
    try LinkArchive(items: [item, Quicklink()]).merging(into: [item])
  }
}

@Test func iconPrivacy() {
  #expect(
    IconLoader.site("https://example.org/private?token=secret#id")?.absoluteString
      == "https://example.org/favicon.ico")
  #expect(IconLoader.site("http://example.org") == nil)
  #expect(IconLoader.site("https://user:pass@example.org") == nil)
  #expect(IconLoader.site("https://{argument name=\"host\"}/x") == nil)
}

@Test func quicklinkBatchRollback() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  // Abort only after one new record has been written, independent of dictionary order.
  let schema =
    Storage.schema + [
      [
        """
        CREATE TRIGGER fail_second_link BEFORE INSERT ON records
        WHEN NEW.scope='links' AND (SELECT count(*) FROM records WHERE scope='links')=1
        BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END
        """
      ]
    ]
  let store = try await Storage.open(at: root, migrations: schema)
  func item(_ name: String) -> Quicklink {
    var link = Quicklink()
    link.name = name
    link.link = "https://example.invalid"
    return link
  }
  let original = item("Original")
  try await store.save([original.id: original], scope: "links")
  let batch = try LinkArchive(items: [item("New"), item("New")]).merging(into: [])
  let replacement = Dictionary(uniqueKeysWithValues: batch.map { ($0.id, $0) })
  await #expect(throws: DatabaseError.self) {
    try await store.save(replacement, scope: "links", deleting: [original.id])
  }
  let reopened = try await Storage.open(at: root, migrations: schema)
  let restored = try await reopened.load(Quicklink.self, scope: "links")
  #expect(restored == [original.id: original])
}

@Test func clipboardPlaceholder() throws {
  let link = try Template(#"https://example.org/{clipboard}?a={argument name="q"}&b={clipboard}"#)
  #expect(link.usesClipboard && link.arguments.count == 1)
  let url = try link.url(values: ["x"], clipboard: "中&/%")
  #expect(url.absoluteString == "https://example.org/%E4%B8%AD%26%2F%25?a=x&b=%E4%B8%AD%26%2F%25")
  #expect(throws: LinkError.self) { try link.url(values: ["x"]) }
  #expect(throws: LinkError.self) { try Template("https://{clipboard}/") }
  #expect(try !Template("~/{{clipboard}}").usesClipboard)
  #expect(
    try Template("~/Documents/{clipboard}").url(values: [], clipboard: "a b").path.hasSuffix("/a b")
  )
}
