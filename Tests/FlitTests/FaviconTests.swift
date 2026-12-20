import AppKit
import Carbon.HIToolbox
import CryptoKit
import os
import SQLite3
import Testing

@testable import Flit

private func chromeRoot(_ profiles: [String] = ["Default"]) throws -> URL {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(
    path: UUID().uuidString, directoryHint: .isDirectory)
  for profile in profiles {
    try FileManager.default.createDirectory(
      at: root.appending(path: profile), withIntermediateDirectories: true)
  }
  return root
}

/// Remembers every file the store asks to open.
private final class Opens: Sendable {
  let paths = OSAllocatedUnfairLock(initialState: [URL]())
  var connect: @Sendable (URL) throws -> Connection {
    { [paths] url in
      paths.withLock { $0.append(url) }
      return try Connection.forReading(url)
    }
  }
  var names: [String] {
    paths.withLock {
      $0.map { $0.deletingLastPathComponent().lastPathComponent + "/" + $0.lastPathComponent }
    }
  }
}

/// Holds Chrome's write lock on a fixture store until released.
private final class WriteLock {
  private var db: OpaquePointer?

  init(_ path: String) throws {
    guard sqlite3_open(path, &db) == SQLITE_OK, let db else {
      sqlite3_close(db)
      throw DatabaseError.failed(SQLITE_CANTOPEN)
    }
    guard sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK else {
      throw DatabaseError.failed(SQLITE_BUSY)
    }
  }

  func release() {
    guard let db else { return }
    sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
    sqlite3_close(db)
    self.db = nil
  }

  deinit { release() }
}

private func color(_ image: CGImage?) -> BookmarkFixture.Ink? { image.flatMap(BookmarkFixture.color) }

private func page(_ address: String) -> URL {
  URL(string: address)!
}

private func write(
  _ icons: [BookmarkFixture.Icon], to root: URL, profile: String = "Default"
) throws {
  try BookmarkFixture.favicons(icons).write(
    to: root.appending(path: profile).appending(path: ChromeFavicons.file))
}

/// Every file under a directory with its size, modification time and digest.
private func contents(_ root: URL) throws -> [String: String] {
  var result: [String: String] = [:]
  let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
  let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys)!
  for case let url as URL in enumerator {
    let values = try url.resourceValues(forKeys: Set(keys))
    guard values.isRegularFile == true else { continue }
    let digest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }
      .joined()
    result[String(url.path.dropFirst(root.path.count))] =
      "\(values.fileSize ?? -1) \(values.contentModificationDate?.timeIntervalSince1970 ?? 0) \(digest)"
  }
  return result
}

@Test func faviconPagesStayOnOneOrigin() {
  func pages(_ address: String) -> [String] {
    ChromeFavicons.pages(for: page(address)).map(\.absoluteString)
  }
  // A plain address is looked up as it was saved, then as the front page of its origin.
  #expect(pages("https://docs.example.invalid/guide") == [
    "https://docs.example.invalid/guide", "https://docs.example.invalid/",
  ])
  // A fragment is dropped before the front page of the same origin comes last.
  #expect(pages("https://frag.example.invalid/page#top") == [
    "https://frag.example.invalid/page#top", "https://frag.example.invalid/page",
    "https://frag.example.invalid/",
  ])
  // Scheme and host fold the way Chrome writes them; port, path and query stay.
  #expect(pages("HTTPS://DOCS.Example.invalid:8443/Guide?a=1") == [
    "HTTPS://DOCS.Example.invalid:8443/Guide?a=1", "https://docs.example.invalid:8443/Guide?a=1",
    "https://docs.example.invalid:8443/",
  ])
  // Credentials stay in the saved address and never reach the front page.
  #expect(pages("https://user:secret@example.invalid/page") == [
    "https://user:secret@example.invalid/page", "https://example.invalid/",
  ])
  #expect(pages("https://[::1]:8080/x") == ["https://[::1]:8080/x", "https://[::1]:8080/"])
  // A host lends its front page to no other host, subdomain or scheme.
  #expect(!pages("https://blank.example.invalid/title").contains("https://example.invalid/"))
  var seen = Set<String>()
  for address in [
    "https://example.invalid/a", "https://example.invalid.evil.invalid/a",
    "https://blank.example.invalid/title", "http://example.invalid/a",
  ] {
    for candidate in pages(address) {
      #expect(seen.insert(candidate).inserted, "\(address) shares \(candidate)")
    }
  }
  #expect(seen.count == 8)
}

