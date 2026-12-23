import ScreenCaptureKit
import SwiftUI

extension Strings {
  static let regionShot = "区域截图"
  static let scrollShot = "滚动截图"
  static let scrollHint = "框选同一窗口中的滚动内容，避开固定栏、滚动条和动画"
  static let scrollStart = "开始滚动"
  static let scrollMinimum = "请扩大到至少 64 × 96 点"
  static let scrollStop = "停止并预览"
  static let scrolling = "正在滚动…"
  static let scrollReview = "已停止或连续未检测到变化，可能已到底。请核对长图后再复制或保存。"
  static let scrollAccess = "请在系统设置 → 隐私与安全性中允许 Flit 使用辅助功能和屏幕录制。"
  static let scrollTarget = "请在单个可见窗口内框选至少 64 × 96 点的区域，保持窗口位置不变。"
  static let scrollSize = "采集尺寸发生变化。请保持窗口和显示器缩放不变后重试。"
  static let scrollUnstable = "画面持续变化。请等待加载完成，避开动画后重试。"
  static let scrollMismatch = "未找到足够重叠的内容。请增大选区高度，避开跳页和动画后重试。"
  static let scrollRepeated = "重复内容或空白过多，无法确定滚动距离。请框入有明显区别的正文。"
  static let scrollEdgeNames: [ScrollEdge: String] = [.top: "顶部", .bottom: "底部", .left: "左侧", .right: "右侧"]
  static let scrollEdges = "正文滚动了，但选区%@没有随之移动。请重新框选正文，避开固定栏和滚动条。"
  static let scrollLimit = "已超出截图大小或滚动次数限制，请缩小选区或分段截图。"
  static let scrollStill = "未检测到滚动，请确认内容可向下滚动并检查辅助功能权限。"
}

struct ScrollTarget: Equatable {
  let id: CGWindowID
  let pid: pid_t
  let frame: CGRect

  var layer: Int = 0

  static func visible(excluding controls: CGWindowID? = nil) -> [Self] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { item in
      guard let id = item[kCGWindowNumber as String] as? UInt32,
        let pid = item[kCGWindowOwnerPID as String] as? pid_t, id != controls,
        let layer = item[kCGWindowLayer as String] as? Int,
        layer == 0 || pid == getpid() || layer == Int(CGWindowLevelForKey(.floatingWindow)),
        let bounds = item[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds)
      else { return nil }
      return Self(id: id, pid: pid, frame: frame, layer: layer)
    }
  }

  static func resolve(_ rect: CGRect, in windows: [Self]) throws -> Self {
    guard let first = windows.first(where: { $0.frame.intersects(rect) }),
      first.pid != getpid(), first.layer == 0, first.frame.contains(rect) else { throw ScrollFailure.target }
    return first
  }

  func validate(_ rect: CGRect, windows: [Self], hit: @autoclosure () -> Int) throws {
    guard try Self.resolve(rect, in: windows) == self, hit() == Int(id) else {
      throw ScrollFailure.target
    }
  }

  // Preview and capture must agree on which whole display points are inside.
  static func aligned(_ selection: CGRect) -> CGRect {
    CGRect(x: ceil(selection.minX), y: ceil(selection.minY),
      width: max(0, floor(selection.maxX) - ceil(selection.minX)),
      height: max(0, floor(selection.maxY) - ceil(selection.minY)))
  }

  static func local(_ selection: CGRect, size: CGSize) throws -> CGRect {
    var rect = aligned(selection)
    rect.origin.y = size.height - rect.maxY
    guard rect.width >= 64, rect.height >= 96, CGRect(origin: .zero, size: size).contains(rect)
    else { throw ScrollFailure.target }
    return rect
  }
}

@MainActor
protocol ScrollSource: AnyObject, Sendable {
  func scroll() throws
  func snapshot() async throws -> CGImage
}

@MainActor
final class ScrollCapture: ScrollSource {
  private let target: ScrollTarget
  private let area: CGRect
  private let local: CGRect
  private let hitPoint: CGPoint
  private let size: CGSize
  private let filter: SCContentFilter

