import SwiftUI

@MainActor @Observable
final class AppState {
  var settingsPage = SettingsPage.general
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

enum SettingsPage: CaseIterable, Identifiable {
  case general, apps, clipboard, links, shortcuts
  var id: Self { self }
  var label: (name: String, symbol: String, tint: Color) {
    switch self {
    case .general: (Strings.general, "gearshape.fill", .gray)
    case .apps: (Strings.apps, "square.grid.2x2.fill", .blue)
    case .clipboard: (Strings.clips, "clipboard.fill", .teal)
    case .links: (Strings.links, "link", .indigo)
    case .shortcuts: (Strings.shortcuts, "keyboard.fill", .orange)
    }
  }
}

struct SettingsView: View {
  let state: AppState
  @AppStorage("compact") var compact = false
  @AppStorage("edge") var edge = 0
  @AppStorage("gap") var gap = 0
  @AppStorage("animate") var animate = false
  @AppStorage("screen") var screen = 0
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorScheme) private var scheme
  @State private var hovered: SettingsPage?

  var body: some View {
    HStack(spacing: 0) {
      sidebar
      VStack(alignment: .leading, spacing: 0) {
        Text(state.settingsPage.label.name)
          .font(.system(size: 23, weight: .bold)).accessibilityAddTraits(.isHeader)
          .padding(.horizontal, 23).padding(.top, 18).padding(.bottom, 4)
        Group {
          switch state.settingsPage {
          case .general: general
          case .clipboard: ClipboardSettings(model: state.clipboard)
          case .links: LinkSettings(state: state)
          case .apps: AppSettings(catalog: state.catalog)
          case .shortcuts: shortcuts
          }
        }.scrollContentBackground(.hidden)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .padding(10)
    .background {
      if opaque {
        Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
      } else {
        SettingsBackdrop().ignoresSafeArea().allowsHitTesting(false)
      }
    }
    .frame(minWidth: 720, idealWidth: 812, minHeight: 480, idealHeight: 604)
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
        Text("Flit").font(.system(size: 24, weight: .bold, design: .rounded))
      }.padding(.horizontal, 5).padding(.vertical, 16)
      ForEach(SettingsPage.allCases) { page in
        let selected = state.settingsPage == page
        Button {
          state.settingsPage = page
        } label: {
          HStack(spacing: 10) {
            SymbolTile(symbol: page.label.symbol, color: page.label.tint, size: 24)
            Text(page.label.name).font(.system(size: 14, weight: selected ? .semibold : .regular))
            Spacer()
          }.padding(.horizontal, 10).frame(height: 40)
            .background(
              selected
                ? Color.accentColor.opacity(scheme == .dark ? 0.32 : 0.15)
                : Color.primary.opacity(hovered == page ? 0.06 : 0),
              in: RoundedRectangle(cornerRadius: 12)
            )
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
          .accessibilityLabel(page.label.name)
          .accessibilityAddTraits(selected ? .isSelected : [])
          .onHover { inside in hovered = inside ? page : nil }
      }
      Spacer()
      Divider().padding(.horizontal, 8)
      HStack {
        Circle().fill(state.storageFailed ? Color.red : state.storage == nil ? .orange : .green)
          .frame(width: 7, height: 7)
        Text(
          state.storageFailed
            ? Strings.storage : state.storage == nil ? Strings.loading : Strings.ready)
        Spacer()
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
          as? String
        {
          Text(version).monospacedDigit().help(Strings.version)
        }
      }.font(.caption).foregroundStyle(.secondary).padding(10)
    }.padding(10).frame(width: 191)
      .background {
        let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
        if opaque {
          shape.fill(Color(nsColor: .controlBackgroundColor))
        } else if #available(macOS 26, *) {
          shape.fill(.background.opacity(0.12)).glassEffect(.clear, in: shape)
        } else {
          shape.fill(.thinMaterial)
        }
      }
      .overlay {
        if !opaque {
          RoundedRectangle(cornerRadius: 23).strokeBorder(
            LinearGradient(
              colors: [.white.opacity(0.8), .white.opacity(0.12), .white.opacity(0.48)],
              startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2
          )
          .allowsHitTesting(false)
        }
      }
  }

  private var general: some View {
    Form {
      Section {
        LoginItemControl()
        Toggle(Strings.compact, isOn: $compact)
        Picker(Strings.screen, selection: $screen) {
          ForEach(Strings.screens.indices, id: \.self) { Text(Strings.screens[$0]).tag($0) }
        }
      } header: {
        SectionTitle(text: Strings.launcherSection, symbol: "magnifyingglass")
      }
      Section {
        spacing(Strings.edge, value: $edge)
        spacing(Strings.gap, value: $gap)
        Toggle(Strings.animate, isOn: $animate)
      } header: {
        SectionTitle(text: Strings.window, symbol: "macwindow")
      }
      Section {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
          VStack(spacing: 12) {
            permission(Strings.accessibility, AXIsProcessTrusted())
            permission(Strings.postEvents, CGPreflightPostEventAccess())
          }
        }
        HStack {
          Text(Strings.permissionHint).font(.callout).foregroundStyle(.secondary)
          Spacer()
          Button(Strings.systemSettings) {
            if let url = URL(
              string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            {
              NSWorkspace.shared.open(url)
            }
          }.fixedSize()
        }
      } header: {
        SectionTitle(text: Strings.permissions, symbol: "hand.raised")
      }
      if state.storageFailed {
        Label(Strings.failed, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
      }
    }.formStyle(.grouped)
  }

  private func spacing(_ name: String, value: Binding<Int>) -> some View {
    LabeledContent(name) {
      Text("\(value.wrappedValue) pt").monospacedDigit().foregroundStyle(.secondary)
      Stepper(name, value: value, in: 0...60).labelsHidden()
    }
  }

  private func permission(_ title: String, _ granted: Bool) -> some View {
    LabeledContent(title) {
      Label {
        Text(granted ? Strings.enabled : Strings.disabled).foregroundStyle(.primary)
      } icon: {
        Image(systemName: granted ? "checkmark.circle.fill" : "minus.circle")
          .foregroundStyle(granted ? Color.green : .secondary)
      }
    }
  }

  private var shortcuts: some View {
    Form {
      Section {
        ShortcutRow(keys: state.keys, name: "launcher", title: Strings.launcher, initial: .launcher)
        ShortcutRow(keys: state.keys, name: "history", title: Strings.clipboard, initial: .history)
      } footer: {
        Text(Strings.keyboardHint)
      }
      Section {
        ForEach(WindowCommand.allCases, id: \.id) { command in
          ShortcutRow(keys: state.keys, name: command.id, title: command.title, initial: nil)
        }
      } header: {
        SectionTitle(text: Strings.window, symbol: "macwindow")
      }
    }.formStyle(.grouped)
  }
}
