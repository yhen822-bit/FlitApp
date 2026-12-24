import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
import os

@testable import Flit

/// What 0.6.2 and 0.7.0 leave behind: the search switched on, and nothing that says how a
/// launch reads, because those versions never asked. These tests launch the model of the
/// version after it on those preferences, over a synthetic Chrome folder.
///
/// A system prompt is not modelled. Whether macOS shows one when the folder is named, and
/// whether it lets go afterwards, is the system's alone. Here the system is permission bits
/// that refuse a folder and a gate that holds one reading until it is let go. What is counted
/// is what Flit asked for, the probe of every reading and of every watcher, and what Flit
/// offered on its own: the confirmation of a folder, a window of the application, a closure
/// here. No window and no NSApplication.

private let choiceKey = "chromeBookmarkOnDemand"

/// Holds one reading of a folder inside its scan until it is let go, as a prompt would hold
/// the access that met it. The wait ends by itself should a test forget it.
private final class Held: Sendable {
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
  func letGo() {
    holding.withLock { $0 = false }
    release.withLock { $0 }.signal()
  }
}

/// A synthetic Chrome folder under preferences in memory, with every path Flit asks for.
@MainActor
private struct UnchosenHome {
  let defaults = MemoryDefaults()
  let home: AccessHome
  private let seen = OSAllocatedUnfairLock(initialState: [String]())
  private let opened = OSAllocatedUnfairLock(initialState: 0)
  private(set) var base: URL = URL(fileURLWithPath: "/")

  init() throws {
    let manager = FileManager.default
    base = manager.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    home = AccessHome(folder: base.path, defaults: defaults)
    try home.write()
  }

  /// The search on, as those versions leave it for a user who never touched the switch of
  /// on-demand reading: no key of it is written, so nothing says how a launch reads. A
  /// profile confirmed in Flit before is kept by its reference.
  func seedEarlier(confirmed: String? = nil) throws {
    defaults.set(true, forKey: Bookmarks.key)
    if let confirmed {
      defaults.set(try Bookmarks.reference(to: home.place(confirmed)), forKey: "chromeBookmarkFolder")
    }
  }

  func launch(held: Held? = nil) -> Bookmarks {
    let seen = seen, opened = opened
    return Bookmarks(
      defaults: defaults, root: home.root, probe: { url in
        seen.withLock { $0.append(url.chromePath) }
        held?.probe(url)
      }, connect: { url in
        opened.withLock { $0 += 1 }
        return try Connection.forReading(url)
      })
  }

  /// Every path of the folder Flit asked for, in order.
  var paths: [String] { seen.withLock { $0 } }
  func forgetPaths() { seen.withLock { $0.removeAll() } }
  /// The icon stores opened so far.
  var iconStores: Int { opened.withLock { $0 } }

  func wait(_ condition: @MainActor () -> Bool) async throws { try await home.wait(condition) }

  func clean() {
    home.clean(restoring: true)
    try? FileManager.default.removeItem(at: base)
  }
}

/// The launch after the step up names nothing of the folder, and neither does the one after
/// it: not the launch, the switch off and on, a rescan or the timer. Nothing is written to
/// what the versions before left. Asked for, the reading is the one reading of a launch.
@Test @MainActor func bookmarkUnchosenLaunchNamesNothingUntilAsked() async throws {
  let h = try UnchosenHome()
  defer { h.clean() }
  try h.seedEarlier(confirmed: nil)
  let left = h.defaults.dictionaryRepresentation()
  for _ in 0..<2 {
    let m = h.launch()
    #expect(m.enabled && m.onDemand && m.readCommand()?.id == Bookmarks.read.id)
    // A retry that would come at once, and time to let it.
    m.missingRetry = .milliseconds(10)
    m.start()
    try await Task.sleep(for: .milliseconds(150))
    #expect(m.status == .waiting && m.statusText == Strings.bookmarksWaiting)
    #expect(h.paths.isEmpty && m.index.isEmpty && !m.running && h.iconStores == 0)
    // The switch of the search off and on, and a rescan: nothing.
    m.setEnabled(false)
    m.setEnabled(true)
    await m.refresh()
    try await Task.sleep(for: .milliseconds(100))
    #expect(m.status == .waiting && h.paths.isEmpty && h.iconStores == 0)
    m.setEnabled(false)
    h.defaults.set(true, forKey: Bookmarks.key)
  }
  // Nothing of the earlier version is renamed, dropped or added by a launch.
  #expect(NSDictionary(dictionary: h.defaults.dictionaryRepresentation()).isEqual(to: left))
  #expect(h.defaults.object(forKey: choiceKey) == nil)

  // Asked: the reading of a launch, once, with its watcher; nothing is opened for an icon
  // until a row is shown.
  let m = h.launch()
  m.start()
  await m.request()
  try await h.wait { h.home.indexed(m) && !m.running }
  #expect(m.sessionRequested && m.readCommand() == nil && !m.index.isEmpty)
  // The root is named by the scan and once more for the watcher.
  #expect(h.paths.filter { $0 == h.home.root.chromePath }.count == 2)
  #expect(h.paths.contains(h.home.state.chromePath) && h.iconStores == 0)
  #expect(!h.paths.contains { $0.hasSuffix("/Favicons") })
  m.setEnabled(false)
}

