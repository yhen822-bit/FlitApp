import AppKit
import CryptoKit
import Foundation
import Testing

@testable import Flit

// Shared by the update flow tests and the settings preview.
func published(_ tag: String = "v0.2.17") -> Release {
  let name = "Flit-" + String(tag.dropFirst()) + "-arm64.dmg"
  let base = Transfer.base + "download/" + tag + "/"
  return Release(tag_name: tag, draft: false, prerelease: false, assets: [
    .init(name: name + ".sha256", url: URL(string: base + name + ".sha256")!, size: 88),
    .init(name: name, url: URL(string: base + name)!, size: 3_000_000),
  ])
}

func unchanged(_ version: String) -> Release {
  Release(tag_name: "v" + version, draft: false, prerelease: false, assets: [])
}

/// Private defaults and a private folder shared by one launch and its relaunch.
struct UpdateHome {
  let defaults: UserDefaults
  let suite: String
  let root: URL

  static func make(installWhenIdle: Bool? = nil, _ seed: (UserDefaults) -> Void = { _ in }) throws
    -> UpdateHome
  {
    let suite = "Flit.UpdateTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(
      at: root.appending(path: "Flit.app"), withIntermediateDirectories: true)
    if let installWhenIdle { defaults.set(installWhenIdle, forKey: "installWhenIdle") }
    seed(defaults)
    return UpdateHome(defaults: defaults, suite: suite, root: root)
  }

  var leftovers: [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
      .filter { $0.hasPrefix(".flit-") }
  }

  func clean() {
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }
}

/// One updater on a set clock. Requests, staging, validation, handoff and exit are all recorded
/// instead of performed; hashing and removing files stay real.
@MainActor
final class UpdateRig {
  let home: UpdateHome
  let updates: Updates
  var clock = Date(timeIntervalSince1970: 1_800_000_000)
  var checks = 0
  var checksum = Data()
  var stages: [String] = []
  var stageError: Error?
  var validated: [String] = []
  var validateError: Error?
  var handed: [String] = []
  var terminated = 0
  var latest: Release?
  var offline = false
  var announced: [Bool] = []
  var notices: [String] = []

  var schedule: UpdateSchedule { UpdateSchedule(defaults: home.defaults) }
  var request: PendingInstall? { updates.pending }
  var folder: URL {
    home.root.appending(path: ".flit-" + (request?.id.uuidString ?? "none"))
  }

  init(_ home: UpdateHome, current version: String) {
    self.home = home
    updates = Updates(defaults: home.defaults)
    updates.current = version
  }

  static func make(_ home: UpdateHome, current version: String = "0.2.16") -> UpdateRig {
    let rig = UpdateRig(home, current: version)
    let updates = rig.updates
    updates.now = { rig.clock }
    updates.appURL = { rig.home.root.appending(path: "Flit.app") }
    updates.allowsRequests = true
    updates.idlePoll = .milliseconds(5)
    updates.confirmationDelay = .milliseconds(20)
    updates.wakeDelay = .milliseconds(20)
    updates.announce = { rig.announced.append($0) }
    updates.upgraded = { rig.notices.append($0) }
    updates.fetchLatest = { current, blocked in
      rig.checks += 1
      if let blocked { throw blocked }
      if rig.offline { throw URLError(.notConnectedToInternet) }
      guard let latest = rig.latest, try latest.newer(than: current) else {
        return unchanged(current)
      }
      return latest
    }
    updates.fetchChecksum = { _ in rig.checksum }
    updates.stage = { release, installer, _ in
      rig.stages.append(release.tag_name)
      if let error = rig.stageError { throw error }
      try rig.stageFiles(for: release, id: installer.id)
    }
    updates.revalidate = { _, version in
      rig.validated.append(version)
      if let error = rig.validateError { throw error }
    }
    updates.handoff = { _, version in
      rig.handed.append(version)
      return 4_242
    }
    updates.terminate = { rig.terminated += 1 }
    return rig
  }

  /// What Installer.prepare leaves behind for one verified package.
  func stageFiles(for release: Release, id: UUID) throws {
    let installer = Installer(app: home.root.appending(path: "Flit.app"), id: id)
    try FileManager.default.createDirectory(
      at: installer.staged.appending(path: "Contents"), withIntermediateDirectories: true)
    let package = Data("fixture package".utf8)
    try package.write(to: installer.package)
    let digest = SHA256.hash(data: package).map { String(format: "%02x", $0) }.joined()
    checksum = Data("\(digest)  \(release.name)\n".utf8)
  }

  // Bounded: a stuck updater fails an expectation instead of hanging the suite.
  func settle() async {
    await wait { updates.task == nil }
    await wait { updates.task == nil }
  }

  func wait(_ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(2))
    }
  }

  func advance(_ seconds: TimeInterval) {
    clock = clock.addingTimeInterval(seconds)
  }

  /// Waits for a verified copy, then quits the way the application does.
  func quitWhileWaiting() async {
    await wait { self.updates.waiting }
    updates.suspend()
    updates.task?.cancel()
    await settle()
  }
}

