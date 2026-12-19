import AppKit
import Carbon.HIToolbox
import Testing
import SwiftUI
import os

@testable import Flit

private func metadata(_ names: [String]) throws -> Data {
  let keys = Dictionary(uniqueKeysWithValues: names.map { ($0, ["name": "Ignored"]) })
  return try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": keys]])
}

@Test @MainActor func bookmarkDiscoveryMetadata() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let root = h.root
  let manager = FileManager.default
  let state = root.appending(path: "Local State")
  let extra = "Team %2F #1"
  for name in [extra, "System Profile", "Other", ".hidden", "Nested/Inside", "Profile "] {
    let dir = root.appending(path: name)
    try manager.createDirectory(at: dir, withIntermediateDirectories: true)
    try BookmarkFixture.account.write(to: dir.appending(path: "AccountBookmarks"))
  }
  try manager.createSymbolicLink(
    at: root.appending(path: "Redirect"), withDestinationURL: root.appending(path: "Other"))
  try metadata([
    extra, "Default", "Profile 1", "System Profile", "Guest Profile", ".hidden",
    "/", "..", "../Other", "Nested/Inside", "Nested\\Inside", "Other\0", "Redirect",
    root.appending(path: "Other").path,
  ]).write(to: state)
  let found = await BookmarkSource().read(root: root)
  #expect(Set(found.profiles.map(\.lastPathComponent)) == ["Default", "Profile 1", extra])
  #expect(found.covered == 3 && found.issue == .linked)
  try metadata([extra]).write(to: state)
  let m = h.bookmarks
  m.setEnabled(true)
  try await h.waitForIndex { m.index.entries.count == 9 }
  #expect(m.status == .indexed(count: 9, profiles: 3, partial: false, truncated: false))
  #expect(!m.offersFallback)
  try Data("{".utf8).write(to: state, options: .atomic)
  try await h.waitForIndex { m.index.entries.count == 6 }
  try metadata([extra]).write(to: state)
  try await h.waitForIndex { m.index.entries.count == 9 }
  try manager.removeItem(at: state)
  try metadata([extra]).write(to: root.appending(path: "Outside"))
  try manager.createSymbolicLink(at: state, withDestinationURL: root.appending(path: "Outside"))
  await m.refresh(force: true)
  try await h.waitForIndex { m.index.entries.count == 6 }
  #expect(ChromeProfiles.registered(in: root).isEmpty)
}

@Test @MainActor func bookmarkDiscoveryDiagnostics() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let manager = FileManager.default
  let m = h.bookmarks
  try manager.removeItem(at: h.root)
  m.setEnabled(true)
  try await h.waitForIndex { m.status == .missing }
  let folder = h.root.appending(path: "Default")
  try manager.createDirectory(at: folder, withIntermediateDirectories: true)
  await m.refresh()
  #expect(m.status == .unavailable(.noFiles))
  let file = folder.appending(path: "Bookmarks")
  let encrypted = folder.appending(path: "EncryptedAccountBookmarks2")
  try BookmarkFixture.account.write(to: encrypted)
  await m.refresh()
  #expect(m.status == .unavailable(.encrypted) && m.index.isEmpty)
  try manager.createSymbolicLink(at: file, withDestinationURL: encrypted)
  await m.refresh()
  #expect(m.status == .unavailable(.linked))
  try manager.removeItem(at: file)
  try manager.createDirectory(at: file, withIntermediateDirectories: false)
  await m.refresh()
  #expect(m.status == .unavailable(.invalidPath))
  try manager.removeItem(at: file)
  try Data("{".utf8).write(to: file)
  await m.refresh()
  #expect(m.status == .unavailable(.unreadable))
  try BookmarkFixture.bar([]).write(to: file)
  await m.refresh()
  #expect(m.status == .indexed(count: 0, profiles: 1, partial: false, truncated: false))
  try BookmarkFixture.account.write(to: file)
  try Data("{".utf8).write(to: folder.appending(path: "AccountBookmarks"))
  await m.refresh(force: true)
  #expect(m.status == .indexed(count: 4, profiles: 1, partial: true, truncated: false))
  #expect(m.statusText.contains(Strings.bookmarksPartial))
  #expect(BookmarkIssue(EACCES) == .denied && BookmarkIssue(EPERM) == .denied)
  #expect(BookmarkIssue(ELOOP) == .linked)
}

