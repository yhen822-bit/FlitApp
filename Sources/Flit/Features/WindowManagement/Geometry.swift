import Foundation

enum WindowCommand: Int, Sendable {
  case left, right, top, bottom, maximize, center, restore
  case maxHeight, maxWidth, thirdLeft, thirdMiddle, thirdRight
  case topLeft, topRight, bottomLeft, bottomRight, fullScreen, previous, next
  case sixthTL, sixthTC, sixthTR, sixthBL, sixthBC, sixthBR
  case reasonable, moveExact, resizeExact, minimizeAll, fixedCenter, swapSides, splitLayout
  case saveLayout, layoutPresets

  // Launcher and visibility settings share this catalog. Old IDs remain routable by Carbon.
  static let allCases: [Self] = [
    .left, .right, .fixedCenter, .center, .maximize, .restore, .swapSides, .splitLayout, .saveLayout,
    .layoutPresets, .top, .bottom,
    .maxHeight, .maxWidth, .fullScreen, .previous, .next, .reasonable,
    .moveExact, .resizeExact, .minimizeAll,
  ]
  static let legacy: [Self] = [
    .thirdLeft, .thirdMiddle, .thirdRight, .topLeft, .topRight, .bottomLeft, .bottomRight,
    .sixthTL, .sixthTC, .sixthTR, .sixthBL, .sixthBC, .sixthBR,
  ]
  static let supported = allCases + legacy
  var cycles: Bool { self == .left || self == .right || self == .fixedCenter }
  /// A window placed against the left or the right edge of a screen.
  var isSide: Bool { self == .left || self == .right }
  /// The other side of the screen.
  var across: WindowCommand { self == .left ? .right : .left }
  /// Opens a panel of layouts before anything moves: a share and a window for the other
  /// side, the saving of a layout, or a saved layout.
  var isLayout: Bool {
    switch self {
    case .splitLayout, .saveLayout, .layoutPresets: true
    default: false
    }
  }
  var id: String { "window." + String(describing: self) }
  var title: String { Strings.windowCommands[rawValue].0 }
  var row: ResultRow {
    ResultRow(
      id: id, title: title, subtitle: Strings.windowCommands[rawValue].1,
      symbol: "macwindow", group: Strings.commands, windowCommand: self)
  }
}

struct ScreenArea: Sendable, Equatable {
  var displayID: UInt32? = nil
  let frame: CGRect
  let visible: CGRect

  static func flip(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
  }

  static func fromAppKit(frame: CGRect, visible: CGRect, primaryTop: CGFloat) -> Self {
    // AX clamps the lower edge one point above a bottom Dock, unlike NSWindow.setFrame.
    var usable = visible
    if visible.minY > frame.minY && visible.height > 1 {
      usable.origin.y += 1
      usable.size.height -= 1
    }
    return Self(
      frame: flip(frame, primaryTop: primaryTop), visible: flip(usable, primaryTop: primaryTop))
  }

  static func best(_ screens: [Self], for rect: CGRect) -> Int? {
    func area(_ index: Int) -> CGFloat {
      let region = screens[index].frame.intersection(rect)
      return region.isNull ? 0 : region.width * region.height
    }
    return screens.indices.max { area($0) < area($1) }
  }