@Test func faviconStoreMatchesThePageThenItsOrigin() async throws {
  let root = try chromeRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  try write(
    [
      // The largest picture that fits is taken, never a bigger one.
      .init("https://docs.example.invalid/guide", pictures: [
        (BookmarkFixture.Ink.red.png, side: 16), (BookmarkFixture.Ink.red.png, side: 32),
        (BookmarkFixture.Ink.red.png(side: 128), side: 128),
      ]),
      .init("https://api.example.invalid/", png: BookmarkFixture.Ink.green.png),
      .init("http://www.example.invalid/harbour", type: 4, png: BookmarkFixture.Ink.purple.png),
      .init("https://touch.example.invalid/", type: 2, png: BookmarkFixture.Ink.yellow.png),
      .init("https://both.example.invalid/", type: 2, png: BookmarkFixture.Ink.yellow.png),
      .init("https://both.example.invalid/", type: 4, png: BookmarkFixture.Ink.grey.png),
      .init("https://broken.example.invalid/", png: Data("not an image".utf8)),
      .init("https://huge.example.invalid/", png: BookmarkFixture.Ink.grey.png(side: 1100)),
      .init("https://large.example.invalid/", png: BookmarkFixture.Ink.blue.png(side: 200)),
      .init("https://legacy.example.invalid/", png: BookmarkFixture.Ink.orange.png, side: 0),
      .init("https://frag.example.invalid/page", png: BookmarkFixture.Ink.pink.png),
      .init("https://blank.example.invalid.evil.invalid/title", png: BookmarkFixture.Ink.cyan.png),
      .init("https://example.invalid/", png: BookmarkFixture.Ink.pink.png),
    ], to: root)
  let store = FaviconStore(root: root)
  func icon(_ address: String) async -> CGImage? {
    await store.icon(for: page(address), profiles: ["Default"])
  }

  let guide = try #require(await icon("https://docs.example.invalid/guide"))
  #expect(BookmarkFixture.color(guide) == BookmarkFixture.Ink.red && guide.width == 32 && guide.height == 32)
  // The page itself was never visited: the front page of the same origin stands in.
  #expect(color(await icon("https://api.example.invalid/v2/reference?lang=zh")) == BookmarkFixture.Ink.green)
  #expect(color(await icon("https://api.example.invalid")) == BookmarkFixture.Ink.green)
  // A manifest icon stands in for the favicon; a touch icon does not.
  #expect(color(await icon("http://www.example.invalid/harbour")) == BookmarkFixture.Ink.purple)
  #expect(color(await icon("https://both.example.invalid/anything")) == BookmarkFixture.Ink.grey)
  #expect(await icon("https://touch.example.invalid/") == nil)
  // A fragment on the bookmark still finds the page.
  #expect(color(await icon("https://frag.example.invalid/page#top")) == BookmarkFixture.Ink.pink)
  // A row from before Chrome kept sizes answers with its real pixels.
  let legacy = try #require(await icon("https://legacy.example.invalid/"))
  #expect(BookmarkFixture.color(legacy) == BookmarkFixture.Ink.orange && legacy.width == 32)
  // A broken or oversized picture is no icon; a large one is decoded down.
  #expect(await icon("https://broken.example.invalid/") == nil)
  #expect(await icon("https://huge.example.invalid/") == nil)
  let large = try #require(await icon("https://large.example.invalid/"))
  #expect(large.width == ChromeFavicons.edge && large.height == ChromeFavicons.edge)
  // Similar hosts, subdomains and parents lend nothing, with or without their own path.
  for address in [
    "https://blank.example.invalid/title", "https://blank.example.invalid/",
    "https://www.example.invalid/harbour", "https://api.example.invalid:8443/v2",
    "https://docs.example.invalid/",
  ] {
    #expect(await icon(address) == nil, "Borrowed an icon: \(address)")
  }
}

