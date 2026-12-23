import AppKit
import ApplicationServices
import Foundation
import IOKit
import ImageIO
import ScreenCaptureKit

// Exercises Flit's scrolling screenshot through its real interface: the status menu, the
// mode bar, a mouse selection and the toolbar. Every pointer action first confirms that
// nobody else moved the pointer or holds a modifier, that the topmost window under the
// point is the expected one, and that the accessibility element there belongs to Flit and
// answers to the expected name. The result is compared row by row with the same window
// captured by ScreenCaptureKit at exact scroll positions of a synthetic page. Only a test
// session is driven: Flit runs with --inspect-ui and a private pasteboard, and the fixture
// and Chrome use disposable profiles. Nothing is installed, saved or pasted for the user.
//
//   ScrollHarness --app <Flit.app> --out <dir> --fixture <FlitScrollFixture.app>
//                  [--chrome <app>] [--runs 3] [scenario ...]

struct HarnessFailure: Error, CustomStringConvertible { let description: String }
func fail(_ text: String) throws -> Never { throw HarnessFailure(description: text) }

// MARK: Pages

enum Page {
  static let sentences = [
    "清晨的山谷里雾气缓慢上升，观测员需要在日出前完成仪器校准，并记录当天的第一组数据，之后再逐项核对一遍。",
    "风速、温度和湿度三条曲线叠加在同一张图上时，必须先用统一的刻度换算，否则读数会互相错开，交接班时尤其要注意这一点。",
    "午后云层抬高，能见度明显好转。",
    "数据表里的每一列对应一个传感器，缺失值用短横线表示，补测结果单独标注，不与原始记录混写，方便日后复核与追溯。",
    "如果仪器在夜间断电，重启之后要重新对时，并检查存储卡是否已经写满。",
    "山路在雨后容易塌方，出发前务必查看沿途各站的天气摘要，并把备用路线写在记录本的最后一页。",
    "校准用的标准砝码每半年送检一次，送检期间使用备用砝码，并在记录中注明编号，避免两套砝码混用。",
    "值班员每天傍晚汇总当天的极值，与上月同期的平均值对照，偏差超过两成时在备注栏写明可能的原因。",
    "望远镜的镜片需要定期除霉，沿海站点每月一次，内陆站点每季度一次，操作时佩戴手套并在通风处进行。",
    "短句也要留痕。",
  ]
  static let items = [
    "检查电池电量与备用电源。", "校准风向标零位，记录室温。", "清理进气口的落叶与灰尘，确认没有小虫筑巢。",
    "备份当天记录并核对时间戳。", "短项。",
  ]
  static let titles = ["观测准备", "仪器校准", "数据记录", "异常处理", "交接班", "季节维护", "档案整理"]
  static let repeated = "重复的表格行　项目名称　数量　单价　备注　合计　审核　签字　日期　状态"

  private static func mark(_ code: inout Int) -> String {
    code += 1
    return String(format: "〔%04d〕", code)
  }

  // A white article: a title, section headings, wrapped long and short lines, bullet
  // lists and generous paragraph gaps. Every block ends with a code, so a reader can
  // follow the result from head to tail.
  static func body(_ kind: String) -> String {
    var code = 0
    var out = "<h1>山地气象观测手册<span class=\"k\">\(mark(&code))</span></h1>"
    if kind == "nested" { out += "<p>下面这块面板自己滚动，页面其余部分保持不动。\(mark(&code))</p><article>" }
    // A spacious page has to stay within the 32 million pixels a long image may hold.
    for section in 0..<(kind == "repeat" ? 3 : kind == "gap" ? 5 : 9) {
      out += "<h2>第\(section + 1)节 · \(titles[section % titles.count])<span class=\"k\">\(mark(&code))</span></h2>"
      for _ in 0..<(kind == "repeat" ? 30 : 4) {
        let text = kind == "repeat" ? repeated : sentences[(section * 4 + code) % sentences.count]
        let live = kind == "animated" ? "<span class=\"live\"></span>" : ""
        out += kind == "repeat" ? "<p>\(text)</p>" : "<p>\(live)\(text)<span class=\"k\">\(mark(&code))</span></p>"
      }
      if kind != "repeat" {
        out += "<ul>"
        for item in items.prefix(3) { out += "<li>\(item)<span class=\"k\">\(mark(&code))</span></li>" }
        out += "</ul>"
      }
    }
    if kind == "nested" { out += "</article><p>面板之后还有一段正文，用来确认选区没有把面板外的内容拼进来。\(mark(&code))</p>" }
    return out
  }

  // A conversation as a chat shows it: day marks, speakers, bubbles of one to four
  // lines on either side, and a time under each. Every bubble ends with a code.
  static func chat() -> String {
    var code = 0
    let speakers = ["观测员甲", "值班员乙", "管理员丙"]
    let lines = [
      "今早的校准做完了，三号机的读数比昨天高了零点四，我把原始记录附在下面。",
      "收到。",
      "下午云层抬高以后能见度好转，\n四点前的照片都可以用，\n之后的对比度不够。",
      "数据表里缺失的那几列是传感器掉线，补测结果我单独标了，没有混进原始记录。",
      "夜间断电后重启要重新对时，\n这一步别漏。",
      "标准砝码半年送检一次，送检期间用备用的，\n记录里写清编号。",
      "好。",
      "山路雨后容易塌方，出发前看一遍沿途各站的天气摘要，\n备用路线写在记录本最后一页。",
      "极值汇总和上月同期对一下，\n偏差超过两成要在备注里写原因。",
      "望远镜的镜片该除霉了，\n沿海站每月一次，\n内陆站每季度一次，\n戴手套在通风处做。",
      "明白，周五之前处理。",
    ]
    var out = "<div class=\"day\">今天 08:30</div>\n"
    var index = 0
    for group in 0..<24 {
      let right = group % 3 == 1
      for _ in 0..<(group % 2 == 0 ? 1 : 2) {
        if index % 11 == 10 { out += "<div class=\"day\">今天 \(String(format: "%02d", 9 + index / 11)):\(String(format: "%02d", (index * 7) % 60))</div>\n" }
        let text = lines[index % lines.count].replacingOccurrences(of: "\n", with: "<br>")
        let side = right ? " right" : ""
        let name = right ? "" : "<div class=\"name\">\(speakers[index % 3])</div>"
        out += "<div class=\"msg\(side)\">\(name)<div class=\"bubble\">\(text)<span class=\"k\">\(mark(&code))</span></div>"
          + "<div class=\"time\">\(String(format: "%02d", 9 + index / 11)):\(String(format: "%02d", (index * 7) % 60))</div></div>\n"
        index += 1
      }
    }
    return out
  }

  static func html(_ kind: String) -> String {
    if kind == "chat" {
      return """
      <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>Flit Scroll Synthetic</title>
      <style>
      html{background:#fff;scroll-behavior:auto}
      body{margin:0;background:#fff;color:#222;font:17px/27px -apple-system,"PingFang SC","Helvetica Neue",sans-serif}
      main{max-width:720px;margin:0 auto;padding:40px 0 120px}
      .day{text-align:center;color:#8a8a8a;font-size:13px;margin:0 0 24px}
      .msg{display:flex;flex-direction:column;max-width:80%;margin:0 0 18px}
      .msg.right{margin-left:auto;align-items:flex-end}
      .name{font-size:13px;color:#8a8a8a;margin:0 0 4px}
      .bubble{background:#f3f4f6;border-radius:16px;padding:9px 14px}
      .right .bubble{background:#dceaff}
      .time{font-size:12px;color:#a3a3a3;margin-top:4px}
      .k{font:13px/1 "Helvetica Neue",sans-serif;color:#888;margin-left:.5em}
      </style></head><body><main>\(chat())</main></body></html>
      """
    }
    let gap = kind == "gap" ? "p{margin:0 0 170px}h2{margin:220px 0 80px}ul{margin:0 0 170px}" : ""
    let thin = kind == "thin"
      ? "::-webkit-scrollbar{width:6px}::-webkit-scrollbar-thumb{background:#c4c4c4;border-radius:3px}"
        + "::-webkit-scrollbar-track{background:transparent}" : ""
    let wide = kind == "wide"
      ? "::-webkit-scrollbar{width:15px}::-webkit-scrollbar-thumb{background:#9a9a9a;border:3px solid #f1f1f1}"
        + "::-webkit-scrollbar-track{background:#f1f1f1}" : ""
    let nested = kind == "nested" ? "article{height:560px;overflow-y:auto;border:1px solid #d0d0d0;padding:0 20px}" : ""
    let fixed = kind == "fixed"
      ? ".bar{position:sticky;top:0;height:46px;margin:0 -20px 30px;background:#eef1f5;"
        + "display:flex;align-items:center;padding:0 20px;color:#333}" : ""
    // A band that never stops changing, before every paragraph.
    let animated = kind == "animated"
      ? ".live{display:block;height:8px;margin:0 0 30px;background:linear-gradient(90deg,#1b7f3b,#2b6fd1,#1b7f3b);"
        + "background-size:200% 100%;animation:slide 1.1s linear infinite}"
        + "@keyframes slide{to{background-position:-200% 0}}" : ""
    let bar = kind == "fixed" ? "<div class=\"bar\">固定栏 · 本章导航（始终停在顶部）</div>" : ""
    return """
    <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>Flit Scroll Synthetic</title>
    <style>
    html{background:#fff;scroll-behavior:auto}
    body{margin:0;background:#fff;color:#222;font:17px/30px -apple-system,"PingFang SC","Helvetica Neue",sans-serif}
    main{max-width:720px;margin:0 auto;padding:40px 0 120px}
    h1{font-size:32px;line-height:48px;margin:0 0 40px;font-weight:700}
    h2{font-size:24px;line-height:36px;margin:96px 0 30px;font-weight:600}
    p{margin:0 0 40px}
    ul{margin:0 0 40px;padding-left:28px}
    li{margin:0 0 10px}
    .k{font:13px/1 "Helvetica Neue",sans-serif;color:#888;margin-left:.5em}
    \(gap)\(thin)\(wide)\(nested)\(fixed)\(animated)
    </style></head><body><main>\(bar)\(body(kind))</main></body></html>
    """
  }

