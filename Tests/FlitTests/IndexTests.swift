import Foundation
import Testing

@testable import Flit

@Test func fuzzyOrder() throws {
  let scores = try ["ab", "abc", "alpha beta", "zabc", "a_xyzb"].map {
    try #require(Fuzzy.score("ab", in: $0))
  }
  #expect(scores == scores.sorted(by: >))
  #expect(Fuzzy.score("slk", in: "slack") != nil)
  #expect(Fuzzy.score("msg", in: "messages") != nil)
  #expect(Fuzzy.score("slk", in: "safari") == nil)
  let terms = Fuzzy.terms(["微信"])
  #expect(terms.contains("wx") && terms.contains("weixin"))
}

@Test func appIndexChanges() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.resolvingSymlinksInPath().appending(
    path: UUID().uuidString, directoryHint: .isDirectory)
  defer { try? fm.removeItem(at: root) }
  @discardableResult
  func add(_ path: String, _ id: String, _ version: String = "1", _ hidden: Bool = false) throws
    -> URL
  {
    let url = root.appending(path: path + ".app", directoryHint: .isDirectory)
    let contents = url.appending(path: "Contents")
    try fm.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist: [String: Any] = [
      "CFBundleIdentifier": id, "CFBundleShortVersionString": version, "LSUIElement": hidden,
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
      .write(to: contents.appending(path: "Info.plist"))
    return url
  }
  let first = try add("one/two/Slack", "test.slack", "2")
  try add("Hidden", "hidden", "1", true)
  try add("Hidden.app/Nested", "nested")
  try fm.createSymbolicLink(at: root.appending(path: "loop"), withDestinationURL: root)
  try fm.createSymbolicLink(at: root.appending(path: "shortcut.app"), withDestinationURL: first)
  let index = AppIndex()
  let original = await index.scan(roots: [root], running: [])
  #expect(original.map(\.id) == ["test.slack"])
  let replacement = try add("New", "test.slack", "10")
  let updated = await index.scan(roots: [root], running: [])
  #expect(updated.first?.url.path == replacement.path)
  let active = await index.scan(roots: [root], running: [first])
  #expect(active.first?.url.path == first.path)
  try fm.removeItem(at: replacement)
  let filtered = Fuzzy.search(active.map(\.row), query: " SLK ")
  #expect(filtered.first?.id == "app:test.slack")
}
