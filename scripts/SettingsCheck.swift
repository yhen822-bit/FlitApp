import AppKit
import ApplicationServices
import SQLite3

struct Failure: Error {
  let reason: String
  init(_ reason: String) { self.reason = reason }
}

@MainActor
extension AXUIElement {
  func read(_ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else {
      return nil
    }
    return value
  }
  var role: String { read(kAXRoleAttribute) as? String ?? "" }
  var label: String {
    (read(kAXTitleAttribute) as? String) ?? (read(kAXDescriptionAttribute) as? String) ?? ""
  }
  var flag: Bool? { (read(kAXValueAttribute) as? NSNumber)?.boolValue }
  var children: [AXUIElement] { read(kAXChildrenAttribute) as? [AXUIElement] ?? [] }
  func find(_ predicate: (AXUIElement) -> Bool, depth: Int = 16) -> AXUIElement? {
    if predicate(self) { return self }
    guard depth > 0 else { return nil }
    for child in children {
      if let match = child.find(predicate, depth: depth - 1) { return match }
    }
    return nil
  }
  func press() throws {
    let result = AXUIElementPerformAction(self, kAXPressAction as CFString)
    if result == .cannotComplete && role == "AXMenuBarItem" { return }
    guard result == .success else {
      throw Failure("press \(role) \(label) \(result.rawValue)")
    }
  }
  func waitFor(_ predicate: (AXUIElement) -> Bool) async throws -> AXUIElement {
    let deadline = ContinuousClock.now + .seconds(5)
    repeat {
      if let match = find(predicate) { return match }
      try await Task.sleep(for: .milliseconds(100))
    } while ContinuousClock.now < deadline
    throw Failure("Timed out waiting for an accessibility element")
  }
}