  // The same article for a native text view: "#" opens a heading, "-" a bullet.
  static func plain() -> String {
    var code = 0
    var out = "# 山地气象观测手册\(mark(&code))\n\n"
    for section in 0..<9 {
      out += "# 第\(section + 1)节 · \(titles[section % titles.count])\(mark(&code))\n\n"
      for paragraph in 0..<4 {
        out += sentences[(section * 4 + paragraph) % sentences.count] + mark(&code) + "\n\n"
      }
      for item in items.prefix(3) { out += "- " + item + mark(&code) + "\n" }
      out += "\n"
    }
    return out
  }
}

// MARK: Scenarios

// `expect` is what a correct Flit does: "ok", or a fragment of the message it must show
// instead of a long image.
struct Scenario {
  let name: String
  var target = "fixture"
  var mode = "web"
  var page = "article"
  var scrollers = "system"
  var insets = (left: CGFloat(40), right: CGFloat(40), top: CGFloat(16), bottom: CGFloat(16))
  var zoom: Double = 1
  var zoomPresses = 0
  var size = CGSize(width: 1100, height: 760)
  var inner = false
  // The page is pulled back under way, as a reader's own scrolling would.
  var reverse = false
  var expect = "ok"

  static let all: [Scenario] = [
    Scenario(name: "article"),
    // Two ways a page changes on its own; both must end in a message, never in an image.
    Scenario(name: "animated", page: "animated", expect: "画面持续变化"),
    Scenario(name: "reverse", reverse: true, expect: "未找到足够重叠"),
    Scenario(name: "gap", page: "gap"),
    Scenario(name: "zoom125", zoom: 1.25),
    Scenario(name: "short", insets: (40, 40, 16, 444)),
    // Too short for this page: the blank before a section heading is wider than the overlap.
    Scenario(name: "tiny", insets: (40, 40, 16, 624), expect: "未找到足够重叠"),
    Scenario(name: "small", insets: (40, 40, 16, 344)),
    Scenario(name: "medium", insets: (40, 40, 16, 244)),
    Scenario(name: "tall", size: CGSize(width: 1100, height: 900)),
    Scenario(name: "overlay", scrollers: "overlay", insets: (40, 2, 16, 16)),
    Scenario(name: "legacy", mode: "text", scrollers: "legacy", insets: (40, 2, 16, 16), expect: "右侧没有"),
    Scenario(name: "wide", page: "wide", insets: (40, 2, 16, 16)),
    Scenario(name: "thin", page: "thin", insets: (40, 2, 16, 16)),
    Scenario(name: "fixed", page: "fixed", expect: "顶部没有"),
    Scenario(name: "nested", page: "nested", insets: (24, 24, 16, 16), inner: true),
    Scenario(name: "repeat", page: "repeat", expect: "重复"),
    Scenario(name: "text", mode: "text"),
    Scenario(name: "chrome", target: "chrome"),
    Scenario(name: "chrome-zoom110", target: "chrome", zoomPresses: 1),
    Scenario(name: "chrome-thin", target: "chrome", page: "thin", insets: (40, 2, 16, 16), expect: "右侧没有"),
    Scenario(name: "chrome-wide", target: "chrome", page: "wide", insets: (40, 2, 16, 16), expect: "右侧没有"),
    Scenario(name: "chrome-gap", target: "chrome", page: "gap"),
    Scenario(name: "chat", page: "chat"),
    Scenario(name: "chrome-chat", target: "chrome", page: "chat"),
    Scenario(name: "safari", target: "safari"),
    Scenario(name: "safari-short", target: "safari", insets: (40, 40, 16, 444)),
    Scenario(name: "safari-small", target: "safari", insets: (40, 40, 16, 616)),
    Scenario(name: "safari-chat", target: "safari", page: "chat"),
    Scenario(name: "safari-gap", target: "safari", page: "gap"),
    Scenario(name: "safari-fixed", target: "safari", page: "fixed", expect: "顶部没有"),
  ]
}

// MARK: Accessibility

func ax(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
  var value: AnyObject?
  guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
  return value
}
func axString(_ element: AXUIElement, _ attribute: String) -> String { ax(element, attribute) as? String ?? "" }
func axBool(_ element: AXUIElement, _ attribute: String) -> Bool {
  (ax(element, attribute) as? NSNumber)?.boolValue ?? false
}
func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
  ax(element, attribute).map { $0 as! AXUIElement }
}
func axFrame(_ element: AXUIElement) -> CGRect {
  var point = CGPoint.zero, size = CGSize.zero
  if let value = ax(element, kAXPositionAttribute) { AXValueGetValue(value as! AXValue, .cgPoint, &point) }
  if let value = ax(element, kAXSizeAttribute) { AXValueGetValue(value as! AXValue, .cgSize, &size) }
  return CGRect(origin: point, size: size)
}
// A size first, then the place: a window moved after it is resized keeps its place.
func axSetFrame(_ element: AXUIElement, _ frame: CGRect) throws {
  var size = frame.size, origin = frame.origin
  guard let sizeValue = AXValueCreate(.cgSize, &size), let pointValue = AXValueCreate(.cgPoint, &origin) else {
    try fail("no AX value")
  }
  guard AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue) == .success,
    AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, pointValue) == .success
  else { try fail("the window took neither the size nor the place \(frame)") }
}
func axChildren(_ element: AXUIElement) -> [AXUIElement] { ax(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func axFind(_ element: AXUIElement, role: String, named names: [String], depth: Int = 14) -> AXUIElement? {
  if axString(element, kAXRoleAttribute) == role,
    names.contains(axString(element, kAXTitleAttribute)) || names.contains(axString(element, kAXDescriptionAttribute))
  { return element }
  guard depth > 0 else { return nil }
  for child in axChildren(element) { if let found = axFind(child, role: role, named: names, depth: depth - 1) { return found } }
  return nil
}
func axAll(_ element: AXUIElement, role: String, depth: Int = 14) -> [AXUIElement] {
  var out: [AXUIElement] = axString(element, kAXRoleAttribute) == role ? [element] : []
  guard depth > 0 else { return out }
  for child in axChildren(element) { out += axAll(child, role: role, depth: depth - 1) }
  return out
}
func axFirst(_ pid: pid_t, role: String) -> AXUIElement? {
  let application = AXUIElementCreateApplication(pid)
  for window in (ax(application, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
    if let found = axAll(window, role: role).first { return found }
  }
  return nil
}

struct Hit {
  let pid: pid_t
  let role: String, title: String, description: String
  init?(_ point: CGPoint) {
    var element: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element)
      == .success, let element else { return nil }
    var owner: pid_t = 0
    AXUIElementGetPid(element, &owner)
    pid = owner
    role = axString(element, kAXRoleAttribute)
    title = axString(element, kAXTitleAttribute)
    description = axString(element, kAXDescriptionAttribute)
  }
}

// MARK: Windows and input

struct OnScreen {
  let pid: pid_t
  let id: CGWindowID
  let layer: Int
  let frame: CGRect
}
func onScreen() -> [OnScreen] {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  return list.compactMap { item in
    guard let id = item[kCGWindowNumber as String] as? UInt32,
      let pid = item[kCGWindowOwnerPID as String] as? pid_t,
      let layer = item[kCGWindowLayer as String] as? Int,
      let frame = CGRect(dictionaryRepresentation: item[kCGWindowBounds as String] as? NSDictionary ?? [:])
    else { return nil }
    return OnScreen(pid: pid, id: id, layer: layer, frame: frame)
  }
}
// Flit pins a target among normal windows only, so the Dock's and the Notification
// Center's overlays do not hide it; a click, however, must reach its own window. The
// Dock keeps a full-screen layer of its own on screen (desktop widgets) that takes no
// input away from the windows above the desktop, so it is passed over everywhere.
func takesInput(_ window: OnScreen) -> Bool {
  guard window.layer != 0 else { return true }
  let owner = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier ?? ""
  return !["com.apple.dock", "com.apple.notificationcenterui", "com.apple.WindowManager"].contains(owner)
}
func topmost(at point: CGPoint, layers: Set<Int>? = nil) -> OnScreen? {
  onScreen().first { $0.frame.contains(point) && (layers?.contains($0.layer) ?? true) && takesInput($0) }
}

let savedMouse = CGEvent(source: nil)?.location ?? .zero
var lastMouse: CGPoint?

// Seconds since a keyboard or a pointer last reported. Posted events count as input as well,
// so what tells outside input apart is the moment this harness or Flit's test session last
// posted one: a report more recent than that is somebody else's, and the run stops.
func hidIdle() -> TimeInterval? {
  let system = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
  guard system != 0 else { return nil }
  defer { IOObjectRelease(system) }
  guard let value = IORegistryEntryCreateCFProperty(system, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
    .takeRetainedValue() as? NSNumber
  else { return nil }
  return value.doubleValue / 1e9
}
var lastOwnEvent = Date.now
var outsideInput = false
func watchInput() {
  guard let idle = hidIdle() else { return }
  if idle < Date.now.timeIntervalSince(lastOwnEvent) - 0.1 { outsideInput = true }
}

func modifiers() -> UInt64 {
  let held: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn, .maskAlphaShift]
  return CGEventSource.flagsState(.hidSystemState).rawValue & held.rawValue
}
func mouse() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }
func post(_ type: CGEventType, _ point: CGPoint) throws {
  guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
  else { try fail("cannot create a mouse event") }
  event.post(tap: .cghidEventTap)
  lastMouse = point
  lastOwnEvent = Date.now
}

struct Guard {
  let pid: pid_t
  let window: CGWindowID
  let names: [String]
  init(pid: pid_t, window: CGWindowID, names: [String] = []) {
    self.pid = pid
    self.window = window
    self.names = names
  }
  // A control is verified through its own accessibility frame: AppKit's position-based
  // hit test stops at the window for views that do not take part in accessibility.
  func check(_ point: CGPoint, _ what: String, control: AXUIElement? = nil) throws {
    if outsideInput { try fail("stopped: outside input before \(what)") }
    if modifiers() != 0 { try fail("stopped: a modifier key is held before \(what)") }
    if let lastMouse, hypot(lastMouse.x - mouse().x, lastMouse.y - mouse().y) > 2 {
      try fail("stopped: the pointer moved elsewhere before \(what)")
    }
    guard let top = topmost(at: point) else { try fail("stopped: no window under \(what)") }
    let owner = NSRunningApplication(processIdentifier: top.pid)?.localizedName ?? "?"
    if top.id != window {
      try fail("stopped: \(what) is covered by window \(top.id) layer \(top.layer) \(top.frame) of \(owner) pid \(top.pid)")
    }
    if let control {
      var owner: pid_t = 0
      AXUIElementGetPid(control, &owner)
      let frame = axFrame(control)
      guard owner == pid, frame.contains(point) else {
        try fail("stopped: \(what) is not on '\(axString(control, kAXTitleAttribute))' \(frame) of pid \(owner)")
      }
      if !names.isEmpty, !names.contains(axString(control, kAXTitleAttribute)), !names.contains(axString(control, kAXDescriptionAttribute)) {
        try fail("stopped: \(what) is '\(axString(control, kAXTitleAttribute))', not \(names)")
      }
      return
    }
    let hit = Hit(point)
    guard let hit, hit.pid == pid else { try fail("stopped: \(what) reaches pid \(hit?.pid ?? -1) \(hit?.role ?? "-")") }
  }
  func click(_ point: CGPoint, _ what: String, control: AXUIElement? = nil) throws {
    try check(point, what, control: control)
    CGWarpMouseCursorPosition(point)
    usleep(80_000)
    try post(.leftMouseDown, point)
    usleep(50_000)
    try post(.leftMouseUp, point)
  }
  func drag(_ from: CGPoint, _ to: CGPoint, _ what: String) throws {
    try check(from, what)
    CGWarpMouseCursorPosition(from)
    usleep(80_000)
    try post(.leftMouseDown, from)
    for step in 1...12 {
      usleep(16_000)
      let x = from.x + (to.x - from.x) * CGFloat(step) / 12
      let y = from.y + (to.y - from.y) * CGFloat(step) / 12
      try post(.leftMouseDragged, CGPoint(x: x, y: y))
    }
    usleep(80_000)
    try post(.leftMouseUp, to)
    // Posted events carry their own location; bring the real pointer to the same place.
    CGWarpMouseCursorPosition(to)
  }
}

// `input` while Flit's test session is posting wheel events of its own.
func wait(_ seconds: TimeInterval, input: Bool = false, _ condition: () -> Bool) async -> Bool {
  let deadline = Date.now.addingTimeInterval(seconds)
  while Date.now < deadline {
    if condition() { return true }
    if input { lastOwnEvent = Date.now } else { watchInput() }
    if outsideInput { return false }
    try? await Task.sleep(for: .milliseconds(100))
  }
  return condition()
}

// MARK: Capture and pixels

struct Raster {
  let width: Int
  var height: Int
  var bytes: [UInt8]
  init(_ image: CGImage) {
    width = image.width
    height = image.height
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    bytes = [UInt8](UnsafeRawBufferPointer(start: context.data!, count: width * height * 4))
  }
  init(width: Int, height: Int, fill: UInt8 = 255) {
    self.width = width
    self.height = height
    bytes = [UInt8](repeating: fill, count: width * height * 4)
  }
  var image: CGImage {
    CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }
  func png() -> Data { NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])! }
}

