import AppKit

enum Preferences {
  static let testSuite: String? = nil
  static var current: UserDefaults { .standard }
}

@main
enum Fixture {
  // The app started normally: on the first run, after an update or after a rollback.
  @MainActor static func launched(failed: Bool) {
    let root = Bundle.main.bundleURL.deletingLastPathComponent()
    let preferences = UserDefaults.standard
    let version = Bundle.main.infoDictionary!["CFBundleShortVersionString"] as! String
    if version == "2.0.0",
      FileManager.default.fileExists(atPath: root.appending(path: "broken").path)
    {
      exit(2)
    }
    let application = NSApplication.shared
    Task {
      // The application calls start() here, which ticks once.
      if failed || preferences.data(forKey: "updatePending") != nil {
        let model = Updates()
        model.confirmationDelay = .milliseconds(100)
        model.upgraded = { version in
          try? version.write(to: root.appending(path: "notice"), atomically: true, encoding: .utf8)
        }
        if failed { model.failedLaunch() }
        model.tick()
        if version == "2.0.0", FileManager.default.fileExists(atPath: root.appending(path: "late").path) {
          try await Task.sleep(for: .seconds(2))
          precondition(model.pending != nil && !model.events.contains { $0.result.contains("已更新到") })
          try Data().write(to: root.appending(path: "observed"))
          exit(2)
        }
        for _ in 0..<80 where model.pending != nil {
          try await Task.sleep(for: .milliseconds(100))
          model.tick()
        }
        await model.task?.value
        try await Task.sleep(for: .milliseconds(400))
        let state = [
          model.pending?.tag ?? "-", model.blocked ?? "-", String(model.autoInstall), model.status,
        ].joined(separator: "|")
        try? state.write(to: root.appending(path: "state"), atomically: true, encoding: .utf8)
      }
      let marker = version + ":" + (preferences.string(forKey: "fixture") ?? "missing")
      try! marker.write(to: root.appending(path: "result"), atomically: true, encoding: .utf8)
      preferences.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
      try await Task.sleep(for: .seconds(6))
      application.terminate(nil)
    }
    application.run()
  }

  @MainActor static func staging(in root: URL) -> [String] {
    try! FileManager.default.contentsOfDirectory(atPath: root.path).filter {
      $0.hasPrefix(".flit-")
    }
  }

  @MainActor static func lines(in root: URL, _ name: String) -> Int {
    ((try? String(contentsOf: root.appending(path: name), encoding: .utf8))?
      .split(separator: "\n").count) ?? 0
  }

  @MainActor static func forgetPreferences() {
    UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
  }

  // Installs in the given mode and holds the staged copy until idle, busy at the first and
  // third probe. `manual` checks first and then presses the button.
  @MainActor static func waiting(
    _ mode: String, root: URL, preferences: UserDefaults, application: NSApplication
  ) async throws {
    let automatic = mode != "manual"
    preferences.set("preserved", forKey: "fixture")
    preferences.set(false, forKey: "automaticUpdates")
    preferences.removeObject(forKey: "installWhenIdle")
    let model = Updates()
    precondition(!model.automatic && !model.autoInstall)
    var probes = 0
    model.canRestart = { background in
      precondition(background == automatic && application.modalWindow == nil)
      probes += 1
      // Busy, then briefly idle, then busy again at the second check.
      if !automatic { return true }
      if mode == "tamper" && probes == 1 {
        let folder = try! FileManager.default.contentsOfDirectory(
          at: root, includingPropertiesForKeys: nil
        ).first { $0.lastPathComponent.hasPrefix(".flit-") }!
        try! Data().write(to: folder.appending(path: "Flit.app/Contents/Info.plist"))
      }
      return (mode == "auto" || mode == "tamper") && probes != 1 && probes != 3
    }
    if automatic {
      model.autoInstall = true
      precondition(model.automatic && Updates().autoInstall)
    } else {
      model.check()
      await model.task?.value
      precondition(model.release != nil && !model.busy)
      model.download()
    }
    let task = model.task!
    model.download()
    model.tick()
    precondition(task == model.task)
    preferences.synchronize()
    if mode == "stall" {
      for _ in 0..<200 {
        if FileManager.default.fileExists(atPath: root.appending(path: "downloading").path) { break }
        try await Task.sleep(for: .milliseconds(25))
      }
      precondition(FileManager.default.fileExists(atPath: root.appending(path: "downloading").path))
      let start = ContinuousClock.now
      task.cancel()
      await task.value
      precondition(ContinuousClock.now - start < .seconds(2))
      precondition(!model.busy && model.pending == nil && model.status == "已取消")
      forgetPreferences()
      exit(0)
    }
    if mode == "cancel" || mode == "disable" {
      while model.busy && !model.waiting {
        try await Task.sleep(for: .milliseconds(50))
      }
      precondition(model.waiting && probes > 0)
      if mode == "cancel" { task.cancel() } else { model.autoInstall = false }
      await task.value
      precondition(!model.busy && model.status == "已取消" && model.release != nil)
      forgetPreferences()
      exit(0)
    }
    await task.value
    if mode == "tamper" && model.status == UpdateFailure.invalid.rawValue {
      // A rejected signature is not requested again in this session.
      precondition(model.pending == nil && model.blocked == "v2.0.0" && staging(in: root).isEmpty)
      model.now = { Date().addingTimeInterval(14_400) }
      model.tick()
      await model.task?.value
      precondition(model.release != nil && staging(in: root).isEmpty)
      precondition(lines(in: root, "requests") == 1)
      forgetPreferences()
      exit(0)
    }
    fatalError(model.status)
  }

