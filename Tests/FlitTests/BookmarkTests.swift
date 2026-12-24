import AppKit
import Carbon.HIToolbox
import Testing

@testable import Flit

@Test func bookmarkAddressSafety() {
  #expect(
    Bookmark(name: "Ok", address: " https://example.invalid/a ")?.url.absoluteString
      == "https://example.invalid/a")
  #expect(Bookmark(name: "Ok", address: "HTTP://EXAMPLE.INVALID:8443/x")?.domain == "example.invalid")
  #expect(Bookmark(name: "  ", address: "https://blank.example.invalid/")?.title == "blank.example.invalid")
  for address in [
    "javascript:alert(1)", "file:///etc/hosts", "chrome://settings", "data:text/html,hi",
    "https:///no-host", "ftp://example.invalid/", "https://user@example.invalid\n.evil/",
    "", "not a url", "https://example.invalid:port/", "vivaldi://notes",
  ] {
    #expect(Bookmark(name: "x", address: address) == nil, "Accepted \(address)")
  }
  // A saved bookmark is checked again by the same rule before it is opened.
  #expect(Bookmark.address("https://example.invalid/a?b=c#d") != nil)
  #expect(Bookmark.address("javascript:alert(1)") == nil)
}

@Test func bookmarkTitlesAreSingleLine() {
  let name = "  Release\u{202E} notes\t draft\n v2 \u{1F4DD}  "
  let bookmark = Bookmark(name: name, address: "https://example.invalid/release")!
  #expect(bookmark.title == "Release notes draft v2 📝")
  let long = Bookmark(name: String(repeating: "题", count: 500), address: "https://example.invalid/")
  #expect(long?.title.count == 200)
  // The same address has one identity regardless of where or under what name it is saved.
  #expect(bookmark.id == Bookmark(name: "Other", address: "https://example.invalid/release")?.id)
  #expect(bookmark.id.count == 24 && bookmark.id.allSatisfy(\.isHexDigit))
  #expect(bookmark.id != Bookmark(name: "x", address: "https://example.invalid/other")?.id)
}

@Test func bookmarkParsingMergesProfiles() async throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(
    path: UUID().uuidString, directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: root) }
  try BookmarkFixture.write(to: root)

  let profiles = ChromeBookmarks.profiles(in: root).map(\.lastPathComponent)
  #expect(profiles == ["Default", "Profile 1"])
  for extra in ["Profile 10", "Profile 2"] {
    try FileManager.default.createDirectory(
      at: root.appending(path: extra), withIntermediateDirectories: true)
  }
  try Data().write(to: root.appending(path: "Profile X"))
  #expect(
    ChromeBookmarks.profiles(in: root).map(\.lastPathComponent)
      == ["Default", "Profile 1", "Profile 2", "Profile 10"])
  #expect(ChromeBookmarks.profiles(in: root.appending(path: "missing")).isEmpty)

  let snapshot = await BookmarkSource().read(root: root)
  // chrome:// and javascript: addresses and the guest profile never become bookmarks.
  // Profiles without a bookmark file are listed but count as nothing found.
  #expect(snapshot.found == 2 && snapshot.covered == 2 && snapshot.failed == 0 && !snapshot.truncated)
  #expect(snapshot.files.count == 2 && snapshot.profiles.count == 4)
  let index = BookmarkIndex(snapshot.entries)
  #expect(index.total == 7 && index.entries.count == 6)
  #expect(Set(index.rows.map(\.title)) == [
    "Example Harbour", "Orphan", "Zeta API", "Zeta Docs", "blank.example.invalid", "微信开放平台",
  ])
  #expect(index.rows.map(\.title) == index.rows.map(\.title).sorted {
    $0.localizedStandardCompare($1) == .orderedAscending
  })
  #expect(index.rows.allSatisfy { $0.group == Strings.chromeBookmarks && $0.id.hasPrefix("bookmark:") })
  #expect(index.rows.allSatisfy { $0.site == nil }, "Bookmarks must not request site icons")
  #expect(index.bookmark(forRow: "bookmark:x") == nil && index.entry(forRow: "bookmark:x") == nil)
  #expect(
    Set(index.rows.map(\.subtitle)) == [
      "www.example.invalid", "orphan.example.invalid", "api.example.invalid", "docs.example.invalid",
      "blank.example.invalid", "open.example.invalid",
    ])
  let guide = try #require(index.rows.first { $0.title == "Zeta Docs" })
  // The title, the name saved in the other profile, the host and the address all match.
  #expect(guide.terms.contains("zeta guide") && guide.terms.contains("docs.example.invalid"))
  #expect(guide.terms.contains("https://docs.example.invalid/guide"))
  #expect(guide.terms.contains("docs.example.invalid/guide"))
  let platform = try #require(index.rows.first { $0.title == "微信开放平台" })
  #expect(platform.terms.contains("wxkfpt") && platform.terms.contains("weixinkaifangpingtai"))
  // A row remembers the profiles that save its address: only they may answer with an icon.
  #expect(index.entry(forRow: guide.id)?.profiles == ["Default", "Profile 1"])
  #expect(index.entry(forRow: platform.id)?.profiles == ["Default"])
  #expect(index.entry(forRow: guide.id)?.bookmark == index.bookmark(forRow: guide.id))
  let harbour = try #require(index.rows.first { $0.title == "Example Harbour" })
  #expect(harbour.terms.contains("www.example.invalid") && harbour.terms.contains("example.invalid"))
  #expect(index.bookmark(forRow: "bookmark:missing") == nil && BookmarkIndex().isEmpty)
}

