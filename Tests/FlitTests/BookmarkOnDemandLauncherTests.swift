import AppKit
import Carbon.HIToolbox
import Testing

@testable import Flit

/// A launcher over a synthetic folder, with nothing of the folder read: no window is shown,
/// no application is opened and the clipboard is not written. Only rows that open nothing
/// are returned: the command that asks for the bookmarks, and the settings command without
/// a window to open.
@MainActor
private func launcher(
  _ reading: ReadingChoice = .onDemand, apps: [IndexedApp] = DemandLauncher.apps
) throws -> (DemandLauncher, TestHome) {
  let home = try TestHome()
  return (try DemandLauncher(home: home.home, reading: reading, apps: apps), home)
}

/// A synthetic folder under preferences in memory.
@MainActor
private struct TestHome {
  let defaults = MemoryDefaults()
  let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appending(path: UUID().uuidString, directoryHint: .isDirectory)
  let home: AccessHome

  init() throws {
    home = AccessHome(folder: base.path, defaults: defaults)
    try home.write()
  }

  func clean() { try? FileManager.default.removeItem(at: base) }
}

/// Launch, typing an application's name, a calculation, the settings command, clearing,
/// cancelling, time passing and a change of source: none of it reads. The command that asks
/// is listed all the while, last, and only returning it reads.
@Test @MainActor func bookmarkOnDemandLauncherWaitsForItsCommand() async throws {
  let (d, base) = try launcher()
  defer {
    d.clean()
    base.clean()
  }
  // A retry that would come at once, and time to let it.
  d.bookmarks.missingRetry = .milliseconds(10)
  d.bookmarks.start()
  try await Task.sleep(for: .milliseconds(100))
  #expect(d.bookmarks.status == .waiting && d.paths.isEmpty)

  // Opened with nothing typed: the command is the last of the list.
  d.launcher.update()
  try await d.settle { d.rows.last?.id == readCommand }
  #expect(d.rows.first?.id != readCommand && d.rows.filter { $0.id == readCommand }.count == 1)

  // An application by name.
  try d.type("google")
  try await d.settle { d.rows.first?.id == "app:example.chrome" }
  // Cleared, then cancelled.
  d.key(kVK_Escape)
  try await d.settle { d.text.isEmpty }
  d.key(kVK_Escape)
  // A calculation.
  try d.type("12*34")
  try await d.settle { d.rows.first?.instantInput != nil }
  d.key(kVK_Escape)
  // The settings command, returned: it opens no window here.
  try d.type("settings")
  try await d.settle { d.rows.first?.id == "settings" }
  d.key(kVK_Return)
  // Another source of the launcher, and back.
  d.launcher.results.history = true
  d.launcher.update()
  try await d.settle { !d.rows.contains { $0.id == readCommand } }
  d.launcher.results.history = false
  d.launcher.update()
  // Time passes with the retry armed.
  try await Task.sleep(for: .milliseconds(200))
  #expect(d.paths.isEmpty && d.bookmarks.status == .waiting && d.bookmarks.index.isEmpty)

  // The query that names only the command lists it alone, and still reads nothing.
  try d.type("读取")
  try await d.settle { d.rows.first?.id == readCommand }
  #expect(d.rows.map(\.id) == [readCommand] && d.paths.isEmpty)

  // Returned on its own row: the reading of a launch.
  d.key(kVK_Return)
  try await d.settle { d.home.indexed(d.bookmarks) && !d.bookmarks.running }
  #expect(d.bookmarks.sessionRequested && d.paths.contains(d.home.root.chromePath))
  // The command is gone once asked, and the bookmarks are found.
  d.launcher.update()
  try await d.settle { !d.rows.contains { $0.id == readCommand } }
  try d.type("zeta api")
  try await d.settle { d.rows.contains { $0.id.hasPrefix("bookmark:") } }
}

/// A Return pressed before the search has landed is kept for the row it meets, never for
/// the command that asks: the command runs only when the list already shows it.
@Test @MainActor func bookmarkOnDemandLauncherReturnIsKeptForAnOrdinaryQuery() async throws {
  let (d, base) = try launcher()
  defer {
    d.clean()
    base.clean()
  }
  d.bookmarks.start()
  // Typed and returned at once: the search is still on its way.
  try d.type("读取")
  d.key(kVK_Return)
  try await d.settle { d.rows.first?.id == readCommand }
  try await Task.sleep(for: .milliseconds(50))
  // The list shows the command and the selection rests on it, but nothing was asked for.
  #expect(!d.bookmarks.sessionRequested && d.paths.isEmpty && d.bookmarks.status == .waiting)
  #expect(d.launcher.results.selection.index == 0 && !d.launcher.visible)
  // Returned again, on the row that is there now.
  d.key(kVK_Return)
  try await d.settle { d.bookmarks.sessionRequested }
  try await d.settle { d.home.indexed(d.bookmarks) && !d.bookmarks.running }
  #expect(!d.paths.isEmpty)
}

/// The command comes after everything a query finds, so that an application matched by the
/// same query stays the row that Return meets.
@Test @MainActor func bookmarkOnDemandLauncherCommandComesLast() async throws {
  let (d, base) = try launcher()
  defer {
    d.clean()
    base.clean()
  }
  d.bookmarks.start()
  try d.type("chrome")
  try await d.settle { d.rows.contains { $0.id == readCommand } }
  #expect(d.rows.first?.id == "app:example.chrome" && d.rows.last?.id == readCommand)
  #expect(d.launcher.results.selection.index == 0 && d.launcher.results.current?.id == "app:example.chrome")
  #expect(d.paths.isEmpty)
}

