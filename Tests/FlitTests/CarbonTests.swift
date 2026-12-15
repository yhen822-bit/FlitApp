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
