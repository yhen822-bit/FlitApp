import AppKit
import Carbon.HIToolbox
import ImageIO
import SQLite3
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

  static func entry(_ name: String, _ address: String, profiles: [String] = []) -> BookmarkIndex.Entry {
    let bookmark = Bookmark(name: name, address: address)!
    return .init(bookmark: bookmark, terms: bookmark.matchingTerms, profiles: profiles)
  }

  /// One icon of a synthetic favicon store: the page it was saved for, the kind of
  /// icon and the pictures Chrome holds for it with the side each row declares.
  struct Icon {
    let page: String
    var type = 1
    var pictures: [(png: Data, side: Int)]

    init(_ page: String, type: Int = 1, png: Data, side: Int? = nil) {
      self.page = page
      self.type = type
      self.pictures = [(png, side ?? BookmarkFixture.side(png))]
    }

    init(_ page: String, type: Int = 1, pictures: [(png: Data, side: Int)]) {
      self.page = page
      self.type = type
      self.pictures = pictures
    }
  }

  /// Chrome saves every icon as a small PNG. Solid colours tell the fixture icons apart.
  static func tile(_ red: Int, _ green: Int, _ blue: Int, side: Int = 32) -> Data {
    let context = try! ShotImage.bitmap(side, side)
    context.setFillColor(
      red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    return NSBitmapImageRep(cgImage: context.makeImage()!)
      .representation(using: .png, properties: [:])!
  }

  static func side(_ png: Data) -> Int {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil),
      let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = header[kCGImagePropertyPixelWidth] as? Int
    else { return 0 }
    return width
  }

  /// The fixture colour of a picture's middle pixel, when it is one.
  static func color(_ image: CGImage) -> Ink? {
    let context = try! ShotImage.bitmap(1, 1)
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let pixel = context.data!.assumingMemoryBound(to: UInt8.self)
    return ink(red: Int(pixel[0]), green: Int(pixel[1]), blue: Int(pixel[2]))
  }

  private static func ink(red: Int, green: Int, blue: Int) -> Ink? {
    Ink.allCases.first { ink in
      abs(red - (ink.rawValue >> 16 & 255)) <= 3 && abs(green - (ink.rawValue >> 8 & 255)) <= 3
        && abs(blue - (ink.rawValue & 255)) <= 3
    }
  }

  /// The fixture colours met down the middle of the launcher's icon column, top to bottom.
  /// The column starts at the list inset plus the row padding, and every icon is centred
  /// in the 34-point slot. The pixels are read as stored and the reference colours are
  /// taken into the bitmap's own colour space, so a display profile shifts neither.
  static func iconColumn(_ bitmap: NSBitmapImageRep, scale: Double) -> [Ink] {
    let x = Int((PanelMetrics.inset + 12 + 17) * scale)
    guard bitmap.bitsPerSample == 8, let data = bitmap.bitmapData else { return [] }
    let space = bitmap.colorSpace
    let first = bitmap.bitmapFormat.contains(.alphaFirst) ? 1 : 0
    let width = bitmap.bitsPerPixel / 8
    let references: [([Int], Ink)] = Ink.allCases.map { ink in
      let color = NSColor(
        srgbRed: CGFloat(ink.rawValue >> 16 & 255) / 255, green: CGFloat(ink.rawValue >> 8 & 255) / 255,
        blue: CGFloat(ink.rawValue & 255) / 255, alpha: 1
      ).usingColorSpace(space) ?? NSColor.black
      return ([color.redComponent, color.greenComponent, color.blueComponent].map {
        Int(($0 * 255).rounded())
      }, ink)
    }
    var runs: [Ink] = []
    var current: Ink?
    for y in 0..<bitmap.pixelsHigh {
      let pixel = data + y * bitmap.bytesPerRow + x * width + first
      let (red, green, blue) = (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
      let ink = references.first { reference, _ in
        abs(red - reference[0]) <= 6 && abs(green - reference[1]) <= 6 && abs(blue - reference[2]) <= 6
      }?.1
      if ink != current {
        if let ink { runs.append(ink) }
        current = ink
      }
    }
    return runs
  }

  /// Solid colours that tell the fixture icons apart.
  enum Ink: Int, CaseIterable {
    case red = 0xDC2626, green = 0x16A34A, blue = 0x2563EB, purple = 0x9333EA, yellow = 0xFACC15
    case cyan = 0x06B6D4, orange = 0xF97316, pink = 0xEC4899, grey = 0x64748B

    var png: Data { png(side: 32) }

    func png(side: Int) -> Data {
      tile(rawValue >> 16 & 255, rawValue >> 8 & 255, rawValue & 255, side: side)
    }
  }

  /// A favicon store in Chrome's own layout: `icon_mapping` from a page address to an
  /// icon, `favicons` for the icon's address and kind, `favicon_bitmaps` for its pictures.
  /// `journal` is SQLite's journal mode, `WAL` for a store that keeps a write-ahead log.
  static func favicons(_ icons: [Icon], journal: String = "DELETE") -> Data {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    var db: OpaquePointer?
    guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
      sqlite3_close(db)
      preconditionFailure("No fixture database")
    }
    func run(_ sql: String) {
      precondition(
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }
    run("""
      CREATE TABLE meta(key LONGVARCHAR PRIMARY KEY, value LONGVARCHAR);
      CREATE TABLE favicons(id INTEGER PRIMARY KEY, url LONGVARCHAR NOT NULL, icon_type INTEGER NOT NULL);
      CREATE TABLE favicon_bitmaps(id INTEGER PRIMARY KEY, icon_id INTEGER NOT NULL,
        last_updated INTEGER NOT NULL DEFAULT 0, image_data BLOB,
        width INTEGER NOT NULL DEFAULT 0, height INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE icon_mapping(id INTEGER PRIMARY KEY, page_url LONGVARCHAR NOT NULL, icon_id INTEGER NOT NULL);
      CREATE INDEX icon_mapping_page_url_idx ON icon_mapping(page_url);
      CREATE INDEX favicons_url ON favicons(url);
      """)
    run("PRAGMA journal_mode=\(journal)")
    enum Value {
      case text(String), blob(Data), int(Int64)
    }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    func insert(_ sql: String, _ values: Value...) {
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
        preconditionFailure(String(cString: sqlite3_errmsg(db)))
      }
      defer { sqlite3_finalize(statement) }
      for (index, value) in values.enumerated() {
        let at = Int32(index + 1)
        let code: Int32
        switch value {
        case .text(let text): code = sqlite3_bind_text(statement, at, text, Int32(text.utf8.count), transient)
        case .blob(let data):
          code = data.withUnsafeBytes {
            sqlite3_bind_blob(statement, at, $0.baseAddress, Int32(data.count), transient)
          }
        case .int(let number): code = sqlite3_bind_int64(statement, at, number)
        }
        precondition(code == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
      }
      precondition(sqlite3_step(statement) == SQLITE_DONE, String(cString: sqlite3_errmsg(db)))
    }
    for (index, icon) in icons.enumerated() {
      let id = Int64(index + 1)
      insert(
        "INSERT INTO favicons(id, url, icon_type) VALUES(?1, ?2, ?3)", .int(id),
        .text("https://icons.example.invalid/\(index).png"), .int(Int64(icon.type)))
      for picture in icon.pictures {
        insert(
          "INSERT INTO favicon_bitmaps(icon_id, image_data, width, height) VALUES(?1, ?2, ?3, ?3)",
          .int(id), .blob(picture.png), .int(Int64(picture.side)))
      }
      insert("INSERT INTO icon_mapping(page_url, icon_id) VALUES(?1, ?2)", .text(icon.page), .int(id))
    }
    sqlite3_close(db)
    return try! Data(contentsOf: url)
  }

  /// A history store with a sentinel row. It sits beside the favicon stores to show
  /// that nothing but `Favicons` is ever opened.
  static func history() -> Data {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let db = try! Connection(url.path)
    try! db.execute("CREATE TABLE urls (url LONGVARCHAR)")
    try! db.execute("INSERT INTO urls VALUES('https://history.example.invalid/never-read')")
    return try! Data(contentsOf: url)
  }

  static let docs = "https://docs.example.invalid/guide"

  /// Synthetic favicon stores beside the standard bookmark files. `Default` answers the
  /// docs page itself and the front page of the API host; `Profile 1` keeps another icon
  /// for the same docs page, which shows which profile answers first. A touch icon, a
  /// broken picture and icons of similar hosts answer nothing.
  static func writeFavicons(to root: URL) throws {
    try favicons([
      Icon(docs, pictures: [(Ink.red.png, side: 16), (Ink.red.png, side: 32)]),
      Icon("https://api.example.invalid/", png: Ink.green.png),
      Icon("http://www.example.invalid/harbour", type: 4, png: Ink.purple.png),
      Icon("https://orphan.example.invalid/", png: Ink.grey.png),
      Icon("https://open.example.invalid/connect", type: 2, png: Ink.yellow.png),
      Icon("https://blank.example.invalid/title", png: Data("not an image".utf8)),
      Icon("https://blank.example.invalid.evil.invalid/title", png: Ink.cyan.png),
      Icon("https://example.invalid/", png: Ink.orange.png),
    ]).write(to: root.appending(path: "Default/Favicons"))
    try favicons([Icon(docs, png: Ink.blue.png)]).write(to: root.appending(path: "Profile 1/Favicons"))
    try favicons([Icon("https://guest.example.invalid/", png: Ink.pink.png)]).write(
      to: root.appending(path: "Guest Profile/Favicons"))
    for profile in ["Default", "Profile 1", "Guest Profile"] {
      try history().write(to: root.appending(path: profile + "/History"))
    }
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
    try BookmarkFixture.writeFavicons(to: root)
    let suite = "Flit.Test." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suite) else { throw HistoryError.removed }
    defer { defaults.removePersistentDomain(forName: suite) }
    // A user who chose that every launch reads: the check follows the reading of a launch.
    defaults.set(false, forKey: Bookmarks.onDemandKey)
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

    // Site icons come from the favicon stores of the profiles that save each bookmark,
    // and only the rows on screen ask. Each row shows its own picture or the bookmark tile.
    let icons = model.icons
    func column() async throws -> [BookmarkFixture.Ink] {
      let render = try await launcher.renderPreview(dark: false)
      // The exact picture the column is read from, for whoever reviews the run.
      if let dir = ProcessInfo.processInfo.environment["FLIT_BOOKMARK_PREVIEW"] {
        try render.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: dir, isDirectory: true).appending(path: "launcher-icons-check.png"))
      }
      return BookmarkFixture.iconColumn(render, scale: search.window!.backingScaleFactor)
    }
    func picture(_ title: String) -> BookmarkFixture.Ink? {
      results.rows.first { $0.title == title }.flatMap { icons.image(for: $0.id) }
        .flatMap(BookmarkFixture.color)
    }
    try await settle { icons.pending == 0 && picture("Zeta API") != nil && picture("Zeta Docs") != nil }
    precondition(
      results.rows.filter { icons.image(for: $0.id) != nil }.map(\.title) == ["Zeta API", "Zeta Docs"],
      "Only bookmark rows carry a site icon")
    // The address saved in both profiles takes Default's picture; the API host lends its
    // front page to a page that was never visited.
    precondition(picture("Zeta API") == .green && picture("Zeta Docs") == .red)
    // Down the icon column of the panel as drawn: each picture sits on its own row.
    let zeta = try await column()
    precondition(zeta == [.green, .red], "Icon column for zeta: \(zeta)")

    // Typing quickly replaces the list while earlier rows are still asking. A row that
    // leaves before its answer arrives keeps nothing, and comes back with its own.
    for text in ["z", "ze", "zet", "har", "harbour", "orph", "api", "docs", "orph", "harbour", "orph"] {
      search.stringValue = text
      launcher.update()
    }
    try await type("orph", count: 1)
    try await settle { icons.pending == 0 && picture("Orphan") != nil }
    precondition(picture("Orphan") == .grey)
    let orphan = try await column()
    precondition(orphan == [.grey], "Icon column for orph: \(orphan)")
    try await type("harbour", count: 1)
    try await settle { icons.pending == 0 && picture("Example Harbour") != nil }
    precondition(picture("Example Harbour") == .purple)
    let harbour = try await column()
    precondition(harbour == [.purple], "Icon column for harbour: \(harbour)")
    try await type("connect", count: 1)
    try await settle { icons.pending == 0 }
    // A touch icon, a broken picture and similar hosts answer nothing.
    precondition(results.rows.first?.title == "微信开放平台" && picture("微信开放平台") == nil)
    let tile = try await column()
    precondition(tile.isEmpty, "Icon column for connect: \(tile)")
    try await type("zeta", count: 4)
    try await settle { icons.pending == 0 && picture("Zeta API") != nil && picture("Zeta Docs") != nil }
    let again = try await column()
    precondition(again == [.green, .red], "Icon column after fast typing: \(again)")
    print(
      "Icons drawn down the list: zeta \(zeta), orph \(orphan), harbour \(harbour), connect \(tile), after fast typing \(again)"
    )

    if let dir = ProcessInfo.processInfo.environment["FLIT_BOOKMARK_PREVIEW"] {
      let output = URL(fileURLWithPath: dir, isDirectory: true)
      try manager.createDirectory(at: output, withIntermediateDirectories: true)
      try await launcher.writePreview(to: output.appending(path: "launcher-bookmarks.png"), dark: false)
      try await launcher.writePreview(to: output.appending(path: "launcher-bookmarks-dark.png"), dark: true)
      // The site icons beside their rows, light and dark: one host under every kind of answer.
      let revision = results.scrollRevision
      search.stringValue = "invalid"
      launcher.update()
      try await settle {
        results.scrollRevision != revision && icons.pending == 0 && picture("Orphan") != nil
          && picture("Example Harbour") != nil
      }
      print("Icon preview rows: \(results.rows.map(\.title))")
      try await launcher.writePreview(to: output.appending(path: "launcher-favicons.png"), dark: false)
      try await launcher.writePreview(to: output.appending(path: "launcher-favicons-dark.png"), dark: true)
      try await type("zeta", count: 4)
      try await settle { icons.pending == 0 && picture("Zeta API") != nil }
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
    // The icons leave with the index and nothing is drawn in their place.
    try await settle { icons.pending == 0 }
    precondition(icons.images.isEmpty && results.rows.allSatisfy { icons.request(for: $0.id) == nil })
    let cleared = try await column()
    precondition(cleared.isEmpty, "Icon column after opt-out: \(cleared)")
    // On again, the same rows find their pictures anew.
    model.setEnabled(true)
    try await type("zeta", count: 4)
    try await settle { icons.pending == 0 && picture("Zeta API") != nil && picture("Zeta Docs") != nil }
    let restored = try await column()
    precondition(restored == [.green, .red], "Icon column after opting in: \(restored)")
    launcher.hide()
    print("PASS: Chrome bookmarks index, ranking, Return in Chrome, action menu, stale rows, account copy, site icons and opt-out")
  }
}

private final class Opened {
  var list: [(URL, URL?)] = []
}
