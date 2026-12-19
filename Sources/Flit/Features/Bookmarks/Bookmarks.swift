import AppKit
import Foundation

enum BookmarkAction: Int, CaseIterable {
  case open, browser, copyURL, copyName

  func row(installed: Bool) -> ResultRow {
    let symbols = ["arrow.up.right", "globe", "link", "character"]
    let titles = [
      installed ? Strings.bookmarkOpenChrome : Strings.openItem, Strings.bookmarkOpenBrowser,
      Strings.bookmarkCopyLink, Strings.bookmarkCopyName,
    ]
    return ResultRow(
      id: String(rawValue), title: titles[rawValue], subtitle: String(describing: self),
      symbol: symbols[rawValue], group: Strings.actions)
  }
}

@MainActor @Observable
final class Bookmarks {
  enum Status: Equatable {
    case off, loading, missing, unreadable
    case indexed(count: Int, profiles: Int, partial: Bool, truncated: Bool)
  }

  static let key = "chromeBookmarks"
  static let browser = "com.google.Chrome"

  /// Tests and previews always start from an empty directory, never the user's profile.
  static var local: URL {
    Preferences.testSuite == nil
      ? FileManager.default.homeDirectoryForCurrentUser.appending(
        path: "Library/Application Support/Google/Chrome")
      : FileManager.default.temporaryDirectory.appending(
        path: "Flit.Test.Chrome." + UUID().uuidString)
  }

  private let defaults: UserDefaults
  private let root: URL
  private let source = BookmarkSource()
  private let watcher = BookmarkWatcher()
  private(set) var index = BookmarkIndex()
  private(set) var status = Status.off
  private(set) var enabled: Bool
  /// The site icons of the rows, read from the stores of the profiles that save them.
  let icons: BookmarkIcons
  var changed: (() -> Void)?
  // Checks and previews receive the address instead of starting a browser.
  var deliver: ((URL, URL?) -> Void)?
  var installed: (String) -> URL? = {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
  } {
    didSet { lookedUp = false }
  }
  /// How often to look again while Chrome has no bookmarks to watch.
  var missingRetry: Duration = .seconds(60)
  private var lookedUp = false
  private var application: URL?
  private var revision = 0
  private var running = false
  private var requested = false
  private var poll: Task<Void, Never>?

  init(
    defaults: UserDefaults = Preferences.current,
    root: URL = Bookmarks.local,
    connect: @escaping @Sendable (URL) throws -> Connection = Connection.forReading
  ) {
    self.defaults = defaults
    self.root = root
    enabled = defaults.bool(forKey: Self.key)
    icons = BookmarkIcons(root: root, connect: connect)
    icons.bookmarks = self
  }

  /// Launch Services answers once per session; typing in the action menu never asks it.
  var chrome: URL? {
    if !lookedUp {
      application = installed(Self.browser)
      lookedUp = true
    }
    return application
  }

  var chromeInstalled: Bool { chrome != nil }

  /// In-memory rows for previews. Files always go through `refresh`.
  func adopt(_ entries: [BookmarkIndex.Entry]) {
    index = BookmarkIndex(entries)
    status = .indexed(
      count: index.entries.count, profiles: 1, partial: false, truncated: false)
    changed?()
  }

  func start() {
    guard enabled else { return }
    Task { await refresh() }
  }

  func setEnabled(_ value: Bool) {
    guard value != enabled else { return }
    enabled = value
    defaults.set(value, forKey: Self.key)
    guard value else {
      clear()
      return
    }
    Task { await refresh() }
  }

  private func clear() {
    revision += 1
    requested = false
    poll?.cancel()
    index = BookmarkIndex()
    status = .off
    // The icons belong to the index: they leave with it and loads in flight are abandoned.
    icons.clear()
    let watcher = watcher
    Task { await watcher.stop() }
    changed?()
  }

  /// Reads off the main actor and publishes only a changed index.
  func refresh() async {
    guard enabled else { return }
    if running {
      requested = true
      return
    }
    running = true
    let token = revision
    if index.isEmpty { status = .loading }
    defer { running = false }
    repeat {
      requested = false
      let snapshot = await source.read(root: root)
      guard token == revision, enabled else {
        resumeAfterSupersededRun()
        return
      }
      await watcher.watch([root] + snapshot.profiles + snapshot.files) { [weak self] in
        Task { @MainActor in await self?.refresh() }
      }
      // After switching off the files are unchanged but the index is gone: rebuild it.
      if snapshot.unchanged, !index.isEmpty {
        pollUnlessFound()
        continue
      }
      // Merging and preparing thousands of rows never happens on the main actor.
      let built = await Task.detached(priority: .utility) {
        BookmarkIndex(snapshot.entries)
      }.value
      guard token == revision, enabled else {
        resumeAfterSupersededRun()
        return
      }
      let previous = index
      index = built
      status = Self.status(for: snapshot, listed: index.entries.count)
      if index != previous { changed?() }
      pollUnlessFound()
    } while requested && enabled
  }

  /// Switching off and on again supersedes a reading in flight. A request that arrived
  /// meanwhile belongs to the new run, which starts once this one has fully returned.
  private func resumeAfterSupersededRun() {
    if enabled { Task { await refresh() } }
  }

  private static func status(for snapshot: BookmarkSource.Snapshot, listed: Int) -> Status {
    if snapshot.covered == 0 { return .missing }
    if snapshot.entries.isEmpty && snapshot.failed == snapshot.found { return .unreadable }
    return .indexed(
      count: listed, profiles: snapshot.covered,
      partial: snapshot.failed > 0, truncated: snapshot.truncated)
  }

  var statusText: String {
    switch status {
    case .off: return Strings.bookmarksOff
    case .loading: return Strings.bookmarksLoading
    case .missing: return Strings.bookmarksMissing
    case .unreadable: return Strings.bookmarksUnreadable
    case .indexed(let count, let profiles, let partial, let truncated):
      var text = Strings.bookmarksReady(count, profiles)
      if partial { text += " · " + Strings.bookmarksPartial }
      if truncated { text += " · " + Strings.bookmarksTruncated }
      return text
    }
  }

  /// Nothing to watch while Chrome is absent; look again later without keeping the user waiting.
  private func pollUnlessFound() {
    poll?.cancel()
    guard enabled, status == .missing else { return }
    poll = Task { [weak self] in
      try? await Task.sleep(for: self?.missingRetry ?? .seconds(60))
      guard !Task.isCancelled, let self, self.enabled else { return }
      await self.refresh()
    }
  }

  func open(_ bookmark: Bookmark, inChrome: Bool) {
    // Checked again here so that no other scheme can leave Flit through a stale row.
    guard let url = Bookmark.address(bookmark.url.absoluteString) else {
      Dialog.message(Strings.openLinkFailed)
      return
    }
    let application = inChrome ? chrome : nil
    if let deliver {
      deliver(url, application)
      return
    }
    let workspace = NSWorkspace.shared
    if let application {
      Task {
        do {
          _ = try await workspace.open(
            [url], withApplicationAt: application, configuration: .init())
        } catch { Dialog.message(Strings.openLinkFailed) }
      }
    } else if workspace.urlForApplication(toOpen: url) == nil || !workspace.open(url) {
      Dialog.message(Strings.openLinkFailed)
    }
  }

  func perform(_ action: BookmarkAction, bookmark: Bookmark) {
    switch action {
    case .copyName: Board.copy(bookmark.title)
    case .copyURL: Board.copy(bookmark.url.absoluteString)
    case .open, .browser: break
    }
  }
}
