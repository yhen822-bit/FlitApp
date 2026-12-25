import AppKit
import IOKit
import Security

/// The isolated self-checks of the packaged app: `--inspect-ui --self-check <name>` in a session
/// named by `FLIT_INSPECTION_ID`. A check runs before the application, its state or any window is
/// made, over data it makes itself in a folder and a preferences domain of its own, and exits.
/// It sends nothing to the system, to another process or to the pasteboard, asks for no
/// authorization and reads no profile. It names what it saw; the tests and
/// scripts/check-selfcheck.sh hold it to that.
enum SelfCheck {
  enum Name: String, CaseIterable { case bookmarks, launcher }

  static let flag = "--self-check"

  /// Why a request is refused.
  struct Refusal: Error, Equatable { let why: String }

  /// The check an inspection session asks for, or why the request is refused. A launch that
  /// asks for none, which is every ordinary launch, gets nothing and goes on as before.
  static func requested(_ arguments: [String], inspection: String?) -> Result<Name, Refusal>? {
    let flags = arguments.indices.filter { arguments[$0] == flag }
    guard let index = flags.first else { return nil }
    guard flags.count == 1, arguments.count == index + 2,
      let name = Name(rawValue: arguments[index + 1])
    else {
      return .failure(
        Refusal(
          why: "\(flag) is given once, with one name, "
            + Name.allCases.map(\.rawValue).joined(separator: " or ") + ", and nothing after it"))
    }
    guard inspection != nil else {
      return .failure(
        Refusal(why: "\(flag) runs only in an isolated --inspect-ui session named by FLIT_INSPECTION_ID"))
    }
    return .success(name)
  }

  /// Exits, always. 0 when the check ran to its end, 1 when it stopped at a mismatch, 2 when
  /// the request was refused or the check stopped for what it saw, 3 when the desktop was not
  /// left to a check that shows a window.
  @MainActor
  static func launch(_ request: Result<Name, Refusal>) -> Never {
    switch request {
    case .failure(let refusal):
      print("FAIL: \(refusal.why)")
      exit(2)
    case .success(let name):
      let application = NSApplication.shared
      application.setActivationPolicy(.accessory)
      Task { @MainActor in exit(await run(name)) }
      application.run()
      exit(2)
    }
  }

  /// 0 when the check ran to its end, 1 when it stopped at a mismatch, 2 when it stopped for
  /// what it saw, 3 when the desktop was not left to it.
  @MainActor
  static func run(_ name: Name) async -> Int32 {
    var lines = [header(name)]
    let status: Int32
    switch name {
    case .bookmarks:
      let report = await BookmarkOverlapCheck.transcript()
      lines += report.lines
      lines.append(report.complete ? "PASS bookmarks" : "FAIL bookmarks: a reading did not end")
      status = report.complete ? 0 : 1
    case .launcher:
      // A panel is shown only to a desktop nobody is at. Whoever touches the keyboard or the
      // pointer from here on has it back at once.
      if let why = desktopBusy() {
        lines.append("SKIP launcher: \(why)")
        status = 3
      } else {
        let activity = Activity()
        // The application state seeds the shortcuts of a session into the preferences of the
        // session the first time it is made. The registration domain of this process already
        // answers that it was, to every suite: nothing is written, for the preferences daemon
        // would keep a file of the domain, emptied or not.
        if let suite = Preferences.testSuite {
          UserDefaults(suiteName: suite)?.register(
            defaults: ["historyShortcutInstalled": Data("true".utf8)])
        }
        let launcher = Launcher(state: AppState())
        let outcome = await LauncherEditCheck.run(launcher, present: { launcher.toggle() }) {
          activity.reason() ?? focusLost(launcher)
        }
        lines += outcome.lines
        if let why = outcome.stopped {
          lines.append("STOP launcher: \(why)")
          status = 2
        } else if !outcome.failures.isEmpty {
          lines += outcome.failures.map { "FAIL launcher: \($0)" }
          status = 1
        } else {
          lines.append("PASS launcher")
          status = 0
        }
      }
    }
    lines.forEach { print($0) }
    return status
  }