@Test func faviconStoreReadsOnlyTheSavingProfiles() async throws {
  let root = try chromeRoot(["Default", "Profile 1", "Guest Profile"])
  defer { try? FileManager.default.removeItem(at: root) }
  let ink = BookmarkFixture.Ink.self
  let shared = "https://shared.example.invalid/one"
  let own = "https://profile.example.invalid/page"
  let other = "https://default.example.invalid/page"
  try write(
    [
      .init(shared, png: ink.red.png), .init(other, png: ink.green.png),
      // An icon for a page this profile does not save.
      .init(own, png: ink.cyan.png),
    ], to: root)
  try write(
    [
      .init(shared, png: ink.blue.png), .init("https://profile.example.invalid/", png: ink.pink.png),
      // An icon for a page this profile does not save.
      .init(other, png: ink.yellow.png),
    ], to: root, profile: "Profile 1")
  try write([.init("https://guest.example.invalid/", png: ink.pink.png)], to: root, profile: "Guest Profile")
  try BookmarkFixture.bar(
    [
      BookmarkFixture.page("Shared", shared), BookmarkFixture.page("Default Only", other),
    ]
  ).write(to: root.appending(path: "Default/Bookmarks"))
  try BookmarkFixture.bar(
    [
      BookmarkFixture.page("Guide Mirror", shared), BookmarkFixture.page("Profile Only", own),
    ]
  ).write(to: root.appending(path: "Profile 1/Bookmarks"))
  for profile in ["Default", "Profile 1", "Guest Profile"] {
    try BookmarkFixture.history().write(to: root.appending(path: profile + "/History"))
  }
  // A row carries the profiles that save its address and nothing else.
  let index = BookmarkIndex(await BookmarkSource().read(root: root).entries)
  func entry(_ title: String) -> BookmarkIndex.Entry {
    index.rows.first { $0.title == title }.flatMap { index.entry(forRow: $0.id) }!
  }
  #expect(entry("Shared").profiles == ["Default", "Profile 1"])
  #expect(entry("Default Only").profiles == ["Default"] && entry("Profile Only").profiles == ["Profile 1"])

  let opens = Opens()
  let store = FaviconStore(root: root, connect: opens.connect)
  // Saved in both profiles: the first in Chrome's order answers, whichever is asked first.
  #expect(color(await store.icon(for: page(shared), profiles: entry("Shared").profiles)) == ink.red)
  #expect(color(await store.icon(for: page(shared), profiles: ["Profile 1", "Default"])) == ink.blue)
  // Saved in one profile: only its own store answers, through the front page when it must,
  // although the other profile holds an icon for that very page.
  #expect(color(await store.icon(for: page(other), profiles: entry("Default Only").profiles)) == ink.green)
  #expect(color(await store.icon(for: page(own), profiles: entry("Profile Only").profiles)) == ink.pink)
  #expect(opens.names.isEmpty == false)
  // Only the two favicon stores of the listed profiles were opened: no history, nothing else.
  #expect(opens.names.sorted() == ["Default/Favicons", "Profile 1/Favicons"])
}

@Test func faviconStoreNeverWritesIntoChrome() async throws {
  let root = try chromeRoot()
  let profile = root.appending(path: "Default")
  defer { try? FileManager.default.removeItem(at: root) }
  try write([.init("https://docs.example.invalid/", png: BookmarkFixture.Ink.red.png)], to: root)
  try BookmarkFixture.history().write(to: profile.appending(path: "History"))
  // Nothing may be created beside the store, not even a journal: the directory is sealed.
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: profile.path)
  defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: profile.path) }
  let before = try contents(root)
  let store = FaviconStore(root: root)
  #expect(color(await store.icon(for: page("https://docs.example.invalid/"), profiles: ["Default"])) == BookmarkFixture.Ink.red)
  #expect(await store.icon(for: page("https://missing.example.invalid/"), profiles: ["Default"]) == nil)
  #expect(await store.icon(for: page("https://missing.example.invalid/"), profiles: ["Default"]) == nil)
  #expect(try contents(root) == before)
  await store.clear()
  #expect(try contents(root) == before)
}

