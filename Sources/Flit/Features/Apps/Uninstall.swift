import AppKit

struct TrashCandidate: Equatable, Sendable {
  let url: URL
  private let device: dev_t
  private let inode: ino_t

  init?(_ url: URL) {
    let path = url.standardizedFileURL.path
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK,
      url.resolvingSymlinksInPath().path == path
    else { return nil }
    self.url = url
    device = info.st_dev
    inode = info.st_ino
  }

  @discardableResult func move() throws -> URL? {
    guard TrashCandidate(url) == self else { throw CocoaError(.fileReadUnknown) }
    var destination: NSURL?
    try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
    return destination as URL?
  }
}

struct UninstallPlan: Sendable {
  let app: IndexedApp
  let bundle: TrashCandidate
  var leftovers: [TrashCandidate] = []

  static func eligible(_ app: IndexedApp) -> Bool {
    app.id.lowercased() != Bundle.main.bundleIdentifier?.lowercased()
      && !app.id.lowercased().hasPrefix("com.apple.")
      && !app.url.path.hasPrefix("/System/") && app.url.pathExtension.lowercased() == "app"
      && !app.url.deletingLastPathComponent().pathComponents.contains {
        $0.lowercased().hasSuffix(".app")
      }
  }

  init?(_ app: IndexedApp, library: URL? = nil) {
    guard Self.eligible(app), let bundle = TrashCandidate(app.url),
      let data = try? Data(contentsOf: app.url.appending(path: "Contents/Info.plist")),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      info["CFBundleIdentifier"] as? String == app.id,
      info["CFBundlePackageType"] as? String == "APPL"
    else { return nil }
    self.app = app
    self.bundle = bundle
    guard let library,
      app.id.range(of: #"^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$"#, options: .regularExpression) != nil
    else { return }
    let names = [
      "Application Support/" + app.id, "Caches/" + app.id, "Preferences/" + app.id + ".plist",
      "Saved Application State/" + app.id + ".savedState", "Logs/" + app.id,
    ]
    leftovers = names.compactMap { TrashCandidate(library.appending(path: $0)) }
  }

  func execute(
    selected: Set<URL>, running: Set<String>,
    move: (TrashCandidate) throws -> Void = { _ = try $0.move() }
  ) -> [URL] {
    guard !running.contains(app.id), Self(app)?.bundle == bundle else { return [app.url] }
    do { try move(bundle) } catch { return [app.url] }
    var failed: [URL] = []
    for file in leftovers where selected.contains(file.url) {
      do { try move(file) } catch { failed.append(file.url) }
    }
    return failed
  }
}

extension AppCatalog {
  func uninstall(_ apps: [IndexedApp]) {
    guard !apps.isEmpty, Preferences.testSuite == nil else { return }
    NSApp.activate()
    let review = NSAlert()
    review.messageText = Strings.uninstall
    review.informativeText = Strings.uninstallHint
    review.showsSuppressionButton = true
    review.suppressionButton?.title = Strings.scanLeftovers
    review.suppressionButton?.state = .off
    review.addButton(withTitle: Strings.review)
    review.addButton(withTitle: Strings.cancel)
    guard review.runModal() == .alertFirstButtonReturn else { return }
    let scan = review.suppressionButton?.state == .on
    Task {
      let plans = await Task.detached {
        let library =
          scan ? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library") : nil
        return apps.compactMap { UninstallPlan($0, library: library) }
      }.value
      guard plans.count == apps.count, apps.allSatisfy({ $0.running == nil }) else {
        Dialog.message(Strings.uninstallBlocked)
        return
      }
      let alert = NSAlert()
      alert.messageText = Strings.moveToTrash
      alert.informativeText = Strings.trashHint
      let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 220))
      scroll.hasVerticalScroller = true
      scroll.hasHorizontalScroller = true
      let list = NSStackView()
      list.spacing = 9
      list.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
      list.orientation = .vertical
      list.alignment = .leading
      var boxes: [(URL, NSButton)] = []
      for plan in plans {
        let label = NSTextField(labelWithString: plan.app.url.path)
        label.isSelectable = true
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        list.addArrangedSubview(label)
        for file in plan.leftovers {
          let box = NSButton(checkboxWithTitle: file.url.path, target: nil, action: nil)
          box.state = .off
          boxes.append((file.url, box))
          list.addArrangedSubview(box)
        }
      }
      list.setFrameSize(list.fittingSize)
      scroll.documentView = list
      list.scrollToVisible(
        NSRect(x: 0, y: list.isFlipped ? 0 : max(0, list.bounds.height - 1), width: 1, height: 1))
      alert.accessoryView = scroll
      alert.addButton(withTitle: Strings.cancel)
      alert.addButton(withTitle: Strings.moveToTrash).hasDestructiveAction = true
      guard alert.runModal() == .alertSecondButtonReturn else { return }
      let selected = Set(boxes.filter { $0.1.state == .on }.map { $0.0 })
      var failures: [URL] = []
      for plan in plans {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        failures += await Task.detached { plan.execute(selected: selected, running: running) }.value
      }
      await refresh()
      if !failures.isEmpty {
        Dialog.message(Strings.trashFailed, detail: failures.map(\.path).joined(separator: "\n"))
      }
    }
  }
}
