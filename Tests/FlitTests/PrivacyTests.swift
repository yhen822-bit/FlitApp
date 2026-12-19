import AppKit
import Testing

@testable import Flit

@Test func privacyDeletedOverflowPages() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let storage = try await Storage.open(at: root)
  let marker = Data("synthetic-private-page-771".utf8)
  let value = String(repeating: String(decoding: marker, as: UTF8.self), count: 4096)
  let payload = ClipPayload(items: [["public.utf8-plain-text": Data(value.utf8)]], text: value)
  let clips = try await storage.insert(payload, config: ClipConfig())
  let clip = try #require(clips.first)
  let file = root.appending(path: "Flit.sqlite")
  let folder = try await storage.folder(clip.id)
  #expect(try Data(contentsOf: file).range(of: marker) != nil)
  try await storage.erase([clip.id])
  #expect(try await storage.history().isEmpty)
  #expect(!FileManager.default.fileExists(atPath: folder.path))
  let remains = try Data(contentsOf: file).range(of: marker) != nil
  #expect(!remains)
}

@MainActor @Test func privacyRichRepresentations() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let storage = try await Storage.open(at: root)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for (type, value) in [(NSPasteboard.PasteboardType.html, "<b>github_pat_fixture</b>"),
                        (.rtf, #"{\rtf1 github_pat_fixture}"#)] {
    board.clearContents()
    let item = NSPasteboardItem()
    try #require(item.setString("ordinary", forType: .string))
    try #require(item.setData(Data(value.utf8), forType: type))
    try #require(board.writeObjects([item]))
    let payload = try #require(Board.snapshot(board))
    let entries = try await storage.insert(payload, config: ClipConfig())
    #expect(entries.isEmpty)
    let folder = try await storage.folder(payload.fingerprint())
    #expect(!FileManager.default.fileExists(atPath: folder.path))
  }
}

@Test func privacyRejectedInsert() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let trigger = """
    CREATE TRIGGER reject BEFORE INSERT ON records
    BEGIN SELECT RAISE(ABORT, 'fixture'); END
    """
  let storage = try await Storage.open(at: root, migrations: Storage.schema + [[trigger]])
  let payload = ClipPayload(items: [["public.html": Data("fixture".utf8)]], text: "fixture")
  await #expect(throws: DatabaseError.self) {
    _ = try await storage.insert(payload, config: ClipConfig())
  }
  let folder = try await storage.folder(payload.fingerprint())
  #expect(try await storage.history().isEmpty)
  #expect(!FileManager.default.fileExists(atPath: folder.path))
}

@Test func privacyFailedDuplicate() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let storage = try await Storage.open(at: root)
  let payload = ClipPayload(items: [["public.html": Data("fixture".utf8)]], text: "fixture")
  let entries = try await storage.insert(payload, config: ClipConfig())
  let db = try Connection(root.appending(path: "Flit.sqlite").path)
  try db.execute("CREATE TRIGGER reject BEFORE INSERT ON records BEGIN SELECT RAISE(ABORT, 'fixture'); END")
  await #expect(throws: DatabaseError.self) {
    _ = try await storage.insert(payload, config: ClipConfig())
  }
  #expect(try await storage.history() == entries)
  #expect(try await storage.payload(payload.fingerprint()).items == payload.items)
}

@Test func privacyCrashRecovery() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let storage = try await Storage.open(at: root)
  let folder = try await storage.folder(String(repeating: "a", count: 64))
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try Data("synthetic".utf8).write(to: folder.appending(path: "content.plist"))
  let reopened = try await Storage.open(at: root)
  _ = try await reopened.prune(ClipConfig())
  #expect(!FileManager.default.fileExists(atPath: folder.path))
}

@Test func privacySafeRichText() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let storage = try await Storage.open(at: root)
  let safe = ClipPayload(items: [["public.html": Data("<b>fixture</b>".utf8)]], text: "")
  let entries = try await storage.insert(safe, config: ClipConfig())
  #expect(entries.first?.text == "fixture")
  let split = ClipPayload(items: [["public.html": Data("github_<b>pat_</b>fixture".utf8)]], text: "")
  #expect(try await storage.insert(split, config: ClipConfig()) == entries)
  #expect(try await storage.payload(safe.fingerprint()).items == safe.items)
}

@MainActor @Test func privacyUpdateError() async throws {
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  let marker = "synthetic-private-error-771"
  rig.updates.fetchLatest = { _, _ in
    throw NSError(domain: marker, code: 1, userInfo: [NSLocalizedDescriptionKey: marker])
  }
  rig.updates.check()
  await rig.settle()
  #expect(rig.updates.events.count == 1)
  #expect(!rig.updates.status.contains(marker))
  let domain = try #require(home.defaults.persistentDomain(forName: home.suite))
  let data = try PropertyListSerialization.data(fromPropertyList: domain, format: .xml, options: 0)
  #expect(!String(decoding: data, as: UTF8.self).contains(marker))
  let log = try #require(home.defaults.data(forKey: "updateLog"))
  #expect(log.range(of: Data(marker.utf8)) == nil)
}
