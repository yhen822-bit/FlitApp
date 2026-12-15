import SwiftUI

@MainActor @Observable
final class AppState {
  var storage: Storage?
  var storageFailed = false
}

struct SettingsView: View {
  let state: AppState

  var body: some View {
    TabView {
      Form {
        Section(Strings.permissions) {
          TimelineView(.periodic(from: .now, by: 2)) { _ in
            VStack(spacing: 12) {
              permission(Strings.accessibility, AXIsProcessTrusted())
              permission(Strings.postEvents, CGPreflightPostEventAccess())
            }
          }
          Text(Strings.permissionHint).foregroundStyle(.secondary)
          Button(Strings.systemSettings) {
            if let url = URL(
              string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            {
              NSWorkspace.shared.open(url)
            }
          }
        }
        Section(Strings.storage) {
          if state.storageFailed {
            Label(Strings.failed, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
          } else {
            Label(
              state.storage == nil ? Strings.loading : Strings.ready, systemImage: "internaldrive")
          }
        }
      }
      .formStyle(.grouped)
      .tabItem { Label(Strings.general, systemImage: "gearshape") }
    }
    .frame(width: 560, height: 410)
    .padding()
  }

  private func permission(_ title: String, _ granted: Bool) -> some View {
    LabeledContent(title) {
      Label(
        granted ? Strings.enabled : Strings.disabled,
        systemImage: granted ? "checkmark.circle.fill" : "minus.circle"
      )
      .foregroundStyle(granted ? Color.green : .secondary)
    }
  }
}
