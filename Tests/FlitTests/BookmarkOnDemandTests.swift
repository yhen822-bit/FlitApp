import Foundation
import os
import Testing

@testable import Flit

/// On-demand reading: nothing of the Chrome folder is read until the user returns the
/// launcher's command that asks, or rescans. It is on unless the user turned the switch off;
/// a session that was never told waits the same way, which BookmarkUnchosenTests follow over
/// the preferences of a version that never asked. These tests count the paths through the
/// probe of every reading; the tests of the launcher drive its panel over the same folder.

private let onDemandKey = "chromeBookmarkOnDemand"
private let folderReference = "chromeBookmarkFolder"

/// A synthetic Chrome folder under preferences in memory, with the probe of every reading.
/// No window and no NSApplication, no real Chrome data.
@MainActor
private struct DemandHome {
  let defaults = MemoryDefaults()
  let home: AccessHome
  let seen = OSAllocatedUnfairLock(initialState: [String]())

  /// `root` is the synthetic folder; `base` the folder it was created below.
  private(set) var base: URL = URL(fileURLWithPath: "/")

  init(reading: ReadingChoice = .onDemand, enabled: Bool = true) throws {
    let manager = FileManager.default
    base = manager.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    home = AccessHome(folder: base.path, defaults: defaults)
    try home.write()
    // As the settings leave them: nothing until the user chooses, then the side they chose.
    switch reading {
    case .onDemand: defaults.set(true, forKey: onDemandKey)
    case .automatic: defaults.set(false, forKey: onDemandKey)
    case .unchosen: break
    }
    if enabled { defaults.set(true, forKey: Bookmarks.key) }
  }

  func launch() -> Bookmarks {
    home.launch { [seen] url in seen.withLock { $0.append(url.chromePath) } }
  }

  func wait(_ condition: @MainActor () -> Bool) async throws { try await home.wait(condition) }

  var paths: [String] { seen.withLock { $0 } }

  func clean() {
    home.clean(restoring: true)
    try? FileManager.default.removeItem(at: base)
  }
}

/// Nothing chooses it: a launch does not read, and nothing of a choice is stored until the
/// user makes one. Turning the switch off is that choice: it is kept, the session reads at
/// once and so does every launch from here on.
@Test @MainActor func bookmarkOnDemandIsOnUnlessTheSwitchIsTurnedOff() async throws {
  let d = try DemandHome(reading: .unchosen)
  defer { d.clean() }
  let m = d.launch()
  #expect(m.onDemand && !m.onDemandChosen && m.enabled)
  #expect(d.defaults.object(forKey: onDemandKey) == nil)
  m.start()
  try await Task.sleep(for: .milliseconds(100))
  #expect(m.status == .waiting && d.paths.isEmpty)
  // On again changes nothing, so nothing is stored.
  m.setOnDemand(true)
  #expect(d.defaults.object(forKey: onDemandKey) == nil)

  // Off: read at once, and the choice kept.
  m.setOnDemand(false)
  try await d.wait { d.home.indexed(m) && !m.running }
  #expect(!m.onDemand && m.onDemandChosen && m.sessionRequested)
  #expect(d.defaults.object(forKey: onDemandKey) as? Bool == false)
  m.setEnabled(false)
  d.defaults.set(true, forKey: Bookmarks.key)

  // A launch that reads by that choice is not held back by a request it never needs.
  let again = d.launch()
  #expect(!again.onDemand && again.onDemandChosen)
  again.start()
  try await d.wait { d.home.indexed(again) && !again.running }
  let before = d.paths.count
  await again.request()
  try await Task.sleep(for: .milliseconds(100))
  #expect(d.paths.count == before)
  again.setEnabled(false)
}

/// The switch is read as the user left it: on, off, or a value that is no switch at all,
/// which is no choice and waits.
@Test @MainActor func bookmarkOnDemandIsReadAsTheUserLeftIt() async throws {
  for (reading, onDemand) in [(ReadingChoice.onDemand, true), (.automatic, false)] {
    let d = try DemandHome(reading: reading)
    defer { d.clean() }
    let m = d.launch()
    #expect(m.onDemand == onDemand && m.onDemandChosen)
  }
  // Not a switch: no choice, as nothing at all.
  let d = try DemandHome(reading: .unchosen)
  defer { d.clean() }
  d.defaults.set("yes", forKey: onDemandKey)
  let odd = d.launch()
  #expect(odd.onDemand && !odd.onDemandChosen)
}

