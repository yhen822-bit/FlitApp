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
  private struct Stamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let seconds: Int
    let nanos: Int
  }

  private var cache: [URL: (Stamp, IndexedApp)] = [:]

  private var monitored: [String: Stamp?] = [:]
  private var previousRoots: [URL] = []
  private var previousRunning = Set<URL>()
  private var previousResult: [IndexedApp] = []

  private func modified(_ path: String) -> Stamp? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    // Installers can preserve mtime when replacing a bundle.
    return Stamp(
      device: info.st_dev, inode: info.st_ino,
      seconds: info.st_ctimespec.tv_sec, nanos: info.st_ctimespec.tv_nsec)
  }

  func scan(roots: [URL], running: Set<URL>) -> [IndexedApp] {
    if previousRoots == roots, previousRunning == running, !monitored.isEmpty,
      monitored.allSatisfy({ modified($0.key) == $0.value })
    {
      return previousResult
    }
    var stamps: [String: Stamp?] = [:]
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
        let plist = url.appending(path: "Contents/Info.plist")
        let stamp = modified(plist.path)
        stamps.updateValue(stamp, forKey: plist.path)
        guard let stamp, let app = read(url, plist: plist, stamp: stamp) else { return }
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

  private func read(_ url: URL, plist: URL, stamp: Stamp) -> IndexedApp? {
    if let (cached, app) = cache[url], cached == stamp { return app }
    guard let data = try? Data(contentsOf: plist),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let id = info["CFBundleIdentifier"] as? String, !id.isEmpty
    else { return nil }
    // A link or an explicit search root can bypass the normal package boundary.
    let ancestors = url.deletingLastPathComponent().pathComponents
    guard !ancestors.contains(where: {
      let component = $0.lowercased()
      return component.hasSuffix(".app") || component.hasSuffix(".xctest")
    }), id != "org.yhen.flit", id != "org.yhen.flit.windowfixture",
      !id.hasPrefix("org.example.fixture."),
      (info["LSBackgroundOnly"] as? NSNumber)?.boolValue != true,
      (info["LSBackgroundOnly"] as? NSString)?.boolValue != true
    else { return nil }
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
    cache[url] = (stamp, app)
    return app
  }
}

@MainActor @Observable
final class AppCatalog {
  weak var links: Links?
  private let index = AppIndex()
  private(set) var candidates: [ResultRow] = []
  private(set) var favorites: [ResultRow] = []
  private var duplicateNames: Set<String> = []
  var apps: [IndexedApp] = [] {
    didSet {
      var seen = Set<String>()
      duplicateNames = Set(apps.compactMap { seen.insert($0.name).inserted ? nil : $0.name })
      rebuild()
    }
  }

  func settingsName(_ app: IndexedApp) -> String {
    duplicateNames.contains(app.name) ? app.name + " · " + app.id : app.name
  }

  private func rebuild() {
    candidates = ranking.rows(apps)
    favorites = Array(Fuzzy.search(candidates, query: "", ranking: ranking).prefix(8))
  }
  var changed: (() -> Void)?
  var extra: [String]
  private var refreshTask: Task<Void, Never>?

  var ranking = Ranking() { didSet { rebuild() } }
  var storage: Storage?
  private let writes: PendingWrites
  private let systemOnly: Bool
  init(
    writes: PendingWrites = PendingWrites(),
    systemOnly: Bool = (CommandLine.arguments.contains("--smoke-test") || Preferences.inspectionID != nil)
      && CommandLine.arguments.contains("--system-only")
  ) {
    self.writes = writes
    self.systemOnly = systemOnly
    extra = systemOnly ? [] : Preferences().read("directories", fallback: [])
  }

  func attach(_ store: Storage) async throws {
    ranking = try await store.loadRanking()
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
        guard self != nil else { return }
        await self?.refresh()
        try? await Task.sleep(for: .seconds(25))
      }
    }
  }

  func refresh() async {
    let paths =
      systemOnly
      ? []
      : NSWorkspace.shared.runningApplications.compactMap {
        $0.bundleURL?.standardizedFileURL
      }
    let base = systemOnly ? [URL(fileURLWithPath: "/System/Applications")] : AppIndex.roots
    let roots = base + extra.map { URL(fileURLWithPath: $0) }
    let fresh = await index.scan(roots: roots, running: Set(paths))
    guard !Task.isCancelled, fresh != apps else { return }
    apps = fresh
    changed?()
  }

  private var generation = UUID()

  func configureLearning(enabled: Bool, clear: Bool = false) {
    generation = UUID()
    ranking.smart.enabled = enabled
    if clear {
      ranking.smart.choices.removeAll()
      ranking.history.removeAll()
    }
    persist()
  }

  func success(_ id: String, query: String) -> () -> Void {
    let epoch = generation
    let word = Fuzzy.normalize(query)
    guard ranking.smart.enabled, ranking.smart.token(word) != nil else { return {} }
    return { [weak self] in
      guard let self, epoch == generation else { return }
      ranking.smart.record(id, query: word, now: .now)
      persist()
    }
  }

  func launch(_ app: IndexedApp, query: String) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    let epoch = generation
    Task {
      do {
        let running = try await NSWorkspace.shared.openApplication(
          at: app.url, configuration: configuration)
        if !running.isActive { running.activate() }
        guard epoch == generation, ranking.smart.enabled else { return }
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

/// File icon lookup can wait for metadata. Keep both the lookup and AppKit's
/// image representation selection out of the launcher's layout pass.
actor LauncherIcons {
  static let shared = LauncherIcons()
  private let cache = NSCache<NSString, CGImage>()
  private let lookup: @Sendable (String) -> NSImage

  init(lookup: @escaping @Sendable (String) -> NSImage = { NSWorkspace.shared.icon(forFile: $0) }) {
    self.lookup = lookup
    cache.countLimit = 256
    cache.totalCostLimit = 16 * 1024 * 1024
  }

  func image(for path: String) -> CGImage? {
    guard !Task.isCancelled else { return nil }
    if let image = cache.object(forKey: path as NSString) { return image }
    let icon = lookup(path)
    guard !Task.isCancelled else { return nil }
    var frame = CGRect(x: 0, y: 0, width: 68, height: 68)
    guard let image = icon.cgImage(forProposedRect: &frame, context: nil, hints: nil) else {
      return nil
    }
    cache.setObject(image, forKey: path as NSString, cost: image.bytesPerRow * image.height)
    return image
  }
}
