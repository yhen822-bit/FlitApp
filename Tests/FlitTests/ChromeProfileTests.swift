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

@Test func bookmarkAuthorizationErrors() {
  #expect(BookmarkIssue.classify(CocoaError(.fileReadNoPermission)) == .denied)
  #expect(BookmarkIssue.classify(CocoaError(.fileReadUnknown)) == .unreadable)
  #expect(BookmarkIssue.classify(POSIXError(.EIO)) == .unreadable)
  let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
    userInfo: [NSUnderlyingErrorKey: POSIXError(.EPERM)])
  #expect(BookmarkIssue.classify(wrapped) == .denied)
  #expect(BookmarkIssue.classify(NSError(domain: "fixture", code: Int(EACCES))) == .unreadable)
}

@Test @MainActor func bookmarkAuthorizationManagedRoot() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let managed = h.root.appending(path: "Managed", directoryHint: .isDirectory)
  try BookmarkFixture.write(to: managed)
  let policy = OSAllocatedUnfairLock(initialState: managed)
  let calls = OSAllocatedUnfairLock(initialState: 0)
  let count: BookmarkAccess.Probe = { url in
    if url.chromePath == managed.chromePath { calls.withLock { $0 += 1 } }
  }
  let m = Bookmarks(defaults: h.defaults, root: h.root, policy: {
    policy.withLock { $0 }
  }, probe: count)
  defer { m.setEnabled(false) }
  m.missingRetry = .milliseconds(10)
  try #require(chmod(managed.path, 0) == 0)
  defer { _ = chmod(managed.path, 0o700) }
  m.setEnabled(true)
  try await h.waitForIndex { m.status == .unavailable(.denied) }
  try #require(chmod(managed.path, 0o700) == 0)
  try await Task.sleep(for: .milliseconds(100))
  await m.refresh()
  #expect(calls.withLock { $0 } == 1)
  let blocked = Bookmarks(defaults: h.defaults, root: h.root, policy: { managed }, probe: count)
  await blocked.refresh()
  #expect(blocked.status == .unavailable(.denied) && blocked.rootDenied)
  #expect(calls.withLock { $0 } == 1)
  policy.withLock { $0 = h.root }
  await m.refresh()
  #expect(m.index.entries.count == 6 && !m.rootDenied)
  policy.withLock { $0 = managed }
  await m.refresh()
  #expect(m.index.isEmpty && m.rootDenied && calls.withLock { $0 } == 1)
  // Only the recorded refusal holds the folder now. The click reads once more, finds it
  // released and asks for nothing.
  await m.authorize { _ in
    Issue.record("A folder that reads again was asked for")
    return nil
  }
  try await h.waitForIndex { m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false) && !m.running }
  #expect(m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false))
  // Refused for real: the reading before the question, then another folder is refused.
  try #require(chmod(managed.path, 0) == 0)
  await m.refresh(force: true)
  try await h.waitForIndex { m.rootDenied && m.issue == .denied }
  await m.authorize { $0.appending(path: "Default") }
  #expect(m.selectionError == .invalidPath && !m.manual && m.index.isEmpty)
  await m.authorize { target in
    policy.withLock { $0 = h.root }
    return target
  }
  #expect(m.selectionError == .invalidPath && !m.manual && m.index.isEmpty)
  // Access is back by the time the folder is confirmed: the confirmation reads it.
  policy.withLock { $0 = managed }
  await m.authorize { target in
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
    return target
  }
  #expect(m.selectionError == nil && !m.manual)
  try await h.waitForIndex { m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false) && !m.running }
  #expect(m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false))
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") != nil)
  try FileManager.default.removeItem(at: h.root.appending(path: "Default"))
  let cold = Bookmarks(defaults: h.defaults, root: h.root, policy: { managed })
  await cold.refresh()
  #expect(!cold.manual && cold.index.entries.count == 6)
  cold.setEnabled(false)
}