@Test @MainActor func bookmarkOnDemandReadsNothingBeforeTheRequest() async throws {
  let d = try DemandHome()
  defer { d.clean() }
  let m = d.launch()
  #expect(m.onDemand && m.enabled && !m.sessionRequested)
  // The retry stays at its default: the folder's link makes every reading partial, and a
  // short retry would start readings of its own after the request, as it may.
  m.start()
  // What a session does on its own: a retry, the switch off and on, and time passing.
  await m.refresh()
  m.setEnabled(false)
  m.setEnabled(true)
  try await Task.sleep(for: .milliseconds(200))
  #expect(m.status == .waiting && m.index.isEmpty && m.statusText == Strings.bookmarksWaiting)
  #expect(!m.running && !m.offersFallback && d.paths.isEmpty)
  // No reading, so nothing of the folder is kept.
  #expect(d.defaults.object(forKey: "chromeBookmarkDeniedSources") == nil)

  // Asked, the reading is the reading of a launch.
  await m.request()
  try await d.wait { d.home.indexed(m) && !m.running }
  #expect(m.sessionRequested)
  let read = d.paths
  #expect(read.contains(d.home.root.chromePath) && read.contains(d.home.state.chromePath))
  // Asked again, it starts nothing: the session reads on its own from here on.
  let count = d.paths.count
  await m.request()
  try await Task.sleep(for: .milliseconds(100))
  #expect(d.paths.count == count && d.home.indexed(m),
    Comment(rawValue: "after the second request: " + d.paths.dropFirst(count).joined(separator: ", ")))
}

@Test @MainActor func bookmarkOnDemandRescanAndAuthorizationRead() async throws {
  let d = try DemandHome()
  defer { d.clean() }
  // A rescan from the settings is a request.
  let m = d.launch()
  m.start()
  #expect(m.status == .waiting && d.paths.isEmpty)
  await m.refresh(force: true)
  try await d.wait { d.home.indexed(m) && !m.running }
  #expect(m.sessionRequested && !d.paths.isEmpty)

  // A click that rereads before it asks is a request too, and asks nothing once read.
  let again = d.launch()
  again.start()
  var asked = 0
  await again.authorize { _ in
    asked += 1
    return nil
  }
  try await d.wait { d.home.indexed(again) && !again.running }
  #expect(asked == 0 && again.sessionRequested)
}

/// A profile chosen while the session waits is kept by its path alone: the folder is not
/// opened, checked or made into a reference until a reading is asked for, and that reading
/// checks it and then reads the profile only.
@Test @MainActor func bookmarkOnDemandChosenProfileIsCheckedByTheFirstReading() async throws {
  let d = try DemandHome()
  defer { d.clean() }
  let profile = d.home.profile.chromePath
  let m = d.launch()
  m.start()
  await m.selectFolder(d.home.profile)
  try await Task.sleep(for: .milliseconds(100))
  #expect(d.paths.isEmpty && m.manual && m.status == .waiting && m.selectionError == nil)
  #expect(d.defaults.string(forKey: pendingFolder) == profile)
  #expect(d.defaults.data(forKey: folderReference) == nil)

  // The next launch keeps the choice and still waits.
  let next = d.launch()
  #expect(next.manual)
  next.start()
  await next.refresh()
  try await Task.sleep(for: .milliseconds(100))
  #expect(next.status == .waiting && next.index.isEmpty && d.paths.isEmpty)

  // Asked: the profile is checked and read, and nothing else of the folder is named.
  await next.request()
  try await d.wait { d.home.indexed(next) && !next.running }
  #expect(!d.paths.isEmpty)
  #expect(d.paths.allSatisfy { $0 == profile || $0.hasPrefix(profile + "/") })
  #expect(d.defaults.data(forKey: folderReference).flatMap(Bookmarks.folderPath(of:)) == profile)
  #expect(d.defaults.string(forKey: pendingFolder) == nil && next.selectionError == nil)
}

/// A wrong profile chosen while the session waits is found wrong by the first reading, as
/// it would have been by the choice: the choice is dropped with its reason shown, and the
/// source before it is what is read.
@Test @MainActor func bookmarkOnDemandWrongProfileKeepsTheEarlierSource() async throws {
  let d = try DemandHome()
  defer { d.clean() }
  let m = d.launch()
  m.start()
  // A place without a bookmark file: accepted by name, refused by its contents.
  await m.selectFolder(d.home.place("Empty"))
  #expect(m.manual && m.selectionError == nil && d.paths.isEmpty)
  await m.request()
  try await d.wait { d.home.indexed(m) && !m.running }
  #expect(m.selectionError == .noFiles && !m.manual)
  #expect(d.defaults.string(forKey: pendingFolder) == nil)
  #expect(d.paths.contains(d.home.root.chromePath))
  #expect(d.home.indexed(m))
}

