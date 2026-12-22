import SwiftUI

/// Settings → 划词. Everything here starts off and stays off until the user turns it on.
struct SelectionSettingsView: View {
  let controller: SelectionBarController
  let keys: Hotkeys
  @State private var bundleID = ""

  private var preferences: Binding<SelectionBarPreferences> {
    Binding(
      get: { controller.preferences },
      set: { controller.update($0, keys: keys) })
  }

  var body: some View {
    let enabled = controller.preferences.enabled
    Form {
      Section {
        Toggle(Strings.selectionEnabled, isOn: member(\.enabled))
      } footer: {
        Text(Strings.selectionEnabledHint)
      }
      Section(Strings.selectionTriggers, symbol: "hand.tap") {
        ShortcutRow(
          keys: keys, name: SelectionBarPreferences.shortcutName, title: Strings.selectionHotkey,
          initial: .selectionBar)
        Toggle(Strings.selectionDrag, isOn: member(\.drag)).disabled(!enabled)
        Toggle(Strings.selectionDoubleClick, isOn: member(\.doubleClick)).disabled(!enabled)
      } footer: {
        Text(Strings.selectionGestureHint)
      }
      Section(Strings.excluded, symbol: "app.badge") {
        HStack {
          TextField(Strings.selectionBundleID, text: $bundleID)
            .textFieldStyle(.roundedBorder)
            .onSubmit(add)
          Button(Strings.selectionAdd, action: add)
            .disabled(controller.preferences.excludedApps.contains(normalized) || normalized.isEmpty)
        }
        ForEach(controller.preferences.excludedApps.sorted(), id: \.self) { id in
          LabeledContent(id) {
            Button(Strings.remove) {
              var next = controller.preferences
              next.excludedApps.removeAll { $0 == id }
              controller.update(next, keys: keys)
            }
          }
        }
      } footer: {
        Text(Strings.selectionExcludedHint)
      }
      Section(Strings.selectionPrivacy, symbol: "hand.raised") {
        Text(Strings.selectionPrivacyHint)
      }
    }
    .formStyle(.grouped)
  }

  private var normalized: String { bundleID.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func add() {
    var next = controller.preferences
    next.excludedApps.append(normalized)
    controller.update(next, keys: keys)
    bundleID = ""
  }

  private func member(_ keyPath: WritableKeyPath<SelectionBarPreferences, Bool>) -> Binding<Bool> {
    Binding(
      get: { preferences.wrappedValue[keyPath: keyPath] },
      set: { value in
        var next = preferences.wrappedValue
        next[keyPath: keyPath] = value
        preferences.wrappedValue = next
      })
  }
}
