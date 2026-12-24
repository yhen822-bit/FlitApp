import CoreGraphics
import Foundation

/// A place a window takes in a saved layout: the application it belongs to, and where the
/// window stood, counted from the usable area of its screen. Nothing else of the window is
/// kept: not its title, not what it showed, not where anything of it is on disk.
struct LayoutSlot: Codable, Equatable, Sendable {
  /// The bundle identifier of the application the window belonged to.
  let application: String
  /// The left and the top of the window, and its size, as fractions of the usable area.
  let x: Double, y: Double, width: Double, height: Double

  init(application: String, frame: CGRect, in visible: CGRect) {
    self.application = application
    // A window read in whole points over an area counted in fractions can be a point over
    // its edge or taller than it: the share is kept within what a place may be.
    x = Self.clamped(visible.width > 0 ? Double(frame.minX - visible.minX) / Double(visible.width) : 0, to: -1...1)
    y = Self.clamped(visible.height > 0 ? Double(frame.minY - visible.minY) / Double(visible.height) : 0, to: -1...1)
    width = Self.clamped(visible.width > 0 ? Double(frame.width) / Double(visible.width) : 0, to: 0.001...1)
    height = Self.clamped(visible.height > 0 ? Double(frame.height) / Double(visible.height) : 0, to: 0.001...1)
  }

  private static func clamped(_ value: Double, to range: ClosedRange<Double>) -> Double {
    min(range.upperBound, max(range.lowerBound, value))
  }

  init(application: String, x: Double, y: Double, width: Double, height: Double) {
    self.application = application
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  private enum CodingKeys: String, CodingKey { case application, x, y, width, height }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    application = try container.decode(String.self, forKey: .application)
    let x = try container.decode(Double.self, forKey: .x)
    let y = try container.decode(Double.self, forKey: .y)
    let width = try container.decode(Double.self, forKey: .width)
    let height = try container.decode(Double.self, forKey: .height)
    // A window that is not on the screen, or of no size, or a number that is not one, is not
    // a place any window can be put in. A share a little past an edge is the rounding of
    // points against fractions, and is kept within the place.
    guard !application.isEmpty, [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0,
      width <= 1.05, height <= 1.05, abs(x) <= 1.05, abs(y) <= 1.05
    else { throw LayoutPresetError.unfit }
    self.x = Self.clamped(x, to: -1...1)
    self.y = Self.clamped(y, to: -1...1)
    self.width = Self.clamped(width, to: 0.001...1)
    self.height = Self.clamped(height, to: 0.001...1)
  }

  /// The frame in a usable area, in whole points. In the area it was taken from, it is the
  /// frame it was taken from; in another it keeps its share of the screen.
  func frame(in visible: CGRect) -> CGRect {
    CGRect(
      x: (visible.minX + visible.width * x).rounded(),
      y: (visible.minY + visible.height * y).rounded(),
      width: max(1, (visible.width * width).rounded()),
      height: max(1, (visible.height * height).rounded()))
  }
}

enum LayoutPresetError: Error { case unfit }

/// A layout of two or three windows, saved under a name: where each stood and the application
/// each belonged to.
struct LayoutPreset: Codable, Equatable, Sendable, Identifiable {
  static let least = 2
  static let most = 3
  /// A name is this long at most.
  static let nameLimit = 40

  var id: UUID
  /// What the user calls it, trimmed.
  var name: String
  /// The screen the windows stood on, and its usable area, in points as they were.
  var screen: CGRect
  var visible: CGRect
  var slots: [LayoutSlot]

  init(id: UUID = UUID(), name: String, screen: ScreenArea, slots: [LayoutSlot]) {
    self.id = id
    self.name = Self.trimmed(name)
    self.screen = screen.frame
    self.visible = screen.visible
    self.slots = slots
  }

  private enum CodingKeys: String, CodingKey { case id, name, screen, visible, slots }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(UUID.self, forKey: .id)
    name = try container.decode(String.self, forKey: .name)
    screen = try container.decode(CGRect.self, forKey: .screen)
    visible = try container.decode(CGRect.self, forKey: .visible)
    slots = try container.decode([LayoutSlot].self, forKey: .slots)
    guard (Self.least...Self.most).contains(slots.count), !slots.isEmpty, visible.width > 0,
      visible.height > 0, screen.width > 0, screen.height > 0, !Self.trimmed(name).isEmpty
    else { throw LayoutPresetError.unfit }
    name = Self.trimmed(name)
  }

  static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Why a name cannot be given to a layout, or nil when it can.
  static func problem(with name: String, among presets: [LayoutPreset]) -> String? {
    let name = trimmed(name)
    guard !name.isEmpty else { return Strings.presetNameNeeded }
    guard name.count <= nameLimit else { return Strings.presetNameLong(nameLimit) }
    guard !presets.contains(where: { $0.name == name }) else { return Strings.presetNameTaken }
    return nil
  }

  /// The screen the preset was saved on, as it is now: the one in the same place, or else
  /// the one that covers most of where it was; nil when there is none.
  static func screen(for preset: LayoutPreset, among screens: [ScreenArea]) -> ScreenArea? {
    ScreenArea.replacement(for: ScreenArea(frame: preset.screen, visible: preset.visible), among: screens)
  }
}

/// The saved layouts, in the preferences: on this machine, and still there after a restart.
enum LayoutPresetStore {
  static let key = "layoutPresets"

  /// The saved layouts; none when none was saved or what is there cannot be read.
  static func load(_ defaults: UserDefaults) -> [LayoutPreset] {
    Preferences(defaults).read(key, fallback: [])
  }

