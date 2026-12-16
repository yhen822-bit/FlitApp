import AppKit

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
    Task {
      do {
        let release = try await Transfer.latest(token: "fixture")
        guard try release.newer(than: "1.0.0") else { exit(3) }
        let sum = try await release.asset(".sha256").download(token: "fixture")
        defer { try? FileManager.default.removeItem(at: sum) }
        let image = try await release.asset().download(token: "fixture") { value in
          if value >= 1 { print("progress complete") }
        }
        defer { try? FileManager.default.removeItem(at: image) }
        try release.verify(image, checksum: Data(contentsOf: sum))
        let installer = Installer(app: app, id: UUID())
        try installer.prepare(image: image, release: release)
        preferences.set("preserved", forKey: "fixture")
        preferences.synchronize()
        try installer.handoff(version: release.version)
      } catch {
        print(error)
        exit(1)
      }
      exit(0)
    }
    RunLoop.main.run()
  }
}
