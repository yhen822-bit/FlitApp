import AppKit
import SwiftUI
import Testing

@testable import Flit

@Test func selfCheckIsAskedForByNameAndOnlyInASession() {
  // An ordinary launch, a smoke run and an inspection session that asks for nothing: no check.
  #expect(SelfCheck.requested([], inspection: nil) == nil)
  #expect(SelfCheck.requested(["--smoke-test", "--system-only"], inspection: nil) == nil)
  let session = UUID().uuidString
  #expect(SelfCheck.requested(["--inspect-ui", "--system-only"], inspection: session) == nil)
  #expect(
    SelfCheck.requested(["--inspect-ui", "--self-check", "bookmarks"], inspection: session)
      == .success(.bookmarks))
  #expect(
    SelfCheck.requested(["--inspect-ui", "--system-only", "--self-check", "launcher"], inspection: session)
      == .success(.launcher))
  // Refused outside a session, whatever else is asked for.
  for arguments in [["--self-check", "bookmarks"], ["--inspect-ui", "--self-check", "bookmarks"]] {
    guard case .failure = SelfCheck.requested(arguments, inspection: nil) else {
      Issue.record("Not refused: \(arguments)")
      continue
    }
  }
  // Refused in a session too: a name that is no check, a missing name, anything after the
  // name, or asked for twice.
  let malformed: [[String]] = [
    ["--inspect-ui", "--self-check", "smoke"],
    ["--inspect-ui", "--self-check", "--system-only"],
    ["--inspect-ui", "--self-check"],
    ["--inspect-ui", "--self-check", "bookmarks", "--system-only"],
    ["--inspect-ui", "--self-check", "bookmarks", "/tmp/run"],
    ["--inspect-ui", "--self-check", "bookmarks", "--self-check", "launcher"],
  ]
  for arguments in malformed {
    guard case .failure = SelfCheck.requested(arguments, inspection: session) else {
      Issue.record("Not refused: \(arguments)")
      continue
    }
  }
}

@Test @MainActor func selfCheckBookmarkFolderConfirmedDuringARescan() async throws {
  let report = await BookmarkOverlapCheck.transcript()
  let indexed = "enabled count=6 status=indexed(count: 6, profiles: 2, partial: false, truncated: false)"
  let refused = "refused count=0 issue=denied reference=saved"
  let held = "rescan-held readings=1 running=true count=0"
  // What the model published while the superseded scan drained and the confirmed folder was
  // reread depends on how the two interleave; the lines around it do not.
  let published = { (line: String) in line.hasPrefix("invalidated") || line.hasPrefix("published") }
  #expect(report.lines.filter { !published($0) } == [
    // Confirmed while the superseded scan drains.
    "scenario confirmed", indexed, "selected count=1 manual=true", refused, held,
    "authorized count=1 manual=true error=nil issue=nil reference=kept running=false",
    "reopened count=1 manual=true issue=nil reference=kept", "attempts=9",
    // Dismissed: the earlier reference stays and reads again once access is back.
    "scenario cancelled", indexed, "selected count=1 manual=true", refused, held,
    "authorized count=0 manual=true error=nil issue=denied reference=kept running=false",
    "released count=1 issue=nil error=nil reference=kept", "attempts=9",
    // Still refused at the confirmation: named, and the earlier reference is not touched.
    "scenario stillDenied", indexed, "selected count=1 manual=true", refused, held,
    "authorized count=0 manual=true error=denied issue=denied reference=kept running=false",
    "released count=1 issue=nil error=nil reference=kept", "attempts=9",
    // Its preferences were in memory: of the check, only its folders were ever on disk.
    "folders made=3 left=0 preferences in memory",
  ])
  #expect(report.complete)
  let scenario = { (name: String) in
    let from = report.lines.firstIndex(of: "scenario " + name)!
    let to = report.lines[from...].firstIndex(of: "attempts=9")!
    return report.lines[from..<to].filter(published)
  }
  let confirmed = scenario("confirmed")
  // The confirmation empties the index, and what it asked for is published once, at the end:
  // nothing drains after it to publish the refusal again.
  #expect(confirmed.first == "invalidated count=0")
  #expect(confirmed.last == "published count=1 issue=nil running=true")
  #expect(confirmed.filter { $0.hasPrefix("published count=1") }.count == 1)
  // A dismissed picker or a failed confirmation publishes nothing: the earlier reference stands.
  #expect(scenario("cancelled").allSatisfy { !$0.hasPrefix("published count=1") })
  #expect(scenario("stillDenied").allSatisfy { !$0.hasPrefix("published count=1") })
  #expect(report.folders.count == 3)
  let manager = FileManager.default
  #expect(report.folders.allSatisfy { !manager.fileExists(atPath: $0.path) })
}