@Test @MainActor func bookmarkAuthorizationPartialAndManual() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let state = h.root.appending(path: "Local State")
  let calls = OSAllocatedUnfairLock(initialState: 0)
  let m = Bookmarks(defaults: h.defaults, root: h.root, probe: { url in
    if url.chromePath == state.chromePath { calls.withLock { $0 += 1 } }
  })
  defer { m.setEnabled(false) }
  try metadata([]).write(to: state)
  try #require(chmod(state.path, 0) == 0)
  defer { _ = chmod(state.path, 0o600) }
  m.missingRetry = .milliseconds(10)
  m.setEnabled(true)
  try await h.waitForIndex { m.issue == .denied && !m.running }
  #expect(m.index.entries.count == 6)
  try #require(chmod(state.path, 0o600) == 0)
  try FileManager.default.removeItem(at: h.root.appending(path: "Default"))
  try await h.waitForIndex { m.index.entries.count == 1 && !m.running }
  #expect(m.issue == .denied && !m.rootDenied && calls.withLock { $0 } == 1)
  await m.refresh(force: true)
  #expect(m.issue == nil && m.index.entries.count == 1)
  let folder = h.root.appending(path: "Profile 1", directoryHint: .isDirectory)
  await m.selectFolder(folder)
  let saved = h.defaults.data(forKey: "chromeBookmarkFolder")
  // The manual profile is refused: read once more, still refused, then asked for once.
  try #require(chmod(folder.path, 0) == 0)
  defer { _ = chmod(folder.path, 0o700) }
  await m.refresh(force: true)
  try await h.waitForIndex { m.issue == .denied && !m.running }
  await m.authorize { target in
    #expect(target == folder)
    return nil
  }
  #expect(m.manual && saved != nil && h.defaults.data(forKey: "chromeBookmarkFolder") == saved)
  // Access is back by the time it is confirmed: the confirmation reads it again.
  await m.authorize { target in
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
    return target
  }
  #expect(m.manual && m.index.entries.count == 1)
  let cold = Bookmarks(defaults: h.defaults, root: h.root)
  await cold.refresh()
  #expect(cold.manual && cold.index.entries.count == 1)
  cold.setEnabled(false)
}

@Test @MainActor func bookmarkAuthorizationStillDenied() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let m = h.bookmarks
  try #require(chmod(h.root.path, 0) == 0)
  defer { _ = chmod(h.root.path, 0o700) }
  m.setEnabled(true)
  try await h.waitForIndex { m.status == .unavailable(.denied) && !m.running }
  await m.authorize { target in
    #expect(target == h.root)
    return target
  }
  #expect(m.selectionError == .denied && !m.manual && m.issue == .denied)
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == nil)
  // Released since, without a folder ever confirmed here: the click reads once more, finds
  // the folder and asks for nothing.
  try #require(chmod(h.root.path, 0o700) == 0)
  await m.authorize { _ in
    Issue.record("A folder that reads again was asked for")
    return nil
  }
  #expect(m.selectionError == nil && m.issue == nil && !m.manual)
  try await h.waitForIndex { m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false) && !m.running }
  #expect(m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false))
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == nil)
  // Refused once more, and confirmed here once access is back: the reference is kept.
  try #require(chmod(h.root.path, 0) == 0)
  await m.refresh(force: true)
  try await h.waitForIndex { m.status == .unavailable(.denied) }
  await m.authorize { target in
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
    return target
  }
  #expect(!m.manual && m.selectionError == nil && m.issue == nil)
  try await h.waitForIndex { m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false) && !m.running }
  #expect(m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false))
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") != nil)
}

