import AppKit

struct IndexedApp: Sendable, Identifiable, Equatable {
  let id: String
  let name: String
  let version: String
  let url: URL
  let terms: [String]

  var row: ResultRow {
    ResultRow(
      id: "app:" + id, title: name, subtitle: id,
      symbol: "app", group: Strings.apps, terms: terms, iconPath: url.path)
  }
}

actor AppIndex {
  static var roots: [URL] {
    ["/Applications", "/System/Applications", "/System/Applications/Utilities"].map {
      URL(fileURLWithPath: $0)
    }
      + [FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")]
  }
  private var cache: [URL: (Date, IndexedApp)] = [:]

  private var monitored: [String: Date?] = [:]
  private var previousRoots: [URL] = []
  private var previousRunning = Set<URL>()
  private var previousResult: [IndexedApp] = []

  private func modified(_ path: String) -> Date? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    return Date(
      timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec)
        / 1e9)
  }

  func scan(roots: [URL], running: Set<URL>) -> [IndexedApp] {
    if previousRoots == roots, previousRunning == running, !monitored.isEmpty,
      monitored.allSatisfy({ modified($0.key) == $0.value })
    {
      return previousResult
    }
    var stamps: [String: Date?] = [:]
    func track(_ url: URL) { stamps.updateValue(modified(url.path), forKey: url.path) }
    var seen: [URL: Int] = [:]
    var found: [String: IndexedApp] = [:]
    let manager = FileManager.default
    func visit(_ source: URL, depth: Int) {
      if Task.isCancelled { return }
      let properties = try? source.resourceValues(forKeys: [
        .isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey,
      ])
      if depth != 0 && properties?.isSymbolicLink != true && properties?.isAliasFile != true
        && properties?.isDirectory != true
      {
        return
      }
      var url = source.resolvingSymlinksInPath().standardizedFileURL
      if source.path != url.path || properties?.isAliasFile == true { track(source) }
      if (try? url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == true {
        guard
          let target = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting])
        else { return }
        url = target.resolvingSymlinksInPath().standardizedFileURL
      }
      if let previous = seen[url], previous <= depth { return }
      seen[url] = depth
      if url.pathExtension.lowercased() == "app" {
        track(url.appending(path: "Contents/Info.plist"))
        guard let app = read(url) else { return }
        if let other = found[app.id] {
          let active = running.contains(app.url)
          if active != running.contains(other.url) {
            if !active { return }
          } else {
            let order = app.version.compare(other.version, options: .numeric)
            if order == .orderedAscending
              || (order == .orderedSame && app.url.path >= other.url.path)
            {
              return
            }
          }
        }
        found[app.id] = app
        return
      }
      if depth <= 2 { track(url) }
      guard depth <= 2, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
        let children = try? manager.contentsOfDirectory(
          at: url,
          includingPropertiesForKeys: [.isDirectoryKey, .isAliasFileKey, .isSymbolicLinkKey],
          options: [.skipsHiddenFiles])
      else { return }
      for child in children { visit(child, depth: depth + 1) }
    }
    for root in roots { visit(root, depth: 0) }
    cache = cache.filter { seen[$0.key] != nil }
    guard !Task.isCancelled else { return previousResult }
    previousRunning = running
    previousRoots = roots
    monitored = stamps
    previousResult = found.values.sorted {
      let order = $0.name.localizedStandardCompare($1.name)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
    return previousResult
  }

  private func read(_ url: URL) -> IndexedApp? {
    let plist = url.appending(path: "Contents/Info.plist")
    guard
      let date = try? plist.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
    else { return nil }
    if let (stamp, app) = cache[url], stamp == date { return app }
    guard let data = try? Data(contentsOf: plist),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let id = info["CFBundleIdentifier"] as? String, !id.isEmpty
    else { return nil }
    for key in ["LSUIElement", "LSBackgroundOnly"] {
      if (info[key] as? NSNumber)?.boolValue == true || (info[key] as? NSString)?.boolValue == true
      {
        return nil
      }
    }
    let raw = url.deletingPathExtension().lastPathComponent
    var name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? raw
    if name.lowercased().hasSuffix(".app") { name.removeLast(4) }
    let names = [
      name, raw, id, info["CFBundleName"] as? String ?? "",
      info["CFBundleDisplayName"] as? String ?? "",
    ]
    let app = IndexedApp(
      id: id, name: name,
      version: info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String
        ?? "0",
      url: url, terms: Fuzzy.terms(names))
    cache[url] = (date, app)
    return app
  }
}

@MainActor @Observable
final class AppCatalog {
  private let index = AppIndex()
  private(set) var candidates: [ResultRow] = []
  private(set) var favorites: [ResultRow] = []
  var apps: [IndexedApp] = [] { didSet { rebuild() } }
  private func rebuild() {
    candidates = ranking.rows(apps)
    favorites = Array(Fuzzy.search(candidates, query: "", ranking: ranking).prefix(8))
  }
  var changed: (() -> Void)?
  var extra: [String] = Preferences().read("directories", fallback: [])
  private var refreshTask: Task<Void, Never>?

  var ranking = Ranking() { didSet { rebuild() } }
  var storage: Storage?
  private let writes: PendingWrites
  init(writes: PendingWrites = PendingWrites()) { self.writes = writes }

  func attach(_ store: Storage) async throws {
    ranking = try await store.load(Ranking.self, scope: "apps")["ranking"] ?? Ranking()
    storage = store
    changed?()
  }

  func persist() {
    changed?()
    guard let storage else {
      Dialog.message(Strings.saveFailed)
      return
    }
    writes.submit { [ranking] in
      do { try await storage.save(["ranking": ranking], scope: "apps") } catch {
        Dialog.message(Strings.saveFailed)
      }
    }
  }

  func setDirectories(_ directories: [String]) {
    do {
      try Preferences().write(directories, key: "directories")
      extra = directories
      start()
    } catch { Dialog.message(Strings.saveFailed) }
  }

  func start() {
    refreshTask?.cancel()
    refreshTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.refresh()
        try? await Task.sleep(for: .seconds(25))
      }
    }
  }

  func refresh() async {
    let paths = NSWorkspace.shared.runningApplications.compactMap {
      $0.bundleURL?.standardizedFileURL
    }
    let roots = AppIndex.roots + extra.map { URL(fileURLWithPath: $0) }
    let fresh = await index.scan(roots: roots, running: Set(paths))
    guard !Task.isCancelled, fresh != apps else { return }
    apps = fresh
    changed?()
  }

  func launch(_ app: IndexedApp, query: String) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    Task {
      do {
        let running = try await NSWorkspace.shared.openApplication(
          at: app.url, configuration: configuration)
        if !running.isActive { running.activate() }
        ranking.record(app.id, query: query)
        persist()
      } catch {
        let alert = NSAlert()
        alert.messageText = Strings.openFailed
        alert.informativeText = app.name
        NSApp.activate()
        alert.runModal()
      }
    }
  }
}

@MainActor
enum AppIcons {
  static let cache = NSCache<NSString, NSImage>()
  static func icon(_ path: String) -> NSImage {
    if let image = cache.object(forKey: path as NSString) { return image }
    let image = NSWorkspace.shared.icon(forFile: path)
    cache.countLimit = 256
    cache.setObject(image, forKey: path as NSString)
    return image
  }
}