@Test func faviconStoreReadsAWalStoreWithoutSideFiles() async throws {
  let root = try chromeRoot()
  let profile = root.appending(path: "Default")
  defer { try? FileManager.default.removeItem(at: root) }
  let file = profile.appending(path: ChromeFavicons.file)
  let ink = BookmarkFixture.Ink.self
  try BookmarkFixture.favicons(
    [.init("https://docs.example.invalid/guide", png: ink.red.png)], journal: "WAL"
  ).write(to: file)
  // The header tells a write-ahead log apart from the rollback journal Chrome usually keeps.
  #expect(Connection.isWriteAheadLog(file))
  let plain = BookmarkFixture.favicons([.init("https://docs.example.invalid/", png: ink.red.png)])
  #expect(!Connection.isWriteAheadLog(URL(fileURLWithPath: "/nonexistent/Favicons")))
  // Sealed: a reading of a WAL store must not need the shared-memory file SQLite would
  // otherwise use or create beside it.
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: profile.path)
  defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: profile.path) }
  let before = try contents(root)
  let store = FaviconStore(root: root)
  let guide = page("https://docs.example.invalid/guide")
  let other = page("https://docs.example.invalid/other")
  #expect(color(await store.icon(for: guide, profiles: ["Default"])) == ink.red)
  // A page that only the front page answers, and one that has nothing at all.
  #expect(await store.icon(for: other, profiles: ["Default"]) == nil)
  let queries = await store.queries
  let after = try contents(root)
  #expect(queries == 3 && after == before)
  // The same store in the rollback layout reads the same way.
  try plain.write(to: profile.appending(path: ChromeFavicons.file))
  #expect(!Connection.isWriteAheadLog(file))
  #expect(color(await store.icon(for: page("https://docs.example.invalid/"), profiles: ["Default"])) == ink.red)
  #expect(try contents(root).count == 1)
}

@Test func faviconStoreFallsBackWhileTheStoreIsUnavailable() async throws {
  let root = try chromeRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appending(path: "Default/Favicons")
  let docs = page("https://docs.example.invalid/")
  let red = BookmarkFixture.favicons([.init("https://docs.example.invalid/", png: BookmarkFixture.Ink.red.png)])
  let store = FaviconStore(root: root)
  await store.setDelays(locked: 0.2, failed: 0.2)

  // Chrome is in the middle of a write: give up at once and ask again soon.
  try red.write(to: file)
  let lock = try WriteLock(file.path)
  let started = ProcessInfo.processInfo.systemUptime
  #expect(await store.icon(for: docs, profiles: ["Default"]) == nil)
  #expect(ProcessInfo.processInfo.systemUptime - started < 1)
  lock.release()
  try await Task.sleep(for: .milliseconds(350))
  #expect(color(await store.icon(for: docs, profiles: ["Default"])) == BookmarkFixture.Ink.red)

  // Damaged, missing, a directory in its place and closed to Flit: none is an icon.
  try Data("not a database".utf8).write(to: file)
  #expect(await store.icon(for: docs, profiles: ["Default"]) == nil)
  try FileManager.default.removeItem(at: file)
  #expect(await store.icon(for: docs, profiles: ["Default"]) == nil)
  try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
  #expect(await store.icon(for: docs, profiles: ["Default"]) == nil)
  try FileManager.default.removeItem(at: file)
  try red.write(to: file)
  try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
  #expect(await store.icon(for: docs, profiles: ["Default"]) == nil)

  // Access restored: the next look after the short wait finds it without a restart.
  try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
  try await Task.sleep(for: .milliseconds(350))
  #expect(color(await store.icon(for: docs, profiles: ["Default"])) == BookmarkFixture.Ink.red)
}