  func target(_ command: WindowCommand, original: CGRect, edge: CGFloat = 0, gap: CGFloat = 0, step: Int = 0,
              widths: WindowWidths? = nil)
    -> CGRect?
  {
    let region = visible.insetBy(dx: edge, dy: edge)
    guard region.width > gap, region.height > gap else { return nil }
    func half(top: Bool, x: CGFloat, width: CGFloat) -> CGRect {
      let height = floor((region.height - gap) / 2)
      return CGRect(
        x: x, y: top ? region.minY : region.minY + height + gap, width: width,
        height: top ? height : region.height - height - gap)
    }
    func third(_ column: CGFloat, top: Bool? = nil) -> CGRect? {
      let available = region.width - gap * 2
      guard available >= 3 else { return nil }
      let start = floor(available * column / 3)
      let width = floor(available * (column + 1) / 3) - start
      let x = region.minX + start + column * gap
      if let top { return half(top: top, x: x, width: width) }
      return CGRect(x: x, y: region.minY, width: width, height: region.height)
    }
    switch command {
    case .left, .right, .fixedCenter:
      let centered = command == .fixedCenter
      let ratios = widths ?? (centered ? .center : .side)
      let available = centered ? region.width : region.width - gap
      let size = CGSize(width: ratios.width(available, step: step, command: command),
                        height: region.height)
      return anchored(command, size: size, edge: edge)
    case .top, .bottom:
      return half(top: command == .top, x: region.minX, width: region.width)
    case .maximize: return region
    case .center:
      return CGRect(
        x: round(region.midX - original.width / 2), y: round(region.midY - original.height / 2),
        width: original.width, height: original.height)
    case .maxHeight:
      return CGRect(x: original.minX, y: region.minY, width: original.width, height: region.height)
    case .maxWidth:
      return CGRect(x: region.minX, y: original.minY, width: region.width, height: original.height)
    case .thirdLeft, .thirdMiddle, .thirdRight:
      return third(CGFloat(command.rawValue - WindowCommand.thirdLeft.rawValue))
    case .topLeft, .topRight, .bottomLeft, .bottomRight:
      let width = floor((region.width - gap) / 2)
      let left = command == .topLeft || command == .bottomLeft
      return half(
        top: command == .topLeft || command == .topRight,
        x: left ? region.minX : region.minX + width + gap,
        width: left ? width : region.width - width - gap)
    case .sixthTL, .sixthTC, .sixthTR, .sixthBL, .sixthBC, .sixthBR:
      let index = command.rawValue - WindowCommand.sixthTL.rawValue
      return third(CGFloat(index % 3), top: index < 3)
    case .reasonable:
      let width = min(1025, round(region.width * 0.6))
      let height = min(900, round(region.height * 0.6))
      return CGRect(
        x: round(region.midX - width / 2), y: round(region.midY - height / 2), width: width,
        height: height)
    case .restore, .fullScreen, .previous, .next, .moveExact, .resizeExact, .minimizeAll, .swapSides,
      .splitLayout, .saveLayout, .layoutPresets:
      return nil
    }
  }
}

/// A process by its number and by when it started: another that has the number since is not it.
struct ProcessIdentity: Hashable, Sendable {
  let pid: pid_t
  /// The second and the fraction of it that the kernel notes for the start of the process.
  let started: UInt64

  init(pid: pid_t, started: UInt64) {
    self.pid = pid
    self.started = started
  }

  /// The process under a number now; nil when there is none, or when it cannot be read.
  static func of(_ pid: pid_t) -> ProcessIdentity? {
    started(pid).map { Self(pid: pid, started: $0) }
  }

  /// When the process under a number started, as the kernel notes it: the same for as long as
  /// the process runs, and another for a process that has the number since. Nil when there is
  /// no such process, or when it cannot be read.
  static func started(_ pid: pid_t) -> UInt64? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    let (seconds, beyond) = info.pbi_start_tvsec.multipliedReportingOverflow(by: 1_000_000)
    return beyond ? info.pbi_start_tvsec : seconds + UInt64(info.pbi_start_tvusec % 1_000_000)
  }

  /// A process as a harness names one, `number:start`; nil for anything else.
  init?(_ named: some StringProtocol) {
    let parts = named.trimmingCharacters(in: .whitespaces).split(separator: ":")
    guard parts.count == 2, let pid = Int32(parts[0]), let started = UInt64(parts[1]) else { return nil }
    self.pid = pid
    self.started = started
  }
}

