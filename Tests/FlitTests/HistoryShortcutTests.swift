import AppKit
import Carbon.HIToolbox
import Testing

@testable import Flit

@Test @MainActor func historyFilterShortcuts() async throws {
  try #require(Preferences.testSuite != nil)
  _ = NSApplication.shared
  let state = AppState()
  state.clipboard.entries = ClipKind.allCases.map {
    Clip(id: $0.rawValue, date: .now, text: "Example", kind: $0, bytes: 7)
  } + [Clip(id: "excluded", date: .now, text: "Other", kind: .text, bytes: 5)]
  let launcher = Launcher(state: state)
  let model = launcher.results
  let field = launcher.search
  let panel = try #require(field.window)
  field.stringValue = "EXAM"
  try #require(panel.makeFirstResponder(field))
  let editor = try #require(field.currentEditor() as? NSTextView)

  func key(_ code: Int, _ flags: NSEvent.ModifierFlags = [.option, .command]) -> Bool {
    launcher.handle(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
      windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
      isARepeat: false, keyCode: UInt16(code))!)
  }

  #expect(!key(kVK_ANSI_2))
  model.history = true
  for flags: NSEvent.ModifierFlags in [[], .command, .control, .option,
    [.option, .command, .shift], [.option, .command, .control], [.option, .command, .function]]
  {
    #expect(!key(kVK_ANSI_2, flags))
  }
  #expect(!key(kVK_ANSI_5))
  #expect(!key(kVK_ANSI_Keypad2))
  model.actionMode = true
  #expect(!key(kVK_ANSI_2))
  model.actionMode = false

  // Start from All, except when testing the return from Files to All.
  for (code, target) in [(kVK_ANSI_2, HistoryFilter.text), (kVK_ANSI_3, .image),
    (kVK_ANSI_4, .files), (kVK_ANSI_1, .all)]
  {
    let expected = target.rows(state.clipboard.entries, query: "EXAM", recognize: false).map(\.id)
    for direct in [true, false] {
      model.filterChanged?(target == .all ? .files : .all)
      model.rows = []
      if direct {
        try #require(key(code))
      } else {
        for _ in 0..<max(1, target.rawValue) { try #require(key(kVK_ANSI_F, .command)) }
      }
      for _ in 0..<100 where model.rows.map(\.id) != expected {
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(model.filter == target)
      #expect(model.rows.map(\.id) == expected)
      #expect(model.current?.id == expected.first)
      #expect(field.stringValue == "EXAM")
    }
  }
  try #require(key(kVK_ANSI_Y, .command))
  try #require(key(kVK_ANSI_3))
  for _ in 0..<100 where model.preview?.id != "image" {
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(model.preview?.id == "image" && model.current?.id == "image")
  try #require(key(kVK_ANSI_3))
  #expect(model.preview?.id == "image" && field.stringValue == "EXAM")
  try #require(key(kVK_Escape, []))
  try #require(key(kVK_ANSI_E, .command))
  #expect(model.renaming && !key(kVK_ANSI_3))
  try #require(key(kVK_Escape, []))
  editor.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0),
    replacementRange: editor.selectedRange())
  try #require(editor.hasMarkedText())
  #expect(!key(kVK_ANSI_3))
  #expect(model.filter == .image && !panel.isVisible)
}
