import AppKit
import SwiftUI
import Testing

@testable import Flit

@Test func keyboardNavigation() {
  var selection = Selection()
  let groups = ["a", "a", "b", "b", "c"]
  selection.move(1, groups: groups, jump: false)
  #expect(selection.index == 1)
  selection.move(1, groups: groups, jump: true)
  #expect(selection.index == 2)
  selection.move(1, groups: groups, jump: false)
  selection.move(-1, groups: groups, jump: true)
  #expect(selection.index == 0)
  selection.move(-1, groups: groups, jump: false)
  #expect(selection.index == 0)
  selection.move(1, groups: [], jump: true)
  #expect(selection.index == 0)
}

@Test @MainActor func hotkeyRollback() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let prefs = Preferences(defaults)
  let rejected = Shortcut(code: 9, modifiers: 512, label: "V")
  var attempts = 0
  let keys = Hotkeys(preferences: prefs) { _, candidate in
    attempts += 1
    return candidate != rejected
  }
  keys.assign(.launcher, to: "other")
  #expect(attempts == 0 && keys.error != nil)
  keys.assign(rejected, to: "launcher")
  #expect(attempts == 1 && keys.error != nil)
  #expect(keys.values["launcher"] == .launcher)
  keys.assign(nil, to: "launcher")
  #expect(keys.values["launcher"] == nil && keys.values["history"] == .history)
  let restored = Hotkeys(preferences: prefs) { _, _ in true }
  #expect(restored.values["launcher"] == nil && restored.values["history"] == .history)
  restored.assign(.launcher, to: "launcher")
  #expect(restored.values["launcher"] == .launcher)
}

@Test @MainActor func carbonRegistration() {
  let registry = CarbonRegistry.shared
  let key = Shortcut(code: 98, modifiers: 0x1B00, label: "F7")
  let registered = registry.replace("fixture", key)
  defer { _ = registry.replace("fixture", nil) }
  #expect(registered)
  let released = registry.replace("fixture", nil)
  #expect(released)
  let again = registry.replace("fixture", key)
  #expect(again)
}

@Test @MainActor func recordingRegisteredKeys() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let keys = Hotkeys(preferences: Preferences(defaults)) { _, _ in true }
  #expect(!keys.consumeRecording("launcher"))
  keys.record("history")
  #expect(keys.consumeRecording("launcher"))
  #expect(keys.error != nil && keys.recording == nil)
  #expect(keys.values["history"] == .history)
  keys.record("launcher")
  #expect(keys.consumeRecording("launcher"))
  #expect(keys.error == nil && keys.recording == nil)
}

@Test @MainActor func retryUnavailableShortcuts() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  var occupied = true
  var attempts: [String] = []
  let keys = Hotkeys(preferences: Preferences(defaults)) { name, shortcut in
    attempts.append(name)
    return shortcut == nil || !occupied
  }
  keys.start()
  #expect(keys.unavailable == ["launcher", "history"])
  attempts.removeAll()
  keys.assign(.launcher, to: "launcher")
  #expect(keys.message(for: "launcher") == Strings.conflict)
  occupied = false
  keys.assign(.launcher, to: "launcher")
  #expect(keys.message(for: "launcher") == nil)
  #expect(keys.message(for: "history") == Strings.conflict)
  keys.assign(.launcher, to: "launcher")
  #expect(attempts == ["launcher", "launcher"])
  keys.assign(nil, to: "history")
  #expect(keys.error == nil && keys.unavailable.isEmpty)
  #expect(keys.values == ["launcher": .launcher])
}

@Test @MainActor func loginItemReflectsSystemStatus() {
  var approved = false
  var requested = false
  var denied = false
  let model = LoginItem(
    read: {
      requested ? (approved ? .enabled : .requiresApproval) : .notRegistered
    },
    write: { value in
      if denied { throw CocoaError(.fileWriteNoPermission) }
      requested = value
    })
  #expect(!model.requested)
  model.set(true)
  #expect(model.requested && model.status == .requiresApproval)
  approved = true
  model.refresh()
  #expect(model.status == .enabled)
  denied = true
  model.set(false)
  #expect(model.failed && model.requested)
  denied = false
  model.set(false)
  #expect(!model.failed && !model.requested)
}

@Test @MainActor func unconfiguredLoginItem() {
  let model = LoginItem(read: { .notFound }, write: { _ in })
  #expect(!model.requested && !model.failed)
  model.set(true)
  #expect(!model.requested && model.failed)
}