@Test func bookmarkSearchMatchesTitleDomainAndAddress() async throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(
    path: UUID().uuidString, directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: root) }
  try BookmarkFixture.write(to: root)
  let index = BookmarkIndex(await BookmarkSource().read(root: root).entries)
  func titles(_ query: String) -> [String] {
    Fuzzy.search(sections: [], query: query, prescored: index.matches(query)).map(\.title)
  }
  // Title, the name saved in the other profile, host and address each find the row.
  #expect(titles("zeta do") == ["Zeta Docs"])
  #expect(titles("zeta gui") == ["Zeta Docs"])
  #expect(titles("api.example") == ["Zeta API"])
  #expect(titles("example.invalid/connect") == ["微信开放平台"])
  #expect(titles("wxkfpt") == ["微信开放平台"])
  #expect(titles(" harbour").first == "Example Harbour")
  #expect(titles("example.invalid").count == 6, "Hosts without www match too")
  #expect(titles("reference?lang").first == "Zeta API")
  #expect(titles("nothing-matches-this").isEmpty)
  // Applications, quicklinks and commands keep their places on equal scores.
  func row(_ id: String, _ group: String) -> ResultRow {
    ResultRow(id: id, title: "Zeta Docs", subtitle: "", symbol: "x", group: group)
  }
  let mixed = Fuzzy.search(
    sections: [[row("app:zeta", Strings.apps), row("link:zeta", Strings.links), row("zeta", Strings.commands)]],
    query: "zeta docs", prescored: index.matches("zeta docs"))
  #expect(mixed.map(\.group) == [Strings.apps, Strings.links, Strings.commands, Strings.chromeBookmarks])
  // Prepared words score exactly like the generic matcher, row by row.
  for entry in index.entries {
    for term in entry.terms {
      let word = BookmarkIndex.Word(term)
      for query in [
        "e", "ze", "zeta", "api", "docs.example", "d_ei", "wxkf", "zz", "a-b", "fdt", "exuld",
        "微信平台", "wxkfpt", "开放", "tlfomdtcriueh", "s//:d", "e x m l", "wxkfpx", " ZETA  docs ",
      ] {
        let prepared = try #require(BookmarkIndex.Query(query))
        #expect(prepared.text == Fuzzy.normalize(query))
        #expect(word.score(prepared) == Fuzzy.score(Fuzzy.normalize(query), in: term), "\(term) / \(query)")
      }
    }
  }
  #expect(BookmarkIndex.Query("") == nil && BookmarkIndex.Query(" \n ") == nil)
  #expect(index.matches("").isEmpty && index.matches("  ").isEmpty)
  for query in ["e", "zeta", "example", "a", "wx", "ie", "https", "guide", "zta dc", "emxl"] {
    let expected = Fuzzy.search(sections: [index.rows], query: query).map(\.id)
    #expect(index.matches(query).map(\.0.id) == Array(expected.prefix(BookmarkIndex.resultLimit)))
  }
  // One letter can match a whole library; only the best rows are handed to the list.
  let wide = BookmarkIndex((0..<120).map { BookmarkFixture.entry("Sample Entry \($0)", "https://site\($0).example.invalid/") })
  #expect(wide.matches("s").count == BookmarkIndex.resultLimit && wide.matches("sample entry 7").count == Fuzzy.search(sections: [wide.rows], query: "sample entry 7").count)
  #expect(wide.matches("sample entry 7").first?.0.title == "Sample Entry 7")
}

