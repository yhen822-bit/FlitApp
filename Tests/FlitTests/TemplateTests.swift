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
    #"https://example.org/{argument name="a"}{argument name="b"}{argument name="c"}{argument name="d"}"#,
    "https://example.org/{broken}", "bad", "https://example.org/{argument",
  ] {
    #expect(throws: (any Error).self) { try Template(input) }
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