/// A launcher whose panel is on screen, invisible and never key: a fixture for a desktop in use.
@MainActor
private func offscreen(_ launcher: Launcher) {
  launcher.hide()
  launcher.anchor = CGRect(x: 0, y: 0, width: 1440, height: 900)
  launcher.search.stringValue = ""
  launcher.update()
  let panel = launcher.search.window!
  panel.alphaValue = 0
  panel.ignoresMouseEvents = true
  panel.orderFrontRegardless()
  panel.makeFirstResponder(launcher.search)
}

/// Two system applications, whose icons differ: no folder of the user is looked at.
private func systemIcons() throws -> [URL] {
  let names = try FileManager.default.contentsOfDirectory(atPath: "/System/Applications")
  return names.filter { $0.hasSuffix(".app") }.sorted().prefix(2).map {
    URL(filePath: "/System/Applications/" + $0, directoryHint: .isDirectory)
  }
}

@Test @MainActor func selfCheckLauncherEditsGoThroughTheFieldEditor() async throws {
  let launcher = Launcher(state: AppState())
  defer { launcher.hide() }
  let icons = try #require(systemIcons().count == 2 ? systemIcons() : nil)
  let outcome = await LauncherEditCheck.run(
    launcher,
    plan: .init(loops: 1, delays: [0, 20], modes: LauncherEditCheck.Mode.allCases, iconPaths: icons),
    present: { offscreen(launcher) }, check: { nil })
  for line in outcome.lines { print(line) }
  #expect(outcome.stopped == nil && outcome.failures.isEmpty)
  #expect(outcome.samples.count == 10)
  // Every edit is in the field, every result is the one the query asks for, and nothing was sent.
  #expect(outcome.samples.allSatisfy { $0.echo && $0.result })
  #expect(outcome.samples.map(\.edits) == [0, 1, 6, 3, 2, 0, 1, 6, 3, 2])
  #expect(outcome.samples.map(\.mode) == LauncherEditCheck.Mode.allCases + LauncherEditCheck.Mode.allCases)
  // Searches superseded before they landed are dropped by design: never more rows published
  // than edits, and at least the last one.
  #expect(outcome.samples.allSatisfy { $0.edits == 0 ? $0.revisions == 0 : (1...max(1, $0.edits)).contains($0.revisions) })
  #expect(outcome.samples.filter { !$0.mode.text.isEmpty }.allSatisfy { $0.first >= 0 })
  // A row that takes the place of another never shows that row's icon; an icon read for the
  // first time comes after the placeholder, one asked for before comes at once.
  let drawn = try #require(outcome.icons)
  #expect(drawn.stale == 0 && drawn.placeholder && drawn.match && drawn.reuse)
  // How long a read took is the script's to say, on a desktop and a process of its own.
  #expect(drawn.read > 0 && drawn.cached >= 0)
  #expect(!launcher.visible)
}

@Test @MainActor func selfCheckLauncherStopsAndClosesThePanelWhenToldTo() async throws {
  let launcher = Launcher(state: AppState())
  defer { launcher.hide() }
  // The second letter of the English query is the last thing edited.
  let outcome = await LauncherEditCheck.run(
    launcher,
    plan: .init(loops: 1, delays: [0], modes: [.english], icons: false),
    present: { offscreen(launcher) }, check: { launcher.search.stringValue == "sa" ? "the keyboard or the pointer was used" : nil })
  #expect(outcome.stopped == "the keyboard or the pointer was used")
  #expect(outcome.failures.isEmpty && outcome.samples.isEmpty && outcome.icons == nil)
  #expect(outcome.lines.filter { $0.hasPrefix("key ") }.count == 2)
  #expect(!launcher.visible)
}

@Test @MainActor func selfCheckLauncherNamesASearchThatNeverLands() async throws {
  let launcher = Launcher(state: AppState())
  defer { launcher.hide() }
  // No time for the search to land: the mismatch is named, not waited out, and the panel closes.
  let outcome = await LauncherEditCheck.run(
    launcher, plan: .init(loops: 1, delays: [0], modes: [.first], icons: false, limit: 0),
    present: { offscreen(launcher) }, check: { nil })
  #expect(outcome.stopped == nil)
  #expect(outcome.failures.count == 1)
  #expect(!launcher.visible)
}
