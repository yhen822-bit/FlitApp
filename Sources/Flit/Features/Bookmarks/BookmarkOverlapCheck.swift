import Foundation
import os

/// A bookmark folder confirmed while a rescan of it is still in flight, over a synthetic Chrome
/// directory: the case that lost the confirmed profile until the next launch. The model is the
/// production one. The picker is a closure, the refusal a permission bit and the scan is held
/// by a gate, so no system authorization is asked for and no real profile is read. Every line
/// names what was seen, in order; the tests and scripts/check-selfcheck.sh say what must be there.
enum BookmarkOverlapCheck {
  enum Confirmation: String, CaseIterable {
    /// Access is back by the time the picker returns.
    case confirmed
    /// The picker is dismissed.
    case cancelled
    /// The folder is still refused when the picker returns, so the confirmation fails.
    case stillDenied
  }

  struct Report {
    var lines: [String] = []
    /// False when a reading did not end within its time.
    var complete = true
    /// What the check made, and removed again.
    var folders: [URL] = []
  }

  @MainActor
  static func transcript() async -> Report {
    var report = Report()
    for confirmation in Confirmation.allCases {
      await scenario(confirmation, report: &report)
    }
    // Its preferences were in memory: a folder is all it has to take along.
    let left = report.folders.filter { FileManager.default.fileExists(atPath: $0.path) }.count
    report.lines.append("folders made=\(report.folders.count) left=\(left) preferences in memory")
    return report
  }

  /// True as soon as the condition holds; false after three seconds.
  @MainActor
  private static func until(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<600 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }

  private static func named(_ issue: BookmarkIssue?) -> String {
    issue.map { "\($0)" } ?? "nil"
  }

  @MainActor
  private static func scenario(_ confirmation: Confirmation, report: inout Report) async {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appending(
      path: "Flit.Test.SelfCheck." + UUID().uuidString, directoryHint: .isDirectory)
    report.folders.append(root)
    defer {
      // A profile left refused cannot be taken out of: a folder of the check is opened first.
      _ = chmod(root.appending(path: "Profile 1").path, 0o700)
      try? manager.removeItem(at: root)
    }
    var lines = ["scenario \(confirmation)"]
    var complete = true
    do {
      try BookmarkFixture.write(to: root)
      // Preferences of the check, in memory.
      let defaults = MemoryDefaults()
      // A user who chose that every launch reads.
      defaults.set(false, forKey: Bookmarks.onDemandKey)
      let folder = root.appending(path: "Profile 1", directoryHint: .isDirectory)
      let gate = Gate(folder: folder.chromePath)
      let m = Bookmarks(defaults: defaults, root: root, probe: gate.probe)
      // What the model publishes, in the order it publishes it.
      var events: [String] = []
      m.invalidated = { events.append("invalidated count=\(m.index.entries.count)") }
      m.changed = {
        events.append("published count=\(m.index.entries.count) issue=\(named(m.issue)) running=\(m.running)")
      }
      defer {
        gate.open()
        m.invalidated = nil
        m.changed = nil
        m.setEnabled(false)
      }
      let reference = "chromeBookmarkFolder"
      let referenceState = { (data: Data?) in
        data == defaults.data(forKey: reference) ? "kept" : "changed"
      }

      // The whole directory, then one profile, then that profile refused.
      m.setEnabled(true)
      complete = await until { !m.running && m.index.entries.count == 6 } && complete
      lines.append("enabled count=\(m.index.entries.count) status=\(m.status)")
      await m.selectFolder(folder)
      complete = await until { !m.running && m.index.entries.count == 1 } && complete
      lines.append("selected count=\(m.index.entries.count) manual=\(m.manual)")
      guard chmod(folder.path, 0) == 0 else { throw CocoaError(.fileWriteNoPermission) }
      await m.refresh(force: true)
      complete = await until { !m.running && m.issue == .denied } && complete
      let saved = defaults.data(forKey: reference)
      lines.append(
        "refused count=\(m.index.entries.count) issue=\(named(m.issue)) reference=\(saved == nil ? "none" : "saved")")
      events.removeAll()

      await m.authorize { target in
        // A rescan is reading the folder when the picker returns.
        gate.hold()
        Task { await m.refresh(force: true) }
        complete = await until { m.running && gate.held == 1 } && complete
        lines.append("rescan-held readings=\(gate.held) running=\(m.running) count=\(m.index.entries.count)")
        switch confirmation {
        case .confirmed:
          guard chmod(target.path, 0o700) == 0 else { return nil }
          // The confirmation invalidates the superseded scan: let it drain.
          m.invalidated = {
            events.append("invalidated count=\(m.index.entries.count)")
            gate.open()
          }
        case .cancelled: return nil
        case .stillDenied: return target
        }
        return target
      }
      // A dismissed picker or a failed confirmation leaves the scan its place.
      if confirmation != .confirmed {
        gate.open()
        complete = await until { !m.running } && complete
      }
      lines += events
      let after = defaults.data(forKey: reference)
      lines.append(
        "authorized count=\(m.index.entries.count) manual=\(m.manual) error=\(named(m.selectionError)) issue=\(named(m.issue)) reference=\(referenceState(saved)) running=\(m.running)"
      )
      switch confirmation {
      case .confirmed:
        complete = await until { !m.running && m.issue == nil } && complete
        // The next launch finds what this one confirmed.
        let cold = Bookmarks(defaults: defaults, root: root)
        await cold.refresh()
        lines.append(
          "reopened count=\(cold.index.entries.count) manual=\(cold.manual) issue=\(named(cold.issue)) reference=\(referenceState(after))"
        )
        cold.setEnabled(false)
      case .cancelled, .stillDenied:
        // Access back: the earlier reference reads as it did before.
        guard chmod(folder.path, 0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        await m.refresh(force: true)
        complete = await until { !m.running && m.issue == nil } && complete
        lines.append(
          "released count=\(m.index.entries.count) issue=\(named(m.issue)) error=\(named(m.selectionError)) reference=\(referenceState(saved))"
        )
      }
      lines.append("attempts=\(gate.asked)")
    } catch {
      complete = false
      lines.append("error \(error)")
    }
    report.lines += lines
    report.complete = report.complete && complete
  }
}

/// Holds a reading of one folder inside its scan until it is let go. The wait ends by itself
/// should nothing let it go.
private struct Gate: Sendable {
  private let folder: String
  private let holding = OSAllocatedUnfairLock(initialState: false)
  private let readings = OSAllocatedUnfairLock(initialState: 0)
  private let attempts = OSAllocatedUnfairLock(initialState: 0)
  private let release = DispatchSemaphore(value: 0)

  init(folder: String) { self.folder = folder }

  var probe: BookmarkAccess.Probe {
    { [folder, holding, readings, attempts, release] url in
      guard url.chromePath == folder else { return }
      attempts.withLock { $0 += 1 }
      guard holding.withLock({ $0 }) else { return }
      readings.withLock { $0 += 1 }
      _ = release.wait(timeout: .now() + .seconds(5))
    }
  }

  /// Readings that reached the held folder.
  var held: Int { readings.withLock { $0 } }
  /// Times the folder was opened for a reading, held or not.
  var asked: Int { attempts.withLock { $0 } }

  func hold() { holding.withLock { $0 = true } }
  func open() {
    holding.withLock { $0 = false }
    release.signal()
  }
}
