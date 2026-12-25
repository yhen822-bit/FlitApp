import SwiftUI
import os

@main
@MainActor
enum Flit {
  static func main() {
    Installer.finishIfNeeded()
    // An isolated self-check, refused unless an inspection session asks for it by name. It
    // runs before the application, its state or any window is made, and exits.
    if let request = SelfCheck.requested(CommandLine.arguments, inspection: Preferences.inspectionID) {
      SelfCheck.launch(request)
    }
    // Images of the split layout panel, drawn off screen in an isolated session, then exit:
    // before the application, its state or any window is made.
    if let index = CommandLine.arguments.firstIndex(of: "--render-split-panel"),
      CommandLine.arguments.indices.contains(index + 1), Preferences.testSuite != nil
    {
      _ = NSApplication.shared
      do {
        let images = try LayoutPanelRenderer.render(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
          + (try LayoutPanelRenderer.renderSnap(to: URL(fileURLWithPath: CommandLine.arguments[index + 1])))
        let shown = NSApp.windows.filter { $0.isVisible }.count
        print("PASS: split layout panel drawn off screen: \(images.count) images, \(shown) windows shown")
        exit(shown == 0 ? 0 : 1)
      } catch {
        print("FAIL: split layout panel could not be drawn: \(error)")
        exit(1)
      }
    }
    let application = FlitApplication.shared
    let delegate = AppDelegate()
    (application as? FlitApplication)?.coordinateQuit(
      delegate.termination, clipboard: delegate.state.clipboard, updates: delegate.state.updates)
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { application.run() }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let state = AppState()
  let termination = Termination()
  private lazy var launcher = Launcher(state: state)
  private var item: NSStatusItem!
  private var awakeMenu: AwakeMenu?
  private var settingsWindow: NSWindow?
  private var snappingChanges: NSObjectProtocol?
  private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Flit", category: "Application")

  func applicationDidFinishLaunching(_ notification: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "Flit")
    item.button?.toolTip = "Flit"
    launcher.openSettings = { [weak self] in self?.settings() }
    if !CommandLine.arguments.contains("--smoke-test") { state.catalog.start() }
    state.selectionBar.blocked = { [weak self] in
      guard let self else { return false }
      return self.launcher.visible || self.state.shots.capturing || self.state.keys.recording != nil
        || self.settingsWindow?.isVisible == true || NSApp.modalWindow != nil
    }
    state.shots.selectionBar = state.selectionBar
    state.selectionBar.configure(SelectionBarController.saved(), keys: state.keys)
    CarbonRegistry.shared.action = { [weak self] name in
      guard let self else { return }
      if self.state.selectionBar.route(name) { return }
      self.state.selectionBar.dismiss()
      guard !self.state.shots.capturing, !self.state.keys.consumeRecording(name) else { return }
      if name.hasPrefix("app:") {
        self.launcher.hide()
        self.state.catalog.toggleApplication(name)
        return
      }
      if name == "capture" {
        self.capture()
        return
      }
      if let command = WindowCommand.supported.first(where: { $0.id == name }) {
        self.launcher.runWindowCommand(command)
      }
      if name == "history" { self.launcher.showHistory() }
      if name == "launcher" { self.launcher.toggle() }
    }
    // An inspection session leaves the keyboard to the installed Flit, unless its harness asks
    // for hotkeys of its own: ones it seeded into the session's suite, never the user's.
    if !CommandLine.arguments.contains("--smoke-test"),
      Preferences.inspectionID == nil
        || ProcessInfo.processInfo.environment["FLIT_INSPECTION_HOTKEYS"] == "1"
    {
      state.keys.start()
    }
    // The watcher of drags is on only for a setting that is on and the permission given. The
    // change is not narrowed to one object of the preferences: the setting is written through
    // another object of the same suite, and each is told of apart from the others.
    state.snappingRefresh = { [weak self] in self?.launcher.windowActions.snapping.refresh() }
    snappingChanges = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // On the main queue, which is the main actor.
      MainActor.assumeIsolated { self?.launcher.windowActions.snapping.refresh() }
    }
    launcher.windowActions.snapping.refresh()
    // A display gone or moved has the windows Flit moved offered a way back, outside an
    // inspection session: a session moves nothing its harness did not ask for.
    if Preferences.inspectionID == nil { launcher.windowActions.watchScreens() }
    let menu = makeStatusMenu(button: item.button)
    item.menu = menu
    state.shots.pins.installRecovery(in: item, at: menu.numberOfItems - 2)
    state.shots.pins.onCompare = { first, second in
      ShotCompare.shared.show(baseline: first, comparison: second)
    }
    installMainMenu()
    Task {
      do {
        // Images of the selection bar over synthetic pages, then exit.
        if let index = CommandLine.arguments.firstIndex(of: "--render-selection"),
          CommandLine.arguments.indices.contains(index + 1), Preferences.testSuite != nil
        {
          await SelectionBarController.renderPreviews(
            to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
          if let suite = Preferences.testSuite {
            Preferences.current.removePersistentDomain(forName: suite)
          }
          exit(0)
        }
        let smoke = CommandLine.arguments.contains("--smoke-test")
        let inspectUI = CommandLine.arguments.contains("--inspect-ui")
        let root: URL
        if let session = Preferences.inspectionID {
          root = FileManager.default.temporaryDirectory.appending(path: "Flit.Test." + session)
          // An inspection session renders either appearance without touching System Settings.
          if let name = ProcessInfo.processInfo.environment["FLIT_INSPECTION_APPEARANCE"],
            !name.isEmpty, let appearance = NSAppearance(named: NSAppearance.Name(name))
          {
            NSApp.appearance = appearance
          }
        } else {
          root =
            smoke || inspectUI
            ? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            : Storage.directory
        }
        let store = try await Storage.open(at: root)
        state.storage = store
        try await state.catalog.attach(store)
        try await state.links.attach(store)
        // Only the user's own session may read the Chrome profile on disk.
        if Preferences.testSuite == nil
          || (Preferences.inspectionID != nil && CommandLine.arguments.contains("--inspect-bookmarks"))
        {
          state.bookmarks.start()
        }
        if inspectUI {
          if Preferences.inspectionID == nil { inspectionFolder = root }
          try await state.clipboard.start(store, front: launcher.front, board: Board.current)
          await state.catalog.refresh()
          if Preferences.inspectionID != nil { settings() } else { launcher.toggle() }
        } else if !smoke {
          try await state.clipboard.start(store, front: launcher.front)
        }
        if smoke {

          precondition(NSApp is FlitApplication)
          print("PASS: FlitApplication handles termination")
          precondition(NSApp.activationPolicy() == .accessory && settingsWindow == nil)
          precondition(item.button != nil && item.menu != nil)
          await state.catalog.refresh()
          precondition(!state.catalog.apps.isEmpty, "No system apps found")
          print("PASS: indexed \(state.catalog.apps.count) applications")
          print(
            "Displays: \(NSScreen.screens.count), Accessibility: \(AXIsProcessTrusted()), Post events: \(CGPreflightPostEventAccess())"
          )
          await launcher.checkInput()
          if CommandLine.arguments.contains("--check-bookmarks") {
            try await Launcher.checkBookmarks()
          }
          try await launcher.checkCaptureFocus()
          _ = launcher.windowActions.validateScreens()
          if let i = CommandLine.arguments.firstIndex(of: "--check-windows"),
            CommandLine.arguments.indices.contains(i + 1)
          {
            try await launcher.windowActions.checkWindows(
              URL(fileURLWithPath: CommandLine.arguments[i + 1]), launcher: launcher, store: store)
          }
          if let index = CommandLine.arguments.firstIndex(of: "--check-browser"),
            let port = CommandLine.arguments.dropFirst(index + 1).first.flatMap(UInt16.init)
          {
            try await launcher.checkBrowser(port: port)
          }
          if CommandLine.arguments.contains("--check-history") {
            let board = Board.current
            try await state.clipboard.start(store, front: launcher.front, board: board)
            try await launcher.checkClipboard(board)
            try await launcher.checkHistorySelection(board)
          } else if CommandLine.arguments.contains("--benchmark") {
            try await launcher.measure(store)
          }
          let statusMenu = item.menu!
          let index = statusMenu.indexOfItem(
            withTarget: self, andAction: #selector(statusSettings(_:)))
          precondition(index >= 0)
          for _ in 0..<2 {
            statusMenu.performActionForItem(at: index)
            try await Task.sleep(for: .milliseconds(350))
            precondition(
              settingsWindow?.isVisible == true && settingsWindow?.isMiniaturized == false)
            settingsWindow?.close()
          }
          settings()
          precondition(settingsWindow?.isVisible == true)
          checkUpdates()
          if CommandLine.arguments.contains("--check-public-update") {
            await state.updates.task?.value
            print("Update check: \(state.updates.status)")
          }
          precondition(state.settingsPage == .updates && state.settingsPage.selection == .general
            && !state.updates.busy)
          try await Task.sleep(for: .milliseconds(300))
          settings()
          precondition(state.settingsPage == .general)
          if CommandLine.arguments.contains("--render-test") {
            try await launcher.renderTest(settingsWindow: settingsWindow!)
          }
          settingsWindow?.close()
          precondition(settingsWindow?.isVisible == false)
          try FileManager.default.removeItem(at: root)
          print("PASS: menu, accessory launch, storage, settings")
          guard let menu = item.menu, let quit = menu.items.last,
            quit.action == #selector(NSApplication.terminate(_:))
          else { exit(1) }
          menu.performActionForItem(at: menu.numberOfItems - 1)
          try await Task.sleep(for: .seconds(2))
          exit(1)
        }
        logger.info("Storage initialized")
      } catch {
        if CommandLine.arguments.contains("--smoke-test") { exit(1) }
        logger.error("Storage initialization failed")
        state.storageFailed = true
        item.button?.image = NSImage(
          systemSymbolName: "exclamationmark.triangle", accessibilityDescription: Strings.failed)
        item.button?.toolTip = Strings.failed
      }
    }
  }

  private var inspectionFolder: URL?

  func makeStatusMenu(button: NSStatusBarButton?) -> NSMenu {
    let menu = NSMenu()
    menu.addItem(withTitle: Strings.launcher, action: #selector(toggleLauncher), keyEquivalent: "")
      .target = self
    menu.addItem(withTitle: Strings.clipboard, action: #selector(history), keyEquivalent: "")
      .target = self
    menu.addItem(withTitle: Strings.capture, action: #selector(capture), keyEquivalent: "")
      .target = self
    menu.addItem(
      withTitle: Strings.settings, action: #selector(statusSettings(_:)), keyEquivalent: ","
    )
    .target = self
    let updateItem = menu.addItem(
      withTitle: Updates.checkTitle, action: #selector(checkUpdates), keyEquivalent: "")
    updateItem.target = self
    state.updates.announce = { [weak updateItem] available in
      updateItem?.title = available ? "发现新版本…" : Updates.checkTitle
    }
    state.updates.canRestart = { [weak self] background in
      guard let self else { return false }
      guard !self.termination.requested && self.state.writes.isEmpty && !self.state.links.editing && !self.state.links.busy
        && !self.state.shots.blocksRestart && !self.state.selectionBar.isActive
        && !self.launcher.visible && NSApp.modalWindow == nil
        && self.settingsWindow?.attachedSheet == nil && self.state.keys.recording == nil
        && self.launcher.windowActions.outstanding == 0
        && self.state.clipboard.pendingOperations == 0 else { return false }
      if background {
        return self.settingsWindow?.isVisible != true && self.settingsWindow?.isMiniaturized != true
      }
      return self.settingsWindow?.isVisible == true && self.settingsWindow?.isMiniaturized == false
        && self.state.settingsPage.selection == .general && self.state.updates.restartButtonVisible
    }
    if Preferences.testSuite == nil {
      state.updates.upgraded = { [weak self] version in self?.noticeUpdated(version) }
      if CommandLine.arguments.contains("--update-failed") {
        state.updates.failedLaunch()
        updateItem.title = "更新失败，已恢复旧版…"
      }
      state.updates.start()
    }
    menu.addItem(.separator())
    menu.addItem(
      withTitle: Strings.quit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    for (entry, icon) in zip(
      menu.items,
      [
        "magnifyingglass", "clipboard", "viewfinder", "gearshape", "arrow.triangle.2.circlepath",
        "", "power",
      ])
    where !icon.isEmpty {
      entry.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
    }
    let awakeMenu = AwakeMenu(state.awake, button: button)
    self.awakeMenu = awakeMenu
    menu.insertItem(awakeMenu.root, at: 3)
    return menu
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    termination.request(clipboard: state.clipboard, writes: state.writes, updates: state.updates) {
      sender.reply(toApplicationShouldTerminate: $0)
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    state.awake.run(.stop)
    if CommandLine.arguments.contains("--smoke-test") { print("PASS: menu quit") }
    if let suite = Preferences.testSuite {
      if Preferences.inspectionID == nil {
        Preferences.current.removePersistentDomain(forName: suite)
      }
      Board.current.releaseGlobally()
    }
    if let inspectionFolder { try? FileManager.default.removeItem(at: inspectionFolder) }
  }

  private func installMainMenu() {
    let main = NSMenu()
    let app = NSMenu()
    main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = app
    app.addItem(withTitle: Strings.settings, action: #selector(settings), keyEquivalent: ",")
      .target = self
    app.addItem(
      withTitle: Strings.quit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let edit = NSMenu()
    edit.title = Strings.edit
    main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
    for (key, action) in [
      ("a", "selectAll:"), ("c", "copy:"), ("v", "paste:"), ("x", "cut:"), ("z", "undo:"),
    ] {
      edit.addItem(
        withTitle: Strings.editActions[key] ?? action, action: NSSelectorFromString(action),
        keyEquivalent: key)
    }
    NSApp.mainMenu = main
  }

  @objc func checkUpdates() {
    guard settingsWindow?.attachedSheet == nil else { return }
    state.settingsPage = .updates
    showSettingsWindow()
    state.updates.check()
  }

  // A quiet confirmation under the status item: no focus, no dialog and no new permission.
  private func noticeUpdated(_ version: String) {
    let panel = NSPanel.notice { panel in
      HStack(spacing: 12) {
        SymbolTile(symbol: "checkmark", color: .green, size: 28)
        Text("已更新到 Flit \(version)").font(.system(size: 14, weight: .medium))
      }.padding(.horizontal, 17).padding(.vertical, 13).flitGlass(radius: 23)
        .onTapGesture { [weak panel] in panel?.orderOut(nil) }
    }
    if let button = item.button, let window = button.window {
      let bar = window.convertToScreen(button.convert(button.bounds, to: nil))
      panel.setFrameOrigin(
        NSPoint(x: bar.midX - panel.frame.width / 2, y: bar.minY - panel.frame.height - 8))
    } else {
      panel.center()
    }
    panel.showNotice(for: 10)
  }

  @objc func toggleLauncher() {
    state.selectionBar.dismiss()
    launcher.toggle()
  }

  @objc func history() { launcher.showHistory() }
  @objc func capture() {
    state.shots.start()
  }

  @objc private func statusSettings(_ sender: NSMenuItem) {
    // Let the status menu finish restoring the previous app before requesting focus.
    DispatchQueue.main.async { [weak self] in self?.settings() }
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    state.clipboard.permissions.refresh()
    launcher.windowActions.snapping.refresh()
  }

  @objc func settings() {
    state.selectionBar.dismiss()
    if state.settingsPage.selection == .general { state.settingsPage = .general }
    showSettingsWindow()
  }

  private func showSettingsWindow() {
    state.clipboard.permissions.refresh()
    launcher.hide()
    if settingsWindow == nil {
      let window = NSWindow(
        contentViewController: NSHostingController(
          rootView: SettingsView(state: state).defaultAppStorage(Preferences.current)))
      window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
      window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      window.isOpaque = false
      window.backgroundColor = .clear
      window.titlebarAppearsTransparent = true
      window.setContentSize(NSSize(width: 812, height: 636))

      window.title = Strings.settingsTitle
      window.isReleasedWhenClosed = false
      window.center()
      if Preferences.testSuite == nil { window.setFrameAutosaveName("FlitSettings") }
      settingsWindow = window
    }
    guard let window = settingsWindow else { return }
    if window.isMiniaturized { window.deminiaturize(nil) }
    if !NSScreen.screens.contains(where: {
      $0.visibleFrame.intersection(window.frame).height > 80
        && $0.visibleFrame.intersection(window.frame).width > 160
    }) {
      window.center()
    }
    NSApp.unhide(nil)
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if !flag { settings() }
    return false
  }
}