  /// What this process is, as the script that started it reads the bundle: its number, the hash
  /// of the code it runs and the version it was built as.
  static func header(_ name: Name) -> String {
    var digest = "none"
    var code: SecCode?
    var standing: SecStaticCode?
    var facts: CFDictionary?
    if SecCodeCopySelf([], &code) == errSecSuccess, let code,
      SecCodeCopyStaticCode(code, [], &standing) == errSecSuccess, let standing,
      SecCodeCopySigningInformation(standing, SecCSFlags(rawValue: kSecCSSigningInformation), &facts)
        == errSecSuccess,
      let hashes = (facts as? [String: Any])?[kSecCodeInfoCdHashes as String] as? [Data],
      let hash = hashes.first
    {
      digest = hash.map { String(format: "%02X", $0) }.joined()
    }
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "-"
    let build = info?["CFBundleVersion"] as? String ?? "-"
    #if arch(arm64)
    let arch = "arm64"
    #else
    let arch = "other"
    #endif
    return "self name=\(name) pid=\(getpid()) cdhash=\(digest) arch=\(arch) version=\(version) build=\(build)"
  }

  /// Why nothing is shown: somebody is at the machine, the screen is locked or a modifier is held.
  static func desktopBusy() -> String? {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    guard session?["kCGSSessionOnConsoleKey"] as? Bool == true,
      session?["CGSSessionScreenIsLocked"] as? Bool != true
    else { return "the screen is locked or no user is at the console" }
    guard let idle = hidIdle() else {
      return "the time since the keyboard and the pointer last reported cannot be read"
    }
    guard idle >= 30 else {
      return "the keyboard or the pointer was used \(Int(idle)) seconds ago"
    }
    return modifiersHeld()
  }

  static func modifiersHeld() -> String? {
    NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty
      ? nil : "a modifier key is held"
  }

  /// Seconds since the keyboard or the pointer last reported; nil when it cannot be read.
  static func hidIdle() -> TimeInterval? {
    let system = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    guard system != 0 else { return nil }
    defer { IOObjectRelease(system) }
    guard
      let value = IORegistryEntryCreateCFProperty(
        system, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0
      )?.takeRetainedValue() as? NSNumber
    else { return nil }
    return value.doubleValue / 1e9
  }

  /// Whether the launcher's panel is the key window and the field editor of its search field is
  /// what an input method would edit. A panel that does not activate its application is what
  /// the launcher shows: the application need not be the active one for its panel to be key.
  @MainActor
  static func focusLost(_ launcher: Launcher) -> String? {
    guard launcher.visible else { return nil }
    guard let panel = launcher.search.window, panel.isVisible, panel.isKeyWindow,
      NSApp.keyWindow === panel, panel.attachedSheet == nil, NSApp.modalWindow == nil,
      NSApp.windows.filter(\.isVisible).count == 1
    else { return "the launcher panel is not the one visible window and the key window" }
    guard let editor = launcher.search.currentEditor() as? NSTextView,
      editor === panel.firstResponder, editor.window === panel, editor.delegate === launcher.search
    else { return "the field editor of the search field is not the first responder of the panel" }
    return nil
  }
}

/// Whether the keyboard or the pointer reported since a check began: from then on the desktop
/// is theirs again and the check stops.
@MainActor
final class Activity {
  private let started = ProcessInfo.processInfo.systemUptime
  private let atStart = SelfCheck.hidIdle()

  func reason() -> String? {
    // Untouched, the idle time grows by exactly the time that passed.
    guard let atStart, let idle = SelfCheck.hidIdle() else {
      return "the time since the keyboard and the pointer last reported cannot be read"
    }
    if idle + 0.05 < atStart + (ProcessInfo.processInfo.systemUptime - started) {
      return "the keyboard or the pointer was used"
    }
    return SelfCheck.modifiersHeld()
  }
}
