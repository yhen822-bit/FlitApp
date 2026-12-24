import Foundation
import SQLite3
import Testing
import os

@testable import Flit

/// Every path the scan or the watcher asked about, in order.
private final class Probes: Sendable {
  private let paths = OSAllocatedUnfairLock(initialState: [String]())
  func note(_ url: URL) { paths.withLock { $0.append(url.chromePath) } }
  var all: [String] { paths.withLock { $0 } }
  func reset() { paths.withLock { $0.removeAll() } }
  func count(_ path: String) -> Int { all.filter { $0 == path }.count }
}

/// Holds one reading of a folder inside its scan until the test lets it go. The wait ends by
/// itself should a test let go of it.
private final class Gate: Sendable {
  private let folder: String
  private let holding = OSAllocatedUnfairLock(initialState: false)
  private let held = OSAllocatedUnfairLock(initialState: 0)
  private let release = OSAllocatedUnfairLock(initialState: DispatchSemaphore(value: 0))

  init(folder: String) { self.folder = folder }

  func probe(_ url: URL) {
    guard url.chromePath == folder, holding.withLock({ $0 }) else { return }
    held.withLock { $0 += 1 }
    _ = release.withLock { $0 }.wait(timeout: .now() + .seconds(5))
  }

  var heldCount: Int { held.withLock { $0 } }
  func hold() {
    release.withLock { $0 = DispatchSemaphore(value: 0) }
    holding.withLock { $0 = true }
  }
  func open() {
    holding.withLock { $0 = false }
    release.withLock { $0 }.signal()
  }
}

/// A synthetic Chrome directory under preferences in memory, left by the previous version
/// and read by the model of the next one. No window and no NSApplication. Permission bits
/// stand in for a system that lets go of the folder; they say nothing about the system
/// prompts themselves.
@MainActor
private struct UpgradeHome {
  let defaults = MemoryDefaults()
  let root: URL
  let probes = Probes()
  var state: URL { root.appending(path: "Local State") }
  var profile: URL { root.appending(path: "Profile 1", directoryHint: .isDirectory) }

  init() throws {
    let manager = FileManager.default
    root = manager.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try BookmarkFixture.write(to: root)
  }

  /// The switch on, every launch reading by the user's choice, and the root confirmed once,
  /// as a version before leaves them for such a user, beside a setting that has nothing to do
  /// with bookmarks. The reference is the data that version wrote: its format is the same
  /// `Bookmarks.reference` of both versions, so neither version needs a migration. A version
  /// before that was never told how to read is left to BookmarkUnchosenTests.
  func seedConfirmed() throws {
    defaults.set(true, forKey: Bookmarks.key)
    defaults.set(false, forKey: Bookmarks.onDemandKey)
    defaults.set(try Bookmarks.reference(to: root), forKey: "chromeBookmarkAutomaticFolder")
    defaults.set(true, forKey: "automaticUpdates")
  }

  func launch(gate: Gate? = nil) -> Bookmarks {
    let probes = probes
    return Bookmarks(
      defaults: defaults, root: root, probe: { url in
        probes.note(url)
        gate?.probe(url)
      })
  }

  func clean() {
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    try? FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: profile.path)
    try? FileManager.default.removeItem(at: root)
  }

  func wait(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<500 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("The bookmark model did not reach the expected state")
  }
}

private let indexed = Bookmarks.Status.indexed(count: 6, profiles: 2, partial: false, truncated: false)

@Test @MainActor func bookmarkUpgradeKeepsReadingOncePerLaunch() async throws {
  let h = try UpgradeHome()
  defer { h.clean() }
  try h.seedConfirmed()
  let reference = h.defaults.data(forKey: "chromeBookmarkAutomaticFolder")
  // One reading asks about each place once in the scan and once for the watcher. The guest
  // profile, `Preferences`, `History` and the icon stores are never named.
  func expected() -> [String] {
    [
      h.root.chromePath, h.root.chromePath, h.state.chromePath, h.state.chromePath,
      h.root.appending(path: "Default").chromePath, h.root.appending(path: "Default").chromePath,
      h.profile.chromePath, h.profile.chromePath,
      h.root.appending(path: "Default/Bookmarks").chromePath, h.root.appending(path: "Default/Bookmarks").chromePath,
      h.profile.appending(path: "Bookmarks").chromePath, h.profile.appending(path: "Bookmarks").chromePath,
      h.root.appending(path: "Default/AccountBookmarks").chromePath,
      h.profile.appending(path: "AccountBookmarks").chromePath,
    ].sorted()
  }
  let m = h.launch()
  m.missingRetry = .milliseconds(10)
  m.start()
  try await h.wait { m.status == indexed && !m.running }
  try await Task.sleep(for: .milliseconds(200))
  #expect(h.probes.all.sorted() == expected())
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == reference)
  #expect(h.defaults.data(forKey: "chromeBookmarkDeniedSources") == nil)
  // The next launch reads the same once more: nothing doubled, nothing asked.
  h.probes.reset()
  let again = h.launch()
  again.missingRetry = .milliseconds(10)
  again.start()
  try await h.wait { again.status == indexed && !again.running }
  try await Task.sleep(for: .milliseconds(200))
  #expect(h.probes.all.sorted() == expected())
  again.setEnabled(false)
  m.setEnabled(false)
}