/// A system that refuses the folder is not met at the launch, and by one ask once: the timer
/// and a second ask name nothing. The application's confirmation comes from the click alone,
/// once for each click, and only while the reading before it is still refused. The next launch
/// names nothing either, and an ask then is kept away by the refusal recorded before.
@Test @MainActor func bookmarkUnchosenRefusalIsMetOnceAndOnlyByAnAsk() async throws {
  let h = try UnchosenHome()
  defer { h.clean() }
  try h.seedEarlier(confirmed: nil)
  try #require(chmod(h.home.root.path, 0) == 0)
  let m = h.launch()
  m.missingRetry = .milliseconds(10)
  m.start()
  try await Task.sleep(for: .milliseconds(150))
  #expect(h.paths.isEmpty && m.status == .waiting && m.issue == nil)

  // Asked: refused once, and not again by the timer or by a second ask.
  await m.request()
  try await h.wait { m.rootDenied && !m.running }
  try await Task.sleep(for: .milliseconds(150))
  #expect(h.paths == [h.home.root.chromePath])
  #expect(m.status == .unavailable(.denied) && m.readCommand() == nil)
  await m.request()
  await m.refresh()
  try await Task.sleep(for: .milliseconds(100))
  #expect(h.paths == [h.home.root.chromePath])

  // The click: one reading more, then the confirmation once; cancelled, nothing is kept.
  var offered = 0
  await m.authorize { _ in
    offered += 1
    return nil
  }
  #expect(offered == 1 && h.paths.count == 2)
  #expect(m.issue == .denied && m.selectionError == nil && !m.manual)

  // The launch after: nothing is named, and the ask is refused by the record alone.
  h.forgetPaths()
  let next = h.launch()
  next.missingRetry = .milliseconds(10)
  next.start()
  try await Task.sleep(for: .milliseconds(150))
  #expect(h.paths.isEmpty && next.status == .waiting)
  await next.request()
  try await h.wait { next.rootDenied && !next.running }
  try await Task.sleep(for: .milliseconds(150))
  #expect(h.paths.isEmpty && next.status == .unavailable(.denied))

  // Two clicks while the folder is still refused: two readings, two confirmations, no more.
  for _ in 0..<2 {
    await next.authorize { _ in
      offered += 1
      return nil
    }
  }
  try await Task.sleep(for: .milliseconds(100))
  #expect(offered == 3 && h.paths.count == 2)

  // Released since, as after the system let go: the click reads and asks for nothing. From
  // here on the session reads on its own, as any session that was asked does.
  try #require(chmod(h.home.root.path, 0o700) == 0)
  await next.authorize { _ in
    offered += 1
    return nil
  }
  try await h.wait { h.home.indexed(next) && !next.running }
  #expect(offered == 3 && h.paths.count > 2 && next.selectionError == nil)
  m.setEnabled(false)
  next.setEnabled(false)
}

