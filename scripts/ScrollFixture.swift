import AppKit
import WebKit

// A disposable scrollable window for exercising Flit's scrolling screenshot against
// WebKit and a native text view. Launch: FlitScrollFixture web <url> | text <file>.
// The content view is placed at FLIT_FIXTURE_RECT (x,y,w,h in screen points); a text
// view takes its scrollers from FLIT_FIXTURE_SCROLLERS (system, legacy, overlay, none).
// With FLIT_FIXTURE_COMMANDS set, each file named "cmd" there is executed and its reply
// replaces "reply": scroll <pixels> [inner], eval <javascript>, zoom <factor>,
// geometry [inner], front.
@main @MainActor
final class Fixture: NSObject, NSApplicationDelegate, WKNavigationDelegate {
  private var window: NSWindow!
  private var web: WKWebView?
  private var scroll: NSScrollView?
  private var loaded = false
  private var tick = 0

  static func main() {
    let app = NSApplication.shared
    let delegate = Fixture()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    menu.addItem(withTitle: "Flit Scroll Fixture", action: nil, keyEquivalent: "").submenu =
      NSMenu(title: "Flit Scroll Fixture")
    menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = NSMenu(title: "Edit")
    NSApp.mainMenu = menu
    let arguments = CommandLine.arguments
    let environment = ProcessInfo.processInfo.environment
    let rect = (environment["FLIT_FIXTURE_RECT"] ?? "80,140,1000,760").split(separator: ",").compactMap {
      Double($0)
    }
    let size = rect.count == 4 ? CGSize(width: rect[2], height: rect[3]) : CGSize(width: 1000, height: 760)
    let origin = rect.count == 4 ? CGPoint(x: rect[0], y: rect[1]) : CGPoint(x: 80, y: 140)
    let content = CGRect(origin: origin, size: size)
    window = NSWindow(
      contentRect: content, styleMask: [.titled, .closable, .resizable, .miniaturizable],
      backing: .buffered, defer: false)
    window.title = "Flit Scroll Fixture"
    window.isReleasedWhenClosed = false
    window.collectionBehavior = [.fullScreenPrimary]
    let style = environment["FLIT_FIXTURE_SCROLLERS"] ?? "system"
    if arguments.count > 2, arguments[1] == "web", let url = URL(string: arguments[2]) {
      let config = WKWebViewConfiguration()
      // Nothing of the page outlives the fixture: no cache, cookies or history on disk.
      config.websiteDataStore = .nonPersistent()
      let view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: config)
      view.navigationDelegate = self
      view.autoresizingMask = [.width, .height]
      window.contentView = view
      web = view
      guard !url.isFileURL, url.host == "127.0.0.1" else { exit(2) }
      view.load(URLRequest(url: url))
    } else if arguments.count > 2, arguments[1] == "text" {
      let text = (try? String(contentsOfFile: arguments[2], encoding: .utf8)) ?? ""
      let view = NSScrollView(frame: CGRect(origin: .zero, size: size))
      let area = NSTextView(frame: CGRect(origin: .zero, size: CGSize(width: size.width, height: 0)))
      area.isEditable = false
      area.isRichText = true
      area.textContainerInset = NSSize(width: 40, height: 24)
      area.textContainer?.lineFragmentPadding = 0
      area.isVerticallyResizable = true
      area.isHorizontallyResizable = false
      area.autoresizingMask = [.width]
      area.textContainer?.widthTracksTextView = true
      area.textStorage?.setAttributedString(Self.attributed(text, width: size.width - 80))
      area.sizeToFit()
      view.documentView = area
      view.hasVerticalScroller = style != "none"
      view.hasHorizontalScroller = false
      view.autohidesScrollers = true
      view.autoresizingMask = [.width, .height]
      if style == "legacy" || style == "overlay" {
        view.scrollerStyle = style == "legacy" ? .legacy : .overlay
      }
      window.contentView = view
      scroll = view
      loaded = true
    } else {
      print("usage: FlitScrollFixture web <url> | text <file>")
      exit(2)
    }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    if let folder = environment["FLIT_FIXTURE_COMMANDS"] {
      Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.serve(folder) }
      }
    }
  }

  // Lines starting with "#" are headings, "-" bullets and blank lines open a paragraph gap.
  private static func attributed(_ text: String, width: CGFloat) -> NSAttributedString {
    let result = NSMutableAttributedString()
    let body = NSFont.systemFont(ofSize: 17), head = NSFont.systemFont(ofSize: 26, weight: .semibold)
    let title = NSFont.systemFont(ofSize: 32, weight: .bold)
    var first = true
    for paragraph in text.components(separatedBy: "\n\n") {
      let lines = paragraph.split(separator: "\n", omittingEmptySubsequences: false)
      guard let lead = lines.first else { continue }
      let style = NSMutableParagraphStyle()
      var font = body, spacing: CGFloat = 0
      if lead.hasPrefix("# ") {
        font = first ? title : head
        spacing = first ? 28 : 14
        style.paragraphSpacingBefore = first ? 0 : 40
      } else {
        style.paragraphSpacing = 20
        if lead.hasPrefix("- ") { style.headIndent = 24; spacing = 6 }
      }
      style.lineSpacing = lead.hasPrefix("- ") ? 6 : 10
      for (index, line) in lines.enumerated() {
        var line = String(line)
        if line.hasPrefix("# ") { line = String(line.dropFirst(2)) }
        if line.hasPrefix("- ") { line = "•\t" + String(line.dropFirst(2)) }
        if index > 0 { style.paragraphSpacing = spacing }
        result.append(NSAttributedString(string: line + "\n",
          attributes: [.font: font, .paragraphStyle: style, .foregroundColor: NSColor(white: 0.13, alpha: 1)]))
      }
      first = false
    }
    return result
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    loaded = true
    if ProcessInfo.processInfo.environment["FLIT_FIXTURE_VERBOSE"] != nil { FileHandle.standardError.write(Data("fixture: loaded\n".utf8)) }
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error) {
    FileHandle.standardError.write(Data("fixture: provisional failure \(error)\n".utf8))
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    FileHandle.standardError.write(Data("fixture: failed \(error)\n".utf8))
  }

  private func reply(_ folder: String, _ value: String) {
    let url = URL(fileURLWithPath: folder).appending(path: "reply")
    try? value.write(to: url, atomically: true, encoding: .utf8)
  }

  private func serve(_ folder: String) {
    if ProcessInfo.processInfo.environment["FLIT_FIXTURE_VERBOSE"] != nil, tick % 50 == 0 {
      FileHandle.standardError.write(Data("fixture: tick loaded=\(loaded)\n".utf8))
    }
    tick += 1
    guard loaded, let raw = try? String(contentsOfFile: folder + "/cmd", encoding: .utf8) else { return }
    try? FileManager.default.removeItem(atPath: folder + "/cmd")
    let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
    let done: (String) -> Void = { [weak self] value in _ = self?.reply(folder, value) }
    func javascript(_ code: String, _ completion: @escaping (String) -> Void) {
      web?.evaluateJavaScript(code, completionHandler: { value, _ in completion("\(value ?? "nil")") })
    }
    switch parts[0] {
    case "scroll": do {
      let words = parts.count > 1 ? parts[1].split(separator: " ").map(String.init) : []
      let rows = Double(words.first ?? "") ?? 0
      if let web = self.web {
        if words.count > 1, words[1] == "inner" {
          javascript("document.querySelector('article').scrollTo(0,\(rows)); 1", done)
        } else {
          javascript("window.scrollTo(0,\(rows)); 1", done)
        }
      } else if let scroll = self.scroll {
        // As a wheel would leave it: never past the end of the document.
        let visible = scroll.contentView.bounds
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(
          CGRect(x: 0, y: rows, width: visible.width, height: visible.height)).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        done("1")
      }
    }
    case "eval":
      javascript(parts.count > 1 ? parts[1] : "", done)
    case "zoom":
      web?.pageZoom = Double(parts.count > 1 ? parts[1] : "") ?? 1
      done("1")
    case "geometry":
      let view = window.contentView!
      let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
      func json(_ value: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: value)) ?? Data(), as: UTF8.self)
      }
      let inner = parts.count > 1 && parts[1] == "inner"
      if let web {
        javascript(inner
          ? "JSON.stringify({y: (a => a.scrollTop)(document.querySelector('article')), doc: (a => a.scrollHeight)(document.querySelector('article')), h: (a => a.clientHeight)(document.querySelector('article'))})"
          : "JSON.stringify({y: window.scrollY, doc: document.documentElement.scrollHeight, h: innerHeight})",
          { value in
            var result = value
            if let data = value.data(using: .utf8), var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
              object["view"] = [frame.minX, frame.minY, frame.width, frame.height]
              object["zoom"] = web.pageZoom
              result = json(object)
            }
            done(result)
          })
      } else if let scroll {
        let document = scroll.documentView!.frame
        done(json([
          "y": scroll.contentView.bounds.minY, "doc": document.height,
          "h": scroll.contentView.bounds.height, "zoom": 1,
          "view": [frame.minX, frame.minY, frame.width, frame.height],
        ]))
      }
    case "front":
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      done("1")
    default:
      done("unknown")
    }
  }
}