@Test @MainActor func bookmarkAuthorizationReusesConfirmedFolder() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let denied = h.root.appending(path: "Profile 1", directoryHint: .isDirectory)
  let m = h.bookmarks
  let asked = OSAllocatedUnfairLock(initialState: 0)
  func pick(_ url: URL?) -> URL? {
    asked.withLock { $0 += 1 }
    return url
  }
  m.missingRetry = .milliseconds(10)
  try #require(chmod(h.root.path, 0) == 0)
  defer { _ = chmod(h.root.path, 0o700) }
  m.setEnabled(true)
  try await h.waitForIndex { m.status == .unavailable(.denied) && !m.running }
  // Nothing was confirmed yet: the folder is read once more, still refused, asked for, and
  // cancelling keeps that so.
  await m.authorize { _ in pick(nil) }
  #expect(asked.withLock { $0 } == 1 && m.issue == .denied && !m.manual)
  // Still refused at the click, with access back by the time it is confirmed.
  await m.authorize { target in
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
    return pick(target)
  }
  let reference = h.defaults.data(forKey: "chromeBookmarkAutomaticFolder")
  #expect(asked.withLock { $0 } == 2 && reference != nil)
  try await h.waitForIndex { m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false) && !m.running }
  #expect(m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false))
  // After a restart one profile is denied: the folder is asked for again, and cancelling
  // still keeps the confirmed reference.
  let cold = Bookmarks(defaults: h.defaults, root: h.root)
  defer { cold.setEnabled(false) }
  try #require(chmod(denied.path, 0) == 0)
  defer { _ = chmod(denied.path, 0o700) }
  await cold.refresh(force: true)
  #expect(cold.issue == .denied && !cold.rootDenied && cold.index.total == 6)
  await cold.authorize { _ in pick(nil) }
  #expect(asked.withLock { $0 } == 3 && cold.issue == .denied && cold.selectionError == nil)
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == reference)
  // Access released, as after a change in the system settings: the confirmed folder is read
  // once more and the picker stays closed, whatever it would have returned.
  try #require(chmod(denied.path, 0o700) == 0)
  await cold.authorize { _ in pick(h.root.appending(path: "Default")) }
  #expect(asked.withLock { $0 } == 3 && cold.issue == nil && cold.selectionError == nil)
  try await h.waitForIndex { cold.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false) && !cold.running }
  #expect(cold.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false))
  #expect(!cold.manual && h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == reference)
}

@Test @MainActor func bookmarkAuthorizationReferenceRenewed() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let manager = FileManager.default
  let managed = h.root.appending(path: "Managed", directoryHint: .isDirectory)
  let moved = h.root.appending(path: "Moved", directoryHint: .isDirectory)
  try BookmarkFixture.write(to: managed)
  let ready = { (model: Bookmarks) in
    model.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false) && !model.running
  }
  let m = Bookmarks(defaults: h.defaults, root: h.root, policy: { managed })
  defer { m.setEnabled(false) }
  // Confirmed once while refused, with access back by the time it is confirmed.
  try #require(chmod(managed.path, 0) == 0)
  m.setEnabled(true)
  try await h.waitForIndex { m.rootDenied && !m.running }
  await m.authorize { target in
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
    return target
  }
  try #require(m.selectionError == nil)
  try await h.waitForIndex { ready(m) }
  let first = h.defaults.data(forKey: "chromeBookmarkAutomaticFolder")
  #expect(first != nil && Bookmarks.folderPath(of: first!) == managed.chromePath)
  // Chrome replaces the folder. The reference still names it and resolves stale.
  try manager.moveItem(at: managed, to: moved)
  try BookmarkFixture.write(to: managed)
  let cold = Bookmarks(defaults: h.defaults, root: h.root, policy: { managed })
  defer { cold.setEnabled(false) }
  // A folder this reading was denied says nothing about its reference: it stays as it was.
  try #require(chmod(managed.path, 0) == 0)
  await cold.refresh()
  #expect(cold.rootDenied && cold.issue == .denied)
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == first)
  // Released, the reading keeps the stale reference current. The reading itself is as before.
  try #require(chmod(managed.path, 0o700) == 0)
  await cold.refresh(force: true)
  let second = h.defaults.data(forKey: "chromeBookmarkAutomaticFolder")
  #expect(second != nil && second != first)
  #expect(Bookmarks.folderPath(of: second!) == managed.chromePath)
  #expect(ready(cold) && !cold.manual)
  // A current reference is left alone.
  let again = Bookmarks(defaults: h.defaults, root: h.root, policy: { managed })
  defer { again.setEnabled(false) }
  await again.refresh()
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == second && ready(again))
}