@Test func bookmarkDamagedAndOversizedFiles() throws {
  let valid = BookmarkFixture.standard
  let parsed = try ChromeBookmarks.parse(valid)
  #expect(parsed.entries.count == 6 && !parsed.truncated)
  #expect(try ChromeBookmarks.parse(valid, limit: 3).entries.count == 3)
  #expect(try ChromeBookmarks.parse(valid, limit: 3).truncated)
  // A file without its roots is damaged rather than empty.
  #expect(throws: ChromeBookmarks.Failure.self) { try ChromeBookmarks.parse(Data("{\"version\":1}".utf8)) }
  #expect(throws: ChromeBookmarks.Failure.self) { try ChromeBookmarks.parse(Data("[".utf8)) }
  #expect(throws: ChromeBookmarks.Failure.self) { try ChromeBookmarks.parse(Data("{".utf8)) }

  // Nesting is bounded before a tree-building parser sees the bytes.
  let deep = Data(String(repeating: "[", count: ChromeBookmarks.maximumDepth + 3).utf8)
  #expect(throws: ChromeBookmarks.Failure.self) { try ChromeBookmarks.parse(deep) }
  let quoted = Data(
    ("{\"roots\":{\"x\":\"" + String(repeating: "[", count: ChromeBookmarks.maximumDepth) + "\"}}").utf8)
  // Brackets inside a string are content, not nesting.
  #expect(try ChromeBookmarks.parse(quoted).entries.isEmpty)

  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(
    path: UUID().uuidString, directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appending(path: "Bookmarks")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  // A directory in place of the file and a file beyond the limit are both refused.
  #expect(throws: (any Error).self) { try ChromeBookmarks.load(root) }
  try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
  #expect(throws: (any Error).self) { try ChromeBookmarks.load(file) }
  try FileManager.default.removeItem(at: file)
  FileManager.default.createFile(atPath: file.path, contents: nil)
  let handle = try FileHandle(forWritingTo: file)
  try handle.truncate(atOffset: UInt64(ChromeBookmarks.maximumBytes + 1))
  try handle.close()
  #expect(throws: ChromeBookmarks.Failure.self) { try ChromeBookmarks.load(file) }
}

@Test func bookmarkSourceKeepsLastGoodReading() async throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(
    path: UUID().uuidString, directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: root) }
  try BookmarkFixture.write(to: root)
  let source = BookmarkSource()
  let first = await source.read(root: root)
  #expect(first.entries.count == 7 && first.failed == 0 && first.covered == 2 && first.found == 2)
  #expect(!first.unchanged)
  let again = await source.read(root: root)
  #expect(again.entries == first.entries && again.failed == 0 && again.unchanged)
  let file = root.appending(path: "Default/Bookmarks")
  try Data("{broken".utf8).write(to: file)
  let damaged = await source.read(root: root)
  #expect(damaged.failed == 1 && damaged.entries == first.entries && !damaged.unchanged)
  try BookmarkFixture.replace(
    BookmarkFixture.bar([BookmarkFixture.page("Fresh", "https://fresh.example.invalid/")]),
    at: file)
  let replaced = await source.read(root: root)
  #expect(replaced.failed == 0 && replaced.entries.map(\.bookmark.title).sorted() == ["Fresh", "Zeta Guide"])
  try FileManager.default.removeItem(at: file)
  let removed = await source.read(root: root)
  #expect(removed.entries.map(\.bookmark.title) == ["Zeta Guide"] && !removed.unchanged)
  #expect(await source.read(root: root).unchanged)
}

@Test func bookmarkAccountFilesJoinLocalOnes() async throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(
    path: UUID().uuidString, directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: root) }
  try BookmarkFixture.write(to: root)
  try BookmarkFixture.writeAccount(to: root)

  let snapshot = await BookmarkSource().read(root: root)
  // Three files in two profiles: both kinds in Default, only the account copy in Profile 1.
  #expect(snapshot.found == 3 && snapshot.covered == 2 && snapshot.failed == 0 && !snapshot.truncated)
  #expect(snapshot.files.map(\.lastPathComponent).sorted() == [
    "AccountBookmarks", "AccountBookmarks", "Bookmarks",
  ])
  let index = BookmarkIndex(snapshot.entries)
  #expect(index.total == 11 && index.entries.count == 10)
  #expect(Set(index.rows.map(\.title)) == [
    "Example Harbour", "Orphan", "Zeta API", "Zeta Docs", "blank.example.invalid", "微信开放平台",
    "Account Ledger", "Account API", "微信支付", "Profile Account",
  ])
  // One address saved in both files is a single row under the local name that answers to both names.
  #expect(index.rows.filter { $0.subtitle == "docs.example.invalid" }.count == 1)
  let docs = try #require(index.rows.first { $0.title == "Zeta Docs" })
  #expect(docs.terms.contains("guide mirror"))
  // Both files of a profile count once; a profile that no longer saves the address is gone.
  #expect(index.entry(forRow: docs.id)?.profiles == ["Default"])
  #expect(index.rows.filter { $0.title == "Profile Account" }.first.flatMap { index.entry(forRow: $0.id)?.profiles } == ["Profile 1"])
  func titles(_ query: String) -> [String] {
    Fuzzy.search(sections: [], query: query, prescored: index.matches(query)).map(\.title)
  }
  #expect(titles("guide mirror") == ["Zeta Docs"])
  #expect(titles("account ledger") == ["Account Ledger"])
  #expect(titles("account/v3").first == "Account API")
  #expect(titles("profile.example") == ["Profile Account"])
  #expect(titles("wxzf") == ["微信支付"] && titles("weixinzhifu") == ["微信支付"])
  #expect(titles("chrome://account").isEmpty, "Only web addresses are indexed from either file")

  // The account copy alone is enough once the local file is gone: the same address
  // now carries the name from that file.
  try FileManager.default.removeItem(at: root.appending(path: "Default/Bookmarks"))
  let alone = await BookmarkSource().read(root: root)
  #expect(alone.found == 2 && alone.covered == 2 && alone.failed == 0)
  let accountOnly = BookmarkIndex(alone.entries)
  #expect(accountOnly.entries.count == 5)
  #expect(!accountOnly.rows.contains { $0.title == "Zeta Docs" })
  #expect(accountOnly.rows.contains { $0.title == "Guide Mirror" })

  // Neither kind: nothing is found and no profile counts.
  try FileManager.default.removeItem(at: root.appending(path: "Default/AccountBookmarks"))
  try FileManager.default.removeItem(at: root.appending(path: "Profile 1/AccountBookmarks"))
  let none = await BookmarkSource().read(root: root)
  #expect(none.found == 0 && none.covered == 0 && none.files.isEmpty && none.entries.isEmpty)
}