@Test @MainActor func bookmarkOnDemandTurningItOffReadsAndTurningItOnKeepsTheSession() async throws {
  let d = try DemandHome()
  defer { d.clean() }
  // Off while the session still waits: it reads at once.
  let m = d.launch()
  m.start()
  try await Task.sleep(for: .milliseconds(100))
  #expect(d.paths.isEmpty)
  m.setOnDemand(false)
  try await d.wait { d.home.indexed(m) && !m.running }
  #expect(!m.onDemand && d.defaults.bool(forKey: onDemandKey) == false)

  // On again in a session that has already read: the index and its watching stay, and the
  // next launch waits.
  let paths = d.paths.count
  m.setOnDemand(true)
  try await Task.sleep(for: .milliseconds(100))
  #expect(m.onDemand && m.sessionRequested && d.home.indexed(m) && !m.index.isEmpty)
  try BookmarkFixture.replace(
    BookmarkFixture.bar([BookmarkFixture.page("Renamed Page", "https://docs.example.invalid/guide")]),
    at: d.home.file("Default/Bookmarks"))
  try await d.wait { m.index.rows.contains { $0.title == "Renamed Page" } && !m.running }
  #expect(d.paths.count > paths)
  let next = d.launch()
  next.start()
  try await Task.sleep(for: .milliseconds(100))
  #expect(next.onDemand && !next.sessionRequested && next.status == .waiting && next.index.isEmpty)
}

@Test @MainActor func bookmarkOnDemandWaitsAgainEveryLaunch() async throws {
  // No index outlives the session that read.
  let d = try DemandHome()
  defer { d.clean() }
  let first = d.launch()
  first.start()
  await first.request()
  try await d.wait { d.home.indexed(first) && !first.running }
  #expect(!first.index.isEmpty)
  first.setEnabled(false)
  d.defaults.set(true, forKey: Bookmarks.key)
  let next = d.launch()
  next.start()
  await next.refresh()
  try await Task.sleep(for: .milliseconds(100))
  #expect(next.status == .waiting && next.index.isEmpty)
  await next.request()
  try await d.wait { d.home.indexed(next) && !next.running }
}

/// A request the system refuses is not tried again: no path of the folder is named on a
/// timer, and the session stays refused.
@Test @MainActor func bookmarkOnDemandRefusedRequestIsNotRetried() async throws {
  let d = try DemandHome()
  defer { d.clean() }
  try #require(chmod(d.home.root.path, 0) == 0)
  let m = d.launch()
  m.missingRetry = .milliseconds(10)
  m.start()
  await m.request()
  try await d.wait { m.rootDenied && !m.running }
  #expect(d.paths == [d.home.root.chromePath])
  try await Task.sleep(for: .milliseconds(200))
  #expect(d.paths == [d.home.root.chromePath])
  #expect(m.status == .unavailable(.denied) && m.index.isEmpty)
}

/// Switching the search off while a reading is on its way clears the index and drops what
/// the reading brings back.
@Test @MainActor func bookmarkOnDemandSwitchedOffDropsALateReading() async throws {
  let d = try DemandHome()
  defer { d.clean() }
  let reached = OSAllocatedUnfairLock(initialState: false)
  let release = DispatchSemaphore(value: 0)
  // The reading is held at the folder until the switch is off.
  let m = d.home.launch { [seen = d.seen, reached] url in
    seen.withLock { $0.append(url.chromePath) }
    if url.chromePath == d.home.root.chromePath {
      reached.withLock { $0 = true }
      _ = release.wait(timeout: .now() + 5)
    }
  }
  m.start()
  #expect(m.status == .waiting)
  let asking = Task { await m.request() }
  for _ in 0..<500 where !reached.withLock({ $0 }) {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(reached.withLock { $0 })
  m.setEnabled(false)
  release.signal()
  await asking.value
  try await Task.sleep(for: .milliseconds(100))
  #expect(!m.enabled && !m.running && m.index.isEmpty && m.status == .off)
}
