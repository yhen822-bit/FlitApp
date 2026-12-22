import AppKit
import Carbon.HIToolbox
import Testing

@testable import Flit

private struct Fixture: Error {}

private func isolated() throws -> (domain: String, defaults: UserDefaults, prefs: Preferences) {
  let domain = "Flit.Test." + UUID().uuidString
  guard let defaults = UserDefaults(suiteName: domain) else { throw Fixture() }
  return (domain, defaults, Preferences(defaults))
}

// What 0.5.15 stored for a user who had the toolbar, the mouse gesture, the
// double Option tap, compatibility mode and network actions all switched on.
private func legacySelectionState(_ defaults: UserDefaults, binding: Shortcut) throws {
  defaults.set(
    try JSONSerialization.data(withJSONObject: [
      "enabled": true, "mouseSelection": true, "doubleOption": true, "delayMilliseconds": 0,
      "order": [], "hidden": [], "excludedApps": [], "compatibilityMode": true,
      "networkEnabled": true, "allowedLinks": [], "targetLanguage": "zh-Hans",
    ]), forKey: "selectionPreferences")
  defaults.set(true, forKey: "selectionShortcutInstalled")
  guard let data = defaults.data(forKey: "shortcuts") else { throw Fixture() }
  var shortcuts = try JSONDecoder().decode([String: Shortcut].self, from: data)
  shortcuts["selection.toolbar"] = binding
  defaults.set(try JSONEncoder().encode(shortcuts), forKey: "shortcuts")
}

private func savedShortcuts(_ defaults: UserDefaults) throws -> [String: Shortcut] {
  guard let data = defaults.data(forKey: "shortcuts") else { throw Fixture() }
  return try JSONDecoder().decode([String: Shortcut].self, from: data)
}

private let spare = Shortcut(
  code: UInt32(kVK_F16), modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey), label: "F16")
private let optionD = Shortcut(code: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey), label: "D")

// Upgrading keeps everything the previous version stored, releases the retired
// combination and never registers, records or reports the retired binding.
@Test @MainActor func upgradeRetiresTheSelectionBinding() throws {
  let (domain, defaults, prefs) = try isolated()
  defer { defaults.removePersistentDomain(forName: domain) }
  let others = ["launcher": Shortcut.launcher, "history": .history, "capture": spare]
  try prefs.write(others, key: "shortcuts")
  try prefs.write(true, key: "historyShortcutInstalled")
  try legacySelectionState(defaults, binding: optionD)
  defaults.set(6, forKey: "edge")
  let stored = defaults.persistentDomain(forName: domain) ?? [:]
  let legacy = defaults.data(forKey: "selectionPreferences")

  var registered: [String: Shortcut] = [:]
  let keys = Hotkeys(preferences: prefs) { id, shortcut in
    if let shortcut { registered[id] = shortcut } else { registered.removeValue(forKey: id) }
    return true
  }
  #expect(keys.values["selection.toolbar"] == optionD)
  keys.start()
  #expect(registered == others)
  #expect(keys.error == nil && keys.unavailable.isEmpty)
  // Starting changed nothing on disk: a rollback reads the previous values.
  #expect(NSDictionary(dictionary: defaults.persistentDomain(forName: domain) ?? [:]).isEqual(to: stored))

  // The released combination is free for another command.
  keys.assign(optionD, to: "capture")
  #expect(keys.message(for: "capture") == nil && keys.error == nil)
  #expect(registered["capture"] == optionD)
  #expect(defaults.data(forKey: "selectionPreferences") == legacy)
  #expect(defaults.object(forKey: "selectionShortcutInstalled") as? Bool == true)
  #expect(defaults.integer(forKey: "edge") == 6)
  // The retired entry is still saved next to the others for an older version.
  let persisted = try savedShortcuts(defaults)
  #expect(persisted["capture"] == optionD && persisted["selection.toolbar"] == optionD)
  #expect(persisted["launcher"] == .launcher && persisted["history"] == .history)

  // Neither recording nor assignment can bring the retired name back.
  keys.record("selection.toolbar")
  #expect(keys.recording == nil)
  keys.assign(.launcher, to: "selection.toolbar")
  #expect(registered["selection.toolbar"] == nil && keys.values["selection.toolbar"] == optionD)
  #expect(!keys.consumeRecording("selection.toolbar"))
  #expect(!registered.keys.contains { $0.hasPrefix("selection.") })
}