@Test func bookmarkDamagedSourceLeavesTheOtherIntact() async throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(
    path: UUID().uuidString, directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: root) }
  try BookmarkFixture.write(to: root)
  try BookmarkFixture.writeAccount(to: root)
  let local = root.appending(path: "Default/Bookmarks")
  let account = root.appending(path: "Default/AccountBookmarks")
  let source = BookmarkSource()
  let first = await source.read(root: root)
  #expect(first.entries.count == 11 && first.failed == 0 && first.covered == 2)

  // A damaged account copy keeps its last reading and leaves the local rows untouched.
  try Data("{half".utf8).write(to: account)
  let damaged = await source.read(root: root)
  #expect(damaged.failed == 1 && damaged.found == 3 && damaged.covered == 2 && !damaged.unchanged)
  #expect(damaged.entries == first.entries)

  // The other way round: the local file is unreadable while the account copy still loads.
  try BookmarkFixture.account.write(to: account)
  try Data("not json".utf8).write(to: local)
  let other = await source.read(root: root)
  #expect(other.failed == 1 && other.found == 3 && other.covered == 2)
  #expect(other.entries.count == 11 && other.entries.contains { $0.bookmark.title == "Account Ledger" })

  // A copy nested past the limit is refused like any other damaged file.
  try BookmarkFixture.standard.write(to: local)
  try Data(String(repeating: "[", count: ChromeBookmarks.maximumDepth + 3).utf8).write(to: account)
  let nested = await source.read(root: root)
  #expect(nested.failed == 1 && nested.covered == 2 && nested.entries.count == 11)

  // With no earlier reading to fall back on, only the intact profile remains.
  try Data("not json".utf8).write(to: local)
  let fresh = await BookmarkSource().read(root: root)
  #expect(fresh.failed == 2 && fresh.found == 3 && fresh.covered == 2)
  #expect(fresh.entries.map(\.bookmark.title) == ["Profile Account"])
}

@Test func bookmarkLargeFileStaysResponsive() async throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(
    path: UUID().uuidString, directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: root) }
  let count = 20_000
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(
    at: root.appending(path: "Default"), withIntermediateDirectories: true)
  let file = root.appending(path: "Default/Bookmarks")
  try BookmarkFixture.library(count).write(to: file)
  #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as! Int > 1_000_000)
  let source = BookmarkSource()
  func now() -> Double { ProcessInfo.processInfo.systemUptime }
  var start = now()
  let snapshot = await source.read(root: root)
  let index = BookmarkIndex(snapshot.entries)
  let cold = now() - start
  #expect(index.entries.count == count && index.rows.count == count)
  start = now()
  _ = await source.read(root: root)
  let warm = now() - start
  var samples: [Double] = []
  for i in 0..<110 {
    let exact = i % 2 == 0
    let query = exact ? "fixture document \(i % 7000)" : "chapter-\(i % 13)"
    start = now()
    let rows = index.matches(query).map(\.0)
    samples.append(now() - start)
    if exact {
      #expect(rows.first?.title == "Fixture Document \(i % 7000)")
    } else {
      #expect(rows.count == BookmarkIndex.resultLimit)
    }
  }
  let p95 = samples.dropFirst(10).sorted()[94] * 1000
  print(
    "Bookmarks \(count): read+index cold \(Int(cold * 1000)) ms, warm \(Int(warm * 1000)) ms, search p95 \(String(format: "%.1f", p95)) ms"
  )
  // Loose guards against a pathological regression; the measured values go in PROGRESS.md.
  #expect(cold < 5 && p95 < 400, "Index or search is too slow")
}

@MainActor
final class Opened {
  var addresses: [(URL, URL?)] = []
}

@MainActor
struct BookmarkSearch {
  let state: AppState
  let launcher: Launcher
  let editor: NSTextView
  let defaults: UserDefaults
  let suite: String
  let root: URL
  let opened = Opened()
  var results: Results { launcher.results }
  var bookmarks: Bookmarks { state.bookmarks }

