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
    WindowCommand.allCases.map(\.id) + [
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