// A fresh installation stores nothing for the removed feature.
@Test @MainActor func freshInstallHasNoSelectionBinding() throws {
  let (domain, defaults, prefs) = try isolated()
  defer { defaults.removePersistentDomain(forName: domain) }
  var registered: [String: Shortcut] = [:]
  let keys = Hotkeys(preferences: prefs) { id, shortcut in registered[id] = shortcut; return true }
  keys.start()
  #expect(registered == ["launcher": .launcher, "history": .history])
  #expect(defaults.object(forKey: "selectionShortcutInstalled") == nil)
  #expect(defaults.object(forKey: "selectionPreferences") == nil)
  #expect(!keys.values.keys.contains { $0.hasPrefix("selection.") })
}

// With the real registry, the retired combination is never handed to Carbon,
// while the other bindings of the same stored set are. The combinations are
// unused elsewhere so that parallel tests never compete for them.
@Test @MainActor func retiredBindingNeverReachesCarbon() throws {
  let (domain, defaults, prefs) = try isolated()
  defer { defaults.removePersistentDomain(forName: domain) }
  let registry = CarbonRegistry.shared
  func function(_ code: Int) -> Shortcut {
    Shortcut(code: UInt32(code), modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey), label: "F")
  }
  let binding = function(kVK_F18)
  // Binding names no other test registers, so a parallel run never removes them.
  let names = ["fixture.history", "fixture.window", "fixture.capture"]
  try prefs.write([names[0]: function(kVK_F19), names[1]: function(kVK_F20)], key: "shortcuts")
  try legacySelectionState(defaults, binding: binding)
  let keys = Hotkeys(preferences: prefs) { registry.replace($0, $1) }
  defer { for id in names { _ = registry.replace(id, nil) } }
  keys.start()
  #expect(keys.unavailable.isEmpty)
  #expect(registry.identifier(for: "selection.toolbar") == nil)
  #expect(registry.identifier(for: names[0]) != nil)
  #expect(registry.identifier(for: names[1]) != nil)
  // The combination the previous version reserved is now taken by another command.
  keys.assign(binding, to: names[2])
  #expect(keys.message(for: names[2]) == nil && keys.unavailable.isEmpty)
  #expect(registry.identifier(for: names[2]) != nil)
}

// An all-on legacy configuration changes nothing at startup: no panel, no
// result, no capture, no registered name, and a clipboard with no pause that
// records the next ordinary copy. No input is synthesized for this.
@Test(.privateBoard) @MainActor func legacyConfigurationChangesNothing() async throws {
  try #require(Preferences.testSuite != nil)
  _ = NSApplication.shared
  let (domain, defaults, prefs) = try isolated()
  defer { defaults.removePersistentDomain(forName: domain) }
  let only: [String: Shortcut] = ["launcher": .launcher]
  try prefs.write(only, key: "shortcuts")
  try legacySelectionState(defaults, binding: optionD)
  var registered: Set<String> = []
  let keys = Hotkeys(preferences: prefs) { id, _ in registered.insert(id); return true }
  keys.start()
  // The history default is installed for a new domain; nothing else is registered.
  #expect(registered == ["launcher", "history"])
  keys.cancel()

  let state = AppState()
  let launcher = Launcher(state: state)
  let owner = state.shots
  let board = Board.current
  let count = board.changeCount
  try await Task.sleep(for: .milliseconds(450))
  #expect(!owner.text.visible && !owner.text.panel.isVisible)
  #expect(!launcher.visible && launcher.search.window?.isVisible != true)
  #expect(!owner.capturing && owner.pins.panels.isEmpty)
  #expect(board.changeCount == count && state.clipboard.entries.isEmpty)
  #expect(state.clipboard.message == nil)
  // Recording was never paused: the next ordinary copy is accepted, once.
  #expect(state.clipboard.consumeChange(count + 1, excluded: false, secure: false))
  #expect(!state.clipboard.consumeChange(count + 1, excluded: false, secure: false))
  launcher.hide()
}