  init(chrome: Bool = false, favicons: Bool = false) throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let manager = FileManager.default
    root = manager.temporaryDirectory.resolvingSymlinksInPath().appending(
      path: UUID().uuidString, directoryHint: .isDirectory)
    try BookmarkFixture.write(to: root)
    if favicons { try BookmarkFixture.writeFavicons(to: root) }
    suite = "Flit.Test." + UUID().uuidString
    defaults = try #require(UserDefaults(suiteName: suite))
    // A user who chose that every launch reads; one never told waits (BookmarkUnchosenTests).
    defaults.set(false, forKey: Bookmarks.onDemandKey)
    let model = Bookmarks(defaults: defaults, root: root)
    model.deliver = { [opened] in opened.addresses.append(($0, $1)) }
    // Never look at what this machine has installed.
    let browser = URL(fileURLWithPath: "/Fixture/Example Browser.app")
    model.installed = { _ in chrome ? browser : nil }
    let appState = AppState()
    appState.bookmarks = model
    var item = Quicklink()
    item.name = "Zeta Website"
    item.shortcode = "zw"
    item.link = "https://example.invalid/"
    appState.links.items = [item]
    appState.catalog.apps = [
      IndexedApp(
        id: "example.zeta", name: "Zeta Notes", version: "1", url: Bundle.main.bundleURL,
        terms: ["zeta notes"])
    ]
    state = appState
    launcher = Launcher(state: state)
    let field = launcher.search
    let panel = try #require(field.window)
    try #require(panel.makeFirstResponder(field))
    editor = try #require(field.currentEditor() as? NSTextView)
  }

  func clean() {
    launcher.hide()
    bookmarks.setEnabled(false)
    try? FileManager.default.removeItem(at: root)
    defaults.removePersistentDomain(forName: suite)
  }

  func enable() async throws {
    bookmarks.setEnabled(true)
    for _ in 0..<300 where bookmarks.index.isEmpty && bookmarks.status != .missing {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(
      bookmarks.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false))
    try #require(defaults.bool(forKey: Bookmarks.key))
  }

  func replace(_ text: String) {
    editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
  }

  func key(_ code: Int, flags: NSEvent.ModifierFlags = []) -> Bool {
    launcher.handle(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: editor.window!.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!)
  }

  /// Let a search started before this call finish and reach the list.
  func settle(_ condition: @MainActor () -> Bool = { true }) async throws {
    for _ in 0..<300 {
      try await Task.sleep(for: .milliseconds(20))
      if condition() { return }
    }
    Issue.record("The launcher did not reach the expected state")
  }

  /// Wait for the watcher to deliver a change to the index.
  func waitForIndex(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("The bookmark index did not refresh")
  }

  func showWithoutTakingFocus() throws {
    let panel = try #require(launcher.search.window)
    panel.alphaValue = 0
    panel.ignoresMouseEvents = true
    panel.orderFrontRegardless()
    try #require(launcher.visible && panel.firstResponder === editor)
  }
}

@Test @MainActor func bookmarkModelLifecycle() async throws {
  // The default root of a test session is an empty temporary directory.
  #expect(Bookmarks.local.path.contains("Flit.Test.Chrome."))
  #expect(!Bookmarks.local.path.contains("Application Support/Google"))
  let search = try BookmarkSearch()
  defer { search.clean() }
  let model = search.bookmarks
  #expect(!model.enabled && model.index.isEmpty && model.statusText == Strings.bookmarksOff)
  await model.refresh()
  #expect(model.index.isEmpty && model.status == .off)
  try await search.enable()
  #expect(model.index.entries.count == 6 && model.index.total == 7)
  #expect(model.statusText == Strings.bookmarksReady(6, 2))
  // Relaunching with the stored preference restores the same reading.
  #expect(Bookmarks(defaults: search.defaults, root: search.root).enabled)

  // A new profile appears without a relaunch.
  var changes = 0
  model.changed = { changes += 1 }
  try FileManager.default.createDirectory(
    at: search.root.appending(path: "Profile 3"), withIntermediateDirectories: true)
  try BookmarkFixture.bar([BookmarkFixture.page("Third", "https://third.example.invalid/")])
    .write(to: search.root.appending(path: "Profile 3/Bookmarks"))
  try await search.waitForIndex { model.index.entries.count == 7 }
  #expect(
    model.status == .indexed(count: 7, profiles: 3, partial: false, truncated: false) && changes >= 1)

  // Chrome's atomic save replaces the file: the watcher follows the new file.
  let file = search.root.appending(path: "Profile 1/Bookmarks")
  try BookmarkFixture.replace(
    BookmarkFixture.bar([
      BookmarkFixture.page("Zeta Guide", "https://docs.example.invalid/guide"),
      BookmarkFixture.page("Added", "https://added.example.invalid/"),
    ]), at: file)
  try await search.waitForIndex { model.index.entries.count == 8 }
  // Reading the same content again produces no notification.
  changes = 0
  await model.refresh()
  try await Task.sleep(for: .milliseconds(700))
  #expect(changes == 0)

  // A damaged save keeps the previous reading until the file is complete again.
  try Data("{half".utf8).write(to: file)
  try await search.waitForIndex { model.status != .indexed(count: 8, profiles: 3, partial: false, truncated: false) }
  #expect(model.index.entries.count == 8 && model.statusText.contains(Strings.bookmarksPartial))
  try BookmarkFixture.replace(
    BookmarkFixture.bar([BookmarkFixture.page("Zeta Guide", "https://docs.example.invalid/guide")]),
    at: file)
  try await search.waitForIndex { model.index.entries.count == 7 && !model.statusText.contains(Strings.bookmarksPartial) }

  // Off and on again while a reading is in flight still ends with a full index.
  model.setEnabled(false)
  model.setEnabled(true)
  try await search.waitForIndex { model.index.entries.count == 7 && model.enabled }
  #expect(model.status == .indexed(count: 7, profiles: 3, partial: false, truncated: false))

  // Switching off releases everything and later changes stay unread.
  changes = 0
  model.setEnabled(false)
  #expect(!model.enabled && model.index.isEmpty && model.status == .off)
  #expect(!search.defaults.bool(forKey: Bookmarks.key) && changes == 1)
  try BookmarkFixture.replace(
    BookmarkFixture.bar([BookmarkFixture.page("Later", "https://later.example.invalid/")]),
    at: file)
  try await Task.sleep(for: .milliseconds(900))
  #expect(model.index.isEmpty && changes == 1 && model.statusText == Strings.bookmarksOff)
}

