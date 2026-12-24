import AppKit
import Carbon.HIToolbox
import os
import Testing

@testable import Flit

/// The id of the launcher's command that asks for the bookmarks of a session that waits.
let readCommand = "bookmark.read"
/// The preference that keeps a profile chosen while reading waits, by its path.
let pendingFolder = "chromeBookmarkFolderPath"
/// How a launch is told to read, as the preferences of three users leave them: the switch of
/// on-demand reading turned on, turned off, or never touched.
enum ReadingChoice { case onDemand, automatic, unchosen }

/// A launcher over a synthetic Chrome folder whose reading waits on demand, with the probe
/// of every reading. The panel is built and never shown: text goes in through the field
/// editor, keys through the launcher's own handler, and no browser is ever started. A Return
/// is delivered only to a row that opens nothing, whatever a test asks for.
@MainActor
struct DemandLauncher {
  /// The applications of the catalog: a browser and a notes application, named by their terms.
  static let fixture = URL(fileURLWithPath: "/Fixture")
  static let apps: [IndexedApp] = [
    IndexedApp(
      id: "example.chrome", name: "Google Chrome", version: "1", url: fixture, terms: ["google chrome"]),
    IndexedApp(id: "example.notes", name: "Zeta Notes", version: "1", url: fixture, terms: ["zeta notes"]),
  ]

  let state: AppState
  let launcher: Launcher
  let home: AccessHome
  let seen = OSAllocatedUnfairLock(initialState: [String]())
  var bookmarks: Bookmarks { state.bookmarks }
  var rows: [ResultRow] { launcher.results.rows }
  var text: String { launcher.search.stringValue }

  /// The switch on, reading as `reading` leaves it, nothing read yet, and `apps` in the catalog.
  init(home: AccessHome, reading: ReadingChoice = .onDemand, apps: [IndexedApp] = DemandLauncher.apps) throws {
    _ = NSApplication.shared
    self.home = home
    switch reading {
    case .onDemand: home.defaults.set(true, forKey: Bookmarks.onDemandKey)
    case .automatic: home.defaults.set(false, forKey: Bookmarks.onDemandKey)
    case .unchosen: break
    }
    home.defaults.set(true, forKey: Bookmarks.key)
    let seen = seen
    let model = home.launch { url in seen.withLock { $0.append(url.chromePath) } }
    model.deliver = { _, _ in }
    model.installed = { _ in URL(fileURLWithPath: "/Fixture/Example Browser.app") }
    let appState = AppState()
    appState.bookmarks = model
    appState.links.items = []
    appState.catalog.apps = apps
    state = appState
    launcher = Launcher(state: state)
    try #require(launcher.search.window?.makeFirstResponder(launcher.search) == true)
  }

  /// Typed as a user types it: through the field editor, so that the launcher hears of it.
  func type(_ text: String) throws {
    let field = launcher.search
    if field.currentEditor() == nil {
      try #require(field.window?.makeFirstResponder(field) == true)
    }
    let editor = try #require(field.currentEditor() as? NSTextView)
    editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
  }

  /// A key of the launcher's own: Return, Escape or an arrow, with `modifiers` if any.
  /// A Return is never delivered to a row that opens something: an application, a link or an
  /// instant result would be opened, run or written here, or bring up a dialog that nothing
  /// in this panel can answer. Only the command that asks and the settings command, which
  /// has no window to open, take one; with no row selected it is kept, as the launcher keeps
  /// a Return pressed ahead of its search.
  @discardableResult func key(_ code: Int, modifiers: NSEvent.ModifierFlags = []) -> Bool {
    if code == kVK_Return, let row = launcher.results.current,
      row.id != readCommand, row.id != "settings"
    {
      Issue.record("A Return was not delivered: the row would open something (\(row.id))")
      return false
    }
    return launcher.handle(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: launcher.search.window?.windowNumber ?? 0, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!)
  }

  /// Every path of the folder the probe was asked for, in order.
  var paths: [String] { seen.withLock { $0 } }

  /// Waits for the list to reach a state, as a search that is on its way.
  func settle(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<300 {
      try await Task.sleep(for: .milliseconds(10))
      if condition() { return }
    }
    Issue.record("The launcher did not reach the expected state; rows: \(rows.map(\.id))")
  }

  func clean() {
    launcher.hide()
    bookmarks.setEnabled(false)
  }
}
