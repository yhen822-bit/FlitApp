import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A synthetic Chrome directory with fictional bookmarks, shared by the tests and the
/// packaged `--check-bookmarks` smoke check. No real profile is ever read.
enum BookmarkFixture {
  static func folder(_ name: String, _ children: [Any]) -> [String: Any] {
    [
      "children": children, "date_added": "13300000000000000", "date_modified": "13300000000000000",
      "guid": UUID().uuidString, "id": "0", "name": name, "type": "folder",
    ]
  }

  static func page(_ name: String, _ url: String) -> [String: Any] {
    [
      "date_added": "13300000000000000", "guid": UUID().uuidString, "id": "5", "name": name,
      "type": "url", "url": url,
    ]
  }

  static func file(_ roots: [String: Any]) -> Data {
    let object: [String: Any] = ["checksum": "fixture", "roots": roots, "version": 1]
    return try! JSONSerialization.data(withJSONObject: object)
  }

  /// The complete reading of the `Default` profile: five on the bar and one elsewhere.
  static var standard: Data {
    file([
      "bookmark_bar": folder(
        "Bookmarks bar",
        [
          page("Zeta Docs", "https://docs.example.invalid/guide"),
          page("Example Harbour", "http://www.example.invalid/harbour"),
          page("微信开放平台", "https://open.example.invalid/connect"),
          folder(
            "Nested",
            [
              page("Zeta API", "https://api.example.invalid/v2/reference?lang=zh"),
              page("", "https://blank.example.invalid/title"),
            ]),
        ]),
      "other": folder("Other", [page("Orphan", "https://orphan.example.invalid/")]),
      "synced": folder("Mobile", [page("Skipped", "chrome://flags/")]),
      "sync_metadata": "not a folder",
    ])
  }

  /// What Chrome writes instead once a profile keeps its bookmarks in the account: one
  /// new page on the bar, one address that the local file already holds under another
  /// name, a nested page and a page that is not a web address.
  static let account: Data = file([
    "bookmark_bar": folder(
      "Bookmarks bar",
      [
        page("Account Ledger", "https://ledger.example.invalid/2026"),
        page("Guide Mirror", "https://docs.example.invalid/guide"),
        folder("Nested", [page("Account API", "https://api.example.invalid/account/v3")]),
      ]),
    "other": folder("Other", [page("微信支付", "https://pay.example.invalid/wallet")]),
    "synced": folder("Mobile", [page("Skipped Too", "chrome://bookmarks")]),
    "sync_metadata": "not a folder",
  ])

  /// Adds the account copy next to the local file of `Default` and leaves `Profile 1`
  /// with nothing but an account file.
  static func writeAccount(to root: URL) throws {
    try account.write(to: root.appending(path: "Default/AccountBookmarks"))
    try FileManager.default.removeItem(at: root.appending(path: "Profile 1/Bookmarks"))
    try file([
      "bookmark_bar": folder("Bar", [page("Profile Account", "https://profile.example.invalid/")]),
    ]).write(to: root.appending(path: "Profile 1/AccountBookmarks"))
  }

  /// `Default` holds the bar and `Profile 1` repeats one address under another name.
  static func write(to root: URL) throws {
    for profile in ["Default", "Profile 1", "Guest Profile"] {
      try FileManager.default.createDirectory(
        at: root.appending(path: profile), withIntermediateDirectories: true)
    }
    try standard.write(to: root.appending(path: "Default/Bookmarks"))
    try file([
      "bookmark_bar": folder("Bookmarks bar", [page("Zeta Guide", "https://docs.example.invalid/guide")]),
      "other": folder("Other", [page("javascript", "javascript:alert(1)")]),
    ]).write(to: root.appending(path: "Profile 1/Bookmarks"))
    // Guest profiles and other files are never read.
    try file(["bookmark_bar": folder("Bar", [page("Guest", "https://guest.example.invalid/")])])
      .write(to: root.appending(path: "Guest Profile/Bookmarks"))
    try Data("not json".utf8).write(to: root.appending(path: "Default/Preferences"))
  }

  /// A profile holding these pages directly on the bookmarks bar.
  static func bar(_ pages: [[String: Any]]) -> Data {
    file(["bookmark_bar": folder("Bookmarks bar", pages)])
  }

