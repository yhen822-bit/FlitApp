import AppKit
import Testing

@testable import Flit

@MainActor
@Test func exactFramePanelUsesIndependentKeyboardFocus() {
  _ = NSApplication.shared
  let rect = CGRect(x: -120, y: 48, width: 780, height: 530)
  for command in [WindowCommand.moveExact, .resizeExact] {
    let panel = FramePanel(command)
    panel.fillDefaults(rect)
    #expect(panel.window.styleMask.contains(.nonactivatingPanel))
    #expect(panel.window.canBecomeKey)
    #expect(!panel.window.canBecomeMain)
    #expect(panel.window.initialFirstResponder === panel.fields[0])
    #expect(panel.fields[0].nextKeyView === panel.fields[1])
    #expect(panel.fields[1].nextKeyView === panel.fields[0])
    #expect(command.exactFrame(panel.fields.map(\.stringValue), original: rect) == rect)
  }
}

@MainActor
@Test func frameDefaultsPreserveTypingAndDeletion() {
  _ = NSApplication.shared
  let panel = FramePanel(.resizeExact)
  let field = panel.fields[0]
  let rect = CGRect(x: 40, y: 40, width: 800, height: 600)
  for value in ["123", ""] {
    field.stringValue = value
    panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    panel.fillDefaults(rect)
    #expect(field.stringValue == value)
    #expect(panel.fields[1].stringValue == "600")
  }
}

@MainActor
@Test func framePromptReusesLauncherWindowAndRestoresContent() {
  _ = NSApplication.shared
  let host = NSPanel(contentRect: CGRect(x: 50, y: 50, width: 680, height: 240),
    styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
  let frame = host.frame
  let content = host.contentView
  let search = NSTextField()
  content?.addSubview(search)
  host.initialFirstResponder = search
  let panel = FramePanel(.moveExact, host: host)
  #expect(panel.window === host)
  #expect(host.contentView !== content)
  #expect(host.initialFirstResponder === panel.fields[0])
  panel.finish()
  #expect(host.contentView === content)
  #expect(host.initialFirstResponder === search)
  #expect(host.frame == frame)
}