/// Holds one reading of a folder inside its scan until the test lets it go, so that the test
/// can act while that reading is in flight. The wait ends by itself should a test let go of it.
private struct ReadingGate: Sendable {
  private let folder: String
  private let holding = OSAllocatedUnfairLock(initialState: false)
  private let readings = OSAllocatedUnfairLock(initialState: 0)
  private let release = DispatchSemaphore(value: 0)

  init(folder: String) { self.folder = folder }

  var probe: BookmarkAccess.Probe {
    { [folder, holding, readings, release] url in
      guard url.chromePath == folder, holding.withLock({ $0 }) else { return }
      readings.withLock { $0 += 1 }
      _ = release.wait(timeout: .now() + .seconds(5))
    }
  }

  var held: Int { readings.withLock { $0 } }

  func hold() { holding.withLock { $0 = true } }

  func open() {
    holding.withLock { $0 = false }
    release.signal()
  }
}

/// Confirms the root while it is refused, with access back by the time it is confirmed, then
/// denies and releases one profile: from here on only the stored exclusion keeps that
/// profile out of the index, as after a relaunch.
@MainActor
private func confirmedThenReleased(_ m: Bookmarks, denied: URL, in h: BookmarkSearch) async throws {
  let source = denied.deletingLastPathComponent()
  m.setEnabled(true)
  try await h.waitForIndex {
    m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false) && !m.running
  }
  try #require(chmod(source.path, 0) == 0)
  await m.refresh(force: true)
  try await h.waitForIndex { m.rootDenied && !m.running }
  await m.authorize { target in
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
    return target
  }
  try #require(m.selectionError == nil && !m.manual)
  try #require(chmod(denied.path, 0) == 0)
  await m.refresh(force: true)
  try #require(m.issue == .denied && !m.rootDenied && m.index.total == 6)
  try #require(chmod(denied.path, 0o700) == 0)
}

/// Starts a reading of the root and leaves it inside its scan.
@MainActor
private func holdReading(_ m: Bookmarks, _ gate: ReadingGate, in h: BookmarkSearch) async throws {
  gate.hold()
  Task { await m.refresh() }
  try await h.waitForIndex { m.running && gate.held == 1 }
}

/// Presses the button while the held reading is out, then once more. Returns the first press.
@MainActor
private func pressTwice(_ m: Bookmarks, asked: OSAllocatedUnfairLock<Int>, in h: BookmarkSearch)
  async throws -> Task<Void, Never>
{
  let press = Task {
    await m.authorize { _ in
      asked.withLock { $0 += 1 }
      return nil
    }
  }
  try await h.waitForIndex { m.authorizing }
  await m.authorize { _ in
    asked.withLock { $0 += 1 }
    return nil
  }
  return press
}

@Test @MainActor func bookmarkAuthorizationWaitsForReading() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let gate = ReadingGate(folder: h.root.chromePath)
  let m = Bookmarks(defaults: h.defaults, root: h.root, probe: gate.probe)
  defer { m.setEnabled(false) }
  let denied = h.root.appending(path: "Profile 1", directoryHint: .isDirectory)
  try await confirmedThenReleased(m, denied: denied, in: h)
  let reference = h.defaults.data(forKey: "chromeBookmarkAutomaticFolder")
  try await holdReading(m, gate, in: h)
  let asked = OSAllocatedUnfairLock(initialState: 0)
  let press = try await pressTwice(m, asked: asked, in: h)
  try await Task.sleep(for: .milliseconds(100))
  // The last result still says denied, but its reading is out: nothing is asked from it.
  #expect(asked.withLock { $0 } == 0 && m.authorizing && m.running && m.issue == .denied)
  gate.open()
  await press.value
  // The held reading was folded into the rereading, which found the folder released.
  #expect(asked.withLock { $0 } == 0 && !m.authorizing && !m.running && m.issue == nil)
  try await h.waitForIndex { m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false) && !m.running }
  #expect(m.status == .indexed(count: 6, profiles: 2, partial: false, truncated: false))
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == reference)
}

