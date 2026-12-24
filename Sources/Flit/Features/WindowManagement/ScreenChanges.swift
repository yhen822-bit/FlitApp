import CoreGraphics
import Foundation

extension ScreenArea {
  /// The screens an inspection session is told of, in place of those the system has, for a
  /// harness on a machine with one display: each `x,y,w,h:x,y,w,h`, the frame of the screen and
  /// its usable area from the top left of the main display, one a `;`, in
  /// FLIT_INSPECTION_SCREENS. They lie where the harness can have a window written and read, so
  /// on the display the machine has. Only a session started with --inspect-ui reads it: the
  /// installed Flit never has a screen but those the system has.
  @MainActor static func told() -> [ScreenArea] {
    guard Preferences.inspectionID != nil,
      let text = ProcessInfo.processInfo.environment["FLIT_INSPECTION_SCREENS"], !text.isEmpty
    else { return [] }
    return text.split(separator: ";").compactMap { entry in
      let rects = entry.split(separator: ":").map { $0.split(separator: ",").compactMap { Double($0) } }
      guard rects.count == 2, rects.allSatisfy({ $0.count == 4 }) else { return nil }
      func rect(_ numbers: [Double]) -> CGRect {
        CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
      }
      return ScreenArea(frame: rect(rects[0]), visible: rect(rects[1]))
    }
  }

  /// The least of a window a screen must have under it for the window to be had for on it: a
  /// narrower or a shorter piece is a corner no one takes hold of.
  static let hold: CGFloat = 24

  /// Whether a frame is out of every screen: none has more than a corner of it.
  static func offScreen(_ rect: CGRect, among screens: [ScreenArea]) -> Bool {
    screens.allSatisfy { screen in
      let share = screen.frame.intersection(rect)
      return share.isNull || share.width < hold || share.height < hold
    }
  }

  /// The screen that took the place of one that is gone or lies elsewhere now: the one lying
  /// where it lay, else the one that covers most of where it lay; nil when none covers any of it.
  static func replacement(for area: ScreenArea, among screens: [ScreenArea]) -> ScreenArea? {
    if let same = screens.first(where: { $0.frame == area.frame }) { return same }
    func covered(_ screen: ScreenArea) -> CGFloat {
      let share = screen.frame.intersection(area.frame)
      return share.isNull ? 0 : share.width * share.height
    }
    return screens.filter { covered($0) > 0 }.max { covered($0) < covered($1) }
  }

  /// The screen nearest to where one lay that no screen covers now, as after a display is
  /// unplugged: the one with the least way between the two; of two as near, the one listed first.
  static func nearest(to area: ScreenArea, among screens: [ScreenArea]) -> ScreenArea? {
    func way(_ screen: ScreenArea) -> CGFloat {
      let a = screen.frame, b = area.frame
      let dx = max(0, a.minX - b.maxX, b.minX - a.maxX)
      let dy = max(0, a.minY - b.maxY, b.minY - a.maxY)
      return hypot(dx, dy)
    }
    return screens.min { way($0) < way($1) }
  }

  /// Where a frame is put back once the screens have changed. A frame a screen still has is
  /// put back as it was. One out of every screen now, as after a display is unplugged, is
  /// carried from the screen it stood on to the one that took its place, as a window is carried
  /// to the next display: by the shares of the usable areas, and no larger than that screen has
  /// room for. Its place is taken by the screen lying where it stood, else the one covering most
  /// of where it stood, else the nearest one to where it stood. Nil, and nothing moves, when
  /// there is no screen at all.
  static func restored(_ saved: CGRect, from area: ScreenArea, among screens: [ScreenArea]) -> CGRect? {
    if !offScreen(saved, among: screens) { return saved }
    guard let now = replacement(for: area, among: screens) ?? nearest(to: area, among: screens) else {
      return nil
    }
    return area.move(saved, to: now)
  }

  /// Where a window goes on this screen from `area` when it keeps `kept` though asked for a
  /// smaller frame: by the same shares as the frame it had there. Nil when this screen has no
  /// room for that size, less the edge margin.
  func carrying(_ rect: CGRect, from area: ScreenArea, edge: CGFloat = 0, kept: CGSize) -> CGRect? {
    let region = visible.insetBy(dx: edge, dy: edge)
    guard kept.width <= region.width + 2, kept.height <= region.height + 2 else { return nil }
    return area.move(rect, to: self, edge: edge, size: kept)
  }
}

/// A window Flit moved and can put back, as it is once the screens have changed.
struct ManagedWindow: Equatable, Sendable {
  /// Where the window is now.
  let now: CGRect
  /// Where it stood before Flit moved it, and the screen that frame stood on.
  let saved: CGRect
  let area: ScreenArea
  /// Whether it is still the window Flit moved, by all that tells a window: its process the
  /// same one as when Flit moved it, the window server listing it under its number, and
  /// accessibility reporting it as the one window of its application standing where it is listed.
  let same: Bool
}

/// What Flit offers once the screens have changed. Of the windows it moved, those out of every
/// screen now and still known to be the windows they were are offered a way back; a window Flit
/// did not move is never among them, whatever became of it, and nothing moves before the user asks.
enum ScreenRecovery {
  struct Offered: Equatable, Sendable {
    let window: ManagedWindow
    /// Where a restore puts the window now.
    let frame: CGRect
  }

  static func offered(_ windows: [ManagedWindow], among screens: [ScreenArea]) -> [Offered] {
    windows.compactMap { window in
      guard window.same, ScreenArea.offScreen(window.now, among: screens),
        let frame = ScreenArea.restored(window.saved, from: window.area, among: screens),
        !ScreenArea.offScreen(frame, among: screens)
      else { return nil }
      return Offered(window: window, frame: frame)
    }
  }
}