/// The list keeps every row a query finds while the panel is sized for the rows the user
/// set, ten by default: with more matches than that, the command lies below the fold and
/// is still reached by the arrow keys, one row at a time or a group at a time. Typed alone,
/// it is the only row.
@Test @MainActor func bookmarkOnDemandLauncherCommandIsReachedWhenRowsAreFull() async throws {
  let many = (1...14).map { n in
    IndexedApp(
      id: "example.chrome\(n)", name: "Chrome Tool \(n)", version: "1", url: DemandLauncher.fixture,
      terms: ["chrome tool \(n)"])
  }
  let (d, base) = try launcher(apps: many)
  defer {
    d.clean()
    base.clean()
  }
  d.bookmarks.start()
  try d.type("chrome")
  try await d.settle { d.rows.count == many.count + 1 }
  // Fifteen rows: the applications, then the command.
  let last = many.count
  #expect(d.rows.last?.id == readCommand && d.rows.prefix(last).allSatisfy { $0.id.hasPrefix("app:") })
  #expect(d.launcher.results.selection.index == 0 && d.paths.isEmpty)
  // The panel with ten rows is lower than one with twenty, which holds the whole list.
  let screen = CGRect(x: 0, y: 0, width: 1280, height: 1000)
  let results = d.launcher.results
  let ten = LauncherLayout(
    in: screen, results: results, compact: false, emptyQuery: false,
    preferences: LauncherPreferences(horizontal: 0, vertical: 7, rows: 10))
  let twenty = LauncherLayout(
    in: screen, results: results, compact: false, emptyQuery: false,
    preferences: LauncherPreferences(horizontal: 0, vertical: 7, rows: 20))
  #expect(ten.frame.height < twenty.frame.height)

  // One row at a time: fourteen keys reach the command, and nothing is read on the way.
  for _ in 0..<last { d.key(kVK_DownArrow) }
  #expect(d.launcher.results.selection.index == last && d.launcher.results.current?.id == readCommand)
  #expect(d.paths.isEmpty)
  // A group at a time: one jump goes back to the top, and one jump forward lands on the
  // first row of the next group, which is the command.
  d.key(kVK_UpArrow, modifiers: .command)
  #expect(d.launcher.results.selection.index == 0)
  d.key(kVK_DownArrow, modifiers: .command)
  // Returned only once the command is the selected row, as the harness insists too.
  try #require(d.launcher.results.selection.index == last && d.launcher.results.current?.id == readCommand)
  d.key(kVK_Return)
  try await d.settle { d.home.indexed(d.bookmarks) && !d.bookmarks.running }
  #expect(d.bookmarks.sessionRequested && d.paths.contains(d.home.root.chromePath))
}

/// The command asks only once the key that returned it has been handled, and what the
/// reading brings back changes no list: the command is gone and the bookmarks are there the
/// next time the launcher lists them.
@Test @MainActor func bookmarkOnDemandLauncherCommandAsksAfterTheKeyIsHandled() async throws {
  let (d, base) = try launcher()
  defer {
    d.clean()
    base.clean()
  }
  d.bookmarks.start()
  try d.type("读取")
  try await d.settle { d.rows.first?.id == readCommand }
  let shown = d.rows.map(\.id)
  // Handling the key asks for nothing itself: the panel is closed first, and the reading
  // starts from the task the key left behind.
  d.key(kVK_Return)
  #expect(!d.bookmarks.sessionRequested && d.paths.isEmpty && !d.launcher.visible)
  try await d.settle { d.home.indexed(d.bookmarks) && !d.bookmarks.running }
  // The reading leaves the closed launcher alone: its list is as it was left.
  #expect(!d.launcher.visible && d.rows.map(\.id) == shown)
  d.launcher.update()
  try await d.settle { !d.rows.contains { $0.id == readCommand } }
  try d.type("zeta api")
  try await d.settle { d.rows.contains { $0.id.hasPrefix("bookmark:") } }
}

/// The command goes with the switch of the search. Switched off while the session waits, the
/// list shows it neither empty nor typed, and nothing is read; switched on again, it is back
/// and the session waits as before.
@Test @MainActor func bookmarkOnDemandLauncherCommandLeavesWhenTheSearchIsOff() async throws {
  let (d, base) = try launcher()
  defer {
    d.clean()
    base.clean()
  }
  d.bookmarks.start()
  d.launcher.update()
  try await d.settle { d.rows.last?.id == readCommand }
  // Off: the command is gone, typed or not, and the folder is still untouched.
  d.bookmarks.setEnabled(false)
  d.launcher.update()
  #expect(!d.rows.contains { $0.id == readCommand })
  try d.type("读取")
  try await d.settle { d.text == "读取" }
  try await Task.sleep(for: .milliseconds(50))
  #expect(!d.rows.contains { $0.id == readCommand } && d.paths.isEmpty)
  // On again: the command is the last of the list again, and nothing has been read.
  d.key(kVK_Escape)
  try await d.settle { d.text.isEmpty }
  d.bookmarks.setEnabled(true)
  d.launcher.update()
  try await d.settle { d.rows.last?.id == readCommand }
  #expect(d.rows.first?.id != readCommand && d.paths.isEmpty && d.bookmarks.status == .waiting)
}

/// A session that reads automatically never lists the command.
@Test @MainActor func bookmarkOnDemandLauncherAutomaticSessionHasNoCommand() async throws {
  let (d, base) = try launcher(.automatic)
  defer {
    d.clean()
    base.clean()
  }
  d.bookmarks.start()
  try await d.settle { d.home.indexed(d.bookmarks) && !d.bookmarks.running }
  d.launcher.update()
  #expect(!d.rows.contains { $0.id == readCommand })
  try d.type("读取")
  try await d.settle { d.text == "读取" }
  try await Task.sleep(for: .milliseconds(50))
  #expect(!d.rows.contains { $0.id == readCommand })
}
