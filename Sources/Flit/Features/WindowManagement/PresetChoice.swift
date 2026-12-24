import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// A key of a page of the layout panel.
enum LayoutPanelKey: Equatable, Sendable {
  case up, down, left, right, confirm, cancel, space, delete

  /// The key an event stands for. None for any other key, and for these with the command,
  /// option or control key held: those belong to the system or to the application.
  static func key(of event: NSEvent) -> Self? {
    guard event.type == .keyDown,
      event.modifierFlags.intersection([.command, .option, .control]).isEmpty
    else { return nil }
    switch Int(event.keyCode) {
    case kVK_UpArrow: return .up
    case kVK_DownArrow: return .down
    case kVK_LeftArrow: return .left
    case kVK_RightArrow: return .right
    case kVK_Return, kVK_ANSI_KeypadEnter: return .confirm
    case kVK_Escape: return .cancel
    case kVK_Tab: return event.modifierFlags.contains(.shift) ? .up : .down
    case kVK_Space: return .space
    case kVK_Delete, kVK_ForwardDelete: return .delete
    default: return nil
    }
  }
}

/// Saving the windows on the screen as a layout: which of them, and under what name. The
/// window the command is run on is chosen from the start; nothing is saved until it all stands.
struct PresetDraft: Equatable, Sendable {
  enum Focus: Equatable, Sendable {
    /// A line of the windows.
    case list(Int)
    /// The field of the name.
    case name
  }
  enum Decision: Equatable, Sendable {
    case stay
    case save(LayoutPreset)
    case cancel
  }

  var candidates: [PresetCandidate]
  var screen: ScreenArea
  var existing: [LayoutPreset]
  var name = ""
  /// The windows chosen, in the order they were chosen.
  var chosen: [LayoutWindow] = []
  var focus: Focus = .list(0)
  /// Why the layout cannot be saved as it stands, to show under the list.
  var problem: String?

  init(candidates: [PresetCandidate], screen: ScreenArea, existing: [LayoutPreset], current: CGRect) {
    self.candidates = candidates
    self.screen = screen
    self.existing = existing
    // The window the command is run on is chosen from the start, as far as it can be saved.
    if let mine = candidates.first(where: { $0.window.frame.isNear(current) && $0.bundle != nil }) {
      chosen = [mine.id]
    }
    focus = candidates.isEmpty ? .name : .list(0)
  }

  /// What keeps the draft from being saved: the windows, or the name.
  var trouble: String? {
    guard (LayoutPreset.least...LayoutPreset.most).contains(chosen.count) else {
      return Strings.presetCountProblem(chosen.count, LayoutPreset.least, LayoutPreset.most)
    }
    return LayoutPreset.problem(with: name, among: existing)
  }

  mutating func type(_ text: String) {
    name = text
    problem = nil
  }

  /// Marks or unmarks a window for the layout.
  mutating func toggle(_ window: LayoutWindow) {
    if let index = chosen.firstIndex(of: window) {
      chosen.remove(at: index)
      problem = nil
      return
    }
    guard let candidate = candidates.first(where: { $0.id == window }) else { return }
    guard candidate.bundle != nil else {
      problem = Strings.presetNoIdentifier
      return
    }
    guard chosen.count < LayoutPreset.most else {
      problem = Strings.presetMost(LayoutPreset.most)
      return
    }
    chosen.append(window)
    problem = nil
  }

  mutating func press(_ key: LayoutPanelKey) -> Decision {
    switch key {
    case .cancel: return .cancel
    case .confirm: return save()
    case .up, .left: move(-1)
    case .down, .right: move(1)
    case .space:
      if case .list(let index) = focus, candidates.indices.contains(index) {
        toggle(candidates[index].id)
      }
    case .delete: break
    }
    return .stay
  }

  /// The keys leave the list for the name at its ends, and the name for the list.
  private mutating func move(_ step: Int) {
    switch focus {
    case .list(let index):
      let next = index + step
      if candidates.indices.contains(next) {
        focus = .list(next)
      } else if step > 0 || index == 0 {
        focus = .name
      }
    case .name:
      if candidates.isEmpty { return }
      focus = .list(step > 0 ? 0 : candidates.count - 1)
    }
  }

  private mutating func save() -> Decision {
    // The keys stay with the windows while the count is wrong, and go to the name for its sake.
    if let trouble {
      problem = trouble
      if (LayoutPreset.least...LayoutPreset.most).contains(chosen.count) { focus = .name }
      return .stay
    }
    let slots = chosen.compactMap { key in candidates.first { $0.id == key } }.map {
      LayoutSlot(application: $0.bundle ?? "", frame: $0.window.frame, in: screen.visible)
    }
    return .save(LayoutPreset(name: name, screen: screen, slots: slots))
  }
}

/// Choosing a saved layout and settling which window takes each of its places. Nothing is
/// applied while a place is open to doubt: a window goes to a place only when it is the one
/// that could, or when the user came to its line.
struct PresetPick: Equatable, Sendable {
  enum Row: Equatable, Sendable {
    case slot(Int)
    case candidate(Int, LayoutWindow)
  }
  enum Stage: Equatable, Sendable {
    case list
    /// Asking whether the layout is to be deleted.
    case deleting(Int)
    /// Settling the places of a layout.
    case placing(Int)
  }
  enum Decision: Equatable, Sendable {
    case stay
    case apply(LayoutPreset, [LayoutWindow])
    case deleted(LayoutPreset)
    case cancel
  }