@Test @MainActor func bookmarkDiscoveryForcedRetry() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let file = h.root.appending(path: "Default/Bookmarks")
  let valid = BookmarkFixture.standard
  let date = Date(timeIntervalSince1970: 1_700_000_000)
  func write(_ data: Data) throws {
    try data.write(to: file)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
  }
  try await h.enable()
  try write(Data(repeating: 0, count: valid.count))
  let stamp = FileStamp(file)
  let m = h.bookmarks
  await m.refresh()
  #expect(m.index.entries.count == 6 && m.statusText.contains(Strings.bookmarksPartial))
  try write(valid)
  try #require(FileStamp(file) == stamp)
  await m.refresh()
  #expect(m.statusText.contains(Strings.bookmarksPartial))
  await m.refresh(force: true)
  #expect(m.index.entries.count == 6 && !m.statusText.contains(Strings.bookmarksPartial))
}

@Test @MainActor func bookmarkDiscoverySelection() async throws {
  let h = try BookmarkSearch(favicons: true)
  defer { h.clean() }
  let m = h.bookmarks
  let folder = h.root.appending(path: "Other/Default", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let address = "https://docs.example.invalid/guide"
  try BookmarkFixture.bar([BookmarkFixture.page("Only here", address)])
    .write(to: folder.appending(path: "AccountBookmarks"))
  try BookmarkFixture.favicons([.init(address, png: BookmarkFixture.Ink.blue.png)])
    .write(to: folder.appending(path: "Favicons"))
  try await h.enable()
  try h.showWithoutTakingFocus()
  h.replace("zeta docs")
  try await h.settle { h.results.current?.title == "Zeta Docs" }
  try #require(h.key(kVK_ANSI_K, flags: .command))
  let id = try #require(m.index.rows.first { $0.title == "Zeta Docs" }?.id)
  let old = try #require(m.icons.request(for: id))
  await m.icons.load(old)
  #expect(m.icons.image(for: id).flatMap(BookmarkFixture.color) == .red)
  await m.selectFolder(folder)
  try #require(m.manual && m.selectionError == nil)
  #expect(!h.results.actionMode && h.opened.addresses.isEmpty)
  #expect(m.index.rows.map(\.title) == ["Only here"])
  await m.icons.load(old)
  #expect(m.icons.image(for: id) == nil)
  let current = try #require(m.icons.request(for: id))
  await m.icons.load(current)
  #expect(m.icons.image(for: id).flatMap(BookmarkFixture.color) == .blue)
  let cold = Bookmarks(defaults: h.defaults, root: h.root)
  cold.start()
  try await h.waitForIndex { cold.index.rows.map(\.title) == ["Only here"] }
  #expect(cold.manual)
  cold.setEnabled(false)
  m.setEnabled(false)
  try BookmarkFixture.account.write(to: folder.appending(path: "Bookmarks"))
  await m.refresh(force: true)
  #expect(m.status == .off && m.index.isEmpty && m.icons.images.isEmpty)
  m.setEnabled(true)
  try await h.waitForIndex { m.index.entries.count == 4 }
  let another = h.root.appending(path: "Profile 1")
  let pending = Task { await m.selectFolder(another) }
  await Task.yield()
  await m.selectFolder(nil)
  await pending.value
  try await h.waitForIndex { m.index.entries.count == 6 }
  #expect(!m.manual && !Bookmarks(defaults: h.defaults, root: h.root).manual)
}

@Test @MainActor func bookmarkDiscoveryPolicySwitch() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  for path in ["/", "../Escape", "//network", "/tmp/../escape", "/tmp/\0", "/${unknown}"] {
    #expect(ChromeProfiles.localFolder(path) == nil)
  }
  let custom = h.root.appending(path: "Managed", directoryHint: .isDirectory)
  let folder = custom.appending(path: "Default")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try BookmarkFixture.account.write(to: folder.appending(path: "Bookmarks"))
  let policy = OSAllocatedUnfairLock(initialState: ChromeProfiles.localFolder(custom.path))
  let m = Bookmarks(defaults: h.defaults, root: h.root, policy: { policy.withLock { $0 } })
  m.setEnabled(true)
  defer { m.setEnabled(false) }
  try await h.waitForIndex { m.index.entries.count == 4 }
  policy.withLock { $0 = nil }
  await m.refresh(force: true)
  #expect(m.index.entries.count == 6)
  policy.withLock { $0 = custom }
  await m.refresh()
  #expect(m.index.entries.count == 4)
}

