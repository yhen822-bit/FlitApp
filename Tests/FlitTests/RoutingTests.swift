import SwiftUI
import Testing

@testable import Flit

@Test func routingMatrixClipActions() {
  let expected: [(ClipAction, String, String, String)] = [
    (.paste, Strings.paste, "clipboard", "↵"), (.copy, Strings.copy, "doc.on.doc", "⌘↵"),
    (.plain, Strings.plain, "textformat", ""), (.rename, Strings.rename, "pencil", "⌘E"),
    (.pin, Strings.pin, "pin", "⌘."), (.delete, Strings.delete, "trash", "⌘X"),
    (.clear, Strings.deleteAll, "trash.slash", "⇧⌘X"),
    (.openFiles, AppAction.open.title, "arrow.up.right", ""),
    (.reveal, AppAction.reveal.title, "folder", ""),
    (.saveImage, Strings.saveImage, "square.and.arrow.down", ""),
    (.copyPNG, Strings.copyPNG, "photo", ""), (.copyText, Strings.copyText, "text.viewfinder", ""),
    (.copyQR, Strings.copyQR, "qrcode.viewfinder", ""),
  ]
  #expect(expected.map(\.0) == ClipAction.allCases)
  for kind in ClipKind.allCases {
    var clip = Clip(id: "sample", date: .now, text: "", kind: kind, bytes: 1)
    let extra: [ClipAction] = switch kind {
    case .files: [.openFiles, .reveal]
    case .image: [.saveImage, .copyPNG, .copyText, .copyQR]
    default: [.plain]
    }
    let menu: [ClipAction] = [.paste, .copy] + extra + [.rename, .pin, .delete, .clear]
    #expect(ClipAction.available(clip) == menu)
    for (action, title, symbol, key) in expected {
      let row = action.row(for: clip)
      #expect(row.id == action.rawValue && row.title == title && row.group == Strings.actions)
      #expect(row.symbol == symbol && row.subtitle == key)
    }
    clip.pinned = true
    #expect(ClipAction.pin.row(for: clip).title == Strings.unpin)
  }
}

@Test @MainActor func routingMatrixVisibility() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let features = LauncherFeature.allCases
  let groups = [["settings"], ["create"], ["history"], ["capture"], WindowCommand.allCases.map(\.id), ["awake.start", "awake.stop"]]
  #expect(features.map(\.title) == [
    Strings.settingsTitle, Strings.linkCommands, Strings.clips, Strings.capture, Strings.window, AwakeRequest.start,
  ])
  let commands = LauncherCommands(defaults: defaults)
  var observed = commands.visible.map(\.id)
  commands.changed = { [weak commands] in observed = commands?.visible.map(\.id) ?? [] }
  for mask in 0..<(1 << features.count) {
    var ids: [String] = []
    for (index, feature) in features.enumerated() {
      let enabled = mask & (1 << index) != 0
      commands.setVisible(enabled, for: feature)
      if enabled { ids += groups[index] }
    }
    #expect(observed == ids)
    #expect(LauncherCommands(defaults: defaults).visible.map(\.id) == ids)
    for row in features.flatMap(\.rows) {
      #expect(commands.isVisible(row) == ids.contains(row.id))
    }
  }
}

@Test func routingMatrixNavigation() {
  for count in 0...8 {
    for bits in 0..<(1 << count) {
      let groups = (0..<count).map { bits & (1 << $0) == 0 ? "A" : "B" }
      let starts = groups.indices.filter { $0 == 0 || groups[$0] != groups[$0 - 1] }
      let slice = (["prefix"] + groups).dropFirst()
      for initial in -1...count {
        let index = max(0, min(initial, count - 1))
        for step in [-1, 1] {
          var selection = Selection(index: initial)
          selection.move(step, groups: slice.lazy.map { $0 }, jump: true)
          let expected = step > 0
            ? starts.first { $0 > index } ?? index
            : starts.filter { $0 <= index }.dropLast().last ?? 0
          #expect(selection.index == expected)
          selection.index = initial
          selection.move(step, groups: slice, jump: false)
          #expect(selection.index == max(0, min(index + step, count - 1)))
        }
      }
    }
  }
}

@Test @MainActor func noticePanelsStayIndependentAndDoNotActivate() {
  _ = NSApplication.shared
  let first = NSPanel.notice { _ in Text("First") }
  let second = NSPanel.notice { _ in Text("Second") }
  #expect(first !== second)
  for panel in [first, second] {
    #expect(!panel.isVisible && !panel.isKeyWindow)
    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(panel.level == .floating && !panel.hidesOnDeactivate && !panel.isOpaque)
    #expect(panel.collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary])
    #expect(panel.contentView?.fittingSize == panel.frame.size)
  }
}