@Test @MainActor func bookmarkMissingProfile() async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try FileManager.default.removeItem(at: search.root)
  search.bookmarks.missingRetry = .milliseconds(150)
  search.bookmarks.setEnabled(true)
  try await search.waitForIndex { search.bookmarks.status == .missing }
  #expect(search.bookmarks.index.isEmpty && search.bookmarks.statusText == Strings.bookmarksMissing)
  // Chrome installed later: there is nothing to watch, so a periodic look finds it.
  try BookmarkFixture.write(to: search.root)
  try await search.waitForIndex { search.bookmarks.index.entries.count == 6 }
  #expect(search.bookmarks.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false))
}

@Test @MainActor func bookmarkAccountSourceLifecycle() async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try BookmarkFixture.writeAccount(to: search.root)
  let model = search.bookmarks
  let account = search.root.appending(path: "Default/AccountBookmarks")
  model.setEnabled(true)
  try await search.waitForIndex { model.index.entries.count == 10 }
  #expect(model.status == .indexed(count: 10, profiles: 2, partial: false, truncated: false))
  #expect(model.statusText == Strings.bookmarksReady(10, 2))

  // A profile whose only file is an account copy appears without a relaunch.
  try FileManager.default.createDirectory(
    at: search.root.appending(path: "Profile 4"), withIntermediateDirectories: true)
  try BookmarkFixture.bar([BookmarkFixture.page("Fourth", "https://fourth.example.invalid/")])
    .write(to: search.root.appending(path: "Profile 4/AccountBookmarks"))
  try await search.waitForIndex { model.index.entries.count == 11 }
  #expect(model.status == .indexed(count: 11, profiles: 3, partial: false, truncated: false))

  // Chrome's atomic save replaces the account copy: the watcher follows the new file.
  let saved = BookmarkFixture.bar([
    BookmarkFixture.page("Guide Mirror", "https://docs.example.invalid/guide"),
    BookmarkFixture.page("Account API", "https://api.example.invalid/account/v3"),
    BookmarkFixture.page("微信支付", "https://pay.example.invalid/wallet"),
    BookmarkFixture.page("Ledger Two", "https://ledger.example.invalid/two"),
  ])
  try BookmarkFixture.replace(saved, at: account)
  try await search.waitForIndex { model.index.rows.contains { $0.title == "Ledger Two" } }
  #expect(model.index.entries.count == 11 && !model.index.rows.contains { $0.title == "Account Ledger" })

  // A damaged save keeps the previous reading and says so; the local rows are not touched.
  try Data("{half".utf8).write(to: account)
  try await search.waitForIndex { model.statusText.contains(Strings.bookmarksPartial) }
  #expect(model.index.entries.count == 11 && model.index.rows.contains { $0.title == "Zeta Docs" })
  try BookmarkFixture.replace(saved, at: account)
  try await search.waitForIndex { !model.statusText.contains(Strings.bookmarksPartial) }
  #expect(model.index.entries.count == 11)

  // Removing a file removes its rows and only its rows.
  try FileManager.default.removeItem(at: account)
  try await search.waitForIndex { model.index.entries.count == 8 }
  #expect(model.status == .indexed(count: 8, profiles: 3, partial: false, truncated: false))
  try FileManager.default.removeItem(at: search.root.appending(path: "Default/Bookmarks"))
  try await search.waitForIndex { model.index.entries.count == 2 }
  #expect(model.status == .indexed(count: 2, profiles: 2, partial: false, truncated: false))
  #expect(Set(model.index.rows.map(\.title)) == ["Fourth", "Profile Account"])

  // Off releases everything and later changes stay unread; on again reads both kinds.
  model.setEnabled(false)
  #expect(model.index.isEmpty && model.status == .off && !search.defaults.bool(forKey: Bookmarks.key))
  try BookmarkFixture.account.write(to: account)
  try await Task.sleep(for: .milliseconds(900))
  #expect(model.index.isEmpty && model.statusText == Strings.bookmarksOff)
  model.setEnabled(true)
  try await search.waitForIndex { model.index.entries.count == 6 }
  #expect(model.status == .indexed(count: 6, profiles: 3, partial: false, truncated: false))
}