@Test func faviconStoreRemembersWhatIsMissingUntilChromeWrites() async throws {
  let root = try chromeRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let ink = BookmarkFixture.Ink.self
  let saved = page("https://docs.example.invalid/saved")
  let missing = page("https://docs.example.invalid/missing")
  try write([.init("https://docs.example.invalid/saved", png: ink.red.png)], to: root)
  let store = FaviconStore(root: root)

  #expect(await store.icon(for: missing, profiles: ["Default"]) == nil)
  let first = await store.queries
  #expect(await store.icon(for: missing, profiles: ["Default"]) == nil)
  #expect(await store.queries == first, "A missing icon is not looked up twice: \(first)")
  #expect(color(await store.icon(for: saved, profiles: ["Default"])) == ink.red)
  #expect(await store.queries == first + 1)

  // Chrome saves the icon: the changed store is read anew and the miss is gone.
  try write(
    [
      .init("https://docs.example.invalid/saved", png: ink.red.png),
      .init("https://docs.example.invalid/missing", png: ink.green.png),
    ], to: root)
  #expect(color(await store.icon(for: missing, profiles: ["Default"])) == ink.green)
  let written = await store.queries
  let found = await store.icon(for: missing, profiles: ["Default"])
  let after = await store.queries
  #expect(found != nil && after == written + 1)

  // Switching off forgets everything; the next look reads the store again.
  await store.clear()
  #expect(color(await store.icon(for: saved, profiles: ["Default"])) == ink.red)
  #expect(await store.queries > written)
}

@Test func faviconDecodeIsBounded() {
  let ink = BookmarkFixture.Ink.self
  #expect(FaviconImage.decode(Data()) == nil)
  #expect(FaviconImage.decode(Data("not an image".utf8)) == nil)
  #expect(FaviconImage.decode(BookmarkFixture.history()) == nil)
  // The header alone refuses a large picture, and a blob over the limit never gets that far.
  #expect(FaviconImage.decode(ink.grey.png(side: 1100)) == nil)
  #expect(FaviconImage.decode(Data(repeating: 0, count: ChromeFavicons.maximumBytes + 1)) == nil)
  let small = FaviconImage.decode(ink.red.png(side: 16))
  #expect(small?.width == 16 && small?.height == 16, "Never enlarged")
  let fitted = FaviconImage.decode(ink.red.png(side: 48))
  #expect(fitted?.width == 48 && fitted?.height == 48)
  let large = FaviconImage.decode(ink.blue.png(side: 300))
  #expect(large?.width == ChromeFavicons.edge && large?.height == ChromeFavicons.edge)
  #expect(BookmarkFixture.color(large!) == ink.blue)
}

