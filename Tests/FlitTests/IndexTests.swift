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
      "CFBundleIdentifier": id, "CFBundleShortVersionString": version, "LSBackgroundOnly": hidden,
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
      .write(to: contents.appending(path: "Info.plist"))
    return url
  }
  let first = try add("one/two/Slack", "test.slack", "2")
  try add("Hidden", "hidden", "1", true)
  let nested = try add("Hidden.app/Nested", "nested")
  try fm.createSymbolicLink(at: root.appending(path: "Helper.app"), withDestinationURL: nested)
  try add("Fixture", "org.yhen.flit.windowfixture")
  try add("UpdateFixture", "org.example.fixture." + UUID().uuidString)
  try add("Flit", "org.yhen.flit")
  try add("Tests.xctest/Fixture", "nested.test")
  try fm.createSymbolicLink(at: root.appending(path: "loop"), withDestinationURL: root)
  try fm.createSymbolicLink(at: root.appending(path: "shortcut.app"), withDestinationURL: first)
  let aliases = root.appending(path: "Aliases", directoryHint: .isDirectory)
  try fm.createDirectory(at: aliases, withIntermediateDirectories: true)
  try URL.writeBookmarkData(
    first.bookmarkData(
      options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil),
    to: aliases.appending(path: "Slack Alias"))
  try URL.writeBookmarkData(
    aliases.bookmarkData(
      options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil),
    to: aliases.appending(path: "Loop"))
  let fromAlias = await AppIndex().scan(roots: [aliases], running: [])
  #expect(fromAlias.map(\.id) == ["test.slack"])
  let index = AppIndex()
  let original = await index.scan(roots: [root], running: [])
  #expect(original.map(\.id) == ["test.slack"])
  let replacement = try add("New", "test.slack", "10")
  let updated = await index.scan(roots: [root], running: [])
  #expect(updated.first?.url.path == replacement.path)
  let active = await index.scan(roots: [root], running: [first])
  #expect(active.first?.url.path == first.path)
  let plist = replacement.appending(path: "Contents/Info.plist")
  let date = Date(timeIntervalSince1970: 1_700_000_000)
  try fm.setAttributes([.modificationDate: date], ofItemAtPath: plist.path)
  _ = await index.scan(roots: [root], running: [])
  let changed = try PropertyListEncoder().encode(["CFBundleIdentifier": "test.replaced"])
  try changed.write(to: plist, options: .atomic)
  try fm.setAttributes([.modificationDate: date], ofItemAtPath: plist.path)
  let rescanned = await index.scan(roots: [root], running: [])
  #expect(Set(rescanned.map(\.id)) == ["test.slack", "test.replaced"])
  try fm.removeItem(at: replacement)
  let filtered = Fuzzy.search(active.map(\.row), query: " SLK ")
  #expect(filtered.first?.id == "app:test.slack")
}

@Test @MainActor func refreshWithinThirtySeconds() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  let catalog = AppCatalog(systemOnly: true)
  catalog.extra = [root.path]
  let id = "org.example.flit.fixture." + UUID().uuidString
  catalog.start()
  let deadline = ContinuousClock.now + .seconds(10)
  while catalog.apps.isEmpty && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(100))
  }
  try #require(!catalog.apps.isEmpty)
  let contents = root.appending(path: "Fixture.app/Contents")
  try fm.createDirectory(at: contents, withIntermediateDirectories: true)
  let plist = try PropertyListSerialization.data(
    fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
  try plist.write(to: contents.appending(path: "Info.plist"))
  let start = ContinuousClock.now
  while !catalog.apps.contains(where: { $0.id == id }) && ContinuousClock.now - start < .seconds(30)
  {
    try await Task.sleep(for: .milliseconds(100))
  }
  #expect(catalog.apps.contains { $0.id == id })
  #expect(ContinuousClock.now - start < .seconds(30))
}

@Test func standaloneAgentVisibility() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let contents = root.appending(path: "Orbit.app/Contents")
  try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let id = "test.orbit"
  let index = AppIndex()
  for background in ["YES", "NO", "1", "0"] {
    let info: [String: Any] = [
      "CFBundleIdentifier": id, "LSUIElement": true, "LSBackgroundOnly": background,
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: contents.appending(path: "Info.plist"), options: .atomic)
    let apps = await index.scan(roots: [root], running: [])
    if background == "YES" || background == "1" {
      #expect(apps.isEmpty)
      continue
    }
    var ranking = Ranking()
    #expect(Fuzzy.search(ranking.rows(apps), query: "orbit").first?.id == "app:" + id)
    ranking.disabled.insert(id)
    ranking = try JSONDecoder().decode(Ranking.self, from: JSONEncoder().encode(ranking))
    #expect(ranking.rows(apps).isEmpty)
    ranking.disabled.remove(id)
    #expect(Fuzzy.search(ranking.rows(apps), query: "ORBIT").count == 1)
  }
}