/// A prompt of the system, should one be shown, holds the reading that met it until it is
/// answered; Flit sees a reading that has not returned. While it waits there is no second
/// ask, by the timer or by another ask, and the application offers nothing.
@Test @MainActor func bookmarkUnchosenReadingHeldByTheSystemIsTheOnlyAsk() async throws {
  let h = try UnchosenHome()
  defer { h.clean() }
  try h.seedEarlier()
  let held = Held(folder: h.home.root.chromePath)
  let m = h.launch(held: held)
  m.missingRetry = .milliseconds(10)
  m.start()
  try await Task.sleep(for: .milliseconds(100))
  #expect(h.paths.isEmpty && m.status == .waiting)

  // Asked: the reading is held where it met the system.
  held.hold()
  let asking = Task { await m.request() }
  try await h.wait { held.heldCount == 1 }
  #expect(m.running && m.status == .loading)
  await m.request()
  await m.refresh()
  try await Task.sleep(for: .milliseconds(150))
  #expect(held.heldCount == 1 && h.paths == [h.home.root.chromePath])

  // Answered with a refusal: nothing is asked again by itself, and nothing is offered.
  try #require(chmod(h.home.root.path, 0) == 0)
  held.letGo()
  await asking.value
  try await h.wait { m.rootDenied && !m.running }
  try await Task.sleep(for: .milliseconds(150))
  #expect(h.paths == [h.home.root.chromePath] && m.status == .unavailable(.denied))
  var offered = 0
  await m.authorize { _ in
    offered += 1
    return nil
  }
  #expect(offered == 1 && h.paths.count == 2)
  m.setEnabled(false)
}

/// Held and then let go, the reading finishes as the reading of a launch: no second ask, and
/// the application has nothing to confirm.
@Test @MainActor func bookmarkUnchosenReadingHeldThenLetGoIsOneReading() async throws {
  let h = try UnchosenHome()
  defer { h.clean() }
  try h.seedEarlier()
  let held = Held(folder: h.home.root.chromePath)
  let m = h.launch(held: held)
  m.start()
  held.hold()
  let asking = Task { await m.request() }
  try await h.wait { held.heldCount == 1 }
  #expect(m.status == .loading)
  held.letGo()
  await asking.value
  try await h.wait { h.home.indexed(m) && !m.running }
  let read = h.paths.count
  #expect(read > 1 && h.paths.filter { $0 == h.home.root.chromePath }.count == 2)
  await m.request()
  try await Task.sleep(for: .milliseconds(150))
  // The link of the fixture makes the reading partial; nothing of it was refused.
  #expect(h.paths.count == read && m.issue != .denied && m.readCommand() == nil)
  m.setEnabled(false)
}

/// What was confirmed in Flit before is kept: a profile chosen by hand is read alone once
/// asked, by the reference the earlier version wrote, and a source refused then stays
/// untouched.
@Test @MainActor func bookmarkUnchosenKeepsTheConfirmedProfileAndTheRefusals() async throws {
  let h = try UnchosenHome()
  defer { h.clean() }
  try h.seedEarlier(confirmed: "Team Work")
  h.defaults.set(
    [BookmarkAccess.key(h.home.root): [BookmarkAccess.key(h.home.profile)]],
    forKey: "chromeBookmarkDeniedSources")
  let left = h.defaults.dictionaryRepresentation()
  let reference = h.defaults.data(forKey: "chromeBookmarkFolder")
  let profile = h.home.place("Team Work").chromePath
  let m = h.launch()
  #expect(m.manual && m.onDemand && m.readCommand() != nil && m.selectionError == nil)
  m.start()
  try await Task.sleep(for: .milliseconds(150))
  #expect(m.status == .waiting && h.paths.isEmpty)
  await m.request()
  try await h.wait { h.home.indexed(m) && !m.running }
  let read = h.paths.count
  // Only the confirmed profile is named, its reference is the data the earlier version
  // wrote, and the refusal recorded before is neither used nor dropped.
  #expect(read > 1 && h.paths.allSatisfy { $0 == profile || $0.hasPrefix(profile + "/") })
  #expect(h.defaults.data(forKey: "chromeBookmarkFolder") == reference)
  #expect(m.index.rows.map(\.title) == ["Team Ledger"] && m.selectionError == nil)
  #expect(NSDictionary(dictionary: h.defaults.dictionaryRepresentation()).isEqual(to: left))
  m.setEnabled(false)
  h.defaults.set(true, forKey: Bookmarks.key)

  // Back to the automatic discovery, asked by the launch after while nothing is read: the
  // reference goes and nothing is named.
  let next = h.launch()
  #expect(next.manual)
  next.start()
  await next.selectFolder(nil)
  try await Task.sleep(for: .milliseconds(150))
  #expect(!next.manual && next.status == .waiting && h.paths.count == read)
  #expect(h.defaults.data(forKey: "chromeBookmarkFolder") == nil)
  next.setEnabled(false)
}