/// What each window stood before Flit changed it, for a restore. The frame is kept with the
/// screen it stood on and the process that showed it: once the screens have changed the frame
/// is put on the screen that took that one's place, and it is had for the window only while
/// the process is the same one.
struct UndoFrames<Key: Hashable> {
  private(set) var frames: [Key: CGRect] = [:]
  /// The screen each frame stood on; nil for one that was not told of it.
  private(set) var screens: [Key: ScreenArea] = [:]
  /// The process showing each window as it was then; nil for one that was not read.
  private(set) var processes: [Key: ProcessIdentity] = [:]
  mutating func success(
    _ key: Key, original: CGRect, command: WindowCommand, on screen: ScreenArea? = nil,
    process: ProcessIdentity? = nil
  ) {
    let kept = command != .restore
    frames[key] = kept ? original : nil
    screens[key] = kept ? screen : nil
    processes[key] = kept ? process : nil
  }
  mutating func remove(_ key: Key) {
    frames.removeValue(forKey: key)
    screens.removeValue(forKey: key)
    processes.removeValue(forKey: key)
  }
  mutating func clear() {
    frames = [:]
    screens = [:]
    processes = [:]
  }
}

extension ScreenArea {
  func anchored(_ command: WindowCommand, size: CGSize, edge: CGFloat) -> CGRect? {
    let region = visible.insetBy(dx: edge, dy: edge)
    guard command.cycles, size.width > 0, size.height > 0,
      size.width <= region.width, size.height <= region.height else { return nil }
    let x = command == .fixedCenter ? round(region.midX - size.width / 2)
      : (command == .left ? region.minX : region.maxX - size.width)
    let y = command == .fixedCenter ? round(region.midY - size.height / 2) : region.minY
    return CGRect(origin: CGPoint(x: x, y: y), size: size)
  }

  /// `kept` is the size of a window whose application will not have it as small as its share of
  /// the other screen: that size goes where the same share of the room has it.
  func move(_ rect: CGRect, to destination: ScreenArea, edge: CGFloat = 0, size kept: CGSize? = nil) -> CGRect {
    let source = visible.insetBy(dx: edge, dy: edge)
    let target = destination.visible.insetBy(dx: edge, dy: edge)
    let scale = min(
      1, target.width / source.width, target.height / source.height,
      target.width / rect.width, target.height / rect.height)
    let width = kept?.width ?? max(1, floor(rect.width * scale))
    let height = kept?.height ?? max(1, floor(rect.height * scale))
    func fraction(_ offset: CGFloat, _ space: CGFloat) -> CGFloat {
      space > 0 ? min(1, max(0, offset / space)) : 0.5
    }
    let x = fraction(rect.minX - source.minX, source.width - rect.width)
    let y = fraction(rect.minY - source.minY, source.height - rect.height)
    return CGRect(
      x: target.minX + round(x * (target.width - width)),
      y: target.minY + round(y * (target.height - height)),
      width: width, height: height)
  }
}

struct WindowOptions: Sendable {
  var edge: CGFloat = 0
  var gap: CGFloat = 0
  var animate = false
  var sideWidths = WindowWidths.side
  var centerWidths = WindowWidths.center

  mutating func loadWidths(_ defaults: UserDefaults) {
    sideWidths = WindowWidths(stored: defaults.string(forKey: WindowWidths.sideKey), fallback: .side)
    centerWidths = WindowWidths(stored: defaults.string(forKey: WindowWidths.centerKey), fallback: .center)
  }
}

struct WindowCycle<Key: Equatable> {
  let key: Key
  let command: WindowCommand
  let screen: ScreenArea
  let edge: CGFloat
  let gap: CGFloat
  let original: CGRect
  let widths: WindowWidths
  var step: Int
  var actual: CGRect

  init?(previous: Self?, key: Key, command: WindowCommand, screen: ScreenArea,
        options: WindowOptions, before: CGRect) {
    guard command.cycles else { return nil }
    self.key = key
    self.command = command
    self.screen = screen
    edge = options.edge
    gap = options.gap
    widths = command == .fixedCenter ? options.centerWidths : options.sideWidths
    actual = before
    if let previous, previous.key == key, previous.command == command,
      previous.screen == screen, previous.widths == widths, previous.edge == edge, previous.gap == gap,
      previous.actual.isNear(before) {
      original = previous.original
      step = previous.step + 1
    } else {
      original = before
      step = 0
    }
  }
}

extension CGRect {
  /// Whether this frame lies where `other` has it, each edge within `tolerance` of it: an
  /// application may keep its window on a grid of its own, near where it was asked, not at.
  func isNear(_ other: CGRect, by tolerance: CGFloat = 2) -> Bool {
    abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
      && abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
  }
}
