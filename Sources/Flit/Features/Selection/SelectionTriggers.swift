import AppKit
import Carbon.HIToolbox

/// Settings of the selection bar. They start from these defaults for everyone:
/// the toolbar of 0.4.0–0.5.15 kept its own keys and none of them carries over.
struct SelectionBarPreferences: Codable, Equatable, Sendable {
  static let key = "selectionBar"
  static let shortcutName = "selection.bar"
  var enabled = false
  /// Show the bar after a drag that selects text.
  var drag = false
  /// Show the bar after a double or triple click that selects a word or paragraph.
  var doubleClick = false
  var excludedApps: [String] = []

  // Fields added after a first release decode to their defaults.
  init(
    enabled: Bool = false, drag: Bool = false, doubleClick: Bool = false, excludedApps: [String] = []
  ) {
    self.enabled = enabled
    self.drag = drag
    self.doubleClick = doubleClick
    self.excludedApps = excludedApps
  }

  private enum CodingKeys: String, CodingKey { case enabled, drag, doubleClick, excludedApps }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    drag = try container.decodeIfPresent(Bool.self, forKey: .drag) ?? false
    doubleClick = try container.decodeIfPresent(Bool.self, forKey: .doubleClick) ?? false
    excludedApps = try container.decodeIfPresent([String].self, forKey: .excludedApps) ?? []
  }

  /// Password managers never take part, whatever the list says.
  static let alwaysExcluded = [
    "com.apple.Passwords", "com.apple.keychainaccess", "com.agilebits.onepassword7",
    "com.1password.1password", "com.bitwarden.desktop", "com.bitwarden.desktop.mas",
  ]

  func excludes(_ bundleID: String) -> Bool {
    Self.alwaysExcluded.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
      || excludedApps.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
  }

  var listensToMouse: Bool { enabled && (drag || doubleClick) }
}

/// The left button from mouse-down to mouse-up. A click releases nothing; a drag
/// of three points or more, a double-click and a triple-click do.
struct SelectionGesture: Equatable, Sendable {
  enum Release: Equatable, Sendable { case drag, double, triple }
  private var origin: CGPoint?
  private var dragged = false
  private var clicks = 0

  var active: Bool { origin != nil }
  /// The pointer has moved far enough for the press to count as a drag.
  var isDrag: Bool { dragged }

  mutating func down(at point: CGPoint, clicks: Int) {
    origin = point
    dragged = false
    self.clicks = clicks
  }

  mutating func drag(to point: CGPoint) {
    guard let origin, !dragged else { return }
    dragged = hypot(point.x - origin.x, point.y - origin.y) >= 3
  }

  mutating func up(at point: CGPoint) -> Release? {
    defer { self = SelectionGesture() }
    guard origin != nil else { return nil }
    if dragged { return .drag }
    return clicks == 2 ? .double : clicks == 3 ? .triple : nil
  }
}

/// Left-button events of other applications, installed only while a gesture is on.
/// Scrolling and the other buttons are watched for the same time: they end a
/// reading that is still waiting for its host.
@MainActor
final class SelectionMouseMonitor {
  private var monitor: Any?
  var handle: ((NSEvent) -> Void)?

  func start() {
    stop()
    monitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .rightMouseDown, .otherMouseDown]
    ) { [weak self] event in
      MainActor.assumeIsolated { self?.handle?(event) }
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}

extension Shortcut {
  /// Suggested combination for showing the bar on demand.
  static let selectionBar = Shortcut(code: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey), label: "D")
}