@Test @MainActor func bookmarkAuthorizationAsksOnceWhenStillDenied() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let gate = ReadingGate(folder: h.root.chromePath)
  let m = Bookmarks(defaults: h.defaults, root: h.root, probe: gate.probe)
  defer { m.setEnabled(false) }
  let denied = h.root.appending(path: "Profile 1", directoryHint: .isDirectory)
  try await confirmedThenReleased(m, denied: denied, in: h)
  let reference = h.defaults.data(forKey: "chromeBookmarkAutomaticFolder")
  try #require(chmod(denied.path, 0) == 0)
  defer { _ = chmod(denied.path, 0o700) }
  try await holdReading(m, gate, in: h)
  let asked = OSAllocatedUnfairLock(initialState: 0)
  let press = try await pressTwice(m, asked: asked, in: h)
  #expect(asked.withLock { $0 } == 0)
  gate.open()
  await press.value
  // Reread and still denied: asked once for two clicks. Cancelling keeps everything.
  #expect(asked.withLock { $0 } == 1 && !m.authorizing && !m.running)
  #expect(m.issue == .denied && !m.rootDenied && m.index.total == 6 && m.selectionError == nil)
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == reference)
}

@Test @MainActor func bookmarkAuthorizationEndsWhenSwitchedOff() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let gate = ReadingGate(folder: h.root.chromePath)
  let m = Bookmarks(defaults: h.defaults, root: h.root, probe: gate.probe)
  let denied = h.root.appending(path: "Profile 1", directoryHint: .isDirectory)
  try await confirmedThenReleased(m, denied: denied, in: h)
  try await holdReading(m, gate, in: h)
  let asked = OSAllocatedUnfairLock(initialState: 0)
  let press = try await pressTwice(m, asked: asked, in: h)
  m.setEnabled(false)
  #expect(m.status == .off && m.index.isEmpty)
  gate.open()
  await press.value
  #expect(asked.withLock { $0 } == 0 && !m.authorizing && !m.running && m.status == .off)
}

@Test @MainActor func bookmarkAuthorizationEndsWhenFolderReplaced() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let gate = ReadingGate(folder: h.root.chromePath)
  let m = Bookmarks(defaults: h.defaults, root: h.root, probe: gate.probe)
  defer { m.setEnabled(false) }
  let denied = h.root.appending(path: "Profile 1", directoryHint: .isDirectory)
  try await confirmedThenReleased(m, denied: denied, in: h)
  try await holdReading(m, gate, in: h)
  let asked = OSAllocatedUnfairLock(initialState: 0)
  let press = try await pressTwice(m, asked: asked, in: h)
  await m.selectFolder(h.root.appending(path: "Default", directoryHint: .isDirectory))
  gate.open()
  await press.value
  try await h.waitForIndex { m.manual && !m.running && m.index.entries.count == 6 }
  // The root was asked for and another folder was chosen meanwhile: the root is not asked for.
  #expect(asked.withLock { $0 } == 0 && !m.authorizing && m.selectionError == nil)
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == nil)
}

