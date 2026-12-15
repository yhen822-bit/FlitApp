import AppKit

// Disposable windows for exercising Flit's public accessibility operations.
@main @MainActor
final class Fixture: NSObject, NSApplicationDelegate {
  private var windows: [NSWindow] = []
  static func main() {
    let app = NSApplication.shared
    let delegate = Fixture()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let main = NSMenu()
    main.addItem(withTitle: "Fixture", action: nil, keyEquivalent: "").submenu = NSMenu()
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Paste", action: #selector(receivePaste), keyEquivalent: "v").target =
      self
    main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
    NSApp.mainMenu = main
    for i in 0..<2 {
      let rect = CGRect(x: 120 + i * 60, y: 200 + i * 60, width: 540, height: 380)
      let window = NSWindow(
        contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
        backing: .buffered, defer: false)
      window.title = "Flit Window Test \(i+1)"
      window.collectionBehavior = [.fullScreenPrimary]
      window.isReleasedWhenClosed = false
      let text = NSTextView(frame: NSRect(origin: .zero, size: rect.size))
      text.string = "Flit"
      text.isEditable = true
      text.isRichText = true
      window.contentView = text
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(text)
      windows.append(window)
    }
    NSApp.activate()
    Task {
      try? await Task.sleep(for: .seconds(45))
      NSApp.terminate(nil)
    }
  }

  @objc func receivePaste() {
    guard let name = ProcessInfo.processInfo.environment["FLIT_TEST_BOARD"],
      name != NSPasteboard.general.name.rawValue, let window = NSApp.keyWindow,
      let text = window.contentView as? NSTextView
    else { return }
    let board = NSPasteboard(name: .init(name))
    guard board.string(forType: .string) == "Flit fixture" else { return }
    if let data = board.data(forType: .rtf),
      let rich = NSAttributedString(rtf: data, documentAttributes: nil),
      rich.string == "Flit fixture"
    {
      text.textStorage?.setAttributedString(rich)
      window.title = "Received RTF"
    } else if board.data(forType: .rtf) == nil {
      text.string = board.string(forType: .string)!
      window.title = "Received plain"
    }
  }
}