@MainActor func capture(window: CGWindowID, rect: CGRect) async throws -> CGImage {
  // The shareable content list can trail a window that has just appeared.
  var target: SCWindow?
  var display: SCDisplay?
  for _ in 0..<30 {
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    display = content.displays.first { $0.frame.contains(rect) }
    target = content.windows.first { $0.windowID == window }
    if target != nil, display != nil { break }
    try await Task.sleep(for: .milliseconds(100))
  }
  guard let display, let target,
    let screen = NSScreen.screens.first(where: {
      ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) == display.displayID
    })
  else {
    let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    let mine = (content?.windows ?? []).filter { $0.owningApplication?.applicationName.contains("Flit") == true }
      .map { "\($0.windowID) \($0.owningApplication?.applicationName ?? "") \($0.frame) onscreen=\($0.isOnScreen)" }
    try fail("target window \(window) is not capturable: display=\(display?.frame ?? .zero) target=\(target?.frame ?? .zero) rect=\(rect) sc=\(mine) screens=\(NSScreen.screens.map { "\($0.frame)" })")
  }
  let filter = SCContentFilter(display: display, including: [target])
  let config = SCStreamConfiguration()
  config.showsCursor = false
  config.sourceRect = CGRect(x: rect.minX - display.frame.minX, y: rect.minY - display.frame.minY,
    width: rect.width, height: rect.height)
  let scale = screen.backingScaleFactor
  config.width = Int(rect.width * scale)
  config.height = Int(rect.height * scale)
  return try await withCheckedThrowingContinuation { continuation in
    SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
      if let image { continuation.resume(returning: image) }
      else { continuation.resume(throwing: error ?? HarnessFailure(description: "capture failed")) }
    }
  }
}

struct Difference {
  let rows: Int
  let mismatched: Int
  let first: Int?
  let maxDelta: Int
}
func compare(_ actual: Raster, _ expected: Raster) -> Difference {
  var mismatched = 0, first: Int?, maxDelta = 0
  let columns = min(actual.width, expected.width)
  for row in 0..<min(actual.height, expected.height) {
    var bad = false
    let a = row * actual.width * 4, b = row * expected.width * 4
    for x in stride(from: 0, to: columns * 4, by: 4) {
      var delta = 0
      for channel in 0..<3 {
        delta = max(delta, abs(Int(actual.bytes[a + x + channel]) - Int(expected.bytes[b + x + channel])))
      }
      if delta > max(2, renderingNoise) { bad = true; maxDelta = max(maxDelta, delta) }
    }
    if bad { mismatched += 1; if first == nil { first = row } }
  }
  return Difference(rows: min(actual.height, expected.height), mismatched: mismatched, first: first, maxDelta: maxDelta)
}

// Side by side strips of the result and the reference: the head, the tail and the joins
// between eighths of the result, with the result on the left and the reference on the right.
func strips(actual: Raster, expected: Raster, folder: URL, name: String) throws {
  let marks = [0, actual.height / 8, actual.height / 4, actual.height * 3 / 8, actual.height / 2,
    actual.height * 5 / 8, actual.height * 3 / 4, actual.height * 7 / 8, max(0, actual.height - 240)]
  for (index, start) in marks.enumerated() where start < actual.height {
    let top = max(0, min(start - 120, actual.height - 240)), length = min(240, actual.height - top)
    var out = Raster(width: actual.width * 2 + 8, height: length, fill: 255)
    for row in 0..<length {
      for x in 0..<(actual.width * 4) {
        let from = (top + row) * actual.width * 4 + x
        out.bytes[row * out.width * 4 + x] = actual.bytes[from]
        if top + row < expected.height {
          let reference = (top + row) * expected.width * 4 + x
          let target = row * out.width * 4 + (actual.width + 8) * 4 + x
          out.bytes[target] = expected.bytes[reference]
        }
      }
    }
    try out.png().write(to: folder.appending(path: String(format: "%@-%d-%05d.png", name, index, top)))
  }
}

// MARK: Pages over loopback

// Serves the synthetic pages to WebKit and Chrome on 127.0.0.1 only, so no browser is
// pointed at a file or at the network.
final class PageServer {
  let port: UInt16
  private let root: URL
  private let source: DispatchSourceRead

  init(root: URL) throws {
    self.root = root
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { try fail("no socket") }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard bound == 0, listen(fd, 16) == 0 else { try fail("cannot listen on 127.0.0.1") }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    port = UInt16(bigEndian: address.sin_port)
    source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
    source.setEventHandler { [weak self] in
      let client = accept(fd, nil, nil)
      guard client >= 0, let self else { return }
      DispatchQueue.global().async { self.serve(client) }
    }
    source.resume()
  }

  private func serve(_ client: Int32) {
    defer { close(client) }
    var request = [UInt8]()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while !request.contains(13), request.count < 16_384 {
      let count = read(client, &buffer, buffer.count)
      guard count > 0 else { return }
      request += buffer[0..<count]
    }
    let head = String(decoding: request, as: UTF8.self)
    let path = head.split(separator: " ").dropFirst().first.map { String($0) } ?? "/"
    let name = path.split(separator: "?").first.map(String.init) ?? ""
    let file = root.appending(path: name.hasPrefix("/") ? String(name.dropFirst()) : name).standardizedFileURL
    guard file.path.hasPrefix(root.standardizedFileURL.path),
      let data = try? FileHandle(forReadingFrom: file).readToEnd()
    else {
      _ = "HTTP/1.0 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8CString.withUnsafeBufferPointer { send(client, $0.baseAddress, $0.count - 1, 0) }
      return
    }
    let type = file.pathExtension == "html" ? "text/html; charset=utf-8" : "application/octet-stream"
    let header = "HTTP/1.0 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\n\r\n"
    var out = Data(header.utf8)
    out += data
    out.withUnsafeBytes { raw in
      var offset = 0
      while offset < raw.count {
        let sent = send(client, raw.baseAddress!.advanced(by: offset), raw.count - offset, 0)
        guard sent > 0 else { return }
        offset += sent
      }
    }
  }

  func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)/\(path)")! }
}

// MARK: Targets

// Distances are points on screen. Web targets also report the page zoom, which turns
// page pixels into points.
struct PageGeometry: Decodable {
  var y: Double
  var doc: Double
  var h: Double
  var zoom: Double?
  var dpr: Double?
}
struct Geometry {
  var offset: Double
  var document: Double
  var viewport: Double
  var zoom: Double
}

@MainActor protocol Target {
  var pid: pid_t { get }
  var window: CGWindowID { get }
  var content: CGRect { get }
  // Offsets are whole page pixels, so every position is exact at any zoom.
  func scrollTo(_ page: Double) async throws
  func geometry() async throws -> Geometry
  func front() async throws
  func close() async
}

func launch(_ executable: String, _ arguments: [String], _ environment: [String: String], log: URL? = nil) throws -> Process {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  var env = ProcessInfo.processInfo.environment
  for (key, value) in environment { env[key] = value }
  process.environment = env
  process.standardOutput = FileHandle.nullDevice
  if let log, FileManager.default.createFile(atPath: log.path, contents: nil),
    let handle = try? FileHandle(forWritingTo: log) {
    process.standardError = handle
  } else { process.standardError = FileHandle.nullDevice }
  try process.run()
  return process
}

