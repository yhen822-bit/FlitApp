import AppKit
import SwiftUI
import Testing

@testable import Flit

@Test func updateRouteBelongsToGeneral() {
  #expect(SettingsPage.sidebar == [.general, .launcher, .apps, .clipboard, .capture, .selectionBar, .links, .windows])
  #expect(SettingsPage.allCases.count == 9)
  #expect(SettingsPage.selectionBar.label == (Strings.selectionBar, "text.cursor"))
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

// The General update section in its four states. Set FLIT_UPDATE_PREVIEW to also write images.
@Test @MainActor func generalUpdateSectionStates() async throws {
  try #require(Preferences.testSuite != nil)
  _ = NSApplication.shared
  let home = try UpdateHome.make(installWhenIdle: true)
  defer { home.clean() }
  let quietHome = try UpdateHome.make()
  defer { quietHome.clean() }
  let rig = UpdateRig.make(home)
  let state = AppState()
  state.updates = rig.updates
  state.clipboard.permissions = ControlPermissions(
    checkAX: { true }, checkPost: { true },
    requestPost: { Issue.record("Unexpected request"); return false })

  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 812, height: 636),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.alphaValue = 0
  window.ignoresMouseEvents = true
  window.orderFrontRegardless()
  defer { window.close() }
  let view = NSHostingView(rootView: SettingsView(state: state).defaultAppStorage(Preferences.current))
  window.contentView = view
  let output = ProcessInfo.processInfo.environment["FLIT_UPDATE_PREVIEW"]
  if let output {
    try FileManager.default.createDirectory(
      at: URL(fileURLWithPath: output, isDirectory: true), withIntermediateDirectories: true)
  }
  func show(_ name: String, _ size: CGSize, dark: Bool = false) async throws {
    window.setContentSize(size)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    state.settingsPage = .updates
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(150))
    view.layoutSubtreeIfNeeded()
    guard let output else { return }
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: output).appending(path: name + ".png"))
  }

  // A transient failure: the result, the retry time and the record agree.
  rig.offline = true
  rig.updates.tick()
  await rig.settle()
  let retry = UpdateStamp.text(rig.clock.addingTimeInterval(60))
  #expect(rig.updates.status == "暂时无法连接更新服务器，请检查网络，1 分钟后自动重试。")
  #expect(rig.updates.plan == retry + " 自动重试")
  #expect(rig.updates.events.map(\.label) == ["自动检查"])
  try await show("update-retry-light", CGSize(width: 812, height: 636))
  try await show("update-retry-dark", CGSize(width: 720, height: 510), dark: true)

  // Up to date: the next automatic check is four hours out.
  rig.offline = false
  rig.advance(60)
  rig.updates.tick()
  await rig.settle()
  let next = UpdateStamp.text(rig.clock.addingTimeInterval(14_400))
  #expect(rig.updates.status == "已是最新版本")
  #expect(rig.updates.lastSummary == UpdateStamp.text(rig.clock) + " · 已是最新版本")
  #expect(rig.updates.plan == next)
  try await show("update-current-light", CGSize(width: 812, height: 636))
  try await show("update-current-dark", CGSize(width: 720, height: 510), dark: true)

  // A release that only waits for the button.
  let quiet = UpdateRig.make(quietHome)
  state.updates = quiet.updates
  quiet.latest = published("v0.2.17")
  await quiet.updates.notes.load("v0.2.17") { _ in
    "更新内容\n" + String(repeating: "• 改进说明一行。\n", count: 12)
  }
  quiet.updates.check()
  await quiet.settle()
  #expect(quiet.updates.status == "发现正式版 0.2.17")
  #expect(quiet.updates.lastSummary == UpdateStamp.text(quiet.clock) + " · 发现正式版 0.2.17")
  #expect(quiet.updates.events.map(\.result) == ["发现正式版 0.2.17"])
  try await show("update-available-light", CGSize(width: 812, height: 636))
  #expect(quiet.updates.restartButtonVisible)
  try await show("update-available-dark", CGSize(width: 720, height: 510), dark: true)
  #expect(quiet.updates.restartButtonVisible)

  // A manual download adds a cancel button and a multiline status. The restart
  // action must stay in the viewport without a second scroll from the user.
  quiet.updates.canRestart = { _ in false }
  quiet.updates.download()
  await quiet.wait { quiet.updates.waiting }
  try await show("update-manual-small", CGSize(width: 720, height: 510))
  #expect(quiet.updates.restartButtonVisible)
  try await show("update-manual-default", CGSize(width: 812, height: 636))
  #expect(quiet.updates.restartButtonVisible)
  quiet.updates.task?.cancel()
  await quiet.settle()

  // Downloaded and verified, waiting for the machine to be idle.
  state.updates = rig.updates
  rig.latest = published("v0.2.18")
  rig.updates.canRestart = { _ in false }
  rig.advance(14_400)
  rig.updates.tick()
  await rig.wait { rig.updates.waiting }
  #expect(rig.updates.plan == "等待空闲后安装 0.2.18")
  #expect(rig.updates.events.map(\.label) == ["自动安装", "自动检查", "自动检查", "自动检查"])
  try await show("update-waiting-light", CGSize(width: 812, height: 636))
  try await show("update-waiting-dark", CGSize(width: 720, height: 510), dark: true)
  rig.updates.suspend()
  rig.updates.task?.cancel()
  await rig.settle()
}