  /// Chrome saves by writing a new file and renaming it over the old one.
  static func replace(_ data: Data, at url: URL) throws {
    let temporary = url.deletingLastPathComponent().appending(path: "Bookmarks.tmp")
    try data.write(to: temporary)
    _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
  }

  static func library(_ count: Int) -> Data {
    var pages: [[String: Any]] = []
    for i in 0..<count {
      pages.append(
        page(
          "Fixture Document \(i)",
          "https://docs\(i % 97).example.invalid/library/\(i)/chapter-\(i % 13)"))
    }
    return file(["bookmark_bar": folder("Bar", pages)])
  }

  static func entry(_ name: String, _ address: String) -> BookmarkIndex.Entry {
    let bookmark = Bookmark(name: name, address: address)!
    return .init(bookmark: bookmark, terms: bookmark.matchingTerms)
  }
}

extension Launcher {
  /// Drives the packaged app's own panel over the synthetic directory. Browsers are
  /// never started: the model reports the address and the chosen application instead.
  static func checkBookmarks() async throws {
    guard Preferences.testSuite != nil else { throw HistoryError.removed }
    _ = NSApplication.shared
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? manager.removeItem(at: root) }
    try BookmarkFixture.write(to: root)
    let suite = "Flit.Test." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suite) else { throw HistoryError.removed }
    defer { defaults.removePersistentDomain(forName: suite) }
    let browser = Bundle.main.bundleURL
    let state = AppState()
    let model = Bookmarks(defaults: defaults, root: root)
    let opened = Opened()
    model.deliver = { [opened] in opened.list.append(($0, $1)) }
    model.installed = { _ in browser }
    state.bookmarks = model
    var link = Quicklink()
    link.name = "Zeta Website"
    link.link = "https://example.invalid/"
    state.links.items = [link]
    state.catalog.apps = [
      IndexedApp(
        id: "example.zeta", name: "Zeta Notes", version: "1", url: browser, terms: ["zeta notes"])
    ]
    let launcher = Launcher(state: state)
    let search = launcher.search
    let results = launcher.results
    func settle(_ ready: @escaping @MainActor () -> Bool) async throws {
      for _ in 0..<300 {
        try await Task.sleep(for: .milliseconds(20))
        if ready() { return }
      }
      throw HistoryError.removed
    }
    func type(_ text: String, count: Int) async throws {
      search.stringValue = text
      launcher.update()
      let revision = results.scrollRevision
      try await settle { results.scrollRevision != revision && results.rows.count == count }
    }
    func key(_ code: Int, flags: NSEvent.ModifierFlags = []) throws {
      guard
        launcher.handle(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: search.window!.windowNumber, context: nil, characters: "",
            charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!)
      else { throw HistoryError.removed }
    }
    let api = "https://api.example.invalid/v2/reference?lang=zh"
    let docs = "https://docs.example.invalid/guide"

    launcher.toggle()
    try await type("zeta", count: 2)
    precondition(results.rows.map(\.title) == ["Zeta Notes", "Zeta Website"] && model.index.isEmpty)
    model.setEnabled(true)
    try await settle { model.index.entries.count == 6 }
    precondition(model.statusText == Strings.bookmarksReady(6, 2))
    // Applications and quicklinks stay ahead of prefix matches from Chrome.
    try await type("zeta", count: 4)
    precondition(
      results.rows.map(\.title) == ["Zeta Notes", "Zeta Website", "Zeta API", "Zeta Docs"])
    precondition(results.rows.map(\.group) == [Strings.apps, Strings.links, Strings.chromeBookmarks, Strings.chromeBookmarks])
    precondition(results.rows.last?.subtitle == "docs.example.invalid" && results.rows.last?.site == nil)
    search.stringValue = ""
    launcher.update()
    precondition(!results.rows.contains { $0.group == Strings.chromeBookmarks })
    search.stringValue = "zeta"
    launcher.update()
    try await settle { results.rows.count == 4 }

    if let dir = ProcessInfo.processInfo.environment["FLIT_BOOKMARK_PREVIEW"] {
      let output = URL(fileURLWithPath: dir, isDirectory: true)
      try manager.createDirectory(at: output, withIntermediateDirectories: true)
      try await launcher.writePreview(to: output.appending(path: "launcher-bookmarks.png"), dark: false)
      try await launcher.writePreview(to: output.appending(path: "launcher-bookmarks-dark.png"), dark: true)
      for dark in [false, true] {
        let window = NSWindow(
          contentRect: CGRect(x: 0, y: 0, width: 812, height: 636), styleMask: .borderless,
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        state.settingsPage = .launcher
        let view = NSHostingView(rootView: SettingsView(state: state).defaultAppStorage(defaults))
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(
          to: output.appending(path: dark ? "settings-bookmarks-dark.png" : "settings-bookmarks.png"))
        window.close()
      }
    }

    // Return prefers Chrome; the menu action for the default browser does not.
    // The application and the quicklink sit above the bookmarks.
    try key(kVK_DownArrow)
    precondition(results.current?.title == "Zeta Website")
    try key(kVK_DownArrow)
    precondition(results.current?.title == "Zeta API")
    try key(kVK_Return)
    precondition(!launcher.visible && opened.list.count == 1)
    precondition(opened.list[0].0.absoluteString == api && opened.list[0].1 == browser)
    launcher.toggle()
    try await type("zeta api", count: 1)
    try key(kVK_ANSI_K, flags: .command)
    precondition(results.actionMode && results.targetTitle == "Zeta API")
    precondition(results.rows.map(\.title) == [
      Strings.bookmarkOpenChrome, Strings.bookmarkOpenBrowser, Strings.bookmarkCopyLink,
      Strings.bookmarkCopyName,
    ])
    search.stringValue = "browser"
    launcher.update()
    precondition(results.rows.map(\.title) == [Strings.bookmarkOpenBrowser])
    try key(kVK_Return)
    precondition(opened.list.count == 2 && opened.list[1].0.absoluteString == api && opened.list[1].1 == nil)
    launcher.hide()

    // Return pressed before the search lands must not follow a bookmark that moved.
    launcher.toggle()
    let original = model.index.entries
    let removed = original.first { $0.bookmark.title == "Zeta API" }!
    search.stringValue = "zeta api"
    launcher.update()
    try key(kVK_Return)
    model.adopt(original.filter { $0.bookmark != removed.bookmark })
    try await settle { results.rows.isEmpty }
    precondition(opened.list.count == 2 && results.rows.isEmpty && search.stringValue == "zeta api")
    model.adopt(original)
    try await settle { results.rows.count == 1 }
    let stale = results.current!
    model.adopt(original.filter { $0.bookmark != removed.bookmark })
    try await settle { results.rows.isEmpty }
    results.activate(stale, at: 0)
    precondition(opened.list.count == 2)
    search.stringValue = "zeta docs"
    launcher.update()
    try key(kVK_Return)
    model.adopt(original + [BookmarkFixture.entry("Unrelated", "https://unrelated.example.invalid/")])
    try await settle { !launcher.visible }
    precondition(opened.list.count == 3 && opened.list[2].0.absoluteString == docs)

    // A profile may keep its bookmarks in the account copy only. Both kinds are merged,
    // a name saved in either file finds the row and a damaged copy keeps its last reading.
    try BookmarkFixture.writeAccount(to: root)
    try await settle { model.index.entries.count == 10 }
    precondition(model.statusText == Strings.bookmarksReady(10, 2))
    launcher.toggle()
    try await type("guide mirror", count: 1)
    precondition(
      results.rows.map(\.title) == ["Zeta Docs"] && results.rows.first?.subtitle == "docs.example.invalid")
    try await type("wxzf", count: 1)
    precondition(results.rows.map(\.title) == ["微信支付"])
    try Data("{half".utf8).write(to: root.appending(path: "Default/AccountBookmarks"))
    try await settle { model.statusText.contains(Strings.bookmarksPartial) }
    precondition(model.index.entries.count == 10)
    launcher.hide()

    // Switching off empties the index, the list and the stored preference.
    launcher.toggle()
    model.setEnabled(false)
    try await type("zeta", count: 2)
    precondition(
      !model.enabled && model.index.isEmpty && model.status == .off && !defaults.bool(forKey: Bookmarks.key))
    launcher.hide()
    print("PASS: Chrome bookmarks index, ranking, Return in Chrome, action menu, stale rows, account copy and opt-out")
  }
}

private final class Opened {
  var list: [(URL, URL?)] = []
}