@MainActor func waitForWindow(_ pid: pid_t) async throws -> CGWindowID {
  var id: CGWindowID?
  await wait(25) {
    id = onScreen().filter { $0.pid == pid && $0.layer == 0 }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }?.id
    return id != nil
  }
  guard let id else { try fail("pid \(pid) showed no window") }
  return id
}
// The scroll view's rectangle on screen. A web area reports the height of the whole
// document, so its viewport ends at the bottom of the window's content view instead.
// With an element, the area is looked for inside that window alone; Safari has windows of
// its user's beside the one under test.
@MainActor func waitForArea(_ pid: pid_t, role: String, window: CGWindowID, element: AXUIElement? = nil) async throws -> CGRect {
  var frame: CGRect?
  await wait(15) {
    frame = (element.map { axAll($0, role: role).first } ?? axFirst(pid, role: role)).map { axFrame($0) }
    return (frame?.width ?? 0) > 100
  }
  guard let frame else { try fail("no \(role) in pid \(pid)") }
  guard role == "AXWebArea", let bottom = onScreen().first(where: { $0.id == window })?.frame.maxY else { return frame }
  return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(100, bottom - frame.minY))
}

// The disposable fixture: a WKWebView or a native text view at an exact rectangle.
@MainActor final class FixtureTarget: Target {
  let process: Process
  let pid: pid_t
  let window: CGWindowID
  let commands: URL
  let role: String
  private(set) var content: CGRect
  private let inner: Bool

  init(app: String, mode: String, source: URL, size: CGSize, scrollers: String, zoom: Double, inner: Bool,
    folder: URL
  ) async throws {
    role = mode == "web" ? "AXWebArea" : "AXScrollArea"
    self.inner = inner
    commands = folder.appending(path: "commands")
    try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
    process = try launch("\(app)/Contents/MacOS/FlitScrollFixture", [mode, mode == "text" ? source.path : source.absoluteString], [
      "FLIT_FIXTURE_RECT": "60,\(Int(NSScreen.screens.first!.frame.height - size.height - 120)),\(Int(size.width)),\(Int(size.height))",
      "FLIT_FIXTURE_SCROLLERS": scrollers, "FLIT_FIXTURE_COMMANDS": commands.path,
    ], log: folder.appending(path: "fixture.log"))
    pid = process.processIdentifier
    content = .zero
    window = try await waitForWindow(pid)
    var ready = false
    for _ in 0..<10 {
      if (try? await command("front", 1.5)) == "1" { ready = true; break }
    }
    guard ready else { try fail("fixture did not answer") }
    content = try await waitForArea(pid, role: role, window: window)
    if zoom != 1 { _ = try await command("zoom \(zoom)") }
  }
  func command(_ text: String, _ timeout: TimeInterval = 10) async throws -> String {
    let reply = commands.appending(path: "reply")
    try? FileManager.default.removeItem(at: reply)
    try text.write(to: commands.appending(path: "cmd"), atomically: true, encoding: .utf8)
    for _ in 0..<Int(timeout * 20) {
      if let value = try? String(contentsOf: reply, encoding: .utf8) { return value }
      try await Task.sleep(for: .milliseconds(50))
    }
    try fail("fixture did not answer \(text)")
  }
  func scrollTo(_ page: Double) async throws {
    _ = try await command("scroll \(Int(page))\(inner ? " inner" : "")")
    // A panel at its end hands scrolling to the page around it; bring both back.
    if inner, page == 0 { _ = try await command("scroll 0") }
  }
  func geometry() async throws -> Geometry {
    let page = try JSONDecoder().decode(PageGeometry.self,
      from: Data(try await command("geometry\(inner ? " inner" : "")").utf8))
    let zoom = page.zoom ?? 1
    content = try await waitForArea(pid, role: role, window: window)
    return Geometry(offset: page.y * zoom, document: page.doc * zoom, viewport: page.h * zoom, zoom: zoom)
  }
  // The inner panel's box in page pixels, from the top left of the content view.
  func innerBox() async throws -> CGRect {
    let data = try await command(
      "eval JSON.stringify(document.querySelector('article').getBoundingClientRect().toJSON())")
    let object = try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Double] ?? [:]
    return CGRect(x: object["left"] ?? 0, y: object["top"] ?? 0, width: object["width"] ?? 0, height: object["height"] ?? 0)
  }
  func front() async throws { _ = try await command("front") }
  func close() async { process.terminate() }
}

// A second Chrome with a disposable profile, placed and read through its DevTools port.
@MainActor final class ChromeTarget: Target {
  let process: Process
  let pid: pid_t
  let window: CGWindowID
  let profile: URL
  private(set) var content: CGRect
  private var socket: URLSessionWebSocketTask?
  private var identifier = 0
  private var pending: [Int: CheckedContinuation<Any, Error>] = [:]
  private var buffer = Data()