  var presets: [LayoutPreset]
  var candidates: [PresetCandidate]
  var stage: Stage = .list
  /// The layout the keys are on in the list.
  var focused = 0
  /// The line the keys are on while placing.
  var row: Row = .slot(0)
  /// The windows the user came to for a place, by place.
  var named: [Int: LayoutWindow] = [:]
  /// For each layout, the windows the user gave its places before in this run of Flit.
  var memories: [UUID: [Int: LayoutWindow]]
  /// Those of the layout in view, by place.
  var remembered: [Int: LayoutWindow] = [:]
  var problem: String?

  init(presets: [LayoutPreset], candidates: [PresetCandidate], memories: [UUID: [Int: LayoutWindow]] = [:]) {
    self.presets = presets
    self.candidates = candidates
    self.memories = memories
  }

  var placing: Int? {
    if case .placing(let index) = stage { return index }
    return nil
  }

  var preset: LayoutPreset? {
    placing.flatMap { presets.indices.contains($0) ? presets[$0] : nil }
  }

  /// The layout in view: the one being placed or asked about, or the one the keys are on.
  var inView: LayoutPreset? {
    let index: Int
    switch stage {
    case .placing(let at), .deleting(let at): index = at
    case .list: index = focused
    }
    return presets.indices.contains(index) ? presets[index] : nil
  }

  /// What each place comes to with the windows on the screen now.
  var resolution: [PresetResolution.State] {
    preset.map { PresetResolution.resolve($0, among: candidates, named: named, remembered: remembered) } ?? []
  }

  /// The states of the places as they are shown. The place whose line the keys are on is
  /// shown without the window just named for it, so that its windows stay in view until the
  /// keys leave it and do not close under them the moment one is named.
  private var shown: [PresetResolution.State] {
    guard let preset else { return [] }
    var named = self.named
    if case .candidate(let slot, _) = row { named[slot] = nil }
    return PresetResolution.resolve(preset, among: candidates, named: named, remembered: remembered)
  }

  /// The lines while placing: each place, and under one that is not settled the windows that
  /// may be named for it. These are the lines the keys walk and the panel draws.
  var rows: [Row] {
    var rows: [Row] = []
    for (slot, state) in shown.enumerated() {
      rows.append(.slot(slot))
      for window in state.candidates { rows.append(.candidate(slot, window)) }
    }
    return rows
  }

  var settled: Bool {
    let states = resolution
    return !states.isEmpty && states.allSatisfy { $0.placed != nil }
  }

  /// How many places are not settled.
  var open: Int { resolution.filter { $0.placed == nil }.count }

  /// The window of each place, once all are settled.
  var assignment: [LayoutWindow] { resolution.compactMap(\.placed) }

  /// Opens a layout of the list.
  mutating func open(_ index: Int) {
    guard presets.indices.contains(index) else { return }
    stage = .placing(index)
    focused = index
    named = [:]
    remembered = memories[presets[index].id] ?? [:]
    row = .slot(0)
    problem = nil
  }

  /// Asks whether a layout of the list is to be deleted.
  mutating func askToDelete(_ index: Int) {
    guard presets.indices.contains(index) else { return }
    stage = .deleting(index)
  }

  /// The keys came to a line: a window under a place is named for it.
  mutating func arrive(at row: Row) {
    guard stage.isPlacing, rows.contains(row) else { return }
    self.row = row
    if case .candidate(let slot, let window) = row {
      // The latest choice stands: a window named for another place leaves it for this one.
      for (other, named) in named where named == window { self.named[other] = nil }
      named[slot] = window
      problem = nil
    }
  }

  mutating func press(_ key: LayoutPanelKey) -> Decision {
    switch stage {
    case .list:
      switch key {
      case .cancel: return .cancel
      case .up, .left:
        if !presets.isEmpty { focused = (focused + presets.count - 1) % presets.count }
      case .down, .right:
        if !presets.isEmpty { focused = (focused + 1) % presets.count }
      case .confirm: open(focused)
      case .delete: askToDelete(focused)
      case .space: break
      }
    case .deleting(let index):
      stage = .list
      if key == .confirm, presets.indices.contains(index) {
        let preset = presets.remove(at: index)
        focused = min(focused, max(0, presets.count - 1))
        return .deleted(preset)
      }
    case .placing:
      switch key {
      case .cancel: stage = .list
      case .confirm:
        if settled, let preset { return .apply(preset, assignment) }
        problem = Strings.presetUnsettled(open)
      case .space, .delete: break
      case .up, .down, .left, .right:
        let rows = self.rows
        if let index = rows.firstIndex(of: row) {
          arrive(at: rows[(index + (key == .up || key == .left ? rows.count - 1 : 1)) % rows.count])
        }
      }
    }
    return .stay
  }
}

extension PresetPick {
  /// The identifier of the line of a place: its number, and, where the place is had, after it
  /// the number of its window in the window server. A harness reads there that every place is
  /// had for a window the run started, before it lets Return apply the layout.
  static func line(of slot: Int, had window: LayoutWindow?) -> String {
    "layout.slot.\(slot + 1)" + (window.map { ".\($0.id)" } ?? "")
  }
}

extension PresetPick.Stage {
  var isPlacing: Bool {
    if case .placing = self { return true }
    return false
  }
}
