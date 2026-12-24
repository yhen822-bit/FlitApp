import AppKit
import SwiftUI
import Testing

@testable import Flit

/// Opt-in manual check of the production settings section and the actual system picker.
/// The operator confirms the synthetic folder. No button is pressed programmatically.
@Test @MainActor func bookmarkFolderConfirmationManual() async throws {
  guard ProcessInfo.processInfo.environment["FLIT_BOOKMARK_PANEL_MANUAL"] == "1" else { return }
  let h = try BookmarkSearch()
  defer { h.clean() }
  let managed = h.root.appending(path: "Chrome", directoryHint: .isDirectory)
  try BookmarkFixture.write(to: managed)
  // A user who chose that every launch reads.
  h.defaults.set(false, forKey: Bookmarks.onDemandKey)
  let m = Bookmarks(defaults: h.defaults, root: h.root, policy: { managed })
  defer { m.setEnabled(false) }
  try #require(chmod(managed.path, 0) == 0)
  defer { _ = chmod(managed.path, 0o700) }
  m.setEnabled(true)
  try await h.waitForIndex { m.rootDenied && !m.running }
  try #require(m.status == .unavailable(.denied))
  // Restore POSIX access before showing the picker. This does not simulate system consent.
  try #require(chmod(managed.path, 0o700) == 0)
  h.state.bookmarks = m
  h.state.settingsPage = .launcher
  let view = SettingsView(state: h.state).defaultAppStorage(h.defaults)
  let window = NSWindow(contentViewController: NSHostingController(rootView: view))
  window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
  window.titlebarAppearsTransparent = true
  window.setContentSize(NSSize(width: 812, height: 636))
  window.isReleasedWhenClosed = false
  defer { window.close() }
  window.title = "Flit · Chrome"
  window.center()
  window.makeKeyAndOrderFront(nil)
  for _ in 0..<1200 {
    if !window.isVisible || (!m.running && !m.rootDenied) { break }
    try await Task.sleep(for: .milliseconds(100))
  }
  try #require(!m.manual && m.selectionError == nil)
  let reference = try #require(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder"))
  #expect(URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: reference)?.path == managed.chromePath)
  #expect(m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false))
  let cold = Bookmarks(defaults: h.defaults, root: h.root, policy: { managed })
  defer { cold.setEnabled(false) }
  await cold.refresh()
  #expect(cold.status == m.status && !cold.manual)
}
