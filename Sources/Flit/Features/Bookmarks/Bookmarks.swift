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
      symbol: symbols[rawValue], group: Strings.actions, alias: self == .copyURL ? "⌘↵" : nil)
  }
}

@MainActor @Observable
final class Bookmarks {
  enum Status: Equatable {
    /// `waiting`: on-demand reading is on and nothing of the folder has been read in this
    /// session, until the user asks for bookmarks.
    case off, loading, waiting, missing, unavailable(BookmarkIssue)
    case indexed(count: Int, profiles: Int, partial: Bool, truncated: Bool)
  }

  static let key = "chromeBookmarks"
  static let browser = "com.google.Chrome"

  /// Tests and previews always start from an empty directory, never the user's profile.
  static var local: URL {
    if let session = Preferences.inspectionID, CommandLine.arguments.contains("--inspect-bookmarks") {
      return FileManager.default.temporaryDirectory.appending(
        path: "Flit.Test." + session + "/Chrome", directoryHint: .isDirectory)
    }
    return Preferences.testSuite == nil
      ? FileManager.default.homeDirectoryForCurrentUser.appending(
        path: "Library/Application Support/Google/Chrome", directoryHint: .isDirectory)
      : FileManager.default.temporaryDirectory.appending(
        path: "Flit.Test.Chrome." + UUID().uuidString)
  }

  private let defaults: UserDefaults
  private static let folderKey = "chromeBookmarkFolder"
  private static let automaticKey = "chromeBookmarkAutomaticFolder"
  private static let exclusionsKey = "chromeBookmarkDeniedSources"
  /// How a launch reads, as the user chose it with the switch of the settings. `true`: the
  /// folder is read only once they have asked for bookmarks in the session, never by the
  /// launch, the switch, the retry or the watcher. `false`: every launch reads. Only a
  /// switch turned off writes `false`, here as in every version before, so it is always a
  /// choice. No key at all is a version before that never asked, or a session that has not
  /// come to it yet: both wait, as nothing of the folder is named at a launch unbidden.
  static let onDemandKey = "chromeBookmarkOnDemand"
  /// A profile chosen while on-demand reading still waits, kept by its path alone: the
  /// folder is not opened, checked or made into a reference until a reading is asked for.
  /// The reference of the source before it stays until then, so that a wrong choice keeps
  /// the earlier setting, as it does when it is checked at once.
  private static let pendingKey = "chromeBookmarkFolderPath"
  private let probe: BookmarkAccess.Probe?
  private(set) var rootDenied = false
  private let root: URL
  private let policy: @Sendable () -> URL?
  private var activeRoot: URL?
  private var selection: URL?
  private(set) var manual = false
  private(set) var selectionError: BookmarkIssue?
  private(set) var issue: BookmarkIssue?
  private var selectionToken = 0
  var invalidated: (() -> Void)?
  private var forceRequested = false
  private var source = BookmarkSource()
  private var watcher = BookmarkWatcher()
  // Equality is evaluated on the worker. Avoid a second, synthesized Equatable
  // comparison in the observation setter on the main actor.
  @ObservationIgnored private var storage = BookmarkIndex()
  private(set) var index: BookmarkIndex {
    get {
      access(keyPath: \.index)
      return storage
    }
    set { withMutation(keyPath: \.index) { storage = newValue } }
  }
  private var reading: Task<(BookmarkSource.Snapshot, Data?, Result<Data, BookmarkIssue>?), Never>?
  private var building: Task<(BookmarkIndex, Bool), Never>?
  private(set) var status = Status.off
  private(set) var enabled: Bool
  /// Reading on demand, kept in the preferences. On unless the user turned the switch off.
  private(set) var onDemand = true
  /// Whether the user has chosen how a launch reads. Nothing is stored until they do; a
  /// session that was never told waits and says so in the settings.
  private(set) var onDemandChosen = false
  /// Whether the user has asked for bookmarks in this session, or the folder was read in it.
  /// Kept in memory only: every launch starts by waiting again, since no index is stored.
  private(set) var sessionRequested = false
  /// Whether a reading may start on its own. Only on-demand reading before the user's
  /// request holds it back.
  private var mayRead: Bool { !onDemand || sessionRequested }
  /// A session that reads on demand and has not been asked yet: the launcher lists the
  /// command that asks, and nothing else of the Chrome folder has been touched.
  var awaitingRequest: Bool { enabled && onDemand && !sessionRequested }
  /// The profile chosen while waiting, checked by the first reading that is asked for.
  private var pendingSelection: URL? {
    guard mayRead, manual, let selection,
      defaults.string(forKey: Self.pendingKey) == selection.chromePath
    else { return nil }
    return selection
  }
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
  /// Retry incomplete discoveries even when a file cannot be watched.
  var missingRetry: Duration = .seconds(60)
  private var lookedUp = false
  private var application: URL?
  private var revision = 0
  private(set) var running = false
  private var requested = false
  /// Told when the running reading has ended, such as an authorization waiting for its rereading.
  private var waiting: [CheckedContinuation<Void, Never>] = []
  /// An authorization is under way, from the click until its picker has returned. A second
  /// click meanwhile starts nothing: one folder is never asked for twice at a time.
  private(set) var authorizing = false
  private var poll: Task<Void, Never>?

