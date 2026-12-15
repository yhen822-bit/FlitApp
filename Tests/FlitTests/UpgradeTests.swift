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
  #expect(restored?.history["sample"]?.first?.query == "abc")
  let links = try await after.load(Quicklink.self, scope: "links")
  #expect(links[link.id] == link)
  let clips = try await after.prune(ClipConfig())
  #expect(clips == previous)
  #expect(!FileManager.default.fileExists(atPath: orphan.path))
}