  init(screen: NSScreen, selection: CGRect, windows: [ScrollTarget]) async throws {
    guard CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess() else {
      throw ScrollFailure.permission
    }
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    try Task.checkCancellation()
    guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
      let display = content.displays.first(where: { $0.displayID == id }),
      display.frame.size == screen.frame.size else { throw ScrollFailure.target }
    local = try ScrollTarget.local(selection, size: screen.frame.size)
    area = local.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
    hitPoint = CGPoint(x: screen.frame.minX + local.midX, y: screen.frame.maxY - local.midY)
    let pinned = try ScrollTarget.resolve(area, in: windows)
    target = pinned
    guard let window = content.windows.first(where: {
      $0.windowID == pinned.id && $0.owningApplication?.processID == pinned.pid
        && $0.frame == pinned.frame
    }) else { throw ScrollFailure.target }
    filter = SCContentFilter(display: display, including: [window])
    let scale = screen.backingScaleFactor
    size = CGSize(width: local.width * scale, height: local.height * scale)
    guard size.width * size.height <= 8_000_000 else { throw ScrollFailure.limit }
  }

  private func validate() throws {
    try Task.checkCancellation()
    guard CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess() else {
      throw ScrollFailure.permission
    }
    // The controls can overlap a tall selection. Only the target window is
    // captured, and the unfiltered center hit must still reach that target.
    guard let controls = ScreenshotController.activeScrollControls else { throw ScrollFailure.target }
    try target.validate(area, windows: ScrollTarget.visible(excluding: controls),
      hit: NSWindow.windowNumber(at: hitPoint, belowWindowWithWindowNumber: 0))
  }

  func scroll() throws {
    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
      wheel1: -Int32(min(360, area.height * 0.4)), wheel2: 0, wheel3: 0)
    else { throw ScrollFailure.permission }
    event.location = CGPoint(x: area.midX, y: area.midY)
    event.flags = []
    // Direct PID posting leaves AppKit scroll events without a window. Ask WindowServer
    // to route at the selected point only after checking the topmost window there.
    try validate()
    event.post(tap: .cgSessionEventTap)
  }

  func snapshot() async throws -> CGImage {
    try validate()
    let image = try await Capture.pixels(filter, size: size, source: local)
    try validate()
    guard image.width == Int(size.width), image.height == Int(size.height)
    else { throw ScrollFailure.dimensions }
    return image
  }
}

enum ScrollLoop {
  static func run(
    snapshot: @MainActor @Sendable () async throws -> CGImage,
    scroll: @MainActor @Sendable () throws -> Bool,
    delay: Duration = .milliseconds(120)
  ) async throws -> ShotImage {
    // A frame at rest follows from the previous one, or the page has not moved. An overlay
    // scroller inside the selection is at rest too while it shows and holds, before it fades
    // some 1.3 seconds after the scroll; such a frame joins to nothing. So a frame at rest
    // that neither joins nor repeats waits for the rest of the window, and is judged at its
    // end: by then the scroller is gone and the frame joins, or a bar that stays is refused.
    // The first frame is what every other frame joins to, and waits the whole window as well.
    func stable(after previous: ScrollFrame? = nil) async throws -> ScrollFrame {
      var anchor: ScrollFrame?
      var consecutive = 0
      for attempt in 1...12 {
        try await Task.sleep(for: delay)
        let frame = try ScrollFrame(await snapshot())
        if let anchor, try frame.isStill(comparedTo: anchor) {
          consecutive += 1
        } else {
          anchor = frame
          consecutive = 1
        }
        // Old frames can arrive after posting the wheel event. Do not queue another
        // event on a short plateau, or compare only adjacent frames during a fade.
        guard consecutive >= 3, previous != nil || attempt == 12 else { continue }
        if let previous, attempt < 12 {
          if try frame.isStill(comparedTo: previous) { continue }
          if (try? frame.advance(from: previous)) == nil { continue }
        }
        return frame
      }
      throw ScrollFailure.unstable
    }
    var stitch = try ScrollStitch(await stable())
    var repeats = 0
    for _ in 0..<100 {
      try Task.checkCancellation()
      guard try await scroll() else { return try stitch.result() }
      try await Task.sleep(for: delay)
      if try stitch.append(await stable(after: stitch.previous)) {
        repeats = 0
      } else {
        repeats += 1
        if repeats == 3 { return try stitch.result() }
      }
    }
    throw ScrollFailure.limit
  }
}
