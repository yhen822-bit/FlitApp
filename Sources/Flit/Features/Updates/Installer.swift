import AppKit
import Security

struct Installer: Sendable {
  let app: URL
  let id: UUID
  var folder: URL { app.deletingLastPathComponent().appending(path: ".flit-" + id.uuidString) }
  var staged: URL { folder.appending(path: "Flit.app") }
  // The verified image stays beside the copy so a later launch can hash it again.
  var package: URL { folder.appending(path: "package.dmg") }
  private var mount: URL { folder.appending(path: "image") }
  private var fm: FileManager { .default }

  static func run(_ path: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let result = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw UpdateFailure.install }
    return String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func prepare(image: URL, release: Release) throws {
    guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/"),
      fm.isWritableFile(atPath: app.path),
      (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == false
    else { throw UpdateFailure.path }
    do {
      try fm.createDirectory(
        at: folder, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
    } catch { throw UpdateFailure.path }
    do {
      try fm.moveItem(at: image, to: package)
      _ = try Self.run(
        "/usr/bin/hdiutil",
        [
          "attach", "-readonly", "-nobrowse", "-noautoopen",
          "-mountpoint", mount.path, package.path,
        ])
      do {
        let source = mount.appending(path: "Flit.app")
        try validate(source, version: release.version)
        try fm.copyItem(at: source, to: staged)
      } catch {
        _ = try Self.run("/usr/bin/hdiutil", ["detach", mount.path])
        throw error
      }
      _ = try Self.run("/usr/bin/hdiutil", ["detach", mount.path])
      try validate(staged, version: release.version)
    } catch {
      cleanup()
      throw error
    }
  }

  func cleanup() {
    guard !fm.fileExists(atPath: mount.path) else { return }
    try? fm.removeItem(at: folder)
  }

  // Removes a copy that will not be installed, including an image left mounted by a crash.
  func discard() {
    if fm.fileExists(atPath: mount.path) {
      _ = try? Self.run("/usr/bin/hdiutil", ["detach", "-force", mount.path])
    }
    try? fm.removeItem(at: folder)
  }

  private func certificate(_ code: SecStaticCode) throws -> Data {
    var info: CFDictionary?
    guard
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        == errSecSuccess,
      let chain = (info as? [String: Any])?[kSecCodeInfoCertificates as String]
        as? [SecCertificate],
      let leaf = chain.first
    else { throw UpdateFailure.invalid }
    return SecCertificateCopyData(leaf) as Data
  }

  private func checked(_ url: URL) throws -> SecStaticCode {
    var code: SecStaticCode?
    let flags = SecCSFlags(
      rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
      SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    else { throw UpdateFailure.invalid }
    return code
  }

  func validate(_ candidate: URL, version: String) throws {
    var running: SecCode?
    var anchor: SecStaticCode?
    guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
      SecCodeCheckValidity(running, [], nil) == errSecSuccess,
      SecCodeCopyStaticCode(running, [], &anchor) == errSecSuccess, let anchor,
      let identifier = Bundle.main.bundleIdentifier,
      let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
      try Release.numbers(current).lexicographicallyPrecedes(Release.numbers(version)),
      candidate.resolvingSymlinksInPath().path == candidate.standardizedFileURL.path,
      let files = fm.enumerator(at: candidate, includingPropertiesForKeys: [.isSymbolicLinkKey])
    else { throw UpdateFailure.invalid }
    for case let file as URL in files {
      guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
        throw UpdateFailure.invalid
      }
    }
    let expected = try certificate(anchor)
    guard try certificate(checked(app)) == expected,
      try certificate(checked(candidate)) == expected,
      let info = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: candidate.appending(path: "Contents/Info.plist")), format: nil)
        as? [String: Any],
      info["CFBundleIdentifier"] as? String == identifier,
      info["CFBundleShortVersionString"] as? String == version,
      info["CFBundleExecutable"] as? String == "Flit",
      try Self.run(
        "/usr/bin/lipo", ["-archs", candidate.appending(path: "Contents/MacOS/Flit").path])
        == "arm64"
    else { throw UpdateFailure.invalid }
  }

  private var ticket: URL { folder.appending(path: "pending") }

  @discardableResult
  func handoff(version: String) throws -> pid_t {
    try Data(version.utf8).write(to: ticket, options: .withoutOverwriting)
    let process = Process()
    process.executableURL = Bundle.main.executableURL
    process.arguments = ["--finish-update", id.uuidString, version, String(getpid())]
    try process.run()
    return process.processIdentifier
  }

  func swap() throws {
    guard renamex_np(app.path, staged.path, UInt32(RENAME_SWAP)) == 0 else {
      throw UpdateFailure.path
    }
  }

  @MainActor
  func restart(version: String, parent: pid_t) async {
    // Consume a staged handoff once, never treat an existing backup as a new update.
    guard folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path,
      (try? Data(contentsOf: ticket)) == Data(version.utf8),
      (try? fm.removeItem(at: ticket)) != nil
    else { return }
    for _ in 0..<600 {
      if kill(parent, 0) != 0 { break }
      try? await Task.sleep(for: .milliseconds(100))
    }
    guard kill(parent, 0) != 0 else {
      cleanup()
      return
    }
    let workspace = NSWorkspace.shared
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    config.activates = false
    var swapped = false
    do {
      try validate(staged, version: version)
      try swap()
      swapped = true
      let launched = try await workspace.openApplication(at: app, configuration: config)
      try await Task.sleep(for: .seconds(4))
      guard !launched.isTerminated else { throw UpdateFailure.install }
      cleanup()
    } catch {
      if swapped {
        do { try swap() } catch {
          let alert = NSAlert()
          alert.messageText = "恢复失败，旧版保留在 " + staged.path
          alert.runModal()
          return
        }
      }
      cleanup()
      config.arguments = ["--update-failed", version]
      do { _ = try await workspace.openApplication(at: app, configuration: config) } catch {
        let alert = NSAlert()
        alert.messageText = "请手动重新打开 " + app.path
        alert.runModal()
      }
    }
  }

  @MainActor
  static func finishIfNeeded() {
    let args = CommandLine.arguments
    guard args.dropFirst().first == "--finish-update" else { return }
    guard args.count == 5, let id = UUID(uuidString: args[2]), let parent = pid_t(args[4]),
      parent > 1
    else { exit(1) }
    let installer = Installer(app: Bundle.main.bundleURL, id: id)
    Task {
      await installer.restart(version: args[3], parent: parent)
      exit(0)
    }
    RunLoop.main.run()
    exit(1)
  }
}