  // A manual check reports and records without moving the automatic time.
  @MainActor static func manualSchedule(preferences: UserDefaults) async {
    let kept = Date().addingTimeInterval(3600)
    preferences.set(kept, forKey: "publicUpdateNext")
    preferences.set(UpdateSchedule.interval, forKey: "updateCadence")
    let model = Updates()
    model.check()
    await model.task?.value
    precondition(preferences.object(forKey: "publicUpdateNext") as? Date == kept)
    precondition(model.status == "发现正式版 2.0.0" && model.pending == nil)
    precondition(model.events.first?.label == "手动检查" && model.plan == UpdateStamp.text(kept))
    forgetPreferences()
    print("PASS manual check kept the automatic schedule")
    exit(0)
  }

  // A failing check backs off; the retry succeeds and clears the failure count.
  @MainActor static func backoff(root: URL) async throws {
    let flag = root.appending(path: "down-check")
    try Data().write(to: flag)
    let start = Date()
    let later = start.addingTimeInterval(61)
    let model = Updates()
    let schedule = UpdateSchedule(defaults: .standard)
    model.now = { start }
    model.tick()
    await model.task?.value
    precondition(schedule.failures == 1 && schedule.next == start.addingTimeInterval(60))
    precondition(model.status == "正式版信息或安装包不完整，请稍后重试，1 分钟后自动重试。")
    precondition(model.plan == UpdateStamp.text(start.addingTimeInterval(60)) + " 自动重试")
    try FileManager.default.removeItem(at: flag)
    // Before the retry time nothing is asked; at the retry time the check succeeds.
    model.tick()
    precondition(model.task == nil && !model.busy)
    model.now = { later }
    model.tick()
    await model.task?.value
    precondition(schedule.failures == 0 && model.status == "发现正式版 2.0.0")
    precondition(schedule.next == later.addingTimeInterval(UpdateSchedule.interval))
    precondition(model.events.map(\.label) == ["自动检查", "自动检查"])
    forgetPreferences()
    print("PASS transient failure backed off and recovered")
    exit(0)
  }

  // A package that fails its checksum is dropped and not requested again until a deliberate retry.
  @MainActor static func corrupt(root: URL) async throws {
    let model = Updates()
    let schedule = UpdateSchedule(defaults: .standard)
    // The first attempt is automatic; the deliberate retry below follows the button rule.
    var deliberate = false
    model.canRestart = { background in
      precondition(background == !deliberate)
      return true
    }
    model.autoInstall = true
    await model.task?.value
    precondition(model.status == UpdateFailure.checksum.rawValue && model.pending == nil)
    precondition(model.blocked == "v2.0.0" && staging(in: root).isEmpty)
    precondition(schedule.failures == 0 && lines(in: root, "requests") == 1)
    model.now = { Date().addingTimeInterval(14_400) }
    model.tick()
    await model.task?.value
    precondition(model.release?.tag_name == "v2.0.0" && model.status.hasPrefix("上次安装未通过验证"))
    precondition(lines(in: root, "requests") == 1 && staging(in: root).isEmpty)
    // The published checksum is corrected: pressing the button retries on purpose.
    let published = root.appending(path: "download/v2.0.0/Flit-2.0.0-arm64.dmg.sha256")
    try FileManager.default.removeItem(at: published)
    try FileManager.default.copyItem(at: root.appending(path: "good.sha256"), to: published)
    deliberate = true
    UserDefaults.standard.set("preserved", forKey: "fixture")
    model.now = { Date() }
    model.download()
    await model.task?.value
    fatalError("deliberate retry did not restart")
  }

