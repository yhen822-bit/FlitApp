import ScreenCaptureKit
import SwiftUI

extension Strings {
  static let regionShot = "区域截图"
  static let scrollShot = "滚动截图"
  static let scrollHint = "框选同一窗口中的滚动内容，避开固定栏、滚动条和动画"
  static let scrollStart = "开始滚动"
  static let scrollStop = "停止并预览"
  static let scrolling = "正在滚动…"
  static let scrollReview = "已停止或连续未检测到变化，可能已到底。请核对长图后再复制或保存。"
  static let scrollAccess = "请在系统设置 → 隐私与安全性中允许 Flit 使用辅助功能和屏幕录制。"
  static let scrollTarget = "请在单个可见窗口内框选至少 64 × 96 点的区域，保持窗口位置不变。"
  static let scrollMismatch = "无法可靠拼接。请避开固定栏、动画、滚动条或重复内容后重试。"
  static let scrollLimit = "已超出截图大小或滚动次数限制，请缩小选区或分段截图。"
  static let scrollStill = "未检测到滚动，请确认内容可向下滚动并检查辅助功能权限。"
}

struct ScrollTarget: Equatable {
  let id: CGWindowID
  let pid: pid_t
  let frame: CGRect

  static func visible() -> [Self] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { item in
      guard let id = item[kCGWindowNumber as String] as? UInt32,
        let pid = item[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
        item[kCGWindowLayer as String] as? Int == 0,
        let bounds = item[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds)
      else { return nil }
      return Self(id: id, pid: pid, frame: frame)
    }
  }

  static func resolve(_ rect: CGRect, in windows: [Self]) throws -> Self {
    guard let first = windows.first(where: { $0.frame.intersects(rect) }),
      first.frame.contains(rect) else { throw ScrollFailure.target }
    return first
  }

  func validate(_ rect: CGRect, windows: [Self], hit: @autoclosure () -> Int) throws {
    guard try Self.resolve(rect, in: windows) == self, hit() == Int(id) else {
      throw ScrollFailure.target
    }
  }

  static func local(_ selection: CGRect, size: CGSize) throws -> CGRect {
    // Round inward before converting bottom-left AppKit coordinates to display points.
    let rect = CGRect(x: ceil(selection.minX), y: ceil(size.height - selection.maxY),
      width: floor(selection.maxX) - ceil(selection.minX),
      height: floor(selection.maxY) - ceil(selection.minY))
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
    try target.validate(area, windows: ScrollTarget.visible(),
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
    else { throw ScrollFailure.alignment }
    return image
  }
}

enum ScrollLoop {
  static func run(
    snapshot: @MainActor @Sendable () async throws -> CGImage,
    scroll: @MainActor @Sendable () throws -> Bool,
    delay: Duration = .milliseconds(120)
  ) async throws -> ShotImage {
    func stable() async throws -> ScrollFrame {
      var last: ScrollFrame?
      for _ in 0..<10 {
        try await Task.sleep(for: delay)
        let frame = try ScrollFrame(await snapshot())
        if frame == last { return frame }
        last = frame
      }
      throw ScrollFailure.alignment
    }
    var stitch = try ScrollStitch(await stable())
    var repeats = 0
    for _ in 0..<100 {
      try Task.checkCancellation()
      guard try await scroll() else { return try stitch.result() }
      try await Task.sleep(for: delay)
      if try stitch.append(await stable()) {
        repeats = 0
      } else {
        repeats += 1
        if repeats == 3 { return try stitch.result() }
      }
    }
    throw ScrollFailure.limit
  }
}