@Test @MainActor func bookmarkAuthorizationEndsWhenSourceChanges() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let managed = h.root.appending(path: "Managed", directoryHint: .isDirectory)
  let other = h.root.appending(path: "Other", directoryHint: .isDirectory)
  try BookmarkFixture.write(to: managed)
  try BookmarkFixture.write(to: other)
  let current = OSAllocatedUnfairLock(initialState: managed)
  let gate = ReadingGate(folder: managed.chromePath)
  let m = Bookmarks(defaults: h.defaults, root: h.root, policy: { current.withLock { $0 } }, probe: gate.probe)
  defer { m.setEnabled(false) }
  try await confirmedThenReleased(m, denied: managed.appending(path: "Profile 1"), in: h)
  let reference = h.defaults.data(forKey: "chromeBookmarkAutomaticFolder")
  try await holdReading(m, gate, in: h)
  let asked = OSAllocatedUnfairLock(initialState: 0)
  let press = try await pressTwice(m, asked: asked, in: h)
  // The source changes to a folder that is denied outright.
  try #require(chmod(other.path, 0) == 0)
  defer { _ = chmod(other.path, 0o700) }
  current.withLock { $0 = other }
  gate.open()
  await press.value
  try await h.waitForIndex { m.rootDenied && !m.running }
  // Denied, but not the folder that was asked for: nothing is asked for either.
  #expect(asked.withLock { $0 } == 0 && !m.authorizing && m.issue == .denied && m.index.isEmpty)
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == reference)
  current.withLock { $0 = managed }
  await m.refresh()
  #expect(!m.rootDenied && m.issue == .denied && m.index.total == 6)
}

@Test @MainActor func bookmarkAuthorizationIsolatedDenials() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let manager = FileManager.default
  let denied = h.root.appending(path: "Profile 1", directoryHint: .isDirectory)
  let file = h.root.appending(path: "Default/Bookmarks")
  let other = h.root.appending(path: "Default/AccountBookmarks")
  let newProfile = h.root.appending(path: "Profile 2", directoryHint: .isDirectory)
  func page(_ name: String) -> Data {
    BookmarkFixture.bar([BookmarkFixture.page(name, "https://fixture.invalid/" + name)])
  }
  try page("visible").write(to: other)
  let attempts = OSAllocatedUnfairLock(initialState: [String: Int]())
  let probe: BookmarkAccess.Probe = { url in
    attempts.withLock { $0[url.chromePath, default: 0] += 1 }
  }
  func count(_ url: URL) -> Int { attempts.withLock { $0[url.chromePath] ?? 0 } }
  let m = Bookmarks(defaults: h.defaults, root: h.root, probe: probe)
  defer { m.setEnabled(false) }
  m.setEnabled(true)
  try await h.waitForIndex { m.index.entries.count == 7 && !m.running }
  // Revocation with unchanged size and mtime must invalidate the warm cache.
  try #require(chmod(denied.path, 0) == 0)
  defer { _ = chmod(denied.path, 0o700) }
  try #require(chmod(file.path, 0) == 0)
  defer { _ = chmod(file.path, 0o600) }
  try await h.waitForIndex { m.issue == .denied && !m.running }
  #expect(m.index.rows.map(\.title) == ["visible"])
  await m.authorize { _ in nil }
  // From here on the recorded refusals alone keep the two places out.
  let before = (count(denied), count(file), count(denied.appending(path: "Bookmarks")))
  try BookmarkFixture.replace(page("edited"), at: other)
  try await h.waitForIndex { m.index.rows.map(\.title) == ["edited"] }
  try manager.createDirectory(at: newProfile, withIntermediateDirectories: true)
  try page("added").write(to: newProfile.appending(path: "Bookmarks"))
  try await h.waitForIndex { m.index.entries.count == 2 }
  try manager.removeItem(at: other)
  try await h.waitForIndex { m.index.rows.map(\.title) == ["added"] }
  m.setEnabled(false)
  #expect(m.index.isEmpty && m.status == .off)
  let cold = Bookmarks(defaults: h.defaults, root: h.root, probe: probe)
  defer { cold.setEnabled(false) }
  cold.setEnabled(true)
  try await h.waitForIndex { cold.index.rows.map(\.title) == ["added"] && !cold.running }
  await cold.refresh()
  #expect(cold.issue == .denied && !cold.rootDenied)
  #expect(count(denied) == before.0 && count(file) == before.1)
  #expect(count(denied.appending(path: "Bookmarks")) == before.2)
  try #require(chmod(file.path, 0o600) == 0)
  await cold.authorize { $0 }
  #expect(cold.issue == .denied && cold.index.entries.count == 7 && !cold.manual)
  // The reading before the question and the one after the confirmation name it once each.
  #expect(count(denied) == before.0 + 2)
  await cold.refresh()
  #expect(count(denied) == before.0 + 2)
  try #require(chmod(denied.path, 0o700) == 0)
  await cold.refresh(force: true)
  #expect(cold.status == .indexed(count: 7, profiles: 3, partial: false, truncated: false))
}