@Test @MainActor func bookmarkDiscoveryPreviews() async throws {
  guard let path = ProcessInfo.processInfo.environment["FLIT_PROFILE_PREVIEW"] else { return }
  let h = try BookmarkSearch()
  defer { h.clean() }
  let output = URL(filePath: path, directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
  let m = h.bookmarks
  func capture(_ name: String, dark: Bool = false) async throws {
    let view = NSHostingView(rootView: Form { LauncherBookmarkSection(bookmarks: m) }.formStyle(.grouped))
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 554, height: 318),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(300))
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    try data.write(to: output.appending(path: name + ".png"))
  }
  try await h.enable()
  try await capture("auto")
  let folder = h.root.appending(path: "Default")
  try FileManager.default.removeItem(at: folder.appending(path: "Bookmarks"))
  try FileManager.default.removeItem(at: h.root.appending(path: "Profile 1/Bookmarks"))
  try Data().write(to: folder.appending(path: "EncryptedBookmarks2"))
  await m.refresh(force: true)
  try await capture("encrypted", dark: true)
  await m.selectFolder(folder)
  try await capture("manual")
}

@Test @MainActor func bookmarkDiscoveryRejectedFolderAndPendingReturn() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  try await h.enable()
  let m = h.bookmarks
  let link = h.root.appending(path: "Alias", directoryHint: .isDirectory)
  try FileManager.default.createSymbolicLink(
    at: link, withDestinationURL: h.root.appending(path: "Default"))
  await m.selectFolder(link)
  #expect(m.selectionError == .linked && !m.manual && m.index.entries.count == 6)
  await m.selectFolder(h.root.appending(path: "Guest Profile"))
  #expect(m.selectionError == .invalidPath && !m.manual)
  let dir = h.root.appending(path: "Default", directoryHint: .isDirectory)
  await m.selectFolder(dir)
  try #require(m.manual)
  try h.showWithoutTakingFocus()
  h.replace("zeta docs")
  try #require(h.key(kVK_Return))
  // Switching source must drop even a queued action on the exact same URL.
  await m.selectFolder(nil)
  try await h.settle { h.results.current?.title == "Zeta Docs" }
  #expect(h.launcher.visible && h.opened.addresses.isEmpty && !m.manual)
}

@Test @MainActor func bookmarkDiscoveryNoChromeLookup() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let m = h.bookmarks
  var lookups = 0
  m.installed = { _ in lookups += 1; return nil }
  let dir = h.root.appending(path: "Work", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  try BookmarkFixture.account.write(to: dir.appending(path: "Bookmarks"))
  let state = h.root.appending(path: "Local State")
  try metadata(["Work"]).write(to: state)
  m.setEnabled(true)
  try await h.waitForIndex { m.index.entries.count == 9 }
  m.installed = { _ in lookups += 1; return Bundle.main.bundleURL }
  await m.refresh(force: true)
  #expect(lookups == 0 && m.index.entries.count == 9)
  for malformed in [#"{"profile":{"info_cache":{"Work":false}}}"#, #"{"profile":{"info_cache":[]}}"#] {
    try Data(malformed.utf8).write(to: state)
    await m.refresh(force: true)
    #expect(m.index.entries.count == 6)
  }
  try Data(repeating: 32, count: 8 * 1024 * 1024 + 1).write(to: state)
  #expect(ChromeProfiles.registered(in: h.root).isEmpty)
}
