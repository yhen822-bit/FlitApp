import Carbon.HIToolbox
import SwiftUI

struct Shortcut: Codable, Equatable, Sendable {
  let code: UInt32
  let modifiers: UInt32
  let label: String

  static let history = Shortcut(
    code: UInt32(kVK_ANSI_V), modifiers: UInt32(optionKey | shiftKey), label: "V")
  static let launcher = Shortcut(
    code: UInt32(kVK_Space), modifiers: UInt32(optionKey), label: "Space")
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.code == rhs.code && lhs.modifiers == rhs.modifiers
  }

  private static let modifiersTable: [(NSEvent.ModifierFlags, Int, String)] = [
    (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
    (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘"),
  ]
  private static let functionKeys = [
    kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
    kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
  ]
  private static let labels = [
    kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←",
    kVK_RightArrow: "→", kVK_DownArrow: "↓", kVK_UpArrow: "↑", kVK_Delete: "⌫",
  ]

  var title: String {
    var result = ""
    for (_, mask, symbol) in Self.modifiersTable where modifiers & UInt32(mask) != 0 {
      result += symbol
    }
    return result + label
  }

  static func capture(_ event: NSEvent) -> Self? {
    var bits: UInt32 = 0
    for (flag, mask, _) in modifiersTable where event.modifierFlags.contains(flag) {
      bits |= UInt32(mask)
    }
    if let index = functionKeys.firstIndex(of: Int(event.keyCode)) {
      return Self(code: UInt32(event.keyCode), modifiers: bits, label: "F" + String(index + 1))
    }
    guard bits != 0, let key = event.charactersIgnoringModifiers, !key.isEmpty else { return nil }
    return Self(
      code: UInt32(event.keyCode), modifiers: bits,
      label: labels[Int(event.keyCode)] ?? key.uppercased())
  }
}

@MainActor
final class CarbonRegistry {
  static let shared = CarbonRegistry()
  private var handler: EventHandlerRef?
  private var bindings: [String: (UInt32, EventHotKeyRef)] = [:]
  private var counter: UInt32 = 0
  var action: ((String) -> Void)?

  private init() {
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard),
      eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        var key = EventHotKeyID()
        let status = GetEventParameter(
          event, EventParamName(kEventParamDirectObject),
          EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
        guard status == noErr, key.signature == 0x466C_6974 else {
          return OSStatus(eventNotHandledErr)
        }
        let id = key.id
        Task { @MainActor in CarbonRegistry.shared.receive(id) }
        return noErr
      }, 1, &spec, nil, &handler)
  }

  func identifier(for name: String) -> EventHotKeyID? {
    guard let binding = bindings[name] else { return nil }
    return EventHotKeyID(signature: 0x466C_6974, id: binding.0)
  }

  private func receive(_ id: UInt32) {
    if let name = bindings.first(where: { $0.value.0 == id })?.key { action?(name) }
  }

  // Acquire the new combination before releasing the last good one.
  func replace(_ name: String, _ shortcut: Shortcut?) -> Bool {
    var replacement: EventHotKeyRef?
    if let shortcut {
      counter &+= 1
      let id = EventHotKeyID(signature: 0x466C_6974, id: counter)
      guard handler != nil,
        RegisterEventHotKey(
          shortcut.code, shortcut.modifiers, id,
          GetApplicationEventTarget(), 0, &replacement) == noErr
      else { return false }
    }
    if let old = bindings.removeValue(forKey: name) { UnregisterEventHotKey(old.1) }
    if let replacement { bindings[name] = (counter, replacement) }
    return true
  }
}

@MainActor @Observable
final class Hotkeys {
  private(set) var values: [String: Shortcut]
  var recording: String?
  private(set) var unavailable: Set<String> = []
  private var lastFailure: (id: String, message: String)?
  var error: String? { lastFailure?.message ?? (unavailable.isEmpty ? nil : Strings.conflict) }

  func message(for id: String) -> String? {
    if let lastFailure, lastFailure.id == id { return lastFailure.message }
    return unavailable.contains(id) ? Strings.conflict : nil
  }

  private let preferences: Preferences
  private let replace: (String, Shortcut?) -> Bool
  private var monitor: Any?

  /// Bindings of a removed feature. An older version stored them next to the
  /// others; they stay for a rollback but are never registered, recorded or
  /// treated as a conflict, so the key combination is free for another command.
  static let retired: Set<String> = ["selection.toolbar"]

