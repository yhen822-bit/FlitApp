import AppKit

enum Preferences {
  static let testSuite: String? = nil
  static var current: UserDefaults { .standard }
}

@main
enum Fixture {
  @MainActor static func main() {
    Installer.finishIfNeeded()
    let app = Bundle.main.bundleURL
    let root = app.deletingLastPathComponent()
    let preferences = UserDefaults.standard
    if CommandLine.arguments.count < 2 || CommandLine.arguments.contains("--update-failed")
      || !CommandLine.arguments.contains("--upgrade")
    {
      let version = Bundle.main.infoDictionary!["CFBundleShortVersionString"] as! String
      if version == "2.0.0",
        FileManager.default.fileExists(atPath: root.appending(path: "broken").path)
      {
        exit(2)
      }
      let marker = version + ":" + (preferences.string(forKey: "fixture") ?? "missing")
      try! marker.write(to: root.appending(path: "result"), atomically: true, encoding: .utf8)
      preferences.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
      let application = NSApplication.shared
      Task {
        try await Task.sleep(for: .seconds(6))
        application.terminate(nil)
      }
      application.run()
      return
    }
    if let mode = CommandLine.arguments.dropFirst(2).first {
      let application = NSApplication.shared
      alarm(60)
      Task {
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
            let folder = try! FileManager.default.contentsOfDirectory(at: root,
              includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix(".flit-") }!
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
        if mode == "cancel" || mode == "disable" {
          while model.busy && !model.waiting { try await Task.sleep(for: .milliseconds(50)) }
          precondition(model.waiting && probes > 0)
          if mode == "cancel" { task.cancel() } else { model.autoInstall = false }
          await task.value
          precondition(!model.busy && model.status == "已取消" && model.release != nil)
          preferences.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
          exit(0)
        }
        await task.value
        if mode == "tamper" && model.status == UpdateFailure.invalid.rawValue {
          preferences.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
          exit(0)
        }
        fatalError(model.status)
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