  init(app: String, source: URL, size: CGSize, zoomPresses: Int) async throws {
    profile = FileManager.default.temporaryDirectory.appending(path: "FlitScrollChrome." + UUID().uuidString)
    process = try launch("\(app)/Contents/MacOS/Google Chrome", [
      "--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check", "--disable-sync",
      "--disable-background-networking", "--remote-debugging-port=0", "--window-position=60,120",
      "--window-size=\(Int(size.width)),\(Int(size.height + 90))", source.absoluteString,
    ], [:])
    pid = process.processIdentifier
    content = .zero
    window = try await waitForWindow(pid)
    let port = profile.appending(path: "DevToolsActivePort")
    for _ in 0..<150 {
      if let text = try? String(contentsOf: port, encoding: .utf8),
        let number = Int(text.split(separator: "\n").first ?? ""),
        let data = try? Data(contentsOf: URL(string: "http://127.0.0.1:\(number)/json/list")!),
        let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
        let page = list.first(where: { ($0["type"] as? String) == "page" }),
        let address = page["webSocketDebuggerUrl"] as? String, let url = URL(string: address)
      {
        let session = URLSession(configuration: .ephemeral)
        socket = session.webSocketTask(with: url)
        socket?.resume()
        receive()
        break
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    guard socket != nil else { try fail("Chrome did not open a DevTools port") }
    // Chromium builds its web accessibility tree only once something asks for it.
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetAttributeValue(application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    content = try await waitForArea(pid, role: "AXWebArea", window: window)
    for _ in 0..<zoomPresses { try await zoomIn() }
  }
  private func receive() {
    socket?.receive { [weak self] result in
      guard let self, case .success(let message) = result else { return }
      Task { @MainActor in
        switch message {
        case .data(let data): self.buffer += data
        case .string(let text): self.buffer += Data(text.utf8)
        @unknown default: break
        }
        if let object = try? JSONSerialization.jsonObject(with: self.buffer) as? [String: Any],
          let id = object["id"] as? Int, let continuation = self.pending.removeValue(forKey: id)
        {
          self.buffer = Data()
          if let error = object["error"] as? [String: Any] { continuation.resume(throwing: HarnessFailure(description: "Chrome \(error)")) }
          else { continuation.resume(returning: object["result"] ?? [:]) }
        }
        self.receive()
      }
    }
  }
  private func call(_ method: String, _ params: [String: Any]) async throws -> Any {
    guard let socket else { try fail("no DevTools socket") }
    identifier += 1
    let id = identifier
    return try await withCheckedThrowingContinuation { continuation in
      pending[id] = continuation
      let message: [String: Any] = ["id": id, "method": method, "params": params]
      let text = String(decoding: try! JSONSerialization.data(withJSONObject: message), as: UTF8.self)
      socket.send(.string(text)) { error in
        if let error { Task { @MainActor in if let c = self.pending.removeValue(forKey: id) { c.resume(throwing: error) } } }
      }
    }
  }
  private func evaluate(_ expression: String) async throws -> Any {
    let result = try await call("Runtime.evaluate", ["expression": expression, "returnByValue": true])
    return (result as? [String: Any])?["result"] ?? [:]
  }
  func scrollTo(_ page: Double) async throws { _ = try await evaluate("window.scrollTo(0,\(Int(page))); 1") }
  func geometry() async throws -> Geometry {
    let result = try await evaluate(
      "JSON.stringify({y: window.scrollY, doc: document.documentElement.scrollHeight, h: innerHeight, dpr: devicePixelRatio})")
    guard let text = (result as? [String: Any])?["value"] as? String,
      let page = try? JSONDecoder().decode(PageGeometry.self, from: Data(text.utf8)),
      let dpr = page.dpr
    else { try fail("Chrome geometry \(result)") }
    content = try await waitForArea(pid, role: "AXWebArea", window: window)
    return Geometry(offset: page.y * dpr / 2, document: page.doc * dpr / 2, viewport: page.h * dpr / 2, zoom: dpr / 2)
  }
  private func zoomIn() async throws {
    let application = AXUIElementCreateApplication(pid)
    for menu in axElement(application, kAXMenuBarAttribute).map({ axChildren($0) }) ?? [] {
      let items = axChildren(menu) + axChildren(menu).flatMap { axChildren($0) }
      for item in items where ["放大", "Zoom In"].contains(axString(item, kAXTitleAttribute)) {
        AXUIElementPerformAction(item, kAXPressAction as CFString)
        try await Task.sleep(for: .milliseconds(900))
        return
      }
    }
    try fail("Chrome has no Zoom In menu item")
  }
  func front() async throws {
    NSRunningApplication(processIdentifier: pid)?.activate()
    try await Task.sleep(for: .milliseconds(400))
  }
  func close() async {
    _ = try? await call("Browser.close", [:])
    try? await Task.sleep(for: .seconds(2))
    if process.isRunning { process.terminate() }
    try? FileManager.default.removeItem(at: profile)
  }
}

// LaunchServices brings a running app forward the way the Dock does. A request from this
// process alone is refused while another app is in front. Safari has the private window
// by the time this is used, so nothing is reopened.
@MainActor func safariFrontmost(_ pid: pid_t) async -> Bool {
  guard NSWorkspace.shared.frontmostApplication?.processIdentifier != pid else { return true }
  guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").contains(where: { $0.processIdentifier == pid })
  else { return false }
  let open = Process()
  open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
  open.arguments = ["-b", "com.apple.Safari"]
  do {
    try open.run()
    open.waitUntilExit()
  } catch { return false }
  return await wait(6) { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
}

// The running Safari, in one private window that leaves no history. Safari offers no
// script channel here, so the page is moved by wheel events of known size from the top
// and the reference tiles are placed by their own rows.
@MainActor final class SafariTarget: Target {
  let pid: pid_t
  let window: CGWindowID
  private(set) var content: CGRect
  private var offset: Double = 0
  private var centre: CGPoint = .zero
  // The page as first shown, at its top: the band watched for the page coming back to rest there.
  private var home: CGRect = .zero
  private let application: AXUIElement
  private let element: AXUIElement
  private let earlier: NSRunningApplication?

  init(url: URL) async throws {
    // Safari is used as it runs; launching it would restore the user's own windows.
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first else {
      try fail("Safari is not running, so it is not driven")
    }
    earlier = NSWorkspace.shared.frontmostApplication
    let pid = app.processIdentifier
    let application = AXUIElementCreateApplication(pid)
    let known = Set(onScreen().filter { $0.pid == pid }.map { $0.id })
    // The menu item is pressed through accessibility alone, and Safari brings its new window
    // forward itself; only a refusal is followed by asking for the front first.
    guard let menu = axElement(application, kAXMenuBarAttribute),
      let file = axChildren(menu).first(where: { ["文件", "File"].contains(axString($0, kAXTitleAttribute)) }),
      let item = (axChildren(file) + axChildren(file).flatMap { axChildren($0) })
        .first(where: { ["新建无痕浏览窗口", "New Private Window"].contains(axString($0, kAXTitleAttribute)) })
    else { try fail("Safari has no New Private Window menu item") }
    var status = AXUIElementPerformAction(item, kAXPressAction as CFString)
    if status != .success {
      AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
      app.activate()
      _ = await wait(4, { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid })
      status = AXUIElementPerformAction(item, kAXPressAction as CFString)
    }
    guard status == .success else { try fail("Safari refused the menu (\(status.rawValue))") }
    var fresh: OnScreen?
    guard await wait(6, { fresh = onScreen().first { $0.pid == pid && $0.layer == 0 && !known.contains($0.id) }; return fresh != nil }),
      let fresh
    else { try fail("Safari opened no private window") }
    window = fresh.id
    self.pid = pid
    self.application = application
    let element = axFirstWindow(pid: pid, frame: fresh.frame) ?? application
    self.element = element
    try axSetFrame(element, CGRect(x: 60, y: 80, width: 1100, height: 900))
    try await Task.sleep(for: .milliseconds(500))
    // The private window in front, as a user who opened it would have it.
    AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    guard await safariFrontmost(pid) else { try fail("Safari did not come to the front") }
    // The address field takes the page through accessibility alone.
    var field: AXUIElement?
    for _ in 0..<40 where field == nil {
      // Safari's field is a plain text field named after the smart search field.
      field = axAll(element, role: "AXTextField").first { field in
        let description = axString(field, kAXDescriptionAttribute)
        return ["智能搜索栏", "Smart Search", "地址", "Address"].contains { description.contains($0) }
          || axString(field, kAXSubroleAttribute) == "AXSearchField"
      } ?? axAll(element, role: "AXComboBox").first
      if field == nil { try await Task.sleep(for: .milliseconds(100)) }
    }
    guard let field, AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, url.absoluteString as CFString) == .success,
      AXUIElementPerformAction(field, kAXConfirmAction as CFString) == .success
    else { try fail("Safari's address field did not take the page") }
    guard await wait(12, { axString(element, kAXTitleAttribute).contains("Flit Scroll Synthetic") }) else {
      try fail("the page did not open in the private window")
    }
    content = try await waitForArea(pid, role: "AXWebArea", window: window, element: element)
    centre = CGPoint(x: content.midX, y: content.midY)
    home = CGRect(x: content.minX + 20, y: content.minY + content.height / 4, width: content.width - 40, height: content.height / 2)
  }

  private func wheel(_ points: Double) async throws {
    watchInput()
    guard !outsideInput else { try fail("stopped: outside input before a wheel event") }
    // A posted event carries its own place; the pointer goes there too, as it would for Flit.
    if hypot(mouse().x - centre.x, mouse().y - centre.y) > 1 {
      CGWarpMouseCursorPosition(centre)
      lastOwnEvent = Date.now
      try await Task.sleep(for: .milliseconds(60))
    }
    // This harness moved the pointer itself: the next guard must not take it for outside input.
    lastMouse = centre
    let over = topmost(at: centre, layers: [0])
    guard over?.id == window else {
      let owner = over.map { "\($0.id) pid \($0.pid) \(NSRunningApplication(processIdentifier: $0.pid)?.localizedName ?? "?") layer \($0.layer) \($0.frame)" } ?? "none"
      try fail("Safari window \(window) is not under the wheel point \(centre): \(owner); Safari windows \(onScreen().filter { $0.pid == pid }.map { "\($0.id) \($0.frame)" })")
    }
    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(points),
      wheel2: 0, wheel3: 0) else { try fail("no wheel event") }
    event.location = centre
    event.flags = []
    event.post(tap: .cgSessionEventTap)
    lastOwnEvent = Date.now
  }

  func scrollTo(_ page: Double) async throws {
    if page == 0 {
      // Flit has scrolled the page since this harness last knew its place, so the top is
      // recognised by the page no longer moving, not by a distance. One event at a time, as Flit
      // posts them: a row of quick events moved a test page by less than their sum.
      var before = Raster(try await capture(window: window, rect: home))
      for _ in 0..<40 {
        try await wheel(400)
        try await Task.sleep(for: .milliseconds(350))
        let after = Raster(try await capture(window: window, rect: home))
        if compare(after, before).mismatched == 0 { break }
        before = after
      }
    } else if page - offset > 0.5 {
      try await wheel(offset - page)
    }
    offset = page
  }

  func geometry() async throws -> Geometry {
    content = try await waitForArea(pid, role: "AXWebArea", window: window, element: element)
    // The offset is the requested one; the reference places each tile by its rows.
    return Geometry(offset: offset, document: 1_000_000, viewport: content.height, zoom: 1)
  }

  func front() async throws {
    guard await safariFrontmost(pid) else { try fail("Safari did not come to the front") }
    try await Task.sleep(for: .milliseconds(400))
  }

  func close() async {
    for button in axChildren(element) where axString(button, kAXSubroleAttribute) == "AXCloseButton" {
      AXUIElementPerformAction(button, kAXPressAction as CFString)
    }
    _ = await wait(5) { !onScreen().contains { $0.id == self.window } }
    if let earlier, earlier.isTerminated == false { earlier.activate() }
  }
}

func axFirstWindow(pid: pid_t, frame: CGRect) -> AXUIElement? {
  let application = AXUIElementCreateApplication(pid)
  return (ax(application, kAXWindowsAttribute) as? [AXUIElement])?.first { axFrame($0) == frame }
}

// MARK: Flit session

@MainActor final class Flit {
  let process: Process
  let pid: pid_t
  let identifier: String
  let board: NSPasteboard

  init(app: String) throws {
    identifier = UUID().uuidString
    board = NSPasteboard(name: NSPasteboard.Name("Flit.Test." + identifier))
    process = try launch("\(app)/Contents/MacOS/Flit", ["--inspect-ui", "--system-only"],
      ["FLIT_INSPECTION_ID": identifier, "FLIT_TEST_BOARD": "Flit.Test." + identifier])
    pid = process.processIdentifier
    let application = AXUIElementCreateApplication(pid)
    for _ in 0..<100 {
      if ax(application, kAXWindowsAttribute) != nil { break }
      usleep(100_000)
    }
  }
  var application: AXUIElement { AXUIElementCreateApplication(pid) }
  var windows: [AXUIElement] { ax(application, kAXWindowsAttribute) as? [AXUIElement] ?? [] }

  func closeSettings() async throws {
    for window in windows where axString(window, kAXTitleAttribute).contains("设置") {
      for button in axChildren(window) where axString(button, kAXSubroleAttribute) == "AXCloseButton" {
        AXUIElementPerformAction(button, kAXPressAction as CFString)
      }
    }
    _ = await wait(5) { !self.windows.contains { axString($0, kAXTitleAttribute).contains("设置") } }
  }
  func startCapture() throws {
    guard let extras = axElement(application, kAXExtrasMenuBarAttribute),
      let item = axFind(extras, role: "AXMenuItem", named: ["截图"])
    else { try fail("no status menu in Flit") }
    guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { try fail("status menu refused") }
  }
  // The overlay, the controls and the review panel all cover a whole display; there is
  // one of them on each.
  var panels: [(element: AXUIElement, id: CGWindowID, frame: CGRect)] {
    let narrow = (NSScreen.screens.map { $0.frame.width }.min()! - 1)
    let short = (NSScreen.screens.map { $0.frame.height }.min()! - 1)
    return windows.compactMap { window in
      let frame = axFrame(window)
      guard frame.width >= narrow, frame.height >= short,
        let found = onScreen().first(where: { $0.pid == pid && $0.frame == frame })
      else { return nil }
      return (window, found.id, frame)
    }
  }
  func dialog() -> (title: String, text: String, button: AXUIElement)? {
    let sheets = panels.map { $0.element }
    for window in windows where !sheets.contains(window) {
      let texts = axAll(window, role: "AXStaticText").map { axString($0, kAXValueAttribute) }.filter { !$0.isEmpty }
      if let button = axAll(window, role: "AXButton").first(where: { ["好", "OK"].contains(axString($0, kAXTitleAttribute)) }) {
        return (axString(window, kAXTitleAttribute), texts.joined(separator: " | "), button)
      }
    }
    return nil
  }
  func exported() -> Data? { board.data(forType: .png) }
  func cancel() async {
    for panel in panels {
      for name in ["取消", "重新框选"] {
        if let button = axFind(panel.element, role: "AXButton", named: [name]) {
          AXUIElementPerformAction(button, kAXPressAction as CFString)
          break
        }
      }
    }
    _ = await wait(4) { self.panels.isEmpty && self.dialog() == nil }
  }
}

// MARK: Reference and capture

// How a frame of Safari stands on a frame of the page at its top: the row shift with the least
// mean channel difference, and how exact the overlap is there, as Flit's matcher sees it.
func shift(of frame: Raster, from base: Raster) -> (shift: Int, mean: Double, differing: Double, beyond: Double, max: Int) {
  let band = min(200, frame.height), y0 = min(20, max(0, frame.height - band))
  var best = (0, Double.infinity)
  for shift in 0...max(0, base.height - band - y0) {
    var sum = 0, n = 0
    for r in stride(from: y0, to: y0 + band, by: 4) {
      let a = (r + shift) * base.width * 4, b = r * frame.width * 4
      for x in stride(from: 0, to: frame.width * 4, by: 32) {
        for channel in 0..<3 { sum += abs(Int(base.bytes[a + x + channel]) - Int(frame.bytes[b + x + channel])); n += 1 }
      }
    }
    let mean = Double(sum) / Double(max(1, n))
    if mean < best.1 { best = (shift, mean) }
  }
  var differing = 0, beyond = 0, peak = 0, pixels = 0
  for r in 0..<frame.height where r + best.0 < base.height {
    let a = (r + best.0) * base.width * 4, b = r * frame.width * 4
    for x in stride(from: 0, to: frame.width * 4, by: 4) {
      var d = 0
      for channel in 0..<3 { d = max(d, abs(Int(base.bytes[a + x + channel]) - Int(frame.bytes[b + x + channel]))) }
      pixels += 1
      if d > 0 { differing += 1 }
      if d > 2 { beyond += 1 }
      peak = max(peak, d)
    }
  }
  return (best.0, best.1, Double(differing) / Double(max(1, pixels)), Double(beyond) / Double(max(1, pixels)), peak)
}

// How a region of the overlap at the found shift stands to Flit's matcher: the share of its
// pixels that differ in a channel, how many differ by more than three levels, and the peak.
func regionShare(_ frame: Raster, _ base: Raster, _ shift: Int, _ y0: Int, _ y1: Int, _ x0: Int, _ x1: Int) -> String {
  var differing = 0, beyond = 0, peak = 0, pixels = 0
  for r in y0..<y1 where r + shift < base.height {
    let a = (r + shift) * base.width * 4, b = r * frame.width * 4
    for x in Swift.stride(from: x0 * 4, to: x1 * 4, by: 4) {
      var d = 0
      for channel in 0..<3 { d = max(d, abs(Int(base.bytes[a + x + channel]) - Int(frame.bytes[b + x + channel]))) }
      pixels += 1
      if d > 0 { differing += 1 }
      if d > 3 { beyond += 1 }
      peak = max(peak, d)
    }
  }
  return String(format: "%.2f%% differ, %d beyond 3, peak %d", 100 * Double(differing) / Double(max(1, pixels)), beyond, peak)
}

// `safari-wheel`: how Safari answers wheel events, which no script channel reports there. One
// event each of three sizes, then three in a quick row as the reference scrolls; after each,
// the page is followed for four seconds.
@MainActor func wheelProbe(_ target: SafariTarget, selection: CGRect, folder: URL) async throws {
  let centre = CGPoint(x: selection.midX, y: selection.midY)
  func post(_ points: Double) {
    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(points), wheel2: 0, wheel3: 0)
    else { return }
    event.location = centre
    event.flags = []
    event.post(tap: .cgSessionEventTap)
    lastOwnEvent = Date.now
  }
  func frame() async throws -> Raster { Raster(try await capture(window: target.window, rect: selection)) }
  // As Flit scrolls: one event of its step after another, each frame against the one before.
  let step = min(360, selection.height * 0.4)
  try await target.scrollTo(0)
  try await Task.sleep(for: .milliseconds(1600))
  var previous = try await frame()
  try await Task.sleep(for: .milliseconds(400))
  previous = try await frame()
  for round in 0..<8 {
    post(-step)
    try await Task.sleep(for: .milliseconds(1500))
    let image = try await frame()
    let result = shift(of: image, from: previous)
    let rows = image.height - result.shift, dy = rows / 5, dx = image.width / 10
    print("step \(round) (-\(step) pt): shifted \(result.shift) px, mean \(String(format: "%.3f", result.mean)), differing \(String(format: "%.3f", result.differing)), beyond 2: \(String(format: "%.4f", result.beyond)), max \(result.max)")
    print("  whole overlap: \(regionShare(image, previous, result.shift, 0, rows, 0, image.width))")
    print("  inset: \(regionShare(image, previous, result.shift, dy, rows - dy, dx, image.width - dx))")
    print("  top band: \(regionShare(image, previous, result.shift, 0, dy, dx, image.width - dx))")
    print("  top 60 px of the selection: \(regionShare(image, previous, result.shift, 0, min(60, rows), 0, image.width))")
    print("  rows 60..160: \(regionShare(image, previous, result.shift, 60, min(160, rows), 0, image.width))")
    print("  rows 160..260: \(regionShare(image, previous, result.shift, 160, min(260, rows), 0, image.width))")
    try image.png().write(to: folder.appending(path: "walk-\(round).png"))
    previous = image
    fflush(stdout)
  }
}

// `fixture-fade`: how an overlay scroller inside the selection fades after a wheel event, as
// Flit's steps see it. Two of Flit's steps; after each, the selection is captured as often as it
// can be for two and a half seconds and every frame is written out with its moment, for the
// loop's rule of stillness to be replayed on real frames.
@MainActor func fadeProbe(_ target: FixtureTarget, selection: CGRect, folder: URL) async throws {
  let centre = CGPoint(x: selection.midX, y: selection.midY)
  func post(_ points: Double) {
    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(points), wheel2: 0, wheel3: 0)
    else { return }
    event.location = centre
    event.flags = []
    event.post(tap: .cgSessionEventTap)
    lastOwnEvent = Date.now
  }
  try await target.front()
  try await Task.sleep(for: .milliseconds(1000))
  var record = ""
  try Raster(try await capture(window: target.window, rect: selection)).png().write(to: folder.appending(path: "fade-init.png"))
  let step = min(360, selection.height * 0.4)
  for round in 0..<2 {
    post(-step)
    let started = Date.now
    for index in 0..<36 {
      let image = try await capture(window: target.window, rect: selection)
      let moment = Int(Date.now.timeIntervalSince(started) * 1000)
      try Raster(image).png().write(to: folder.appending(path: String(format: "fade\(round)-\(index).png")))
      record += "\(round) \(index) \(moment)\n"
      try await Task.sleep(for: .milliseconds(30))
    }
    fflush(stdout)
    try await Task.sleep(for: .milliseconds(800))
  }
  try record.write(to: folder.appending(path: "fade.txt"), atomically: true, encoding: .utf8)
  print("recorded \(record.split(separator: "\n").count) frames")
  fflush(stdout)
}

