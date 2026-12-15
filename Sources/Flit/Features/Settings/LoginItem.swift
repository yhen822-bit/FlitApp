import ServiceManagement
import SwiftUI

@MainActor @Observable
final class LoginItem {
  private(set) var status: SMAppService.Status = .notRegistered
  private(set) var failed = false
  private let read: () -> SMAppService.Status
  private let write: (Bool) throws -> Void

  init(
    read: @escaping () -> SMAppService.Status = { SMAppService.mainApp.status },
    write: @escaping (Bool) throws -> Void = { enabled in
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    }
  ) {
    self.read = read
    self.write = write
    refresh()
  }

  var requested: Bool { status == .enabled || status == .requiresApproval }
  func refresh() { status = read() }
  func set(_ enabled: Bool) {
    refresh()
    failed = false
    guard enabled != requested else { return }
    do { try write(enabled) } catch { failed = true }
    refresh()
    if requested != enabled { failed = true }
  }
}

struct LoginItemControl: View {
  @State private var model = LoginItem()
  var body: some View {
    Toggle(Strings.loginItem, isOn: Binding(get: { model.requested }, set: { model.set($0) }))
      .disabled(Preferences.testSuite != nil)
      .onAppear { model.refresh() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in model.refresh() }
    if model.status == .requiresApproval {
      Button(Strings.approveLogin) { SMAppService.openSystemSettingsLoginItems() }
    }
    if model.failed {
      Text(Strings.loginFailed).foregroundStyle(.red)
    }
  }
}