@Test @MainActor func bookmarkIconsFollowTheRowsWhileTyping() async throws {
  let search = try BookmarkSearch(favicons: true)
  defer { search.clean() }
  let icons = search.bookmarks.icons
  let ink = BookmarkFixture.Ink.self
  // What each row of the fixture may show: a picture from its own profile, or nothing.
  let expected = [
    "Zeta API": ink.green, "Zeta Docs": ink.red, "Example Harbour": ink.purple, "Orphan": ink.grey,
  ]
  func everyRowHasItsOwn() -> Bool {
    search.results.rows.filter { $0.group == Strings.chromeBookmarks }.allSatisfy {
      color(icons.image(for: $0.id)) == expected[$0.title]
    }
  }
  // What the list does for each answer: the rows of the answer before stop asking, and
  // every bookmark row starts the load its own `.task` starts.
  var asking: [Task<Void, Never>] = []
  func type(_ text: String, pause: UInt64) async throws {
    asking.forEach { $0.cancel() }
    asking = []
    search.replace(text)
    if pause > 0 { try await Task.sleep(for: .milliseconds(pause)) }
    for row in search.results.rows {
      guard let request = icons.request(for: row.id) else { continue }
      asking.append(Task { await icons.load(request) })
    }
  }
  func settle() async {
    for task in asking { await task.value }
    asking = []
  }
  let typing = [
    "z", "ze", "zet", "zeta", "har", "harbour", "orph", "connect", "bla", "blank", "api", "docs",
    "guide", "zeta api", "zeta docs", "harbour",
  ]

  // Off: no row asks for an icon and nothing is read or kept.
  try await type("zeta", pause: 60)
  await settle()
  #expect(search.results.rows.count == 2 && icons.images.isEmpty)
  #expect(search.results.rows.allSatisfy { icons.request(for: $0.id) == nil })
  #expect(await icons.queries() == 0)
  try await search.enable()

  try await type("zeta", pause: 60)
  await settle()
  #expect(search.results.rows.map(\.title) == ["Zeta Notes", "Zeta Website", "Zeta API", "Zeta Docs"])
  #expect(search.results.rows.filter { icons.image(for: $0.id) != nil }.map(\.title) == ["Zeta API", "Zeta Docs"])
  let first = await icons.queries()

  // Typing quickly replaces the list while earlier rows are still asking. Every row
  // still ends up with its own picture or the tile, as often as the same keys are typed.
  for text in typing { try await type(text, pause: 8) }
  try await type("harbour", pause: 60)
  await settle()
  #expect(search.results.rows.map(\.title) == ["Example Harbour"] && everyRowHasItsOwn())
  let read = await icons.queries()
  #expect(read > first)
  for text in typing { try await type(text, pause: 8) }
  try await type("harbour", pause: 60)
  await settle()
  #expect(everyRowHasItsOwn())
  let again = await icons.queries()
  #expect(again == read, "Kept pictures and remembered misses spare Chrome: \(read)")
  // Each remaining row is read once on its first answer; typing it all again asks nothing.
  let table = [
    ("zeta", ["Zeta Notes", "Zeta Website", "Zeta API", "Zeta Docs"]),
    ("orph", ["Orphan"]), ("connect", ["微信开放平台"]), ("blank", ["blank.example.invalid"]),
    ("zeta docs", ["Zeta Docs"]), ("zeta api", ["Zeta API"]),
  ]
  var passes: [Int] = []
  for _ in 0..<2 {
    for (text, titles) in table {
      try await type(text, pause: 60)
      await settle()
      #expect(search.results.rows.map(\.title) == titles && everyRowHasItsOwn(), "Query \(text)")
    }
    passes.append(await icons.queries())
  }
  #expect(passes[0] > read && passes[1] == passes[0], "Lookups per pass: \(passes)")

  // The action menu keeps its own symbols; closing the switch empties everything at once.
  try #require(search.key(kVK_ANSI_K, flags: .command) && search.results.actionMode)
  #expect(search.results.rows.allSatisfy { icons.request(for: $0.id) == nil })
  search.bookmarks.setEnabled(false)
  #expect(icons.images.isEmpty && icons.pending == 0)
  #expect(search.results.rows.allSatisfy { icons.request(for: $0.id) == nil })
}

// Measure cold loads on a dedicated main actor, outside other tests' UI layout work.
@Test func bookmarkIconsAreBoundedAndAbandoned() async {
  await #expect(processExitsWith: .success) {
    try await checkBookmarkIconsAreBoundedAndAbandoned()
  }
}

