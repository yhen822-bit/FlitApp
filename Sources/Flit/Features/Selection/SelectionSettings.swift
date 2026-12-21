import SwiftUI

struct SelectionPreferences: Codable, Equatable, Sendable {
  static let shortcutName = "selection.toolbar"
  var enabled = true
  var mouseSelection = false
  var doubleOption = false
  var delayMilliseconds = 300
  var order: [String] = []
  var hidden: Set<String> = []
  var excludedApps: Set<String> = []
  var compatibilityMode = false
  var networkEnabled = false
  var allowedLinks: Set<String> = []
  var targetLanguage = "zh-Hans"

  func ordered(_ actions: [SelectionUIButton]) -> [SelectionUIButton] {
    let byID = Dictionary(actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<String>()
    return (order + actions.map(\.id)).compactMap {
      seen.insert($0).inserted ? byID[$0] : nil
    }
  }

  func visible(_ actions: [SelectionUIButton]) -> [SelectionUIButton] {
    ordered(actions).filter { !hidden.contains($0.id) }
  }

  mutating func move(_ id: String, by offset: Int, in actions: [SelectionUIButton]) {
    var ids = ordered(actions).map(\.id)
    guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset) else { return }
    ids.swapAt(index, index + offset)
    order = ids
  }

  mutating func exclude(_ bundleID: String) {
    let value = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
    if !value.isEmpty { excludedApps.insert(value) }
  }
}

struct SelectionSettingsView: View {
  @Binding var preferences: SelectionPreferences
  let keys: Hotkeys
  let actions: [SelectionUIButton]
  let links: [SelectionUIButton]
  var languages = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es"]
  @State private var bundleID = ""

  var body: some View {
    Form {
      Section("划词工具栏", symbol: "text.cursor") {
        Toggle("启用划词工具栏", isOn: $preferences.enabled)
        Text("请在「系统设置 → 隐私与安全性 → 辅助功能」中允许 Flit。面板打开时用方向键选择、回车执行、Esc 关闭。回车默认只展开结果或复制原文。").font(.caption).foregroundStyle(.secondary)
        ShortcutRow(keys: keys, name: SelectionPreferences.shortcutName, title: "显示工具栏", initial: .selection)
        Toggle("鼠标划选后显示", isOn: $preferences.mouseSelection)
        Text("拖选文字或双击鼠标选词后显示。单击不会触发。等待期间按 Esc 或普通字符键会取消这次划词。").font(.caption).foregroundStyle(.secondary)
        Stepper("显示延迟  \(preferences.delayMilliseconds) 毫秒",
                value: $preferences.delayMilliseconds, in: 0...1500, step: 50)
          .disabled(!preferences.mouseSelection)
        Toggle("双击 Option 显示", isOn: $preferences.doubleOption)
        Picker("翻译为", selection: $preferences.targetLanguage) {
          ForEach(languages, id: \.self) { code in
            Text(Locale(identifier: "zh-Hans").localizedString(forIdentifier: code) ?? code).tag(code)
          }
        }
      }
      Section("按钮与顺序", symbol: "line.3.horizontal") {
        Text("首排固定显示「复制原文」和「更多操作」，中间最多三个与选中内容相关的操作，其余都在「更多操作」里。这里的顺序决定相关操作的先后和更多菜单的排列，不会改变首尾两项的位置。隐藏某项后，它的结果也不再显示。").font(.caption).foregroundStyle(.secondary)
        let ordered = preferences.ordered(actions)
        ForEach(ordered) { action in
          HStack {
            Toggle(isOn: membership($preferences.hidden, action.id, inverted: true)) {
              Label(action.title, systemImage: action.symbol)
            }.toggleStyle(.checkbox)
            Spacer()
            moveButton(action, -1).disabled(action.id == ordered.first?.id)
            moveButton(action, 1).disabled(action.id == ordered.last?.id)
          }
        }
      }
      Section("排除应用", symbol: "app.badge") {
        HStack {
          TextField("应用标识符（如 com.example.Editor）", text: $bundleID)
          Button("添加") { preferences.exclude(bundleID); bundleID = "" }
            .disabled(bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        ForEach(preferences.excludedApps.sorted(), id: \.self) { id in
          LabeledContent(id) {
            Button("移除") { _ = preferences.excludedApps.remove(id) }
          }
        }
      }
      Section("兼容与隐私", symbol: "hand.raised") {
        Toggle("启用兼容模式", isOn: $preferences.compatibilityMode)
        Text("仅在主动唤醒且能确认是只读静态文本时，提示自行复制。点按读取后仅在本机处理。提示期间暂停历史采集。可能仍有复制写入时，关闭后再暂停约 400 毫秒。连续唤醒时，请等保护结束后重新复制。").font(.caption)
        Toggle("允许联网操作", isOn: $preferences.networkEnabled)
        Text("打开网址或 IP 会交给默认浏览器，可能留下记录。快捷链接还需逐项授权。").font(.caption)
        if !links.isEmpty {
          Text("仅在手动执行时，允许以下快捷链接使用选中文字。").foregroundStyle(.secondary)
          ForEach(links) { link in
            Toggle(link.title, isOn: membership($preferences.allowedLinks, link.id))
              .disabled(!preferences.networkEnabled)
          }
        }
      }
    }.formStyle(.grouped)
  }

  private func moveButton(_ item: SelectionUIButton, _ offset: Int) -> some View {
    let title = offset < 0 ? "上移" : "下移"
    return Button(title, systemImage: offset < 0 ? "chevron.up" : "chevron.down") {
      preferences.move(item.id, by: offset, in: actions)
    }.labelStyle(.iconOnly).buttonStyle(.borderless).help(title)
  }

  private func membership(_ set: Binding<Set<String>>, _ id: String, inverted: Bool = false) -> Binding<Bool> {
    Binding(get: { set.wrappedValue.contains(id) != inverted }, set: { value in
      if value != inverted { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
    })
  }
}