@Test(arguments: [false, true]) @MainActor func bookmarkRowsOpenInBrowser(chrome: Bool) async throws {
  let search = try BookmarkSearch(chrome: chrome)
  defer { search.clean() }
  try search.showWithoutTakingFocus()
  search.replace("zeta")
  try await search.settle()
  // Disabled: applications and quicklinks only.
  #expect(search.results.rows.map(\.title) == ["Zeta Notes", "Zeta Website"])
  try await search.enable()
  search.replace("zeta")
  try await search.settle { search.results.rows.count == 4 }
  #expect(search.results.rows.map(\.group) == [Strings.apps, Strings.links, Strings.chromeBookmarks, Strings.chromeBookmarks])
  #expect(search.results.rows.map(\.title) == ["Zeta Notes", "Zeta Website", "Zeta API", "Zeta Docs"])
  #expect(search.results.rows.map(\.subtitle) == ["example.zeta", "快捷链接", "api.example.invalid", "docs.example.invalid"])
  // An empty query never lists bookmarks.
  search.replace("")
  #expect(!search.results.rows.contains { $0.group == Strings.chromeBookmarks })
  // Exact shortcodes and application aliases keep the list to themselves.
  search.replace("zw")
  #expect(search.results.rows.map(\.id) == ["link:" + search.state.links.items[0].id])
  search.state.catalog.ranking.aliases["example.zeta"] = "zn"
  search.replace("zn")
  try await search.settle { search.results.rows.first?.id == "app:example.zeta" }
  #expect(search.results.rows.first?.id == "app:example.zeta")
  // A shorter bookmark title must not push the application or the quicklink down.
  search.replace("zeta")
  try await search.settle { search.results.rows.count == 4 }
  #expect(search.results.rows.map(\.title) == ["Zeta Notes", "Zeta Website", "Zeta API", "Zeta Docs"])
  search.state.catalog.apps = []
  search.state.links.items = []
  search.launcher.update()
  try await search.settle { search.results.rows.count == 2 }
  #expect(search.results.rows.map(\.title) == ["Zeta API", "Zeta Docs"])

  // Return opens the selected bookmark in the default browser, or in Chrome when installed.
  search.replace("zeta docs")
  try await search.settle { search.results.rows.count == 1 }
  try #require(search.results.rows.map(\.title) == ["Zeta Docs"])
  try #require(search.key(kVK_Return))
  #expect(!search.launcher.visible)
  let first = try #require(search.opened.addresses.first)
  #expect(search.opened.addresses.count == 1)
  #expect(first.0.absoluteString == "https://docs.example.invalid/guide")
  #expect(first.1 == (chrome ? URL(fileURLWithPath: "/Fixture/Example Browser.app") : nil))
  #expect(search.bookmarks.statusText == Strings.bookmarksReady(6, 2))

  // The action menu names the browser and offers copies.
  try search.showWithoutTakingFocus()
  search.replace("zeta api")
  try await search.settle { search.results.rows.count == 1 }
  try #require(search.results.current?.title == "Zeta API")
  try #require(search.key(kVK_ANSI_K, flags: .command))
  #expect(search.results.actionMode && search.results.targetTitle == "Zeta API")
  #expect(search.results.rows.map(\.title) == [
    chrome ? Strings.bookmarkOpenChrome : Strings.openItem, Strings.bookmarkOpenBrowser,
    Strings.bookmarkCopyLink, Strings.bookmarkCopyName,
  ])
  search.replace("browser")
  #expect(search.results.rows.map(\.title) == [Strings.bookmarkOpenBrowser])
  try #require(search.key(kVK_Return))
  let second = try #require(search.opened.addresses.dropFirst().first)
  #expect(search.opened.addresses.count == 2)
  #expect(second.0.absoluteString == "https://api.example.invalid/v2/reference?lang=zh")
  #expect(second.1 == nil, "The default browser action must not pick Chrome")
}

