import AppKit
import Testing

@testable import Flit

@MainActor
@Test func exactFramePanelUsesIndependentKeyboardFocus() {
  _ = NSApplication.shared
  let rect = CGRect(x: -120, y: 48, width: 780, height: 530)
  for command in [WindowCommand.moveExact, .resizeExact] {
    let panel = FramePanel(command, before: rect)
    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(panel.canBecomeKey)
    #expect(!panel.canBecomeMain)
    #expect(panel.initialFirstResponder === panel.fields[0])
    #expect(panel.fields[0].nextKeyView === panel.fields[1])
    #expect(panel.fields[1].nextKeyView === panel.fields[0])
    #expect(command.exactFrame(panel.fields.map(\.stringValue), original: rect) == rect)
  }
}