// Set under FLIT_SCROLL_DEBUG: the folder every reference tile is written to.
var debugFolder: URL?
// The largest difference a browser's own drawing may add to the same content at another
// scroll position: Safari shades the top of the page under its toolbar by a few levels.
// Elsewhere the same content is the same pixels, and the comparisons are exact.
var renderingNoise = 0

// The page raster grows with what the tiles show: Safari tells no document height.
@MainActor func reference(_ target: Target, selection: CGRect, delta: Double, scale: Double) async throws -> (Raster, Double) {
  var raster: Raster?
  var last = -1.0
  var placed = -1
  var end = 0.0
  for index in 0...200 {
    watchInput()
    if outsideInput { try fail("stopped: outside input while taking the reference") }
    let tile = try await target.geometry().zoom
    // Tiles overlap by 150 points so each one can be placed on the rows already known.
    let page = Double(index) * (max(40, selection.height - 150) / tile).rounded()
    try await target.scrollTo(page)
    try await Task.sleep(for: .milliseconds(1500))
    let geometry = try await target.geometry()
    var rows = Raster(try await capture(window: target.window, rect: selection))
    // A page may still be settling after it stopped, as Safari does at its end: take the
    // frame that stays.
    for _ in 0..<6 {
      try await Task.sleep(for: .milliseconds(400))
      let again = Raster(try await capture(window: target.window, rect: selection))
      if again.bytes == rows.bytes { break }
      rows = again
    }
    if let debugFolder { try rows.png().write(to: debugFolder.appending(path: String(format: "tile-%02d.png", index))) }
    // Taken out, so that the rows go into the one buffer: a copy would double the page.
    var out = raster ?? Raster(width: rows.width, height: 0, fill: 0)
    raster = nil
    var top = Int(((geometry.offset + delta) * scale).rounded())
    // The reported offset can round differently from what was painted, and a page at its
    // end moves less than asked: place each tile where its first rows continue the rows
    // the previous tile left, nearest to the asked place first. A probe that begins in a
    // blank gap would match anywhere in the gap, so it reaches past the gap.
    var probe = min(300, rows.height)
    let blank = [UInt8](repeating: 255, count: rows.width * 4)
    for row in 0..<rows.height {
      let at = row * rows.width * 4
      if memcmp(rows.bytes.withUnsafeBytes { $0.baseAddress! + at }, blank, blank.count) != 0 {
        probe = min(rows.height, max(probe, row + 300))
        break
      }
    }
    // No more of the new tile continues what the last one reached than the overlap, less
    // the few rows by which the reported offset may differ from what was painted.
    if index > 0 { probe = min(probe, max(40, rows.height - (top - placed) - 8)) }
    let noise = renderingNoise
    func equal(_ at: Int, _ count: Int) -> Bool {
      guard at >= 0, at + count <= out.height else { return false }
      for row in 0..<count {
        let a = row * rows.width * 4, b = (at + row) * out.width * 4
        if memcmp(rows.bytes.withUnsafeBytes { $0.baseAddress! + a }, out.bytes.withUnsafeBytes { $0.baseAddress! + b },
          rows.width * 4) == 0 { continue }
        guard noise > 0 else { return false }
        for i in 0..<(rows.width * 4) where rows.bytes[a + i] != out.bytes[b + i] {
          if i % 4 == 3 || abs(Int(rows.bytes[a + i]) - Int(out.bytes[b + i])) > noise { return false }
        }
      }
      return true
    }
    if index > 0 {
      let wanted = (top + probe) * out.width * 4
      let exact = top >= 0 && wanted <= out.bytes.count
        && out.bytes[(top * out.width * 4)..<wanted] == rows.bytes[0..<(probe * rows.width * 4)]
      // Where the browser's own drawing may differ slightly, the asked place is tried first.
      if !exact, !(noise > 0 && equal(top, probe)) {
        var found: Int?
        for shift in [-2, 2, -1, 1, -4, 4, -3, 3] where found == nil {
          if top + shift > placed, equal(top + shift, probe) { found = top + shift }
        }
        if found == nil {
          // The page stopped short of the asked offset: look back as far as the last tile.
          var at = top - 5
          while at > placed, !equal(at, probe) { at -= 1 }
          if at > placed { found = at }
        }
        // A page already at its end stays where the last tile left it.
        if found == nil, equal(placed, probe) { raster = out; break }
        guard let found else {
          // Where the tile does continue the page, if anywhere within a screen: to tell a
          // page that moved further than asked from one that redrew itself.
          var elsewhere: [Int] = []
          if let debugFolder, index > 0 {
            for at in max(0, placed - rows.height)...min(out.height - probe, placed + rows.height) where equal(at, probe) {
              elsewhere.append(at)
            }
          }
          try fail("reference tile \(index) does not continue the page at row \(top) (last tile at \(placed), rows \(rows.height), probe \(probe); found at \(elsewhere); content \(target.content))")
        }
        top = found
      }
    }
    let reach = top + rows.height
    if reach > out.height {
      out.bytes.append(contentsOf: [UInt8](repeating: 0, count: (reach - out.height) * out.width * 4))
      out.height = reach
    }
    for row in 0..<rows.height {
      for x in 0..<(rows.width * 4) { out.bytes[(top + row) * out.width * 4 + x] = rows.bytes[row * rows.width * 4 + x] }
    }
    raster = out
    // The last scroll position can bring the selection's bottom no further than this.
    end = Double(top + rows.height) / scale
    if top <= placed || geometry.offset <= last || geometry.offset + delta + selection.height >= geometry.document { break }
    placed = top
    last = geometry.offset
  }
  guard var raster else { try fail("no reference") }
  // What the last scroll position can bring into the selection, in points.
  let used = min(raster.height, Int((end * scale).rounded()))
  raster.bytes.removeSubrange((used * raster.width * 4)..<raster.bytes.count)
  raster.height = used
  return (raster, end)
}

