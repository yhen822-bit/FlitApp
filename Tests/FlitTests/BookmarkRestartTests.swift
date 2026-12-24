import Foundation
import Testing
import os

@testable import Flit

/// Run with scripts/check-bookmark-restart.sh. Never instantiate NSApplication or a window.
@Test @MainActor func bookmarkProcessRestart() async throws {
  let environment = ProcessInfo.processInfo.environment
  guard let phase = environment["FLIT_RESTART_PHASE"] else { return }
  let id = try #require(UUID(uuidString: environment["FLIT_RESTART_ID"] ?? ""))
  let suite = "Flit.Test.Restart." + id.uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  // A user who chose that every launch reads. The seed writes the choice; the restore finds
  // it, as the launch after a restart does.
  if phase == "seed" { defaults.set(false, forKey: Bookmarks.onDemandKey) }
  let manager = FileManager.default
  let base = manager.temporaryDirectory.resolvingSymlinksInPath()
    .appending(path: suite, directoryHint: .isDirectory)
  let managed = base.appending(path: "Chrome", directoryHint: .isDirectory)
  let blocked = base.appending(path: "Other", directoryHint: .isDirectory)
  let profile = managed.appending(path: "Profile 1", directoryHint: .isDirectory)
  let readable = managed.appending(path: "Default", directoryHint: .isDirectory)
  let file = readable.appending(path: "Bookmarks", directoryHint: .notDirectory)
  let policy = OSAllocatedUnfairLock(initialState: phase == "seed" ? managed : blocked)
  let attempts = OSAllocatedUnfairLock(initialState: [String]())
  let probe: BookmarkAccess.Probe = { url in attempts.withLock { $0.append(url.chromePath) } }
  let model = Bookmarks(defaults: defaults, root: base, policy: { policy.withLock { $0 } }, probe: probe)
  func wait(_ condition: () -> Bool) async throws {
    for _ in 0..<400 {
      if !model.running && condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!model.running && condition())
  }
  let pid = ProcessInfo.processInfo.processIdentifier
  if phase == "seed" {
    try manager.createDirectory(at: base, withIntermediateDirectories: false)
    try BookmarkFixture.write(to: managed)
    try BookmarkFixture.write(to: blocked)
    // Confirmed while refused, with access back by the time it is confirmed.
    try #require(chmod(managed.path, 0) == 0)
    model.setEnabled(true)
    try await wait { model.rootDenied }
    await model.authorize { target in
      #expect(target.chromePath == managed.chromePath)
      try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
      return target
    }
    try #require(!model.manual && model.selectionError == nil)
    try await wait { model.index.entries.count == 6 }
    try #require(chmod(profile.path, 0) == 0)
    defer { _ = chmod(profile.path, 0o700) }
    await model.refresh()
    try await wait { model.issue == .denied && !model.rootDenied }
    #expect(model.index.total == 6)
    try #require(chmod(blocked.path, 0) == 0)
    defer { _ = chmod(blocked.path, 0o700) }
    policy.withLock { $0 = blocked }
    await model.refresh()
    try await wait { model.rootDenied && model.index.isEmpty }
    defaults.set(Int(pid), forKey: "seedPID")
    try #require(defaults.synchronize())
    print("seed pid=\(pid) partial and root exclusions saved")
    return
  }
  try #require(phase == "restore")
  defer {
    model.setEnabled(false)
    defaults.removePersistentDomain(forName: suite)
    try? manager.removeItem(at: base)
  }
  let seed = defaults.integer(forKey: "seedPID")
  try #require(seed > 0 && seed != Int(pid) && model.enabled)
  let reference = try #require(defaults.data(forKey: "chromeBookmarkAutomaticFolder"))
  #expect(URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: reference)?.path == managed.chromePath)
  // POSIX access was restored before the first host exited. Only persisted denials can block it.
  let paused = Bookmarks(defaults: defaults, root: base, policy: { blocked }, probe: probe)
  await paused.refresh()
  await paused.refresh()
  #expect(paused.rootDenied && paused.index.isEmpty && attempts.withLock { $0.isEmpty })
  policy.withLock { $0 = managed }
  model.start()
  try await wait { model.index.total == 6 && model.issue == .denied && !model.rootDenied }
  try BookmarkFixture.replace(BookmarkFixture.account, at: file)
  try await wait { model.index.entries.count == 4 }
  try manager.removeItem(at: file)
  try await wait { model.index.isEmpty }
  try BookmarkFixture.standard.write(to: file)
  try await wait { model.index.entries.count == 6 }
  let seen = attempts.withLock { $0 }
  #expect(!seen.isEmpty && seen.allSatisfy {
    ($0 == managed.chromePath || $0.hasPrefix(managed.chromePath + "/"))
      && !$0.hasPrefix(profile.chromePath)
  })
  print("restore pid=\(pid) seed=\(seed) probes=\(seen.count) outside-readable-scope=0")
  // A folder still denied asks again: cancelling changes nothing and another folder is refused.
  try #require(chmod(profile.path, 0) == 0)
  defer { _ = chmod(profile.path, 0o700) }
  await model.authorize { _ in nil }
  #expect(model.selectionError == nil && model.issue == .denied && model.index.total == 6)
  await model.authorize { _ in base }
  #expect(!model.manual && model.selectionError == .invalidPath && model.index.total == 6)
  #expect(defaults.data(forKey: "chromeBookmarkAutomaticFolder") == reference)
  // The confirmed folder is read again once the system lets go of it. The picker never
  // opens, so even a picker handing over another folder cannot replace the confirmed one.
  try #require(chmod(profile.path, 0o700) == 0)
  var asked = 0
  await model.authorize { _ in
    asked += 1
    return base
  }
  try await wait { model.issue == nil && model.index.total == 7 }
  #expect(asked == 0 && !model.manual && model.selectionError == nil)
  #expect(defaults.data(forKey: "chromeBookmarkAutomaticFolder") == reference)
  try #require(chmod(file.path, 0) == 0)
  defer { _ = chmod(file.path, 0o600) }
  await model.refresh()
  try await wait { model.index.total == 1 && model.issue == .denied }
  try #require(chmod(file.path, 0o600) == 0)
  await model.refresh(force: true)
  try await wait { model.index.total == 7 && model.issue == nil }
  policy.withLock { $0 = blocked }
  await model.refresh()
  try await wait { model.index.isEmpty && model.rootDenied }
  await model.refresh(force: true)
  try await wait { model.index.total == 7 && !model.rootDenied }
  policy.withLock { $0 = managed }
  attempts.withLock { $0.removeAll() }
  await model.selectFolder(readable)
  try await wait { model.manual && model.index.total == 6 }
  #expect(attempts.withLock { $0.allSatisfy {
    $0 == readable.chromePath || $0.hasPrefix(readable.chromePath + "/")
  } })
  let saved = try #require(defaults.data(forKey: "chromeBookmarkFolder"))
  let alias = base.appending(path: "Alias", directoryHint: .isDirectory)
  try manager.createSymbolicLink(at: alias, withDestinationURL: managed)
  await model.selectFolder(alias.appending(path: "Default", directoryHint: .isDirectory))
  #expect(model.selectionError == .linked)
  // The manual folder still denied asks again, and refuses the root it was chosen from.
  try #require(chmod(file.path, 0) == 0)
  defer { _ = chmod(file.path, 0o600) }
  await model.refresh()
  try await wait { model.issue == .denied && model.index.isEmpty }
  await model.authorize { _ in managed }
  #expect(model.selectionError == .invalidPath && model.index.isEmpty)
  #expect(defaults.data(forKey: "chromeBookmarkFolder") == saved)
  // Released again, it is read without asking, whatever a picker would have returned.
  try #require(chmod(file.path, 0o600) == 0)
  asked = 0
  await model.authorize { _ in
    asked += 1
    return managed
  }
  try await wait { model.issue == nil && model.index.total == 6 }
  #expect(asked == 0 && model.manual && model.selectionError == nil)
  #expect(defaults.data(forKey: "chromeBookmarkFolder") == saved)
  await model.selectFolder(managed)
  #expect(model.selectionError == .invalidPath && model.index.total == 6)
  let unrelated = base.appending(path: "Empty", directoryHint: .isDirectory)
  try manager.createDirectory(at: unrelated, withIntermediateDirectories: false)
  await model.selectFolder(unrelated)
  #expect(model.selectionError == .noFiles && model.index.total == 6)
  try manager.createSymbolicLink(at: unrelated.appending(path: "Bookmarks"), withDestinationURL: file)
  await model.selectFolder(unrelated)
  #expect(model.selectionError == .linked && model.index.total == 6)
  #expect(defaults.data(forKey: "chromeBookmarkFolder") == saved)
  let encrypted = base.appending(path: "Offline", directoryHint: .isDirectory)
  try manager.createDirectory(at: encrypted, withIntermediateDirectories: false)
  try Data().write(to: encrypted.appending(path: "EncryptedBookmarks2"))
  await model.selectFolder(encrypted)
  #expect(model.manual && model.status == .unavailable(.encrypted))
  model.setEnabled(false)
  await model.refresh(force: true)
  #expect(model.status == .off && model.index.isEmpty && model.icons.images.isEmpty)
}
