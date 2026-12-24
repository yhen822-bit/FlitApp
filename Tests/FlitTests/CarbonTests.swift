import AppKit
import Carbon.HIToolbox
import Foundation
import Testing

@testable import Flit

// Exercise the app's Carbon event target without synthesizing global keystrokes.
@MainActor
private func deliver(_ identifier: EventHotKeyID) throws {
  var event: EventRef?
  let status = CreateEvent(
    nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
    GetCurrentEventTime(), EventAttributes(kEventAttributeNone), &event)
  try #require(status == noErr)
  let hotkey = try #require(event)
  defer { ReleaseEvent(hotkey) }
  var value = identifier
  let parameter = SetEventParameter(
    hotkey, EventParamName(kEventParamDirectObject),
    EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &value)
  try #require(parameter == noErr)
  let delivered = SendEventToEventTarget(hotkey, GetApplicationEventTarget())
  try #require(delivered == noErr)
}

@Test @MainActor func registeredCommandsRouteToTheirNames() async throws {
  let registry = CarbonRegistry.shared
  let previous = registry.action
  defer { registry.action = previous }
  var delivered: [String] = []
  registry.action = { delivered.append($0) }
  let bindings =
    WindowCommand.supported.map(\.id) + [
      "launcher", "history", "capture", "app:org.yhen.flit.windowfixture",
    ]
  let shortcut = Shortcut(
    code: UInt32(kVK_F16),
    modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey), label: "F16")
  for name in bindings {
    try #require(registry.replace(name, shortcut))
    defer { _ = registry.replace(name, nil) }
    let identifier = try #require(registry.identifier(for: name))
    try deliver(identifier)
    let deadline = ContinuousClock.now + .seconds(1)
    while delivered.last != name && ContinuousClock.now < deadline { await Task.yield() }
    try #require(delivered.last == name)
    try #require(registry.replace(name, nil))
    try deliver(identifier)
  }
  await Task.yield()
  #expect(delivered == bindings)
}

@Test @MainActor func functionKeyRecording() throws {
  func key(_ code: Int, _ flags: NSEvent.ModifierFlags) throws -> Shortcut? {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: 0, context: nil, characters: "",
        charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: UInt16(code)))
    return Shortcut.capture(event)
  }
  #expect(try key(kVK_F1, [.function])?.title == "F1")
  #expect(try key(kVK_F12, [])?.modifiers == 0)
  #expect(try key(kVK_F20, [.command, .function])?.title == "⌘F20")
  #expect(try key(kVK_ANSI_A, []) == nil)
}

@Test @MainActor func shortcutModifierCombinations() throws {
  let modifiers: [(NSEvent.ModifierFlags, Int, String)] = [
    (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
    (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘"),
  ]
  for mask in 0..<16 {
    let selected = modifiers.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
    let flags = selected.reduce(NSEvent.ModifierFlags.capsLock) { $0.union($1.0) }
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
      context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false,
      keyCode: UInt16(kVK_Space)))
    let shortcut = Shortcut.capture(event)
    if mask == 0 {
      #expect(shortcut == nil)
    } else {
      let expected = selected.reduce(UInt32(0)) { $0 | UInt32($1.1) }
      #expect(shortcut?.modifiers == expected)
      #expect(shortcut?.title == selected.map(\.2).joined() + "Space")
    }
  }
}

@Test @MainActor func historyMigrationPreservesBindings() throws {
  let domain = "Flit.Test." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: domain))
  defer { defaults.removePersistentDomain(forName: domain) }
  let prefs = Preferences(defaults)
  let custom = Shortcut(code: 21, modifiers: 2048, label: "4")
  try prefs.write(["history": custom], key: "shortcuts")
  let keys = Hotkeys(preferences: prefs) { _, _ in true }
  #expect(keys.values["history"] == custom)
  #expect(prefs.read("shortcuts", fallback: [String: Shortcut]())["history"] == custom)
  defaults.removeObject(forKey: "historyShortcutInstalled")
  let unreadable = Data("fixture".utf8)
  defaults.set(unreadable, forKey: "shortcuts")
  let failed = Hotkeys(preferences: prefs) { _, _ in true }
  #expect(failed.error != nil)
  #expect(defaults.data(forKey: "shortcuts") == unreadable)
  #expect(defaults.object(forKey: "historyShortcutInstalled") == nil)
}

@Test @MainActor func legacyWindowBindingsSurvive() throws {
  let domain = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: domain))
  defer { defaults.removePersistentDomain(forName: domain) }
  let prefs = Preferences(defaults)
  let bindings = ["window.thirdMiddle": Shortcut.launcher, "window.left": Shortcut.history]
  try prefs.write(bindings, key: "shortcuts")
  try prefs.write(true, key: "historyShortcutInstalled")
  defaults.set(["window.left", "window.thirdMiddle"], forKey: "hiddenLauncherCommands")
  var registered: [String: Shortcut] = [:]
  let keys = Hotkeys(preferences: prefs) { id, key in registered[id] = key; return true }
  keys.start()
  #expect(registered == bindings)
  #expect(WindowCommand.allCases.count == 21)
  #expect(WindowCommand.allCases.contains(.fixedCenter))
  #expect(Set(WindowCommand.allCases).isDisjoint(with: WindowCommand.legacy))
  #expect(WindowCommand.supported.contains { $0.id == "window.thirdMiddle" })
  keys.assign(.launcher, to: WindowCommand.fixedCenter.id)
  #expect(keys.values == bindings)
  keys.assign(Shortcut(code: 21, modifiers: 2048, label: "4"), to: WindowCommand.fixedCenter.id)
  #expect(keys.values.count == 3)
  #expect(defaults.stringArray(forKey: "hiddenLauncherCommands") == ["window.left", "window.thirdMiddle"])
}