// What Flit's own check sees: the windows over the selection, and the one AppKit names at
// its centre. Printed when Flit refuses the selection as not one window.
@MainActor func targetReport(_ rect: CGRect, _ point: CGPoint) -> String {
  _ = NSApplication.shared
  let over = onScreen().filter { $0.frame.intersects(rect) }.map {
    "\($0.id) pid \($0.pid) \(NSRunningApplication(processIdentifier: $0.pid)?.localizedName ?? "?") layer \($0.layer) \($0.frame)"
  }
  return "windows over the selection: \(over.joined(separator: " | ")); AppKit names \(NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)) at \(point)"
}

struct Outcome {
  var scenario: String
  var run: Int
  func record() -> [String: Any] {
    ["scenario": scenario, "run": run, "ok": ok, "reason": reason, "seconds": seconds, "width": width, "height": height,
      "expectedHeight": expectedHeight, "mismatchedRows": mismatched, "firstMismatch": firstMismatch ?? -1, "maxDelta": maxDelta]
  }
  var ok = false
  var reason = ""
  var seconds = 0.0
  var width = 0, height = 0
  var expectedHeight = 0
  var mismatched = 0
  var firstMismatch: Int?
  var maxDelta = 0
}

@MainActor func perform(_ scenario: Scenario, run: Int, flit: Flit, target: Target, page: Raster, delta: Double,
  selection: CGRect, folder: URL, scale: Double, end: Double
) async -> Outcome {
  var outcome = Outcome(scenario: scenario.name, run: run)
  let name = String(format: "%@@%d", scenario.name, run)
  do {
    try await target.scrollTo(0)
    try await Task.sleep(for: .milliseconds(1600))
    try await target.front()
    // Another window over the selection would be frozen into the overlay and refused
    // by Flit as a changed target; wait for the target to be on top or stop.
    let centre = CGPoint(x: selection.midX, y: selection.midY)
    guard await wait(12, { topmost(at: centre, layers: [0])?.id == target.window }) else {
      try fail("stopped: the target is covered at \(centre) by window \(topmost(at: centre)?.id ?? 0) of pid \(topmost(at: centre)?.pid ?? 0)")
    }
    if ProcessInfo.processInfo.environment["FLIT_SCROLL_DEBUG"] != nil {
      print("before capture: \(try await target.geometry())", terminator: "; ")
    }
    watchInput()
    guard !outsideInput else { try fail("stopped: outside input before the capture") }
    // Under FLIT_SCROLL_DEBUG, what Safari showed before Flit's first step, to compare with
    // what it shows after a step Flit refused.
    var firstFrame = target is SafariTarget && debugFolder != nil
      ? Raster(try await capture(window: target.window, rect: selection)) : nil
    try flit.startCapture()
    guard await wait(10, { !flit.panels.isEmpty }) else { try fail("no capture overlay") }
    try await Task.sleep(for: .milliseconds(600))
    // The bar follows the pointer's display and is built a moment after the overlay.
    var option: AXUIElement?
    guard await wait(6, {
      option = flit.windows.lazy.compactMap({ axFind($0, role: "AXCheckBox", named: ["滚动截图"]) }).first
      return option != nil
    }), let option
    else { try fail("no mode bar") }
    let bar = axFrame(option)
    let optionPoint = CGPoint(x: bar.midX, y: bar.midY)
    guard let overlay = flit.panels.first(where: { $0.frame.contains(optionPoint) }) else {
      try fail("no overlay under the mode bar")
    }
    try Guard(pid: flit.pid, window: overlay.id, names: ["滚动截图"]).click(optionPoint, "the 滚动截图 option", control: option)
    try await Task.sleep(for: .milliseconds(300))
    try Guard(pid: flit.pid, window: overlay.id).drag(CGPoint(x: selection.minX, y: selection.minY),
      CGPoint(x: selection.maxX, y: selection.maxY), "the body selection")
    var start: AXUIElement?
    guard await wait(5, {
      start = axFind(overlay.element, role: "AXButton", named: ["开始滚动"])
      return start.map { axBool($0, kAXEnabledAttribute) } ?? false
    }), let start
    else { try fail("no enabled 开始滚动 after the selection") }
    let frame = axFrame(start)
    let started = Date.now
    try Guard(pid: flit.pid, window: overlay.id, names: ["开始滚动"]).click(CGPoint(x: frame.midX, y: frame.midY), "开始滚动",
      control: start)
    if scenario.reverse, let fixture = target as? FixtureTarget {
      // Once Flit's second step is under way, so the first has been joined, the page goes back
      // up by more than two steps: what comes next has moved down, and none of it may be appended.
      let step = min(360, selection.height * 0.4)
      var reached = false
      for _ in 0..<300 {
        if let offset = try? await fixture.geometry().offset, offset >= step * 1.5 { reached = true; break }
        try await Task.sleep(for: .milliseconds(100))
      }
      guard reached else { try fail("the page never reached Flit's second step") }
      guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 600, wheel2: 0, wheel3: 0)
      else { try fail("no wheel event") }
      event.location = centre
      event.flags = []
      event.post(tap: .cgSessionEventTap)
      lastOwnEvent = Date.now
    }
    var dialog = flit.dialog()
    var copy: AXUIElement?
    guard await wait(150, input: true, {
      dialog = flit.dialog()
      if dialog == nil { copy = flit.panels.lazy.compactMap { axFind($0.element, role: "AXButton", named: ["拷贝"]) }.first }
      return dialog != nil || copy != nil
    }) else { try fail("neither a review panel nor a message within 150 seconds") }
    outcome.seconds = Date.now.timeIntervalSince(started)
    // Flit's own wheel events carry the selection's centre and move the pointer there.
    lastMouse = nil
    if let dialog {
      outcome.reason = dialog.text.isEmpty ? dialog.title : dialog.text
      if outcome.reason.contains("单个可见窗口") { print("  \(targetReport(selection, centre))"); fflush(stdout) }
      if var first = firstFrame, let safari = target as? SafariTarget {
        let after = Raster(try await capture(window: safari.window, rect: selection))
        let result = shift(of: after, from: first)
        let rows = after.height - result.shift, dy = rows / 5, dx = after.width / 10
        print("  after the refused step: shifted \(result.shift) px, max \(result.max); whole \(regionShare(after, first, result.shift, 0, rows, 0, after.width)); inset \(regionShare(after, first, result.shift, dy, rows - dy, dx, after.width - dx)); top band \(regionShare(after, first, result.shift, 0, dy, dx, after.width - dx)); top 60 px \(regionShare(after, first, result.shift, 0, min(60, rows), 0, after.width))")
        for row in stride(from: 0, to: min(120, rows), by: 10) {
          print("    rows \(row)...\(row + 10): \(regionShare(after, first, result.shift, row, row + 10, 0, after.width))")
        }
        try first.png().write(to: debugFolder!.appending(path: "refused-before.png"))
        try after.png().write(to: debugFolder!.appending(path: "refused-after.png"))
        fflush(stdout)
        firstFrame = nil
      }
      AXUIElementPerformAction(dialog.button, kAXPressAction as CFString)
      _ = await wait(3) { flit.dialog() == nil }
      return outcome
    }
    guard let copy else { try fail("no review panel") }
    let before = flit.board.changeCount
    let button = axFrame(copy)
    let buttonPoint = CGPoint(x: button.midX, y: button.midY)
    // The review panel settles after it opens; its frames agree a moment later.
    var preview: (element: AXUIElement, id: CGWindowID, frame: CGRect)?
    guard await wait(6, {
      preview = flit.panels.first(where: { $0.frame.contains(buttonPoint) })
      return preview != nil
    }), let preview
    else { try fail("no review panel under 拷贝") }
    try Guard(pid: flit.pid, window: preview.id, names: ["拷贝"]).click(buttonPoint, "拷贝", control: copy)
    guard await wait(15, { flit.board.changeCount != before && flit.exported() != nil }) else { try fail("nothing was copied") }
    guard let data = flit.exported(), let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { try fail("copied data is not an image") }
    try data.write(to: folder.appending(path: name + ".png"))
    let actual = Raster(image)
    outcome.width = actual.width
    outcome.height = actual.height
    // The result starts at the selection's top and must reach the page's last row.
    let first = Int((delta * scale).rounded()), last = Int((end * scale).rounded())
    let beyond = max(0, actual.height - last)
    let height = last - first
    outcome.expectedHeight = height
    var expected = Raster(width: page.width, height: height)
    expected.bytes.replaceSubrange(0..<(height * page.width * 4), with: page.bytes[(first * page.width * 4)..<(last * page.width * 4)])
    let difference = compare(actual, expected)
    outcome.mismatched = difference.mismatched
    outcome.firstMismatch = difference.first
    outcome.maxDelta = difference.maxDelta
    try expected.png().write(to: folder.appending(path: name + "-expected.png"))
    try strips(actual: actual, expected: expected, folder: folder, name: name)
    // An inner panel hands the rest of its scrolling to the page around it.
    outcome.ok = difference.mismatched == 0 && (actual.height == height || (scenario.inner && actual.height > height))
    if !outcome.ok {
      outcome.reason = difference.mismatched > 0
        ? "\(difference.mismatched) of \(difference.rows) rows differ, first at \(difference.first ?? -1), max delta \(difference.maxDelta)"
        : "result \(actual.height) px, expected \(height) px"
    } else if beyond > 0 {
      outcome.reason = "\(height) px of the panel, then \(beyond) px of the page around it"
    }
    return outcome
  } catch {
    outcome.reason = (error as? HarnessFailure)?.description ?? "\(error)"
    if outsideInput, !outcome.reason.hasPrefix("stopped: outside input") { outcome.reason = "stopped: outside input (\(outcome.reason))" }
    return outcome
  }
}

