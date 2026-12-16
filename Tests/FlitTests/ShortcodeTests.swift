import Foundation
import Testing

@testable import Flit

private func fixture(_ name: String, _ code: String?) -> Quicklink {
  var item = Quicklink()
  item.name = name
  item.link = "https://example.org"
  item.shortcode = code
  return item
}

@Test func shortcodeArchiveCompatibility() throws {
  let old = #"{"schemaVersion":1,"items":[{"name":"Old","link":"https://example.org"}]}"#
  let legacy = try JSONDecoder().decode(LinkArchive.self, from: Data(old.utf8))
  #expect(legacy.items == [fixture("Old", nil)])
  let item = fixture("Docs", "文档")
  let data = try JSONEncoder().encode(LinkArchive(items: [item]))
  let archive = try JSONDecoder().decode(LinkArchive.self, from: data)
  #expect(try archive.merging(into: legacy.items) == legacy.items + [item])

  var hidden = fixture("Private", " GH ")
  hidden.hidden = true
  let conflict = fixture("Other", "gh")
  #expect(conflict.conflicts(with: [hidden], aliases: []))
  #expect(throws: LinkError.duplicate) {
    try LinkArchive(items: [hidden]).merging(into: [], aliases: ["gh"])
  }
  #expect(hidden.conflicts(with: [], aliases: ["gh"]))
  #expect(!fixture("Empty", "  ").conflicts(with: legacy.items, aliases: []))
  #expect(throws: LinkError.duplicate) {
    try LinkArchive(items: [item, conflict]).merging(into: [hidden])
  }
  #expect(throws: LinkError.duplicate) {
    try LinkArchive(items: [hidden, conflict]).merging(into: [])
  }
}

@Test @MainActor func shortcodeSelectionAndSearch() {
  let model = Links()
  var hidden = fixture("Hidden", "gone")
  hidden.hidden = true
  model.items = [fixture("Reference", "refx"), fixture("Manual", nil), hidden]
  #expect(model.match(" ReFX ")?.id == "link:Reference")
  #expect(model.match("gone") == nil)
  #expect(model.match("ref") == nil)
  #expect(model.match("") == nil)
  #expect(Fuzzy.search(model.rows, query: "ref").map(\.title) == ["Reference"])
  #expect(Fuzzy.search(model.rows, query: "mnl").map(\.title) == ["Manual"])
  #expect(Fuzzy.search(model.rows + [.settings], query: "settings").first?.id == "settings")
}

@Test @MainActor func shortcodeEditDuplicateAndClear() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let model = Links()
  try await model.attach(Storage.open(at: root))
  var item = fixture("Docs", "doc")
  model.commit([item])
  while model.busy { await Task.yield() }
  model.perform(.duplicate, item: item, apps: [])
  while model.busy { await Task.yield() }
  #expect(model.items == [item, fixture("Docs 2", nil)])
  item.shortcode = "new"
  model.commit([item])
  while model.busy { await Task.yield() }
  let reopened = Links()
  try await reopened.attach(Storage.open(at: root))
  #expect(reopened.match("doc") == nil)
  #expect(reopened.match("new")?.title == item.name)
  item.shortcode = nil
  reopened.commit([item])
  while reopened.busy { await Task.yield() }
  try await model.attach(Storage.open(at: root))
  #expect(model.items == [item])
  #expect(model.match("new") == nil)
}
