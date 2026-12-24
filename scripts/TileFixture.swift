import AppKit

// Disposable document windows with synthetic text, for driving Flit's left and right cycles
// and its layouts from another process and measuring where the windows meet. Nothing here is
// a real document. Two windows, one more for each of FLIT_TILE_RECT_C to _H that is set, or
// with FLIT_TILE_EXACT set only those asked for; FLIT_TILE_FIRST is the number of the first
// name they take, that two processes of the fixture name their windows apart. Each takes its
// content rectangle from FLIT_TILE_RECT_<name> (x,y,w,h in screen points, AppKit coordinates)
// and its minimum width from FLIT_TILE_MIN_WIDTH_<name>, its greatest width from
// FLIT_TILE_MAX_WIDTH_<name>, and with FLIT_TILE_GRID_<name> (a number of points) it keeps
// its frame on a grid of that size, as a window that shows whole rows and columns does, or one
// on a display whose pixels are not whole points; with FLIT_TILE_LAG_<name> (seconds) a change
// asked from outside takes that long to happen, as it does in an application that resizes its
// window on a later turn of its own; with FLIT_TILE_STICKY_<name> set it keeps its place, and with
// FLIT_TILE_PINNED_<name> set it keeps its top left, taking a size and no place; with
// FLIT_TILE_EDITABLE_<name> its
// text can be edited, to tell whether keys meant for another window reached it. With
// FLIT_TILE_COMMANDS set to a folder, each file named "cmd" there is executed and its reply
// replaces "reply": front <n> brings that window to the front as the key window, frame <n>
// answers the window's frame as "x,y,w,h", shadow <n> <0|1> turns its shadow off or on, move
// <n> <dx> <dy> moves it by hand, close <n> closes it, show <n> brings a closed one back,
// place <n> <x,y,w,h> puts it at a frame nothing asked Flit for, text <n> answers the text
// of its document, insertion <n> answers where the insertion point of that text is, as
// "location,length", minimize <n> and unminimize <n> take it to the Dock and back, pinned
// <n> <0|1> makes it keep its top left whatever is asked of it, sticky
// <n> <0|1> makes it keep its place whatever is asked of it, as an application that will not
// move a window does, writes <n> answers how many times the window's frame was set, as
// "own,dragged,written,moved": by a command of the harness, while the left button was held,
// by anything else, and how many times it changed place or size at all; yield <n> <pid>
// gives the front up to the process of that number, as the application in front has to since
// macOS 14 for another to be given it; and quit ends it at once: ended by a signal, macOS tells of an application that quit unexpectedly, and leaves
// its prompt on the desktop.
@main @MainActor
final class Fixture: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private var windows: [Counted] = []
  private var texts: [NSTextView] = []
  private var tick = 0
  /// Set while a command of the harness sets a frame: that one is the harness's own.
  private static var serving = false
  /// When the left button was last held: a window let go settles for a moment after.
  private static var letGo = Date.distantPast
  private static let names = ["A", "B", "C", "D", "E", "F", "G", "H"]
  private static let tints: [NSColor] = [
    NSColor(srgbRed: 1, green: 0.97, blue: 0.9, alpha: 1),
    NSColor(srgbRed: 0.9, green: 0.96, blue: 1, alpha: 1),
    NSColor(srgbRed: 0.92, green: 1, blue: 0.93, alpha: 1),
    NSColor(srgbRed: 1, green: 0.92, blue: 0.92, alpha: 1),
    NSColor(srgbRed: 0.95, green: 0.92, blue: 1, alpha: 1),
    NSColor(srgbRed: 0.93, green: 0.97, blue: 1, alpha: 1),
    NSColor(srgbRed: 1, green: 0.98, blue: 0.82, alpha: 1),
    NSColor(srgbRed: 0.86, green: 0.96, blue: 0.96, alpha: 1),
  ]

  /// A frame was set on a window from outside this class: said by which hand.
  private static func received(_ own: inout Int, _ dragged: inout Int, _ written: inout Int) {
    if NSEvent.pressedMouseButtons != 0 { letGo = .now }
    if serving { own += 1 }
    else if NSEvent.pressedMouseButtons != 0 || Date.now < letGo + 0.08 { dragged += 1 }
    else { written += 1 }
  }

  /// A window that counts what is set on its frame, and can be told to keep its place: asked
  /// to move, it stays where it is, though the asking is counted.
  final class Counted: NSWindow {
    var sticky = false
    /// Keeps its top left: a size asked of it takes, a place does not.
    var pinned = false
    /// The grid its frame is kept on; 0 for none.
    var grid: CGFloat = 0
    /// The widest it will be; 0 for no limit.
    var widest: CGFloat = 0
    /// How long a change asked from outside waits before it takes, as a window of an
    /// application that resizes it on a later turn of its own does; 0 for at once. Changes
    /// asked while one waits are one when they take: the last of each place and each size.
    var lag: TimeInterval = 0
    private var pending: NSRect?
    private var pendingDisplay = false
    private var waiting = false
    var own = 0, dragged = 0, written = 0, moved = 0

    /// The frame the window takes for one it is asked for: no wider than it will be, and on
    /// its grid where it has one.
    private func taken(_ frame: NSRect) -> NSRect {
      var result = frame
      if widest > 0 { result.size.width = min(result.size.width, widest) }
      if grid > 0 {
        func snap(_ value: CGFloat) -> CGFloat { (value / grid).rounded() * grid }
        result = CGRect(
          x: snap(result.minX), y: snap(result.minY), width: snap(result.width), height: snap(result.height))
      }
      return result
    }
    private func take(_ frame: NSRect, _ flag: Bool) { super.setFrame(taken(frame), display: flag) }
    /// Sets the frame now, or once the wait is over when it is one asked from outside.
    private func settle(_ frame: NSRect, _ flag: Bool) {
      guard lag > 0, !Fixture.serving else {
        take(frame, flag)
        return
      }
      // Of what is asked, each place and each size is had apart, as an application takes
      // them that is asked for one and then the other: a window asked for a size alone keeps
      // where its top left is, and one asked for a place alone keeps its size. A part that is
      // not asked for is the one on its way, where there is one.
      var next = pending ?? self.frame
      var top = next.maxY
      if frame.minX != self.frame.minX || frame.maxY != self.frame.maxY {
        next.origin.x = frame.minX
        top = frame.maxY
      }
      if frame.size != self.frame.size { next.size = frame.size }
      next.origin.y = top - next.size.height
      pending = next
      pendingDisplay = flag
      guard !waiting else { return }
      waiting = true
      // A timer asked to be exact: the system otherwise lets one fire a little late. It fires
      // on the run loop of the main thread, the one the window is had on.
      RunLoop.main.add(Timer(timeInterval: lag, repeats: false) { [weak self] _ in
        MainActor.assumeIsolated { self?.takePending() }
      }, forMode: .common)
    }

    /// Takes what was asked since the wait began, as one change.
    private func takePending() {
      if let frame = pending { take(frame, pendingDisplay) }
      pending = nil
      waiting = false
    }
    override func setFrameOrigin(_ point: NSPoint) {
      Fixture.received(&own, &dragged, &written)
      guard !sticky, !pinned else { return }
      settle(CGRect(origin: point, size: self.frame.size), false)
    }
    override func setFrame(_ frame: NSRect, display flag: Bool) {
      Fixture.received(&own, &dragged, &written)
      if pinned {
        // Its top left stays where it is on the screen, whatever corner AppKit keeps.
        let now = self.frame
        super.setFrame(
          CGRect(x: now.minX, y: now.maxY - frame.height, width: frame.width, height: frame.height),
          display: flag)
        return
      }
      guard sticky else {
        settle(frame, flag)
        return
      }
      super.setFrame(NSRect(origin: self.frame.origin, size: frame.size), display: flag)
    }
    override func setFrameTopLeftPoint(_ point: NSPoint) {
      Fixture.received(&own, &dragged, &written)
      guard !sticky, !pinned else { return }
      let size = self.frame.size
      settle(CGRect(x: point.x, y: point.y - size.height, width: size.width, height: size.height), false)
    }
  }

  /// A window changed place or size at all, by whichever hand.
  func windowDidMove(_ notification: Notification) {
    guard let window = notification.object as? Counted else { return }
    window.moved += 1
  }
  func windowDidResize(_ notification: Notification) {
    guard let window = notification.object as? Counted else { return }
    window.moved += 1
  }

  static func main() {
    let app = NSApplication.shared
    let delegate = Fixture()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let main = NSMenu()
    main.addItem(withTitle: "Flit Tile Fixture", action: nil, keyEquivalent: "").submenu =
      NSMenu(title: "Flit Tile Fixture")
    main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = NSMenu(title: "Edit")
    NSApp.mainMenu = main
    let environment = ProcessInfo.processInfo.environment
    // The first two are always shown; one more for each of C to H asked for. A process told
    // to be exact shows those asked for alone, from the first name it was given.
    let first = Int(environment["FLIT_TILE_FIRST"] ?? "") ?? 0
    let mine = (first..<Self.names.count).filter { environment["FLIT_TILE_RECT_\(Self.names[$0])"] != nil }
    let exact = environment["FLIT_TILE_EXACT"] != nil
    let shown = exact || environment["FLIT_TILE_RECT_\(Self.names[min(first + 2, Self.names.count - 1)])"] != nil
      ? mine.count : max(2, mine.count)
    let shift = (environment["FLIT_TILE_SHIFT"] ?? "0,0").split(separator: ",").compactMap { Double($0) }
    for index in 0..<shown {
      let name = Self.names[first + index]
      var rect = Self.rect(environment["FLIT_TILE_RECT_\(name)"], index)
      if shift.count == 2 { rect.origin = CGPoint(x: rect.minX + shift[0], y: rect.minY + shift[1]) }
      let window = Counted(
        contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
        backing: .buffered, defer: false)
      window.title = "Flit Tile Fixture \(name)"
      window.delegate = self
      let minimum = Int(environment["FLIT_TILE_MIN_WIDTH_\(name)"] ?? "") ?? 160
      window.minSize = NSSize(width: minimum, height: 120)
      window.grid = CGFloat(Double(environment["FLIT_TILE_GRID_\(name)"] ?? "") ?? 0)
      window.widest = CGFloat(Double(environment["FLIT_TILE_MAX_WIDTH_\(name)"] ?? "") ?? 0)
      window.sticky = environment["FLIT_TILE_STICKY_\(name)"] == "1"
      window.pinned = environment["FLIT_TILE_PINNED_\(name)"] == "1"
      window.lag = Double(environment["FLIT_TILE_LAG_\(name)"] ?? "") ?? 0
      window.collectionBehavior = [.fullScreenPrimary]
      window.isReleasedWhenClosed = false
      // Disposable windows: nothing of them is to come back at the next launch, and a run that
      // ends badly is not to leave macOS asking to reopen them.
      window.isRestorable = false
      // A flat tint up to every edge, so that a line of pixels across the seam shows only
      // the two windows and the shadow one casts on the other.
      let scroll = NSScrollView(frame: CGRect(origin: .zero, size: rect.size))
      scroll.autoresizingMask = [.width, .height]
      scroll.hasVerticalScroller = false
      scroll.hasHorizontalScroller = false
      scroll.drawsBackground = true
      scroll.backgroundColor = Self.tints[first + index]
      let text = NSTextView(frame: CGRect(x: 0, y: 0, width: rect.width, height: 0))
      text.isEditable = environment["FLIT_TILE_EDITABLE_\(name)"] == "1"
      text.isRichText = true
      text.drawsBackground = true
      text.backgroundColor = Self.tints[first + index]
      text.isVerticallyResizable = true
      text.isHorizontallyResizable = false
      text.textContainer?.widthTracksTextView = true
      text.textContainerInset = NSSize(width: 48, height: 40)
      text.textStorage?.setAttributedString(Self.document(name))
      text.sizeToFit()
      scroll.documentView = text
      window.contentView = scroll
      window.makeKeyAndOrderFront(nil)
      windows.append(window)
      texts.append(text)
    }
    NSApp.activate(ignoringOtherApps: true)
    // An editable document has the insertion point in its first sentence, as a document a
    // person was writing in would: a key that reaches it shows.
    for (index, text) in texts.enumerated() where text.isEditable {
      text.setSelectedRange(NSRange(location: Self.document(Self.names[index]).length - 60, length: 0))
      windows[index].makeFirstResponder(text)
    }
    if let folder = environment["FLIT_TILE_COMMANDS"] {
      Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.serve(folder) }
      }
    }
  }

  private static func rect(_ text: String?, _ index: Int) -> CGRect {
    let parts = (text ?? "").split(separator: ",").compactMap { Double($0) }
    if parts.count == 4 { return CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3]) }
    return CGRect(x: 140 + 380 * index, y: 380 - 80 * index, width: 760, height: 480)
  }

  // Numbered sentences of a document that never existed, under a heading that names the pane.
  private static func document(_ name: String) -> NSAttributedString {
    let result = NSMutableAttributedString()
    let title = NSFont.systemFont(ofSize: 30, weight: .bold)
    let body = NSFont.systemFont(ofSize: 16)
    let grey = NSColor(calibratedWhite: 0.25, alpha: 1)
    result.append(NSAttributedString(string: "合成文稿 \(name)\n", attributes: [.font: title, .foregroundColor: grey]))
    result.append(NSAttributedString(
      string: "Flit 左右贴边验证用的占位文稿，不含任何真实内容。\n\n",
      attributes: [.font: body, .foregroundColor: grey]))
    let sentences = [
      "这一段文字只用来占位，让窗口里有一点可以辨认的内容。",
      "左右两个窗口都使用同样的合成文稿，便于对照它们相接的位置。",
      "文稿没有标题栏以外的装饰，背景是均匀的浅色。",
      "每一行都编了号，截图时可以看出窗口是否被移动或缩放。",
      "这里的句子与任何真实的文件、邮件或消息都没有关系。",
      "窗口可以自由缩放，最小宽度由启动时的环境变量决定。",
      "贴边之后，文稿的行宽随窗口一起变化。",
      "这些占位句子到此为止。",
    ]
    for (index, sentence) in sentences.enumerated() {
      result.append(NSAttributedString(
        string: "\(index + 1). \(sentence)\n\n", attributes: [.font: body, .foregroundColor: grey]))
    }
    return result
  }

  private func serve(_ folder: String) {
    tick += 1
    guard let raw = try? String(contentsOfFile: folder + "/cmd", encoding: .utf8) else { return }
    try? FileManager.default.removeItem(atPath: folder + "/cmd")
    let words = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
    if words == ["quit", "all"] {
      reply(folder, "quitting")
      exit(0)
    }
    guard words.count >= 2, let index = Int(words[1]), windows.indices.contains(index) else {
      reply(folder, "usage")
      return
    }
    let window = windows[index]
    switch words[0] {
    case "front":
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      reply(folder, window.isKeyWindow ? "key" : "not key")
    case "frame":
      let frame = window.frame
      reply(folder, "\(frame.minX),\(frame.minY),\(frame.width),\(frame.height)")
    case "shadow":
      window.hasShadow = words.count > 2 && words[2] == "1"
      window.invalidateShadow()
      reply(folder, window.hasShadow ? "1" : "0")
    case "move":
      // A change by hand: the window goes to a frame nothing asked Flit for.
      let parts = words.dropFirst(2).compactMap { Double($0) }
      guard parts.count == 2 else {
        reply(folder, "usage")
        return
      }
      let frame = window.frame
      Self.serving = true
      window.setFrameOrigin(NSPoint(x: frame.minX + parts[0], y: frame.minY + parts[1]))
      Self.serving = false
      reply(folder, "moved")
    case "close":
      window.close()
      reply(folder, "closed")
    case "show":
      // A window closed before, back on the screen: the window server may know it under
      // another number from here on.
      window.makeKeyAndOrderFront(nil)
      reply(folder, "shown")
    case "place":
      // A frame nothing asked Flit for, exactly: a window standing where a layout would put it.
      let numbers = (words.count > 2 ? words[2] : "").split(separator: ",").compactMap { Double($0) }
      guard numbers.count == 4 else {
        reply(folder, "usage")
        return
      }
      Self.serving = true
      window.setFrame(
        CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]), display: true)
      Self.serving = false
      reply(folder, "placed")
    case "text":
      reply(folder, (window.contentView as? NSScrollView)?.documentView.flatMap { ($0 as? NSTextView)?.string } ?? "")
    case "insertion":
      if let text = (window.contentView as? NSScrollView)?.documentView as? NSTextView {
        reply(folder, "\(text.selectedRange().location),\(text.selectedRange().length)")
      } else {
        reply(folder, "no text")
      }
    case "sticky":
      window.sticky = words.count > 2 && words[2] == "1"
      reply(folder, window.sticky ? "sticky" : "free")
    case "pinned":
      window.pinned = words.count > 2 && words[2] == "1"
      reply(folder, window.pinned ? "pinned" : "free")
    case "writes":
      reply(folder, "\(window.own),\(window.dragged),\(window.written),\(window.moved)")
    case "yield":
      guard words.count > 2, let other = pid_t(words[2]), let app = NSRunningApplication(processIdentifier: other) else {
        reply(folder, "usage")
        return
      }
      // Only while this process is the application in front: to give up what it does not
      // have would be to ask for it.
      guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else {
        reply(folder, "not in front")
        return
      }
      if #available(macOS 14.0, *) { NSApp.yieldActivation(to: app) }
      reply(folder, "yielded")
    case "minimize":
      // Miniaturizing takes a moment: the answer waits until the window has changed, or will not.
      window.miniaturize(nil)
      settle(window, wanted: true) { [self] in
        reply(folder, window.isMiniaturized ? "minimized" : "not minimized")
      }
    case "unminimize":
      window.deminiaturize(nil)
      settle(window, wanted: false) { [self] in
        reply(folder, window.isMiniaturized ? "still minimized" : "shown")
      }
    default:
      reply(folder, "usage")
    }
  }

  /// Answers once the window has been miniaturized or brought back, or after a second when it
  /// has not changed: the state follows the request, it is not there the moment it is made.
  private func settle(_ window: NSWindow, wanted: Bool, tries: Int = 20, then answer: @escaping @MainActor () -> Void) {
    if window.isMiniaturized == wanted || tries == 0 {
      answer()
      return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
      MainActor.assumeIsolated { settle(window, wanted: wanted, tries: tries - 1, then: answer) }
    }
  }

  private func reply(_ folder: String, _ value: String) {
    try? value.write(to: URL(fileURLWithPath: folder).appending(path: "reply"), atomically: true, encoding: .utf8)
  }
}
