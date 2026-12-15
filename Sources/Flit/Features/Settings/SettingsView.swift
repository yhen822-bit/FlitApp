import SwiftUI

@MainActor @Observable
final class AppState {
  var storage: Storage?
  var storageFailed = false
  let writes = PendingWrites()
  let catalog: AppCatalog
  let links: Links
  init() {
    catalog = AppCatalog(writes: writes)
    links = Links(writes: writes)
  }
  let clipboard = Clipboard()
  let keys = Hotkeys { CarbonRegistry.shared.replace($0, $1) }
}

struct SettingsView: View {
  let state: AppState
  @AppStorage("compact") var compact = false
  @AppStorage("edge") var edge = 0
  @AppStorage("gap") var gap = 0
  @AppStorage("animate") var animate = false
  @AppStorage("screen") var screen = 0

  var body: some View {
    TabView {
      Form {
        Section(Strings.launcher) {
          LoginItemControl()
          Toggle(Strings.compact, isOn: $compact)
          Picker(Strings.screen, selection: $screen) {
            ForEach(Strings.screens.indices, id: \.self) { Text(Strings.screens[$0]).tag($0) }
          }
        }
        Section(Strings.window) {
          Stepper(Strings.edge + " · " + String(edge) + " pt", value: $edge, in: 0...60)
          Stepper(Strings.gap + " · " + String(gap) + " pt", value: $gap, in: 0...60)
          Toggle(Strings.animate, isOn: $animate)
        }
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
      ClipboardSettings(model: state.clipboard).tabItem {
        Label(Strings.clips, systemImage: "clipboard")
      }
      LinkSettings(state: state).tabItem { Label(Strings.links, systemImage: "link") }
      AppSettings(catalog: state.catalog).tabItem {
        Label(Strings.apps, systemImage: "square.grid.2x2")
      }
      Form {
        ShortcutRow(keys: state.keys, name: "launcher", title: Strings.launcher, initial: .launcher)
        ShortcutRow(keys: state.keys, name: "history", title: Strings.clipboard, initial: .history)
        Section(Strings.window) {
          ForEach(WindowCommand.allCases, id: \.id) { command in
            ShortcutRow(keys: state.keys, name: command.id, title: command.title, initial: nil)
          }
        }
      }.formStyle(.grouped).tabItem { Label(Strings.shortcuts, systemImage: "keyboard") }
    }
    .frame(width: 560, height: 480)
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