@Test @MainActor func bookmarkReturnRejectsStaleResults() async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try await search.enable()
  try search.showWithoutTakingFocus()
  let model = search.bookmarks
  let original = model.index.entries
  let api = original.first { $0.bookmark.title == "Zeta API" }!
  let rest = original.filter { $0.bookmark != api.bookmark }
  let mirror = BookmarkFixture.entry("Zeta API Mirror", "https://mirror.example.invalid/")

  // Return is pressed before the search finishes and the bookmark then disappears.
  search.replace("zeta api")
  try #require(search.key(kVK_Return))
  model.adopt(rest + [mirror])
  try await search.settle { search.results.rows.first?.title == "Zeta API Mirror" }
  #expect(search.opened.addresses.isEmpty)
  #expect(search.results.rows.map(\.title) == ["Zeta API Mirror"] && search.editor.string == "zeta api")
  try #require(search.key(kVK_Return))
  #expect(search.opened.addresses.map(\.0.absoluteString) == ["https://mirror.example.invalid/"])

  // An unrelated change during a pending Return keeps the original target.
  try search.showWithoutTakingFocus()
  search.replace("zeta docs")
  try #require(search.key(kVK_Return))
  model.adopt(original + [BookmarkFixture.entry("Unrelated", "https://unrelated.example.invalid/")])
  try await search.settle { !search.launcher.visible }
  #expect(search.opened.addresses.count == 2)
  #expect(search.opened.addresses.last?.0.absoluteString == "https://docs.example.invalid/guide")

  // A visible row whose bookmark was removed meanwhile opens nothing.
  try search.showWithoutTakingFocus()
  model.adopt(original)
  search.replace("zeta api")
  try await search.settle { search.results.rows.count == 1 }
  let stale = try #require(search.results.current)
  model.adopt(rest)
  try await search.settle { search.results.rows.isEmpty }
  search.results.activate(stale, at: 0)
  #expect(search.opened.addresses.count == 2 && search.results.current == nil)

  // The selection follows a surviving bookmark and never revives a removed one.
  model.adopt(original)
  search.replace("zeta")
  try await search.settle { search.results.rows.count == 4 }
  try #require(search.key(kVK_DownArrow) && search.key(kVK_DownArrow))
  #expect(search.results.current?.title == "Zeta API" && search.results.selection.index == 2)
  // Renamed in place, it stays selected even when its new rank moves it down a row.
  let renamed = BookmarkFixture.entry("Zeta API v2", api.bookmark.url.absoluteString)
  model.adopt(rest + [renamed])
  try await search.settle { search.results.current?.title == "Zeta API v2" }
  #expect(search.results.rows.map(\.title) == ["Zeta Notes", "Zeta Website", "Zeta Docs", "Zeta API v2"])
  #expect(search.results.selection.index == 3)
  try #require(search.key(kVK_Return))
  #expect(search.opened.addresses.count == 3)
  #expect(search.opened.addresses.last?.0.absoluteString == api.bookmark.url.absoluteString)

  // The action menu follows a new title and closes when its bookmark is removed.
  try search.showWithoutTakingFocus()
  search.replace("zeta api v2")
  try await search.settle { search.results.rows.count == 1 }
  try #require(search.key(kVK_ANSI_K, flags: .command) && search.results.actionMode)
  model.adopt(rest + [BookmarkFixture.entry("Zeta API v3", api.bookmark.url.absoluteString)])
  try await search.settle { search.results.targetTitle == "Zeta API v3" }
  #expect(search.results.actionMode && search.results.rows.map(\.title).count == 4)
  model.adopt(rest)
  try await search.settle { !search.results.actionMode }
  #expect(search.editor.string == "zeta api v2" && search.results.rows.isEmpty)
  #expect(search.opened.addresses.count == 3)
}

@Test @MainActor func bookmarkPreferenceRoundTrip() async throws {
  let suite = "Flit.Test." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  // A user who chose that every launch reads; one never told waits (BookmarkUnchosenTests).
  defaults.set(false, forKey: Bookmarks.onDemandKey)
  let model = Bookmarks(defaults: defaults, root: root)
  #expect(!model.enabled && model.statusText == Strings.bookmarksOff)
  model.setEnabled(false)
  #expect(defaults.object(forKey: Bookmarks.key) == nil)
  model.setEnabled(true)
  model.start()
  model.start()
  for _ in 0..<300 where model.status == .loading || model.status == .off {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(Bookmarks(defaults: defaults, root: root).enabled)
  #expect(model.status == .missing && model.index.isEmpty)
}

@Test @MainActor func bookmarkMissingUntilAccountCopyAppears() async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try FileManager.default.removeItem(at: search.root)
  search.bookmarks.missingRetry = .milliseconds(150)
  search.bookmarks.setEnabled(true)
  try await search.waitForIndex { search.bookmarks.status == .missing }
  // Chrome installed later with the bookmarks already in the account: there is no local
  // file, and the periodic look finds the account copy by itself.
  try FileManager.default.createDirectory(
    at: search.root.appending(path: "Default"), withIntermediateDirectories: true)
  try BookmarkFixture.account.write(to: search.root.appending(path: "Default/AccountBookmarks"))
  try await search.waitForIndex { search.bookmarks.index.entries.count == 4 }
  #expect(search.bookmarks.status == .indexed(count: 4, profiles: 1, partial: false, truncated: false))
  #expect(search.bookmarks.statusText == Strings.bookmarksReady(4, 1))
}

/// The packaged smoke check against the test build. Set FLIT_TEST_BOOKMARK_PREVIEW to run
/// it and FLIT_BOOKMARK_PREVIEW for the launcher and settings images.
@Test @MainActor func bookmarkPreviews() async throws {
  guard ProcessInfo.processInfo.environment["FLIT_TEST_BOOKMARK_PREVIEW"] == "1" else { return }
  try await Launcher.checkBookmarks()
}