@Test @MainActor func bookmarkUpgradeGrantLostProbesOnceThenWaits() async throws {
  let h = try UpgradeHome()
  defer { h.clean() }
  try h.seedConfirmed()
  let reference = h.defaults.data(forKey: "chromeBookmarkAutomaticFolder")
  // The system let go of the folder with the update: the new version is refused on its first
  // entry, asks about nothing under the root, watches nothing and never polls.
  try #require(chmod(h.root.path, 0) == 0)
  let m = h.launch()
  m.missingRetry = .milliseconds(10)
  m.start()
  try await h.wait { m.rootDenied && !m.running }
  try await Task.sleep(for: .milliseconds(200))
  #expect(m.status == .unavailable(.denied) && h.probes.all == [h.root.chromePath])
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == reference)
  // The launch after that is not even refused again: the recorded refusal keeps it away.
  let gate = Gate(folder: h.root.chromePath)
  let next = h.launch(gate: gate)
  next.missingRetry = .milliseconds(10)
  next.start()
  try await h.wait { next.rootDenied && !next.running }
  #expect(h.probes.count(h.root.chromePath) == 1)
  // Two clicks while the reading of the first is under way: one reading, one question.
  // Cancelling keeps the reference and the refusal.
  var asked = 0
  gate.hold()
  let first = Task { await next.authorize { _ in asked += 1; return nil } }
  try await h.wait { next.authorizing && gate.heldCount == 1 }
  await next.authorize { _ in asked += 1; return nil }
  gate.open()
  await first.value
  #expect(asked == 1 && h.probes.count(h.root.chromePath) == 2)
  #expect(next.issue == .denied && next.selectionError == nil && !next.authorizing)
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == reference)
  // Released since, as after a system prompt was answered or a setting changed: the click
  // reads once more, recovers, and the picker never opens.
  try #require(chmod(h.root.path, 0o700) == 0)
  var late = 0
  await next.authorize { _ in
    late += 1
    return nil
  }
  try await h.wait { next.status == indexed && !next.running }
  #expect(late == 0 && next.status == indexed)
  // That reading and its watcher name the root once each.
  #expect(h.probes.count(h.root.chromePath) == 4)
  // Refused again and this time confirmed in Flit: the reading before the question, the
  // folder's own listing, then the reading after it. The confirmed reference is kept.
  try #require(chmod(h.root.path, 0) == 0)
  await next.refresh(force: true)
  try await h.wait { next.issue == .denied && !next.running }
  h.probes.reset()
  await next.authorize { target in
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
    return target
  }
  try await h.wait { next.status == indexed && !next.running }
  #expect(h.probes.count(h.root.chromePath) == 3)
  #expect(!next.manual)
  let confirmed = h.defaults.data(forKey: "chromeBookmarkAutomaticFolder")
  #expect(confirmed != nil && Bookmarks.folderPath(of: confirmed!) == h.root.chromePath)
  next.setEnabled(false)
  m.setEnabled(false)
}

@Test @MainActor func bookmarkUpgradeWithoutConfirmedFolder() async throws {
  let h = try UpgradeHome()
  defer { h.clean() }
  // Authorized through the system prompt only: the switch is on, every launch reads by the
  // user's choice, and Flit holds no reference.
  h.defaults.set(true, forKey: Bookmarks.key)
  h.defaults.set(false, forKey: Bookmarks.onDemandKey)
  try #require(chmod(h.root.path, 0) == 0)
  let m = h.launch()
  m.start()
  try await h.wait { m.rootDenied && !m.running }
  var asked = 0
  await m.authorize { _ in
    asked += 1
    return nil
  }
  #expect(asked == 1 && m.issue == .denied && h.probes.count(h.root.chromePath) == 2)
  // Access returns without Flit being told, as after an update that the system asks about
  // again on the click: the reading finds it and no folder is asked for.
  try #require(chmod(h.root.path, 0o700) == 0)
  await m.refresh(force: true)
  try await h.wait { m.status == indexed && !m.running }
  try #require(chmod(h.root.path, 0) == 0)
  await m.refresh(force: true)
  try await h.wait { m.issue == .denied && !m.running }
  try #require(chmod(h.root.path, 0o700) == 0)
  await m.authorize { _ in
    asked += 1
    return h.root
  }
  try await h.wait { m.status == indexed && !m.running }
  #expect(asked == 1 && m.status == indexed && m.selectionError == nil)
  #expect(h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") == nil)
  m.setEnabled(false)
}