@Test func glassPanelFitsCompleteGroups() {
  let groups = Array(repeating: "a", count: 6) + ["b", "b"]
  let chrome = PanelMetrics.header + PanelMetrics.footer + 2 * PanelMetrics.inset
  let six = chrome + PanelMetrics.section + 6 * PanelMetrics.row
  #expect(PanelMetrics.height(groups: groups, preview: false, available: 800) == six)
  #expect(PanelMetrics.height(groups: groups, preview: true, available: 800) == 480)
  #expect(PanelMetrics.height(groups: [], preview: false, available: 190) == 190)
  #expect(
    PanelMetrics.height(groups: ["a", "b"], preview: false, available: 800) == chrome + 2
      * (PanelMetrics.section + PanelMetrics.row))
}

@Test @MainActor func glassSurfaces() {
  for surface in [GlassSurface.launcher, .settings] {
    let background = FrostedSurface(surface)
    background.setFrameSize(NSSize(width: 680, height: 420))
    #expect(background.hitTest(NSPoint(x: 30, y: 30)) == nil)
    #expect(background.subviews.allSatisfy { $0.frame == background.bounds })
    if #available(macOS 26, *) {
      let lens = background.subviews.compactMap { $0 as? NSGlassEffectView }.first
      #expect(lens?.style == .clear)
      #expect(lens?.cornerRadius == surface.radius)
    } else {
      #expect(
        background.subviews.contains { ($0 as? NSVisualEffectView)?.blendingMode == .behindWindow })
    }
    for dark in [false, true] {
      let normal = surface.tintOpacity(dark: dark, increasedContrast: false)
      #expect(normal < surface.tintOpacity(dark: dark, increasedContrast: true))
    }
  }
}

@Test @MainActor func glassEdgeTracksPointer() throws {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 680, height: 420),
    styleMask: .borderless, backing: .buffered, defer: false)
  let background = FrostedSurface(.launcher)
  window.contentView = background
  background.layoutSubtreeIfNeeded()
  let sheen = try #require(background.subviews.last)
  let gradient = try #require(sheen.layer?.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
  let mask = try #require((gradient.mask as? CAShapeLayer)?.path)
  #expect(mask.boundingBox.width == background.bounds.width - 4)
  #expect(gradient.isHidden)
  let event = try #require(
    NSEvent.mouseEvent(
      with: .mouseMoved, location: NSPoint(x: 170, y: 10),
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 0, clickCount: 0, pressure: 0))
  sheen.mouseMoved(with: event)
  let workspace = NSWorkspace.shared
  if workspace.accessibilityDisplayShouldReduceMotion
    || workspace.accessibilityDisplayShouldReduceTransparency
  {
    #expect(gradient.isHidden)
  } else {
    #expect(!gradient.isHidden)
    #expect(gradient.startPoint.x == 0.25)
  }
  sheen.mouseExited(with: event)
  #expect(gradient.isHidden)
}

@Test @MainActor func launcherCommandPreferences() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set(true, forKey: "compact")
  let commands = LauncherCommands(defaults: defaults)
  let ids = ["settings", "create", "history", "capture"] + WindowCommand.allCases.map(\.id) + ["awake.start", "awake.stop"]
  #expect(commands.visible.map(\.id) == ids)
  #expect(Set(ids).count == ids.count)
  var changes = 0
  commands.changed = { changes += 1 }
  for feature in LauncherFeature.allCases {
    commands.setVisible(false, for: feature)
    commands.setVisible(false, for: feature)
    let restored = LauncherCommands(defaults: defaults)
    #expect(restored.visible.map(\.id) == ids.filter { !feature.rows.map(\.id).contains($0) })
    commands.setVisible(true, for: feature)
    #expect(LauncherCommands(defaults: defaults).visible.map(\.id) == ids)
  }
  #expect(changes == 2 * LauncherFeature.allCases.count)
  #expect(defaults.bool(forKey: "compact"))
}