  init(
    defaults: UserDefaults = Preferences.current,
    root supplied: URL? = nil,
    policy: (@Sendable () -> URL?)? = nil,
    probe: BookmarkAccess.Probe? = nil,
    connect: @escaping @Sendable (URL) throws -> Connection = Connection.forReading
  ) {
    self.defaults = defaults
    self.probe = probe
    let root = supplied ?? Bookmarks.local
    self.root = root
    if let policy { self.policy = policy }
    else if supplied == nil && Preferences.testSuite == nil { self.policy = ChromeProfiles.managedRoot }
    else { self.policy = { nil } }
    if let data = defaults.data(forKey: Self.folderKey) {
      manual = true
      // Use the saved location, never resolve aliases, follow a move or mount a volume.
      if let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data)?.path,
        let folder = ChromeProfiles.localFolder(path)
      {
        selection = folder
      }
    }
    // A profile chosen while reading waited is kept by its path until a reading checks it.
    if let path = defaults.string(forKey: Self.pendingKey),
      let folder = ChromeProfiles.localFolder(path)
    {
      manual = true
      selection = folder
    }
    enabled = defaults.bool(forKey: Self.key)
    // A launch after an update finds what the version before left. Without the key it never
    // asked the user, and the folder is not named until they ask for bookmarks.
    if let chosen = defaults.object(forKey: Self.onDemandKey) as? Bool {
      onDemand = chosen
      onDemandChosen = true
    }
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
    icons.clear()
    index = BookmarkIndex(entries)
    status = .indexed(
      count: index.entries.count, profiles: 1, partial: false, truncated: false)
    changed?()
  }

  /// A launch reads at once for a user who turned reading on demand off; otherwise nothing
  /// of the folder is touched until the user asks for bookmarks in this session.
  func start() {
    guard enabled else { return }
    guard mayRead else {
      status = .waiting
      return
    }
    Task { await refresh() }
  }

  /// The user asks for bookmarks, as by the command of the launcher. It starts the reading
  /// that on-demand reading held back; from here on the session reads on its own, and a
  /// session that reads automatically, or has already been asked, is left alone.
  func request() async {
    guard enabled, onDemand, !sessionRequested else { return }
    sessionRequested = true
    await refresh()
  }

  /// The launcher's row by which a session that waits asks for its bookmarks. The launcher
  /// lists it last, under every application and link a query finds, so that Return meets it
  /// only by choice.
  func readCommand() -> ResultRow? { awaitingRequest ? Self.read : nil }

  /// Turns reading on demand on or off, and keeps the choice. Off, a session that still
  /// waits reads at once, as every launch did before the choice was kept, and so does every
  /// launch from here on; on, a session that has already read keeps its index and its
  /// watching until the next launch, which waits again.
  func setOnDemand(_ value: Bool) {
    guard value != onDemand else { return }
    onDemand = value
    onDemandChosen = true
    defaults.set(value, forKey: Self.onDemandKey)
    guard !value, enabled, !sessionRequested else { return }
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

  var offersFallback: Bool {
    if manual { return true }
    switch status {
    case .missing, .unavailable: return true
    case .indexed(let count, _, let partial, _): return count == 0 || partial
    default: return false
    }
  }

  /// The local reference kept for a confirmed folder. It names the folder only; the system
  /// alone decides access to it.
  nonisolated static func reference(to url: URL) throws -> Data {
    try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: [.pathKey])
  }

  /// The folder a stored reference names, from the data alone.
  nonisolated static func folderPath(of data: Data) -> String? {
    URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data)?.path
  }

  private var referenceKey: String { manual ? Self.folderKey : Self.automaticKey }

  /// The folder read now, evaluated away from the main actor.
  private func currentFolder() async -> URL {
    await Task.detached(priority: .utility) { [selection, policy, root] in
      selection ?? policy() ?? root
    }.value
  }

  /// Reads everything once more and returns once that reading has ended. A reading still in
  /// flight is not left behind: the request joins it and returns when the whole run is over.
  private func reread() async {
    guard running else {
      await refresh(force: true)
      return
    }
    forceRequested = true
    requested = true
    await withCheckedContinuation { waiting.append($0) }
  }

  /// Confirm only the current source. A root grant must never narrow discovery to one profile.
  /// The folder is read once more first, whether it was confirmed before or not, and only how
  /// that reading ends decides: no longer refused, nothing is asked for, and a system prompt
  /// that appears on the way belongs to this click; still refused, the picker opens once.
  func authorize(using choose: (URL) async -> URL?) async {
    guard enabled, !authorizing else { return }
    authorizing = true
    defer { authorizing = false }
    let token = selectionToken
    let target = await currentFolder()
    guard token == selectionToken else { return }
    await reread()
    // Switched off, another mode or source, or released meanwhile: nothing is asked.
    let current = await currentFolder()
    guard token == selectionToken, enabled, current.chromePath == target.chromePath,
      issue == .denied
    else { return }
    guard let chosen = await choose(target), token == selectionToken else { return }
    guard chosen.isFileURL, (chosen.host(percentEncoded: false) ?? "").isEmpty,
      chosen.chromePath == target.chromePath
    else { selectionError = .invalidPath; return }
    await saveFolder(chosen, single: manual, confirming: true)
  }

  func selectFolder(_ url: URL?) async {
    await saveFolder(url, single: url != nil)
  }

  private func saveFolder(_ url: URL?, single: Bool, confirming: Bool = false) async {
    selectionToken += 1
    let token = selectionToken
    selectionError = nil
    if let url {
      guard enabled, url.isFileURL, (url.host(percentEncoded: false) ?? "").isEmpty,
        ChromeProfiles.localFolder(url.path) != nil,
        !single || ChromeProfiles.allowed(url.lastPathComponent)
      else { selectionError = .invalidPath; return }
      if !mayRead {
        // Reading on demand still waits: the folder is not opened, checked or made into a
        // reference. It is kept by its path, and the first reading that is asked for checks
        // it as it would have been checked here. The managed root is a preference, not a
        // file of the folder, so it may be compared with the choice.
        guard single else { selectionError = .invalidPath; return }
        let automatic = await Task.detached(priority: .utility) { [policy, root] in
          (policy() ?? root).chromePath
        }.value
        guard token == selectionToken, enabled else { return }
        guard automatic != url.chromePath, !automatic.hasPrefix(url.chromePath + "/")
        else { selectionError = .invalidPath; return }
        defaults.set(url.chromePath, forKey: Self.pendingKey)
        selection = url
        manual = true
        clear()
        status = .waiting
        return
      }
      let result = await Task.detached(priority: .utility) { [policy, root] in
        Self.confirm(url, single: single, policy: policy, root: root)
      }.value
      guard token == selectionToken, enabled else { return }
      switch result {
      case .failure(let issue): selectionError = issue; return
      case .success(let data):
        defaults.set(data, forKey: single ? Self.folderKey : Self.automaticKey)
        defaults.removeObject(forKey: single ? Self.automaticKey : Self.folderKey)
        defaults.removeObject(forKey: Self.pendingKey)
      }
    } else {
      defaults.removeObject(forKey: Self.folderKey)
      defaults.removeObject(forKey: Self.pendingKey)
    }
    selection = single ? url : nil
    manual = single
    clear()
    if confirming && running {
      // A rescan may have started while the picker was open. Its cancelled run
      // cannot publish this confirmation or clear the saved denial. Wait for
      // it to drain, then join or start a forced read of the confirmed source.
      let confirmed = revision
      await withCheckedContinuation { waiting.append($0) }
      guard enabled, revision == confirmed else { return }
      await reread()
      return
    }
    await refresh(force: url != nil)
  }

  /// Opens, checks and makes a reference of a chosen folder: what choosing does at once
  /// when the session may read, and what the first asked-for reading does for a folder
  /// chosen while it waited.
  nonisolated private static func confirm(
    _ url: URL, single: Bool, policy: @Sendable () -> URL?, root: URL
  ) -> Result<Data, BookmarkIssue> {
    do {
      let automatic = (policy() ?? root).chromePath
      if single {
        guard automatic != url.chromePath, !automatic.hasPrefix(url.chromePath + "/")
        else { return .failure(.invalidPath) }
      } else if automatic != url.chromePath {
        return .failure(.invalidPath)
      }
      let fd = try ChromeProfiles.directory(url, listing: !single)
      defer { close(fd) }
      if single { try ChromeProfiles.validateProfile(fd) }
      let data = try Self.reference(to: url)
      guard Self.folderPath(of: data) == url.chromePath
      else { return .failure(.invalidPath) }
      return .success(data)
    } catch { return .failure(BookmarkIssue.classify(error)) }
  }

  private func clear() {
    selectionToken += 1
    selectionError = nil
    issue = nil
    rootDenied = false
    activeRoot = nil
    forceRequested = false
    // Whatever asked for the folder is asked for again: a cleared session waits anew.
    sessionRequested = false
    revision += 1
    requested = false
    poll?.cancel()
    index = BookmarkIndex()
    status = .off
    // The icons belong to the index: they leave with it and loads in flight are abandoned.
    icons.clear()
    reading?.cancel()
    building?.cancel()
    source = BookmarkSource()
    let watcher = watcher
    self.watcher = BookmarkWatcher()
    Task { await watcher.stop() }
    invalidated?()
    changed?()
  }

  /// Reads off the main actor and publishes only a changed index.
  func refresh(force: Bool = false) async {
    guard enabled else { return }
    if manual && selection == nil { status = .unavailable(.invalidPath); return }
    // On-demand reading waits for the user. A rescan or an authorization is their request;
    // the switch, the retry, the watcher and a chosen profile are not.
    if !mayRead {
      guard force else {
        status = .waiting
        return
      }
    }
    if force { selectionError = nil }
    forceRequested = forceRequested || force
    if running {
      requested = true
      return
    }
    // From this reading on, the session reads on its own.
    sessionRequested = true
    running = true
    let token = revision
    if index.isEmpty { status = .loading }
    defer {
      running = false
      // A request that arrived during this run, such as an authorization waiting for its
      // rereading, continues only now that the run is over.
      let waiters = waiting
      waiting = []
      waiters.forEach { $0.resume() }
    }
    repeat {
      requested = false
      let forceRead = forceRequested
      forceRequested = false
      let reference = activeRoot == nil || forceRead ? defaults.data(forKey: referenceKey) : nil
      let exclusions = defaults.dictionary(forKey: Self.exclusionsKey) as? [String: [String]] ?? [:]
      // A profile chosen while reading waited is checked by this reading, the first asked
      // for. The source before it is what a wrong choice falls back to.
      let pending = pendingSelection
      let earlier = defaults.data(forKey: Self.folderKey).flatMap(Self.folderPath(of:))
        .flatMap(ChromeProfiles.localFolder)
      let read = Task.detached(priority: .utility) { [source, root, policy, selection, probe] in
        var chosen = selection
        var checked: Result<Data, BookmarkIssue>?
        if let pending {
          let result = Self.confirm(pending, single: true, policy: policy, root: root)
          checked = result
          if case .failure = result { chosen = earlier }
        }
        let location = chosen ?? policy() ?? root
        // Restore implicit user-selected access without UI, mounts or switching to a moved folder.
        let scope = BookmarkAccess.key(location)
        var target = location
        var renewed: Data?
        if let reference, forceRead || exclusions[scope]?.contains(scope) != true,
          Self.folderPath(of: reference) == location.chromePath
        {
          var stale = false
          if let restored = try? URL(
            resolvingBookmarkData: reference, options: [.withoutUI, .withoutMounting],
            relativeTo: nil, bookmarkDataIsStale: &stale),
            restored.chromePath == location.chromePath
          {
            target = restored
            // A replaced folder leaves its reference stale while it still names the folder.
            // The reading decides whether it may replace the stored one.
            if stale, let data = try? Self.reference(to: restored),
              Self.folderPath(of: data) == location.chromePath
            {
              renewed = data
            }
          }
        }
        return (
          await source.read(
            root: target, single: chosen != nil, force: forceRead, exclusions: exclusions, probe: probe),
          renewed, checked
        )
      }
      reading = read
      let (snapshot, renewed, checked) = await read.value
      reading = nil
      guard token == revision, enabled else {
        resumeAfterSupersededRun()
        return
      }
      if let checked {
        // The profile chosen while reading waited has been checked by this reading: it
        // replaces the earlier reference, or a wrong one is dropped and the earlier source
        // is what was read.
        switch checked {
        case .failure(let issue):
          selectionError = issue
          defaults.removeObject(forKey: Self.pendingKey)
          selection = earlier
          manual = earlier != nil
        case .success(let data):
          defaults.set(data, forKey: Self.folderKey)
          defaults.removeObject(forKey: Self.pendingKey)
        }
      }
      // Another folder may have been confirmed meanwhile, and a folder this run was denied
      // says nothing about its reference: only a released one is replaced.
      if let renewed, !snapshot.rootDenied, defaults.data(forKey: referenceKey) == reference {
        defaults.set(renewed, forKey: referenceKey)
      }
      let location = snapshot.root
      if activeRoot != location {
        let switched = activeRoot != nil
        activeRoot = location
        icons.clear(root: snapshot.single ? location.deletingLastPathComponent() : location)
        if switched {
          index = BookmarkIndex()
          invalidated?()
          changed?()
        }
      }
      let watcher = watcher
      var watched = snapshot.profiles + snapshot.files
      if snapshot.listedRoot {
        watched.append(location)
        if !snapshot.stateDenied {
          watched.append(location.appending(component: "Local State", directoryHint: .notDirectory))
        }
      }
      if snapshot.denied != Set(exclusions[snapshot.scope] ?? []) {
        var updated = exclusions
        updated[snapshot.scope] = snapshot.denied.isEmpty ? nil : snapshot.denied.sorted()
        if updated.isEmpty { defaults.removeObject(forKey: Self.exclusionsKey) }
        else { defaults.set(updated, forKey: Self.exclusionsKey) }
      }
      rootDenied = snapshot.rootDenied
      await watcher.watch(watched, probe: probe) { [weak self] in
        Task { @MainActor in
          guard let self, self.revision == token else { return }
          await self.refresh()
        }
      }
      guard token == revision, enabled else {
        await watcher.stop()
        resumeAfterSupersededRun()
        return
      }
      issue = snapshot.issue
      // The source and its published index share the same lifetime.
      if snapshot.unchanged {
        status = Self.status(for: snapshot, listed: index.entries.count)
        scheduleRetry()
        continue
      }
      // Merging and preparing thousands of rows never happens on the main actor.
      let previous = index
      let build = Task.detached(priority: .utility) {
        let built = BookmarkIndex(snapshot.entries)
        return (built, built != previous)
      }
      building = build
      let (built, differs) = await build.value
      building = nil
      guard token == revision, enabled else {
        resumeAfterSupersededRun()
        return
      }
      if differs { index = built }
      status = Self.status(for: snapshot, listed: index.entries.count)
      if differs {
        icons.clear()
        changed?()
      }
      scheduleRetry()
    } while requested && enabled
  }

  /// Switching off and on again supersedes a reading in flight. A request that arrived
  /// meanwhile belongs to the new run, which starts once this one has fully returned.
  private func resumeAfterSupersededRun() {
    if enabled { Task { await refresh() } }
  }

  private static func status(for snapshot: BookmarkSource.Snapshot, listed: Int) -> Status {
    if snapshot.covered == 0 {
      if let issue = snapshot.issue, issue != .missing { return .unavailable(issue) }
      if snapshot.encrypted { return .unavailable(.encrypted) }
      return snapshot.profiles.isEmpty ? .missing : .unavailable(.noFiles)
    }
    if !snapshot.truncated && snapshot.entries.isEmpty && snapshot.failed == snapshot.found {
      return .unavailable(snapshot.issue ?? .unreadable)
    }
    return .indexed(
      count: listed, profiles: snapshot.covered,
      partial: snapshot.issue != nil, truncated: snapshot.truncated)
  }

  var statusText: String {
    switch status {
    case .off: return Strings.bookmarksOff
    case .waiting: return Strings.bookmarksWaiting
    case .loading: return Strings.bookmarksLoading
    case .missing: return Strings.bookmarksMissing
    case .unavailable(let reason): return reason.message
    case .indexed(let count, let profiles, let partial, let truncated):
      var text = Strings.bookmarksReady(count, profiles)
      if partial {
        text += " · " + Strings.bookmarksPartial
        if let issue, issue != .unreadable { text += " · " + issue.message }
      }
      if truncated { text += " · " + Strings.bookmarksTruncated }
      return text
    }
  }

  /// Partial scans still discover readable siblings. A blocked root has nothing to poll.
  private func scheduleRetry() {
    poll?.cancel()
    guard enabled, !rootDenied else { return }
    switch status {
    case .missing, .unavailable, .indexed(_, _, true, _): break
    default: return
    }
    poll = Task { [weak self] in
      try? await Task.sleep(for: self?.missingRetry ?? .seconds(60))
      guard !Task.isCancelled, let self, self.enabled else { return }
      await self.refresh()
    }
  }

  private func open(_ bookmark: Bookmark, inChrome: Bool, success: @escaping () -> Void) {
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
    NSWorkspace.shared.openLink(url, with: application, success: success)
  }

  func perform(_ action: BookmarkAction, bookmark: Bookmark, success: @escaping () -> Void = {}) {
    switch action {
    case .copyName: Board.copy(bookmark.title)
    case .copyURL: Board.copy(bookmark.url.absoluteString)
    case .open, .browser: open(bookmark, inChrome: action == .open, success: success)
    }
  }
}

extension Bookmarks {
  /// The launcher's command by which a session that waits asks for its bookmarks. Reached
  /// from the search task, so not isolated to the main actor; its terms are matched as they
  /// are, in lower case as every command's are.
  nonisolated static let read = ResultRow(
    id: "bookmark.read", title: Strings.bookmarkRead, subtitle: "Chrome Bookmarks",
    symbol: "bookmark", group: Strings.commands,
    terms: [Fuzzy.normalize(Strings.bookmarkRead), "chrome bookmarks"])

  /// Whether a query names the command that asks.
  nonisolated static func readCommand(matches query: String) -> Bool {
    let needle = Fuzzy.normalize(query)
    return !needle.isEmpty && read.terms.contains { Fuzzy.score(needle, in: $0) != nil }
  }
}