@Test @MainActor func bookmarkAuthorizationMetadataRevoked() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let manager = FileManager.default
  let state = h.root.appending(path: "Local State")
  let custom = h.root.appending(path: "Custom", directoryHint: .isDirectory)
  try manager.createDirectory(at: custom, withIntermediateDirectories: true)
  try metadata(["Custom"]).write(to: state)
  try BookmarkFixture.account.write(to: custom.appending(path: "Bookmarks"))
  let attempts = OSAllocatedUnfairLock(initialState: 0)
  let count: BookmarkAccess.Probe = { url in
    if url.chromePath == state.chromePath || url.chromePath.hasPrefix(custom.chromePath + "/")
      || url.chromePath == custom.chromePath
    { attempts.withLock { $0 += 1 } }
  }
  let m = Bookmarks(defaults: h.defaults, root: h.root, probe: count)
  defer { m.setEnabled(false) }
  m.setEnabled(true)
  try await h.waitForIndex { m.index.entries.count == 9 && !m.running }
  let before = attempts.withLock { $0 }
  try #require(chmod(state.path, 0) == 0)
  defer { _ = chmod(state.path, 0o600) }
  await m.refresh()
  try await h.waitForIndex { m.issue == .denied && !m.running }
  #expect(!m.rootDenied && m.index.entries.count == 6)
  let cold = Bookmarks(defaults: h.defaults, root: h.root, probe: count)
  defer { cold.setEnabled(false) }
  await cold.refresh()
  #expect(cold.index.entries.count == 6 && cold.issue == .denied)
  #expect(attempts.withLock { $0 } == before + 1)
  m.setEnabled(false)
  try #require(chmod(state.path, 0o600) == 0)
  await cold.refresh(force: true)
  #expect(cold.index.entries.count == 9 && cold.issue == nil)
}

@Test @MainActor func bookmarkAuthorizationWaitsForOverlappingManualRefresh() async throws {
  let h = try BookmarkSearch()
  defer { h.clean() }
  let folder = h.root.appending(path: "Profile 1", directoryHint: .isDirectory)
  let gate = ReadingGate(folder: folder.chromePath)
  let m = Bookmarks(defaults: h.defaults, root: h.root, probe: gate.probe)
  defer { gate.open(); m.setEnabled(false) }
  m.setEnabled(true)
  try await h.waitForIndex { !m.running && m.index.entries.count == 6 }
  await m.selectFolder(folder)
  try #require(m.manual && m.index.entries.count == 1)
  try #require(chmod(folder.path, 0) == 0)
  defer { _ = chmod(folder.path, 0o700) }
  await m.refresh(force: true)
  try await h.waitForIndex { m.issue == .denied && !m.running }
  await m.authorize { target in
    // A rescan is still reading when the picker returns the confirmed folder.
    gate.hold()
    Task { await m.refresh(force: true) }
    try? await h.waitForIndex { m.running && gate.held == 1 }
    guard chmod(target.path, 0o700) == 0 else { Issue.record("Fixture permission"); return nil }
    // Release the superseded scan exactly when confirmation invalidates it.
    m.invalidated = { gate.open() }
    return target
  }
  #expect(m.manual && m.index.entries.count == 1)
  let cold = Bookmarks(defaults: h.defaults, root: h.root)
  await cold.refresh()
  #expect(cold.manual && cold.index.entries.count == 1)
  cold.setEnabled(false)
}