@Test @MainActor func launcherCommandFiltering() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let commands = LauncherCommands(defaults: defaults)
  let app = ResultRow(
    id: "app:fixture", title: "Left Half", subtitle: "", symbol: "app", group: Strings.apps)
  let link = ResultRow(
    id: "link:fixture", title: "Left Half", subtitle: "", symbol: "link", group: Strings.links)
  func matches() -> [String] {
    Fuzzy.search([app, link] + commands.visible, query: "left half").map(\.id)
  }
  #expect(matches().contains(WindowCommand.left.id))
  for feature in LauncherFeature.allCases { commands.setVisible(false, for: feature) }
  #expect(LauncherCommands(defaults: defaults).visible.isEmpty)
  #expect(matches() == [app.id, link.id])
  commands.setVisible(true, for: .windows)
  #expect(matches() == [app.id, link.id, WindowCommand.left.id])
  #expect(Fuzzy.search(commands.visible, query: "左半屏").first?.id == WindowCommand.left.id)
}

@Test @MainActor func launcherLegacyFeatureVisibility() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let legacy = ["window.left", "window.thirdMiddle", "capture", "unknown"]
  defaults.set(legacy, forKey: "hiddenLauncherCommands")
  let commands = LauncherCommands(defaults: defaults)
  #expect(commands.visibility(.windows) == .mixed)
  #expect(commands.visibility(.capture) == .hidden)
  #expect(!commands.isVisible(WindowCommand.left.row))
  #expect(commands.isVisible(WindowCommand.right.row))
  commands.setVisible(false, for: .links)
  #expect(LauncherCommands(defaults: defaults).visibility(.windows) == .mixed)
  commands.setVisible(false, for: .windows)
  let restored = LauncherCommands(defaults: defaults)
  #expect(restored.visibility(.windows) == .hidden)
  #expect(restored.visible.allSatisfy { $0.windowCommand == nil })
  restored.setVisible(true, for: .windows)
  let shown = LauncherCommands(defaults: defaults)
  #expect(shown.visible.compactMap(\.windowCommand) == WindowCommand.allCases)
  #expect(shown.visibility(.links) == .hidden)
  #expect(shown.visibility(.capture) == .hidden)
  #expect(defaults.stringArray(forKey: "hiddenLauncherCommands") == legacy)
}

@Test @MainActor func launcherGroupPreview() async throws {
  guard let path = ProcessInfo.processInfo.environment["FLIT_GROUP_PREVIEW"] else { return }
  try #require(Preferences.testSuite != nil)
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set(["window.left", "capture"], forKey: "hiddenLauncherCommands")
  let commands = LauncherCommands(defaults: defaults)
  let bounds = CGRect(x: 0, y: 0, width: 590, height: 360)
  let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  let view = NSHostingView(rootView: Form {
    LauncherVisibilitySection(commands: commands)
  }.formStyle(.grouped))
  window.contentView = view
  view.frame = bounds
  try await Task.sleep(for: .milliseconds(300))
  view.layoutSubtreeIfNeeded()
  let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
  view.cacheDisplay(in: view.bounds, to: rep)
  let data = try #require(rep.representation(using: .png, properties: [:]))
  try data.write(to: URL(fileURLWithPath: path))
}

@Test @MainActor func launcherHiddenGroupMigration() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set(WindowCommand.allCases.map(\.id), forKey: "hiddenLauncherCommands")
  let migrated = LauncherCommands(defaults: defaults)
  #expect(migrated.visibility(.windows) == .hidden)
  // Simulate a catalog with commands absent from the old preference list.
  defaults.removeObject(forKey: "hiddenLauncherCommands")
  let restored = LauncherCommands(defaults: defaults)
  #expect(restored.visibility(.windows) == .hidden)
  #expect(restored.visible.map(\.id) == ["settings", "create", "history", "capture", "awake.start", "awake.stop"])
  restored.setVisible(true, for: .windows)
  #expect(LauncherCommands(defaults: defaults).visibility(.windows) == .shown)
}

@Test @MainActor func launcherStaleRowActivation() {
  let model = Results()
  var executions: [Int] = []
  model.execute = { executions.append($0) }
  model.rows = [.capture]
  model.activate(.settings, at: 0)
  model.activate(WindowCommand.left.row, at: 1)
  #expect(executions.isEmpty)
  model.activate(.capture, at: 0)
  #expect(executions == [0])
}