  // With idle install on, a manual check that finds a release installs under the idle rule.
  @MainActor static func manualAuto(preferences: UserDefaults) async {
    preferences.set(true, forKey: "installWhenIdle")
    preferences.set("preserved", forKey: "fixture")
    let model = Updates()
    model.canRestart = { background in
      precondition(background)
      return true
    }
    model.check()
    await model.task?.value
    fatalError("manual check with idle install did not restart")
  }

  // Downloads and verifies, then quits while waiting for idle the way the application does.
  @MainActor static func resumeWait(root: URL, preferences: UserDefaults) async throws {
    preferences.set("preserved", forKey: "fixture")
    let model = Updates()
    model.canRestart = { background in
      precondition(background)
      return false
    }
    model.autoInstall = true
    while model.busy && !model.waiting {
      try await Task.sleep(for: .milliseconds(50))
    }
    precondition(model.waiting)
    model.suspend()
    model.task?.cancel()
    await model.task?.value
    precondition(model.pending?.tag == "v2.0.0" && staging(in: root).count == 1)
    preferences.synchronize()
    exit(0)
  }

  // The next launch verifies the published release and the retained copy, then finishes.
  @MainActor static func resumeRun() async {
    let model = Updates()
    precondition(model.pending?.tag == "v2.0.0" && model.plan.hasPrefix("即将继续安装"))
    model.canRestart = { background in
      precondition(background)
      return true
    }
    model.tick()
    await model.task?.value
    fatalError("relaunch did not finish the install: " + model.status)
  }

  @MainActor static func main() {
    Installer.finishIfNeeded()
    let arguments = CommandLine.arguments
    guard arguments.count >= 2, !arguments.contains("--update-failed"),
      arguments.contains("--upgrade")
    else {
      launched(failed: arguments.contains("--update-failed"))
      return
    }
    let app = Bundle.main.bundleURL
    let root = app.deletingLastPathComponent()
    let preferences = UserDefaults.standard
    if let mode = arguments.dropFirst(2).first {
      let application = NSApplication.shared
      alarm(60)
      Task {
        switch mode {
        case "stall", "cancel", "disable", "tamper", "auto", "manual":
          try await waiting(mode, root: root, preferences: preferences, application: application)
        case "manual-schedule": await manualSchedule(preferences: preferences)
        case "backoff": try await backoff(root: root)
        case "corrupt": try await corrupt(root: root)
        case "manual-auto": await manualAuto(preferences: preferences)
        case "resume-wait": try await resumeWait(root: root, preferences: preferences)
        case "resume-run": await resumeRun()
        default: fatalError(mode)
        }
        application.run()
      }
      application.run()
      return
    }
    Task {
      do {
        let release = try await Transfer.latest(current: "1.0.0")
        guard try release.newer(than: "1.0.0") else { exit(3) }
        let sum = try await release.asset(".sha256").download()
        defer { try? FileManager.default.removeItem(at: sum) }
        let image = try await release.asset().download() { value in
          if value >= 1 { print("progress complete") }
        }
        defer { try? FileManager.default.removeItem(at: image) }
        try release.verify(image, checksum: Data(contentsOf: sum))
        let installer = Installer(app: app, id: UUID())
        try installer.prepare(image: image, release: release)
        preferences.set("preserved", forKey: "fixture")
        preferences.synchronize()
        try installer.handoff(version: release.version)
      } catch let limit as RateLimit {
        guard limit.until.timeIntervalSinceNow > 110 else { exit(4) }
        print(limit.endpoint == .latest ? "limited check" : "limited download")
        // The limit belongs to this scenario only; later rounds start clean.
        UserDefaults.standard.removeObject(forKey: UpdateEndpoint.latest.key)
        UserDefaults.standard.removeObject(forKey: UpdateEndpoint.downloads.key)
        exit(1)
      } catch {
        print(error)
        exit(1)
      }
      exit(0)
    }
    RunLoop.main.run()
  }
}
