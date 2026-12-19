import Foundation
import Testing

@testable import Flit

@Test func preserveAcrossReopen() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let before = try await Storage.open(at: root)
  var rank = Ranking()
  rank.record("sample", query: "abc")
  rank.disabled.insert("disabled")
  _ = rank.alias("sample", for: "sample")
  try await before.save(["ranking": rank], scope: "apps")
  var link = Quicklink()
  link.name = "Test"
  link.link = "https://example.org"
  link.hidden = true
  try await before.save([link.name: link], scope: "links")
  let payload = ClipPayload(items: [["public.utf8-plain-text": Data("test".utf8)]], text: "test")
  let previous = try await before.insert(payload, config: ClipConfig())
  let orphan = root.appending(path: "Attachments").appending(
    path: String(repeating: "f", count: 64))
  try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
  let after = try await Storage.open(
    at: root, migrations: Storage.schema + [["CREATE INDEX by_scope ON records(scope)"]])
  let restored = try await after.load(Ranking.self, scope: "apps")["ranking"]
  #expect(restored?.aliases == rank.aliases)
  #expect(restored?.disabled == rank.disabled)
  #expect(restored?.history["sample"]?.first?.query == rank.smart.token("abc"))
  let links = try await after.load(Quicklink.self, scope: "links")
  #expect(links[link.id] == link)
  let clips = try await after.prune(ClipConfig())
  #expect(clips == previous)
  #expect(!FileManager.default.fileExists(atPath: orphan.path))
}

@Test @MainActor func linkActionsPersist() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let model = Links()
  try await model.attach(Storage.open(at: root))
  var link = Quicklink()
  link.name = "Fixture"
  link.link = "https://example.org"
  model.commit([link])
  while model.busy { await Task.yield() }
  #expect(model.rows.map(\.title) == ["Fixture"])
  model.perform(.duplicate, item: link, apps: [])
  while model.busy { await Task.yield() }
  model.perform(.toggle, item: link, apps: [])
  while model.busy { await Task.yield() }
  let restored = Links()
  try await restored.attach(Storage.open(at: root))
  #expect(restored.items.count == 2)
  #expect(restored.rows.map(\.title) == ["Fixture 2"])
  restored.commit([])
  while restored.busy { await Task.yield() }
  try await model.attach(Storage.open(at: root))
  #expect(model.items.isEmpty)
}

@Test @MainActor func disabledCatalogPersists() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let catalog = AppCatalog()
  let app = IndexedApp(
    id: "test.fixture", name: "Fixture", version: "1", url: root, terms: ["fixture"])
  let storage = try await Storage.open(at: root)
  try await catalog.attach(storage)
  catalog.apps = [app]
  for active in [false, true] {
    catalog.setEnabled(active, for: app.id)
    #expect(catalog.candidates.isEmpty == !active)
    let deadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < deadline {
      if let ranking = try await storage.load(Ranking.self, scope: "apps")["ranking"],
        ranking.disabled.contains(app.id) == !active
      {
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    let restored = AppCatalog()
    try await restored.attach(Storage.open(at: root))
    restored.apps = [app]
    #expect(restored.candidates.isEmpty == !active)
    #expect(restored.favorites.isEmpty == !active)
  }
}

@Test @MainActor func finishIncludesOrderedAndNestedWrites() async {
  let writes = PendingWrites()
  var sequence: [Int] = []
  writes.submit {
    await Task.yield()
    sequence.append(1)
    writes.submit { sequence.append(3) }
  }
  writes.submit { sequence.append(2) }
  #expect(!writes.isEmpty)
  await writes.finish()
  #expect(writes.isEmpty)
  #expect(sequence == [1, 2, 3])
}

@Test @MainActor func quitWaitsForPendingChanges() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let writes = PendingWrites()
  let catalog = AppCatalog(writes: writes)
  let model = Links(writes: writes)
  try await catalog.attach(store)
  try await model.attach(store)
  var link = Quicklink()
  link.name = "Local"
  link.link = "~/Documents"
  catalog.setEnabled(false, for: "fixture.one")
  model.commit([link])
  catalog.setEnabled(false, for: "fixture.two")
  await writes.finish()
  let reopened = try await Storage.open(at: root)
  let rank = try await reopened.load(Ranking.self, scope: "apps")["ranking"]
  #expect(rank?.disabled == Set(["fixture.one", "fixture.two"]))
  let links = try await reopened.load(Quicklink.self, scope: "links")
  #expect(links[link.id] == link)
}