  static func save(_ presets: [LayoutPreset], to defaults: UserDefaults) throws {
    try Preferences(defaults).write(presets, key: key)
  }
}

/// The windows the user gave each place of the saved layouts, for as long as Flit runs: the
/// ones each was saved with, and the ones it was placed with once the user confirmed them.
/// Nothing of it is kept anywhere: after a restart no place is had for a window until the user
/// names one. A window is had again only while it is still that window: in a process that is
/// the one it was given in, under its number in the window server, and the same window of its
/// application as when it was given.
@MainActor enum LayoutPresetMemory {
  private static var given: [UUID: [Int: LayoutWindow]] = [:]

  /// What was given each place of each layout.
  static var all: [UUID: [Int: LayoutWindow]] { given }

  /// The windows a layout was saved or placed with, a place each.
  static func remember(_ preset: LayoutPreset, _ windows: [LayoutWindow]) {
    guard windows.count == preset.slots.count, Set(windows).count == windows.count else { return }
    var places: [Int: LayoutWindow] = [:]
    for (slot, window) in windows.enumerated() { places[slot] = window }
    given[preset.id] = places
  }

  static func forget(_ preset: LayoutPreset) { given[preset.id] = nil }
}

/// A window on the screen as a saved layout sees it: the window as it was listed, and the
/// identifier of its application. The name and the title are shown while the panel is open
/// and kept for nothing else.
struct PresetCandidate: Equatable, Sendable, Identifiable {
  let window: LayoutCandidate<LayoutWindow>
  /// nil for a process without an identifier: it can neither be saved nor found again.
  let bundle: String?
  var id: LayoutWindow { window.key }
}

/// Which window takes each place of a saved layout, never by guess: a place is had for a
/// window only when the user gave it that window, by naming it for the place now or by
/// saving or placing the layout with it before in this run of Flit. The one window of an
/// application left on the screen, be it the only one there, is not had for a place: the user
/// comes to it, or nothing moves.
enum PresetResolution {
  enum State: Equatable, Sendable {
    /// The window the user gave this place before in this run of Flit, found again as that window.
    case taken(LayoutWindow)
    /// The window the user named for this place.
    case chosen(LayoutWindow)
    /// Windows of that application are on the screen and the user gave none for this place:
    /// one or more, the user comes to one of them.
    case ambiguous([LayoutWindow])
    /// No window of that application is on the screen that is free. Others may be named in
    /// its place, a window named for another place among them: it changes places rather than
    /// being used twice.
    case missing([LayoutWindow])

    /// The window that goes here, once that is settled.
    var placed: LayoutWindow? {
      switch self {
      case .taken(let window), .chosen(let window): window
      case .ambiguous, .missing: nil
      }
    }

    var candidates: [LayoutWindow] {
      switch self {
      case .taken, .chosen: []
      case .ambiguous(let windows), .missing(let windows): windows
      }
    }
  }

  /// What each place of a preset comes to with the windows on the screen now, given the
  /// windows the user named for a place and the ones they gave each place before in this run
  /// of Flit. A window given for one place is never up for another. A window that is gone
  /// leaves its place open, whatever other window of its application is on the screen.
  static func resolve(
    _ preset: LayoutPreset, among candidates: [PresetCandidate], named: [Int: LayoutWindow],
    remembered: [Int: LayoutWindow] = [:]
  ) -> [State] {
    let listed = Set(candidates.map(\.id))
    var firm: [Int: LayoutWindow] = [:]
    for slot in preset.slots.indices {
      // The one named now stands; else the one given before. A window named now that is gone
      // leaves the place open: the one given before does not step back in.
      guard let window = named[slot] ?? remembered[slot], listed.contains(window),
        !firm.values.contains(window)
      else { continue }
      firm[slot] = window
    }
    let taken = Set(firm.values)
    return preset.slots.indices.map { slot in
      if let window = firm[slot] { return named[slot] == window ? .chosen(window) : .taken(window) }
      let free = candidates.filter { !taken.contains($0.id) }.map(\.id)
      let application = preset.slots[slot].application
      let own = candidates.filter { !taken.contains($0.id) && $0.bundle == application }.map(\.id)
      guard own.isEmpty else { return .ambiguous(own) }
      // A window the user named for another place may be had for this one instead.
      let elsewhere = firm.filter { $0.key != slot && named[$0.key] == $0.value }.map(\.value)
      return .missing(free + elsewhere)
    }
  }
}

/// What a window does when a layout asks it to a frame.
@AXWorker protocol LayoutPane {
  /// Where the window is now; nil when it cannot be read.
  var current: CGRect? { get }
  /// Sets the window to a frame. It may keep more width than asked where its application
  /// insists; it answers whether it stands where the frame has it.
  func layOut(_ frame: CGRect) -> Bool
  /// Puts the window back at a frame it had.
  func putBack(_ frame: CGRect) -> Bool
}

/// Moving several windows to their frames as one change: all go, or none does.
@AXWorker enum LayoutSet {
  enum Outcome: Equatable, Sendable {
    /// Every window is at its frame.
    case applied
    /// A window would not go where asked, or could not be read: every window is back where it was.
    case failed
  }

  static func place<P: LayoutPane>(_ moves: [(pane: P, frame: CGRect)]) -> Outcome {
    var done: [(pane: P, before: CGRect)] = []
    func putBack() {
      // The last to move goes back first.
      for move in done.reversed() { _ = move.pane.putBack(move.before) }
    }
    for move in moves {
      guard let before = move.pane.current else {
        putBack()
        return .failed
      }
      done.append((move.pane, before))
      guard move.pane.layOut(move.frame) else {
        putBack()
        return .failed
      }
    }
    return .applied
  }
}