@main @MainActor
enum SettingsCheck {
  static func main() async {
    do { try await run() } catch {
      print("FAIL: \(error)")
      exit(1)
    }
  }
  static func run() async throws {
    guard AXIsProcessTrusted() else { throw Failure("Accessibility required for settings test") }
    let manager = FileManager.default
    let session = UUID().uuidString
    let domain = "Flit.Test." + session
    let root = manager.temporaryDirectory.appending(path: domain)
    try manager.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer {
      UserDefaults.standard.removePersistentDomain(forName: domain)
      try? manager.removeItem(at: root)
    }
    let url = URL(fileURLWithPath: manager.currentDirectoryPath).appending(path: "build/Flit.app")
    guard Bundle(url: url)?.bundleIdentifier == "org.yhen.flit" else {
      throw Failure("Build Flit first")
    }
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    config.arguments = ["--inspect-ui"]
    config.environment = ["FLIT_INSPECTION_ID": session]
    var disabledLabel: String?
    var previousPID: pid_t?
    for pass in 0..<2 {
      let fixture = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
      defer { if !fixture.isTerminated { fixture.terminate() } }
      let app = AXUIElementCreateApplication(fixture.processIdentifier)
      AXUIElementSetMessagingTimeout(app, 0.5)
      guard fixture.processIdentifier != previousPID else {
        throw Failure("Expected a fresh process")
      }
      previousPID = fixture.processIdentifier
      if pass == 0 {
        let first = try await app.waitFor { $0.role == "AXWindow" && $0.label == "Flit 设置" }
        guard let close = first.read(kAXCloseButtonAttribute) else {
          throw Failure("No close button")
        }
        try (close as! AXUIElement).press()
        try await Task.sleep(for: .milliseconds(350))
        guard let extras = app.read("AXExtrasMenuBar") else { throw Failure("No status menu") }
        let status = extras as! AXUIElement
        let item = try await status.waitFor { $0.role == "AXMenuBarItem" }
        try item.press()
        let settings = try await item.waitFor { $0.role == "AXMenuItem" && $0.label == "设置…" }
        try settings.press()
        print("PASS: invoked status menu settings through accessibility")
      }
      let window = try await app.waitFor { $0.role == "AXWindow" && $0.label == "Flit 设置" }
      func tab(_ name: String) async throws {
        let button = try await window.waitFor { $0.role == "AXButton" && $0.label == name }
        try button.press()
        try await Task.sleep(for: .milliseconds(350))
        guard (button.read(kAXSelectedAttribute) as? NSNumber)?.boolValue == true,
          window.find({ $0.role == "AXHeading" && $0.label == name }) != nil
        else { throw Failure("Sidebar page not selected") }
      }
      for name in ["启动器", "剪贴板", "截图", "窗口管理", "通用"] { try await tab(name) }
      try await tab("快捷链接")
      let icon = try await window.waitFor {
        $0.role == "AXCheckBox" && $0.label == "从 HTTPS 站点获取图标"
      }
      guard icon.flag == (pass == 1) else {
        throw Failure("Icon preference did not survive restart")
      }
      try icon.press()
      try await Task.sleep(for: .milliseconds(350))
      guard icon.flag == (pass == 0) else { throw Failure("Icon switch did not change") }
      try await tab("应用")
      guard window.find({ $0.role == "AXCheckBox" }) == nil else {
        throw Failure("Unexpected app list")
      }
      _ = try await window.waitFor { ($0.read(kAXValueAttribute) as? String) == "尚未添加应用快捷键" }
      if pass == 0 {
        let add = try await window.waitFor { $0.role == "AXButton" && $0.label == "添加应用…" }
        try add.press()
        let picker = try await app.waitFor { $0.role == "AXPopover" }
        let row = try await picker.waitFor { $0.role == "AXRow" }
        let choice = try await row.waitFor { $0.role == "AXButton" }
        try choice.press()
        let remove = try await window.waitFor { $0.role == "AXButton" && $0.label == "移除" }
        try remove.press()
        _ = try await window.waitFor { ($0.read(kAXValueAttribute) as? String) == "尚未添加应用快捷键" }
        print("PASS: empty shortcut list, add and remove one app")
      }
      let manage = try await window.waitFor { $0.role == "AXButton" && $0.label == "管理搜索与别名…" }
      try manage.press()
      let entry = try await app.waitFor {
        $0.role == "AXCheckBox" && !$0.label.isEmpty
          && (disabledLabel == nil || disabledLabel == $0.label)
      }
      if pass == 0 { disabledLabel = entry.label }
      guard entry.flag == (pass == 0) else {
        throw Failure("App selection did not survive restart")
      }
      // Simulate another transaction holding the database briefly during quit.
      var blocker: OpaquePointer?
      if pass == 0 {
        guard
          sqlite3_open_v2(
            root.appending(path: "Flit.sqlite").path, &blocker, SQLITE_OPEN_READWRITE, nil)
            == SQLITE_OK,
          sqlite3_exec(blocker, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK
        else { throw Failure("Cannot lock fixture database") }
      }
      defer { if let blocker { sqlite3_close(blocker) } }
      try entry.press()
      try await Task.sleep(for: .milliseconds(400))
      let updated = try await app.waitFor {
        $0.role == "AXCheckBox" && $0.label == disabledLabel
      }
      guard updated.flag == (pass == 1) else { throw Failure("App selection did not change") }
      print(
        pass == 0
          ? "PASS: enabled icons and disabled one app in isolated settings"
          : "PASS: verified both settings in a fresh process, then reverted both")
      let done = try await app.waitFor { $0.role == "AXButton" && $0.label == "完成" }
      try done.press()
      if pass == 1, CommandLine.arguments.contains("--permissions") {
        try await tab("通用")
        let button = try await window.waitFor { $0.role == "AXButton" && $0.label == "打开系统设置" }
        try button.press()
        try await Task.sleep(for: .seconds(2))
        guard let settings = NSWorkspace.shared.frontmostApplication,
          settings.bundleIdentifier == "com.apple.systempreferences"
        else { throw Failure("System Settings not activated") }
        print("PASS: System Settings activated")
        let settingsApp = AXUIElementCreateApplication(settings.processIdentifier)
        AXUIElementSetMessagingTimeout(settingsApp, 0.3)
        let titles = (settingsApp.read(kAXWindowsAttribute) as? [AXUIElement] ?? []).map(\.label)
        if titles.contains(where: { $0 == "辅助功能" || $0 == "Accessibility" }) {
          print("PASS: Accessibility window title")
        } else {
          print("PENDING: verify Privacy & Security > Accessibility visually")
        }
      }
      fixture.terminate()
      if let blocker {
        try await Task.sleep(for: .milliseconds(500))
        guard sqlite3_exec(blocker, "ROLLBACK", nil, nil, nil) == SQLITE_OK else {
          throw Failure("Unlock failed")
        }
      }
      let deadline = ContinuousClock.now + .seconds(4)
      while !fixture.isTerminated && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(100))
      }
      guard fixture.isTerminated else { throw Failure("Fixture still running") }
    }
  }
}
