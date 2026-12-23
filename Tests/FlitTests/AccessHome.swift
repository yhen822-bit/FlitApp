import Foundation
import Testing

@testable import Flit

/// A synthetic Chrome folder under preferences of one test, with every reading watched by
/// the probe it hands to the model. No window and no NSApplication. Permission bits stand
/// in for a system that refuses or lets go of a folder; they say nothing about the system
/// prompts themselves.
@MainActor
struct AccessHome {
  let defaults: UserDefaults
  /// The synthetic Chrome folder, below the folder the test was given.
  let root: URL

  init(folder: String, defaults: UserDefaults) {
    self.defaults = defaults
    root = URL(fileURLWithPath: folder).appending(path: "Chrome", directoryHint: .isDirectory)
  }

  var state: URL { root.appending(path: "Local State") }
  var profile: URL { root.appending(path: "Profile 1", directoryHint: .isDirectory) }

  func place(_ name: String) -> URL { root.appending(path: name, directoryHint: .isDirectory) }
  func file(_ path: String) -> URL { root.appending(path: path) }

  /// The standard fixture with four places discovery finds: `Default` with both files, an
  /// empty place registered in Local State, `Profile 1`, and a place registered by its own
  /// name holding only the account file. Beside them: a guest and a system profile, a
  /// hidden place, a link to `Default` and a registered name that escapes the folder,
  /// none of which discovery may name. `History` files sit beside the icon stores.
  func write() throws {
    let manager = FileManager.default
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    try BookmarkFixture.write(to: root)
    try BookmarkFixture.writeFavicons(to: root)
    try BookmarkFixture.account.write(to: file("Default/AccountBookmarks"))
    for name in ["Team Work", "Empty", "System Profile", ".hidden"] {
      try manager.createDirectory(at: place(name), withIntermediateDirectories: true)
    }
    try BookmarkFixture.bar([BookmarkFixture.page("Team Ledger", "https://team.example.invalid/")])
      .write(to: file("Team Work/AccountBookmarks"))
    try BookmarkFixture.bar([BookmarkFixture.page("System", "https://system.example.invalid/")])
      .write(to: file("System Profile/Bookmarks"))
    try BookmarkFixture.bar([BookmarkFixture.page("Hidden", "https://hidden.example.invalid/")])
      .write(to: file(".hidden/Bookmarks"))
    try manager.createSymbolicLink(at: file("Alias"), withDestinationURL: place("Default"))
    let registered = ["Default", "Profile 1", "Team Work", "Empty", "Guest Profile", "System Profile", ".hidden", "Alias", "../Escape"]
    let state: [String: Any] = [
      "profile": ["info_cache": Dictionary(uniqueKeysWithValues: registered.map { ($0, ["name": $0]) })]
    ]
    try JSONSerialization.data(withJSONObject: state).write(to: self.state)
  }

  func launch(probe: BookmarkAccess.Probe? = nil) -> Bookmarks {
    // The retry stays at its default: a pass that comes by itself would fall inside a window.
    Bookmarks(defaults: defaults, root: root, probe: probe)
  }

  func wait(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<500 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("The bookmark model did not reach the expected state")
  }

  func indexed(_ model: Bookmarks) -> Bool {
    if case .indexed = model.status { return true }
    return false
  }

  func refuses(_ url: URL) { _ = chmod(url.path, 0o000) }
  func allows(_ url: URL) { _ = chmod(url.path, 0o700) }

  /// Refusal by permission bits must not outlive the run and stop the cleanup.
  func clean(restoring: Bool) {
    guard restoring else { return }
    for path in [root.path, profile.path] { _ = chmod(path, 0o700) }
  }
}
