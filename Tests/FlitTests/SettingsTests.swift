import AppKit
import SwiftUI
import Testing

@testable import Flit

@Test func updateRouteBelongsToGeneral() {
  #expect(SettingsPage.sidebar == [.general, .launcher, .apps, .clipboard, .capture, .links, .windows])
  #expect(SettingsPage.updates.selection == .general)
  #expect(SettingsPage.updates.label.name == Strings.general)
  for page in SettingsPage.sidebar { #expect(page.selection == page) }
}

@Test(arguments: [false, true]) @MainActor
func generalAndUpdateScrollDestinations(granted: Bool) async throws {
  try #require(Preferences.testSuite != nil)
  _ = NSApplication.shared
  let state = AppState()
  state.clipboard.permissions = ControlPermissions(
    checkAX: { granted }, checkPost: { granted },
    requestPost: { Issue.record("Unexpected request"); return false })
  let release = Release(tag_name: "v1.2.3", draft: false, prerelease: false, assets: [])
  await state.updates.notes.load(release.tag_name) { _ in
    String(repeating: "Release notes\n", count: 80)
  }

  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 812, height: granted ? 636 : 604),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  let view = NSHostingView(rootView: SettingsView(state: state).defaultAppStorage(Preferences.current))
  window.contentView = view
  if granted {
    // An ordered window updates its clip view later than an offscreen layout pass.
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.orderFrontRegardless()
  }
  func scrollViews(in root: NSView) -> [NSScrollView] {
    let children = root.subviews.flatMap { scrollViews(in: $0) }
    return (root as? NSScrollView).map { [$0] + children } ?? children
  }
  func layout() async throws {
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(150))
    view.layoutSubtreeIfNeeded()
  }
  try await layout()
  let form = try #require(scrollViews(in: view).first)
  #expect(form.contentView.bounds.minY == 0)

  // Start a check, then deliver the release after the form has already scrolled.
  state.settingsPage = .updates
  try await layout()
  state.updates.release = release
  state.updates.status = state.updates.availableStatus
  try await layout()
  #expect(state.updates.restartButtonVisible)
  window.setContentSize(CGSize(width: 720, height: 510))
  try await layout()
  #expect(state.updates.restartButtonVisible)
  let notes = try #require(scrollViews(in: view).dropFirst().first)
  let bottom = try #require(notes.documentView).bounds.height - notes.contentView.bounds.height
  try #require(bottom > 0)
  let position = form.contentView.bounds.minY
  notes.contentView.scroll(to: CGPoint(x: 0, y: bottom))
  notes.reflectScrolledClipView(notes.contentView)
  try await layout()
  #expect(abs(notes.contentView.bounds.minY - bottom) < 1)
  #expect(form.contentView.bounds.minY == position)
  #expect(state.updates.restartButtonVisible)

  // A second menu request must work even if the route did not change.
  form.contentView.scroll(to: .zero)
  form.reflectScrolledClipView(form.contentView)
  try await layout()
  #expect(!state.updates.restartButtonVisible)
  state.settingsPage = .updates
  try await layout()
  #expect(state.updates.restartButtonVisible)
  state.settingsPage = .general
  try await layout()
  #expect(form.contentView.bounds.minY == 0)
  #expect(!state.updates.restartButtonVisible)

  // Manually scrolling to the actions in General also permits a manual restart.
  let end = try #require(form.documentView).bounds.height - form.contentView.bounds.height
  form.contentView.scroll(to: CGPoint(x: 0, y: end))
  form.reflectScrolledClipView(form.contentView)
  try await layout()
  #expect(state.updates.restartButtonVisible)
  state.settingsPage = .launcher
  try await layout()
  #expect(!state.updates.restartButtonVisible)
  state.settingsPage = .updates
  try await layout()
  #expect(state.updates.restartButtonVisible)
  #expect(state.updates.release?.tag_name == release.tag_name)
}