// MARK: Entry

@main struct Harness {
  @MainActor static func main() async {
    var options: [String: String] = [:]
    var names: [String] = []
    var arguments = Array(CommandLine.arguments.dropFirst())
    while !arguments.isEmpty {
      let argument = arguments.removeFirst()
      if argument == "--resume" { options["--resume"] = "1"; continue }
      if argument.hasPrefix("--") { options[argument] = arguments.isEmpty ? "" : arguments.removeFirst() }
      else { names.append(argument) }
    }
    guard let app = options["--app"], let out = options["--out"] else {
      print("usage: ScrollHarness --app <Flit.app> --out <dir> --fixture <FlitScrollFixture.app> [--chrome <app>] [--runs 3] [scenario ...]")
      exit(2)
    }
    let folder = URL(fileURLWithPath: out)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let runs = Int(options["--runs"] ?? "3") ?? 3
    var outcomes: [Outcome] = []
    // With --resume, the runs an earlier attempt of a scenario finished are kept.
    var earlierOutcomes: [[String: Any]] = []
    var flit: Flit?
    var target: Target?
    var earlier: NSRunningApplication?
    var status = 0
    do {
      earlier = NSWorkspace.shared.frontmostApplication
      if ProcessInfo.processInfo.environment["FLIT_SCROLL_DEBUG"] != nil { debugFolder = folder }
      lastOwnEvent = Date.now
      print("screens \(NSScreen.screens.map { "\($0.frame) x\($0.backingScaleFactor)" }); keyboard and pointer idle for \(Int(hidIdle() ?? 0)) s")
      fflush(stdout)
      let server = try PageServer(root: folder)
      if names == ["fixture-fade"] {
        let pages = folder.appending(path: "fixture-fade")
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        try Page.html("article").write(to: pages.appending(path: "article.html"), atomically: true, encoding: .utf8)
        let target = try await FixtureTarget(app: options["--fixture"] ?? "", mode: "web", source: server.url("fixture-fade/article.html"),
          size: CGSize(width: 1100, height: 760), scrollers: "overlay", zoom: 1, inner: false, folder: pages)
        try await fadeProbe(target, selection: CGRect(x: target.content.minX + 40, y: target.content.minY + 16,
          width: target.content.width - 42, height: target.content.height - 32).integral, folder: pages)
        await target.close()
        flit = nil
        try fail("probe finished")
      }
      if names == ["safari-wheel"] {
        let pages = folder.appending(path: "safari-wheel")
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        try Page.html("article").write(to: pages.appending(path: "article.html"), atomically: true, encoding: .utf8)
        let source = server.url("safari-wheel/article.html")
        let safari = try await SafariTarget(url: source)
        let insets = (ProcessInfo.processInfo.environment["FLIT_WHEEL_INSETS"] ?? "40,40,16,16").split(separator: ",").compactMap { Double($0) }
        let left = insets.count == 4 ? insets[0] : 40, right = insets.count == 4 ? insets[1] : 40
        let top = insets.count == 4 ? insets[2] : 16, bottom = insets.count == 4 ? insets[3] : 16
        try await wheelProbe(safari, selection: CGRect(x: safari.content.minX + left, y: safari.content.minY + top,
          width: safari.content.width - left - right, height: safari.content.height - top - bottom).integral, folder: pages)
        await safari.close()
        flit = nil
        try fail("probe finished")
      }
      flit = try Flit(app: app)
      try await flit!.closeSettings()
      for scenario in Scenario.all where names.isEmpty || names.contains(scenario.name) {
        if scenario.target == "chrome", options["--chrome"] == nil { continue }
        if scenario.target == "safari", NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty {
          // Safari is used only as it runs: launching it would restore the user's own windows.
          print("scenario \(scenario.name): skipped, Safari is not running")
          continue
        }
        let pages = folder.appending(path: scenario.name)
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        let file = pages.appending(path: scenario.mode == "text" ? "article.txt" : scenario.page + ".html")
        try (scenario.mode == "text" ? Page.plain() : Page.html(scenario.page)).write(to: file, atomically: true, encoding: .utf8)
        let source = scenario.mode == "text" ? file : server.url("\(scenario.name)/\(scenario.page).html")
        print("page \(source.absoluteString)")
        print("scenario \(scenario.name): preparing the reference")
        fflush(stdout)
        if scenario.target == "safari" {
          renderingNoise = 3
          target = try await SafariTarget(url: source)
        } else if scenario.target == "chrome" {
          target = try await ChromeTarget(app: options["--chrome"] ?? "", source: source, size: scenario.size,
            zoomPresses: scenario.zoomPresses)
        } else {
          target = try await FixtureTarget(app: options["--fixture"] ?? "", mode: scenario.mode, source: source, size: scenario.size,
            scrollers: scenario.scrollers, zoom: scenario.zoom, inner: scenario.inner, folder: pages)
        }
        let scale = Double(NSScreen.screens.first!.backingScaleFactor)
        var content = target!.content
        if let fixture = target as? FixtureTarget, scenario.inner {
          let box = try await fixture.innerBox(), zoom = try await fixture.geometry().zoom
          content = CGRect(x: content.minX + box.minX * zoom, y: content.minY + box.minY * zoom,
            width: box.width * zoom, height: box.height * zoom)
        }
        let selection = CGRect(x: content.minX + scenario.insets.left, y: content.minY + scenario.insets.top,
          width: content.width - scenario.insets.left - scenario.insets.right,
          height: content.height - scenario.insets.top - scenario.insets.bottom).integral
        // The selection's top in page pixels, measured from the scroll view's top.
        let delta = Double(selection.minY - content.minY)
        var page = Raster(width: Int(selection.width * scale), height: Int(selection.height * scale))
        var end = delta + selection.height
        do {
          (page, end) = try await reference(target!, selection: selection, delta: delta, scale: scale)
        } catch {
          // A page that should be refused may have no single image to compare with.
          guard scenario.expect != "ok" else { throw error }
          print("scenario \(scenario.name): no reference, as expected for a refused page")
        }
        try page.png().write(to: pages.appending(path: "reference.png"))
        print("scenario \(scenario.name): selection \(selection), page \(page.width)x\(page.height)")
        fflush(stdout)
        var first = 1
        if options["--resume"] != nil,
          let data = try? Data(contentsOf: pages.appending(path: "summary.json")),
          let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        {
          for item in list where (item["scenario"] as? String) == scenario.name
            && !((item["reason"] as? String) ?? "").hasPrefix("stopped") {
            earlierOutcomes.append(item)
            first = max(first, (item["run"] as? Int ?? 0) + 1)
          }
        }
        if first > 1 { print("scenario \(scenario.name): runs 1...\(first - 1) were finished earlier") }
        for run in first...max(first, runs) where run <= runs {
          var outcome = await perform(scenario, run: run, flit: flit!, target: target!, page: page, delta: delta,
            selection: selection, folder: pages, scale: scale, end: end)
          // A page that must be refused passes only with the expected message.
          if scenario.expect != "ok" { outcome.ok = !outcome.ok && outcome.reason.contains(scenario.expect) }
          outcomes.append(outcome)
          print("run \(scenario.name)#\(run): \(outcome.ok ? "PASS" : "FAIL") \(outcome.reason) \(outcome.width)x\(outcome.height) in \(String(format: "%.1f", outcome.seconds))s")
        fflush(stdout)
          await flit!.cancel()
          if !flit!.panels.isEmpty || flit!.dialog() != nil {
            flit!.process.terminate()
            try await Task.sleep(for: .seconds(1))
            flit = try Flit(app: app)
            try await flit!.closeSettings()
          }
          if outcome.reason.hasPrefix("stopped:") { status = 1; break }
        }
        // This scenario's runs, finished now or by an earlier attempt.
        var records = earlierOutcomes
        for outcome in outcomes where outcome.scenario == scenario.name {
          records.append(outcome.record())
        }
        if let data = try? JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys]) {
          try? data.write(to: pages.appending(path: "summary.json"))
        }
        await target!.close()
        target = nil
        if status == 1 { break }
      }
    } catch {
      print("FAIL: \(error)")
      status = 1
    }
    await target?.close()
    if let flit, flit.process.isRunning { flit.process.terminate() }
    CGWarpMouseCursorPosition(savedMouse)
    // The desktop as it was: the pointer back, and the app that was in front.
    try? await Task.sleep(for: .milliseconds(400))
    if let earlier, earlier.isTerminated == false { earlier.activate() }
    var summary = earlierOutcomes
    for outcome in outcomes { summary.append(outcome.record()) }
    if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
      try? data.write(to: folder.appending(path: "summary.json"))
    }
    exit(Int32(status))
  }
}