/// A profile confirmed before and refused since is not named by an ask: the refusal recorded
/// before keeps it away. Only the click reads it, and lets go by the system, it recovers
/// without a confirmation.
@Test @MainActor func bookmarkUnchosenRefusedProfileWaitsForTheClick() async throws {
  let h = try UnchosenHome()
  defer { h.clean() }
  try h.seedEarlier(confirmed: "Team Work")
  let profile = h.home.place("Team Work")
  h.defaults.set(
    [BookmarkAccess.key(profile): [BookmarkAccess.key(profile)]], forKey: "chromeBookmarkDeniedSources")
  let m = h.launch()
  m.start()
  // The refusal recorded before keeps the launch from the folder, and the session waits.
  try await Task.sleep(for: .milliseconds(150))
  #expect(h.paths.isEmpty && m.status == .waiting)
  await m.request()
  try await h.wait { m.rootDenied && !m.running }
  try await Task.sleep(for: .milliseconds(150))
  #expect(h.paths.isEmpty && m.status == .unavailable(.denied))
  try #require(chmod(profile.path, 0) == 0)
  var offered = 0
  // Still refused: one reading, one confirmation.
  await m.authorize { _ in
    offered += 1
    return nil
  }
  #expect(offered == 1 && h.paths == [profile.chromePath])
  // Let go: one reading, no confirmation, and the refusal is forgotten.
  try #require(chmod(profile.path, 0o700) == 0)
  await m.authorize { _ in
    offered += 1
    return nil
  }
  try await h.wait { h.home.indexed(m) && !m.running }
  // The reading and its watcher name the profile and its file alone.
  #expect(offered == 1 && h.paths.count > 1 && m.issue == nil)
  #expect(h.paths.allSatisfy { $0.hasPrefix(profile.chromePath) })
  #expect(h.defaults.object(forKey: "chromeBookmarkDeniedSources") == nil)
  m.setEnabled(false)
}

/// The launcher of a session that was never told: the command that asks is the last row,
/// and an application by name, a calculation, the settings command, clearing, cancelling and
/// another source of the launcher read nothing. Returned on its own row, it reads.
@Test @MainActor func bookmarkUnchosenLauncherListsItsCommandAndQueriesReadNothing() async throws {
  let h = try UnchosenHome()
  defer { h.clean() }
  try h.seedEarlier()
  let d = try DemandLauncher(home: h.home, reading: .unchosen)
  defer {
    d.clean()
    h.clean()
  }
  // A retry that would come at once, and time to let it.
  d.bookmarks.missingRetry = .milliseconds(10)
  d.bookmarks.start()
  try await Task.sleep(for: .milliseconds(100))
  #expect(d.bookmarks.status == .waiting && d.paths.isEmpty)
  d.launcher.update()
  try await d.settle { d.rows.last?.id == readCommand }
  #expect(d.rows.filter { $0.id == readCommand }.count == 1)
  try d.type("google")
  try await d.settle { d.rows.first?.id == "app:example.chrome" }
  d.key(kVK_Escape)
  try await d.settle { d.text.isEmpty }
  try d.type("12*34")
  try await d.settle { d.rows.first?.instantInput != nil }
  d.key(kVK_Escape)
  try d.type("settings")
  try await d.settle { d.rows.first?.id == "settings" }
  d.key(kVK_Return)
  d.launcher.results.history = true
  d.launcher.update()
  try await d.settle { !d.rows.contains { $0.id == readCommand } }
  d.launcher.results.history = false
  d.launcher.update()
  try await Task.sleep(for: .milliseconds(200))
  #expect(d.paths.isEmpty && d.bookmarks.status == .waiting && d.bookmarks.index.isEmpty)

  try d.type("读取")
  try await d.settle { d.rows.first?.id == readCommand }
  #expect(d.rows.map(\.id) == [readCommand] && d.paths.isEmpty)
  d.key(kVK_Return)
  try await d.settle { d.home.indexed(d.bookmarks) && !d.bookmarks.running }
  #expect(d.bookmarks.sessionRequested && d.paths.contains(d.home.root.chromePath))
}