@Test @MainActor func bookmarkUpgradePartialRefusalSkipsTheDeniedSource() async throws {
  let h = try UpgradeHome()
  defer { h.clean() }
  try h.seedConfirmed()
  // One profile was refused before the update and the exclusion the version before recorded
  // survives.
  try #require(chmod(h.profile.path, 0) == 0)
  h.defaults.set(
    [BookmarkAccess.key(h.root): [BookmarkAccess.key(h.profile)]], forKey: "chromeBookmarkDeniedSources")
  let m = h.launch()
  m.missingRetry = .milliseconds(10)
  m.start()
  try await h.wait {
    m.issue == .denied && m.status == .indexed(count: 6, profiles: 1, partial: true, truncated: false)
      && !m.running
  }
  // The partial state keeps the minute retry running: allowed places are read again, the
  // refused profile is not named again.
  try await h.wait { h.probes.count(h.root.chromePath) > 2 }
  #expect(h.probes.count(h.profile.chromePath) == 0)
  // The click reads it once more; still refused, the folder is asked for once.
  var asked = 0
  await m.authorize { _ in
    asked += 1
    return nil
  }
  #expect(asked == 1 && h.probes.count(h.profile.chromePath) == 1)
  #expect(h.probes.count(h.profile.appending(path: "Bookmarks").chromePath) == 0)
  try await Task.sleep(for: .milliseconds(200))
  #expect(h.probes.count(h.profile.chromePath) == 1)
  // Released: the next click reads it and no folder is asked for.
  try #require(chmod(h.profile.path, 0o700) == 0)
  await m.authorize { _ in
    asked += 1
    return nil
  }
  try await h.wait { m.status == indexed && !m.running }
  #expect(asked == 1 && m.status == indexed)
  m.setEnabled(false)
}

@Test @MainActor func bookmarkUpgradePreferencesSurviveUntouched() async throws {
  let h = try UpgradeHome()
  defer { h.clean() }
  try h.seedConfirmed()
  h.defaults.set(["anything": [1, 2, 3]], forKey: "unrelated")
  let before = h.defaults.dictionaryRepresentation().filter { $0.key == "unrelated" }
  let m = h.launch()
  m.start()
  try await h.wait { m.status == indexed && !m.running }
  // Nothing of the previous version is renamed, dropped or added.
  #expect(h.defaults.bool(forKey: Bookmarks.key) && h.defaults.bool(forKey: "automaticUpdates"))
  #expect(Bookmarks.folderPath(of: h.defaults.data(forKey: "chromeBookmarkAutomaticFolder") ?? Data())
    == h.root.chromePath)
  #expect(h.defaults.data(forKey: "chromeBookmarkFolder") == nil)
  #expect(NSDictionary(dictionary: h.defaults.dictionaryRepresentation().filter { $0.key == "unrelated" })
    .isEqual(to: before))
  let keys = h.defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("chromeBookmark") }
  #expect(Set(keys) == ["chromeBookmarks", "chromeBookmarkAutomaticFolder", Bookmarks.onDemandKey])
  m.setEnabled(false)
}

@Test @MainActor func bookmarkUpgradeIconsStayAwayFromARefusedFolder() async throws {
  let h = try UpgradeHome()
  defer { h.clean() }
  try h.seedConfirmed()
  try BookmarkFixture.writeFavicons(to: h.root)
  let opens = OSAllocatedUnfairLock(initialState: 0)
  let connect: @Sendable (URL) throws -> Connection = { url in
    opens.withLock { $0 += 1 }
    return try Connection.forReading(url)
  }
  // The whole folder refused: nothing is indexed, so no row can ask for an icon.
  try #require(chmod(h.root.path, 0) == 0)
  let m = Bookmarks(defaults: h.defaults, root: h.root, connect: connect)
  m.start()
  try await h.wait { m.rootDenied && !m.running }
  try await Task.sleep(for: .milliseconds(100))
  #expect(m.index.isEmpty && opens.withLock { $0 } == 0)
  // No probe names an icon store on the way to a refusal.
  #expect(!h.probes.all.contains { $0.hasSuffix("/Favicons") })
  m.setEnabled(false)
  try #require(chmod(h.root.path, 0o700) == 0)
  // A store that is refused is not opened again at once, however long the requests take:
  // three requests, one attempt, with the wait at its default length.
  let store = FaviconStore(root: h.root, connect: { url in
    opens.withLock { $0 += 1 }
    throw DatabaseError.failed(SQLITE_CANTOPEN)
  })
  let page = URL(string: "https://docs.example.invalid/guide")!
  for _ in 0..<3 { _ = await store.icon(for: page, profiles: ["Default"]) }
  #expect(opens.withLock { $0 } == 1)
  // Chrome touched the store, and the wait is short now: one more attempt, which is not
  // repeated until the wait is over. A sleep only ever lasts longer, never shorter.
  try BookmarkFixture.writeFavicons(to: h.root)
  await store.setDelays(locked: 0.05, failed: 0.05)
  _ = await store.icon(for: page, profiles: ["Default"])
  #expect(opens.withLock { $0 } == 2)
  try await Task.sleep(for: .milliseconds(150))
  _ = await store.icon(for: page, profiles: ["Default"])
  #expect(opens.withLock { $0 } == 3)
}