  init(preferences: Preferences = Preferences(), replace: @escaping (String, Shortcut?) -> Bool) {
    self.preferences = preferences
    self.replace = replace
    values = preferences.read("shortcuts", fallback: ["launcher": .launcher])
    if !preferences.read("historyShortcutInstalled", fallback: false) {
      // Never replace a custom binding or overwrite unreadable preferences during migration.
      if let data = preferences.defaults.data(forKey: "shortcuts"),
        (try? JSONDecoder().decode([String: Shortcut].self, from: data)) == nil
      {
        lastFailure = ("history", Strings.failed)
        return
      }
      if values["history"] == nil && !values.values.contains(.history) {
        values["history"] = .history
      }
      do {
        try preferences.write(values, key: "shortcuts")
        try preferences.write(true, key: "historyShortcutInstalled")
      } catch { lastFailure = ("history", Strings.failed) }
    }
  }

  private var active: [String: Shortcut] {
    values.filter { !Self.retired.contains($0.key) && !gated.contains($0.key) }
  }

  /// Bindings whose feature is switched off. They stay saved and are neither
  /// registered nor treated as a conflict until the feature is switched on.
  private var gated: Set<String> = []

  func start() {
    for (id, shortcut) in active {
      if !replace(id, shortcut) { unavailable.insert(id) }
    }
  }

  /// Registers a saved binding, or releases it, with the feature it belongs to.
  func setEnabled(_ enabled: Bool, for id: String) {
    guard !Self.retired.contains(id) else { return }
    if enabled {
      gated.remove(id)
      guard let shortcut = values[id] else { unavailable.remove(id); return }
      if replace(id, shortcut) { unavailable.remove(id) } else { unavailable.insert(id) }
    } else {
      gated.insert(id)
      unavailable.remove(id)
      _ = replace(id, nil)
    }
  }

  /// Offers a combination to a feature the user just switched on, when nothing
  /// else in use has it. An existing binding is never replaced.
  func installDefault(_ shortcut: Shortcut, for id: String) {
    guard values[id] == nil, !active.contains(where: { $0.key != id && $0.value == shortcut })
    else { return }
    assign(shortcut, to: id)
  }

  func assign(_ shortcut: Shortcut?, to id: String) {
    guard !Self.retired.contains(id) else { return }
    cancel()
    lastFailure = nil
    if shortcut == values[id] {
      if unavailable.contains(id), gated.contains(id) || replace(id, shortcut) {
        unavailable.remove(id)
      }
      return
    }
    guard !active.contains(where: { $0.key != id && $0.value == shortcut }),
      gated.contains(id) || replace(id, shortcut)
    else {
      lastFailure = (id, Strings.conflict)
      return
    }
    var updated = values
    updated[id] = shortcut
    do {
      try preferences.write(updated, key: "shortcuts")
      values = updated
      unavailable.remove(id)
    } catch {
      if gated.contains(id) {
        unavailable.remove(id)
      } else if !replace(id, values[id]) {
        _ = replace(id, nil)
        unavailable.insert(id)
      } else {
        unavailable.remove(id)
      }
      lastFailure = (id, Strings.failed)
    }
  }

  func cancel() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    recording = nil
  }

  // Registered combinations are delivered by Carbon before the local key monitor.
  func consumeRecording(_ binding: String) -> Bool {
    guard let recording else { return false }
    if let shortcut = values[binding] { assign(shortcut, to: recording) }
    return true
  }

  func record(_ name: String) {
    guard !Self.retired.contains(name) else { return }
    cancel()
    recording = name
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      if event.keyCode == kVK_Escape {
        self?.cancel()
      } else if let shortcut = Shortcut.capture(event) {
        self?.assign(shortcut, to: name)
      } else {
        NSSound.beep()
      }
      return nil
    }
  }
}

struct ShortcutRow: View {
  let keys: Hotkeys
  let name: String
  let title: String
  let initial: Shortcut?

  var body: some View {
    VStack(alignment: .leading) {
      LabeledContent(title) {
        Button {
          if keys.recording == name { keys.cancel() } else { keys.record(name) }
        } label: {
          if keys.recording == name {
            Text(Strings.recording).foregroundStyle(Color.accentColor)
          } else if let value = keys.values[name] {
            KeyCap(value.title)
          } else {
            Label(Strings.record, systemImage: "plus").font(.callout).foregroundStyle(.secondary)
              .padding(.horizontal, 9).padding(.vertical, 4).background(
                .primary.opacity(0.05), in: Capsule())
          }
        }.buttonStyle(.plain)
        Menu {
          Button(Strings.clear) { keys.assign(nil, to: name) }.disabled(keys.values[name] == nil)
          Button(Strings.reset) { keys.assign(initial, to: name) }
        } label: {
          Label(Strings.more, systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      }
      if let message = keys.message(for: name) {
        HStack {
          Text(message).foregroundStyle(.red)
          if keys.unavailable.contains(name) {
            Button(Strings.retry) { keys.assign(keys.values[name], to: name) }
          }
        }
      }
    }
    .onDisappear { if keys.recording == name { keys.cancel() } }
  }
}
