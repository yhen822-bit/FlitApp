import AppKit

// Disposable windows for exercising Flit's public accessibility operations.
@main @MainActor
final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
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
      if let text = ProcessInfo.processInfo.environment["FLIT_MIN_WIDTH"], let width = Int(text) {
        window.minSize = NSSize(width: width, height: 100)
        window.setFrame(CGRect(x: 20, y: 180, width: width, height: 400), display: false)
      }
      window.title = "Flit Window Test \(i+1)"
      window.collectionBehavior = [.fullScreenPrimary]
      window.isReleasedWhenClosed = false
      window.delegate = self
      let text = NSTextView(frame: NSRect(origin: .zero, size: rect.size))
      text.string = "Flit"
      text.isEditable = true
      text.isRichText = true
      window.contentView = text
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(text)
      windows.append(window)
    }
    if let root = ProcessInfo.processInfo.environment["FLIT_TEST_ROOT"] {
      let folder = URL(fileURLWithPath: root)
      let image = NSImage(size: NSSize(width: 900, height: 200), flipped: false) { rect in
        NSColor.white.setFill()
        rect.fill()
        NSString(string: "SAMPLE TEXT").draw(
          at: NSPoint(x: 80, y: 55),
          withAttributes: [
            .font: NSFont.systemFont(ofSize: 90, weight: .medium), .foregroundColor: NSColor.black,
          ])
        return true
      }
      if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
        let png = rep.representation(using: .png, properties: [:])
      {
        try? png.write(to: folder.appending(path: "Sample.png"))
      }
      for name in ["One 1.txt", "第二份.txt"] {
        try? Data("Fixture".utf8).write(to: folder.appending(path: name))
      }
    }
    NSApp.activate()
    Task {
      let manual = ProcessInfo.processInfo.environment["FLIT_MANUAL_KEYS"] == "1"
      try? await Task.sleep(for: .seconds(manual ? 360 : 45))
      NSApp.terminate(nil)
    }
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    window.styleMask.remove(.resizable)
    window.title = "Fixed size"
  }
  func application(_ application: NSApplication, open urls: [URL]) {
    guard let receiver = NSApp.keyWindow ?? NSApp.mainWindow ?? windows.last else { return }
    receiver.title = "URL mismatch"
    guard let root = ProcessInfo.processInfo.environment["FLIT_TEST_ROOT"], urls.count == 1,
      urls.first?.resolvingSymlinksInPath().path
        == URL(fileURLWithPath: root).appending(path: "One 1.txt").resolvingSymlinksInPath().path
    else { return }
    receiver.title = "Opened local file"
  }

  @objc func receivePaste() {
    guard let name = ProcessInfo.processInfo.environment["FLIT_TEST_BOARD"],
      name != NSPasteboard.general.name.rawValue, let window = NSApp.keyWindow,
      let text = window.contentView as? NSTextView
    else { return }
    let board = NSPasteboard(name: .init(name))
    if let root = ProcessInfo.processInfo.environment["FLIT_TEST_ROOT"] {
      let folder = URL(fileURLWithPath: root)
      if let data = board.data(forType: .png),
        let expected = try? Data(contentsOf: folder.appending(path: "Sample.png")),
        data == expected, NSImage(data: data) != nil
      {
        window.title = "Received image"
        return
      }
      let files = board.pasteboardItems?.compactMap {
        $0.string(forType: .fileURL).flatMap { URL(string: $0)?.path }
      }
      if files == ["One 1.txt", "第二份.txt"].map({ folder.appending(path: $0).path }) {
        window.title = "Received files"
        return
      }
    }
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