@Test @MainActor func compactResultsKeepRowsAndFiltersAligned() {
  let results = Results()
  results.history = true
  let sample = ResultRow(id: "sample", title: String(repeating: "Layout 布局 ", count: 80),
    subtitle: "example.org", symbol: "link", group: Strings.clipboard)
  results.rows = [sample]
  #expect(results.showsFilters)
  let view = NSHostingView(rootView: ResultsView(model: results))
  view.sizingOptions = []
  view.frame = CGRect(x: 0, y: 0, width: 420, height: 240)
  view.layoutSubtreeIfNeeded()
  #expect(view.fittingSize.height <= 240)
  #expect(results.current?.title == sample.title)
  results.actionMode = true
  #expect(!results.showsFilters)
  #expect(PanelMetrics.height(groups: [sample.group], preview: false, available: 220)
    == PanelMetrics.header + PanelMetrics.footer + PanelMetrics.inset * 2
      + PanelMetrics.section + PanelMetrics.row)
}

@Test func launcherTextBacking() {
  for dark in [true, false] {
    let surface = GlassSurface.launcher
    #expect(surface.tintOpacity(dark: dark, increasedContrast: false) >= 0.55)
    #expect(surface.tintOpacity(dark: dark, increasedContrast: true) >= 0.85)
  }
}

@MainActor @Test func sidePreviewPlacement() {
  let secondary = CGRect(x: -1600, y: -900, width: 1600, height: 860)
  let list = CGRect(x: -1140, y: -700, width: 680, height: 520)
  #expect(SidePreview.frame(beside: list, in: secondary)
    == CGRect(x: -448, y: -420, width: 320, height: 240))
  #expect(SidePreview.frame(beside: list.offsetBy(dx: 400, dy: 0), in: secondary)
    == CGRect(x: -1072, y: -420, width: 320, height: 240))
  #expect(SidePreview.frame(beside: list, in: secondary.insetBy(dx: 130, dy: 0)) == nil)
  #expect(SidePreview.frame(beside: list, in: secondary.insetBy(dx: 0, dy: 320)) == nil)
}

@Test func boundedSideImage() throws {
  let bitmap = try ShotImage.bitmap(2048, 512)
  let cg = try #require(bitmap.makeImage())
  let bytes = try #require(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
  let small = try Media.decode(bytes, maxSize: 640)
  #expect(small.width == 640 && small.height == 160)
  #expect(throws: HistoryError.self) { try Media.decode(Data(), maxSize: 640) }
}

@MainActor private func compactResultsBitmap(_ results: Results) throws -> Data {
  _ = NSApplication.shared
  let frame = CGRect(x: 0, y: 0, width: 420, height: 240)
  let panel = SelectionUIPanel(
    contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  defer { panel.contentView = nil }
  let host = NSHostingView(rootView: ResultsView(model: results).environment(\.timeZone, .gmt))
  host.sizingOptions = []
  host.frame = frame
  panel.contentView = host
  panel.displayIfNeeded()
  host.layoutSubtreeIfNeeded()
  let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: frame))
  host.cacheDisplay(in: frame, to: bitmap)
  #expect(!panel.isVisible && !panel.isKeyWindow)
  return try #require(bitmap.representation(using: .png, properties: [:]))
}

@Test @MainActor func instantLastDigitFitsCompactRow() throws {
  func render(_ digit: String) throws -> Data {
    let results = Results()
    let value = "0." + String(repeating: "3", count: 37) + digit
    results.rows = [ResultRow(
      id: "instant", title: value, subtitle: Strings.calculation, symbol: "equal",
      group: Strings.instantResult, instantInput: "fixture")]
    return try compactResultsBitmap(results)
  }

  // A truncated value renders the same pixels for two distinct final digits.
  let first = try render("1")
  let second = try render("8")
  #expect(first != second)
}

@Test @MainActor func historyPreviewTimeSurvivesLongTitles() throws {
  func render(_ minutes: Int) throws -> Data {
    let clip = Clip(
      id: "example", date: Date(timeIntervalSince1970: 1_700_000_000 + Double(minutes * 60)),
      text: String(repeating: "Long history title 示例内容 ", count: 12), kind: .text, bytes: 512)
    let results = Results()
    results.history = true
    results.rows = HistoryFilter.all.rows([clip], query: "", recognize: false)
    return try compactResultsBitmap(results)
  }

  // Only the minutes change. A squeezed-out time leaves identical rows.
  let first = try render(0)
  let later = try render(35)
  #expect(first != later)
}

@Test func captureCommandMatchesDisplayedTitleAndShortName() {
  for query in [Strings.takeShot, Strings.capture, "Screenshot"] {
    #expect(Fuzzy.search([.capture], query: query).map(\.id) == ["capture"])
  }
}
