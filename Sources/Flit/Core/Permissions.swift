import AppKit
import Observation

enum ControlSettings {
  case accessibility, deviceControl, split

  init(_ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) {
    if version.majorVersion < 27 {
      self = .accessibility
    } else if version.majorVersion == 27 && version.minorVersion < 3 {
      self = .deviceControl
    } else {
      self = .split
    }
  }

  var destination: String {
    switch self {
    case .accessibility: "com.apple.preference.security?Privacy_Accessibility"
    case .deviceControl, .split: "com.apple.settings.PrivacySecurity.extension"
    }
  }

  @MainActor static func open() {
    let workspace = NSWorkspace.shared
    if let url = URL(string: "x-apple.systempreferences:\(ControlSettings().destination)"),
      workspace.open(url) { return }
    if let app = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
      workspace.openApplication(at: app, configuration: .init(), completionHandler: nil)
    }
  }
}

@MainActor @Observable
final class ControlPermissions {
  private(set) var accessibility = false
  private(set) var postEvents = false
  private(set) var requested = false
  private let checkAX: () -> Bool
  private let checkPost: () -> Bool
  private let requestPost: () -> Bool

  init(
    checkAX: @escaping () -> Bool = { AXIsProcessTrusted() },
    checkPost: @escaping () -> Bool = { CGPreflightPostEventAccess() },
    requestPost: @escaping () -> Bool = { CGRequestPostEventAccess() }
  ) {
    self.checkAX = checkAX
    self.checkPost = checkPost
    self.requestPost = requestPost
    refresh()
  }

  @discardableResult
  func refresh() -> Bool {
    let trusted = checkAX()
    let allowed = checkPost()
    if accessibility != trusted { accessibility = trusted }
    if postEvents != allowed { postEvents = allowed }
    return allowed
  }

  // Only the explicit settings action may prompt. A request result can precede a TCC update.
  func requestPaste() {
    guard !requested, !refresh() else { return }
    requested = true
    _ = requestPost()
    refresh()
  }
}