@MainActor private func checkBookmarkIconsAreBoundedAndAbandoned() async throws {
  let root = try chromeRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let ink = BookmarkFixture.Ink.self
  var fixture: [BookmarkFixture.Icon] = []
  var entries: [BookmarkIndex.Entry] = []
  for index in 0..<(BookmarkIcons.limit * 2) {
    let address = "https://site\(index).example.invalid/"
    fixture.append(.init(address, png: ink.red.png))
    entries.append(.init(bookmark: Bookmark(name: address, address: address)!, terms: [], profiles: ["Default"]))
  }
  try write(fixture, to: root)
  let suite = "Flit.Test." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set(true, forKey: Bookmarks.key)
  let model = Bookmarks(defaults: defaults, root: root)
  model.adopt(entries)
  defer { model.setEnabled(false) }
  let icons = model.icons
  let requests = model.index.rows.map { icons.request(for: $0.id)! }

  func now() -> Double { ProcessInfo.processInfo.systemUptime }
  var cold: [Double] = []
  for request in requests {
    let start = now()
    await icons.load(request)
    cold.append(now() - start)
  }
  // The least recently shown icons go first; the rest stay.
  #expect(icons.images.count == BookmarkIcons.limit)
  #expect(icons.images[requests.last!.key] != nil && icons.images[requests.first!.key] == nil)
  let sorted = cold.sorted()
  print(
    "Icons cold read+decode p50 \(Int(sorted[sorted.count / 2] * 1000)) ms, p95 \(Int(sorted[sorted.count * 95 / 100] * 1000)) ms"
  )
  #expect(sorted.last! < 5, "Reading one icon is too slow: \(sorted.last!)")

  // A kept icon answers from memory; asking a thousand times costs no lookup.
  let before = await icons.queries()
  let start = now()
  for _ in 0..<8 {
    for request in requests.suffix(BookmarkIcons.limit) { await icons.load(request) }
  }
  let kept = now() - start
  print("Icons \(BookmarkIcons.limit) kept rows asked 1024 times in total: \(Int(kept * 1000)) ms")
  let after = await icons.queries()
  #expect(after == before && icons.images.count == BookmarkIcons.limit)

  // A load still in flight when the switch goes off publishes nothing.
  let slowRoot = try chromeRoot()
  defer { try? FileManager.default.removeItem(at: slowRoot) }
  try write([.init("https://docs.example.invalid/", png: ink.red.png)], to: slowRoot)
  let slowSuite = "Flit.Test." + UUID().uuidString
  let slowDefaults = try #require(UserDefaults(suiteName: slowSuite))
  defer { slowDefaults.removePersistentDomain(forName: slowSuite) }
  slowDefaults.set(true, forKey: Bookmarks.key)
  let slow = Bookmarks(
    defaults: slowDefaults, root: slowRoot,
    connect: { url in
      Thread.sleep(forTimeInterval: 0.4)
      return try Connection.forReading(url)
    })
  slow.adopt([.init(bookmark: Bookmark(name: "docs", address: "https://docs.example.invalid/")!, terms: [], profiles: ["Default"])])
  let request = slow.icons.request(for: slow.index.rows[0].id)!
  let late = slow.icons
  let flight = Task {
    await late.load(request)
  }
  try await Task.sleep(for: .milliseconds(80))
  #expect(late.pending == 1)
  slow.setEnabled(false)
  await flight.value
  #expect(late.images.isEmpty && late.pending == 0 && late.request(for: request.key) == nil)
}

@Test @MainActor func visibleBookmarkRetriesLockedDatabase() async throws {
  let root = try chromeRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let h = try UpdateHome.make()
  defer { h.clean() }
  h.defaults.set(true, forKey: Bookmarks.key)
  let opens = Opens()
  let model = Bookmarks(defaults: h.defaults, root: root, connect: opens.connect)
  let address = "https://retry.invalid/"
  try write([.init(address, png: BookmarkFixture.Ink.green.png)], to: root)
  let lock = try WriteLock(root.appending(path: "Default/Favicons").path)
  defer { lock.release() }
  let bookmark = try #require(Bookmark(name: "Retry", address: address))
  model.adopt([.init(bookmark: bookmark, terms: [], profiles: ["Default"])])
  let icons = model.icons
  let request = try #require(icons.request(for: model.index.rows[0].id))
  let visible = Task { await icons.watch(request) }
  defer { visible.cancel() }
  for _ in 0..<200 where opens.names.isEmpty || icons.pending != 0 {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(opens.names.count == 1 && icons.image(for: request.key) == nil)
  lock.release()
  for _ in 0..<300 where icons.image(for: request.key) == nil {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(color(icons.image(for: request.key)) == .green && opens.names.count == 2)
}
