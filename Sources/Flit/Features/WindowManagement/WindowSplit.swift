import AppKit

extension WindowTarget {
  /// The windows Flit put on a side of a screen, with where each was left.
  static var sides = SideLayouts<AXUIElement>()

  /// The window as one of the windows on screen: the active Space lists it at its frame.
  func onScreen() -> Bool {
    guard let frame = frame() else { return false }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.contains { item in
      guard (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
        (item[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
        let bounds = CGRect(dictionaryRepresentation: item[kCGWindowBounds as String] as? NSDictionary ?? [:])
      else { return false }
      return abs(bounds.minX - frame.minX) <= 1 && abs(bounds.minY - frame.minY) <= 1
        && abs(bounds.width - frame.width) <= 1 && abs(bounds.height - frame.height) <= 1
    }
  }

  /// The window Flit most recently put on the other side of a screen, when it still stands
  /// where Flit left it and is on screen; never this window itself.
  func partner(on screen: ScreenArea, of side: WindowCommand) -> (target: WindowTarget, layout: SideLayout)? {
    Self.sides.partner(
      on: screen, of: side, otherThan: element, current: { WindowTarget(element: $0).frame() },
      onScreen: { WindowTarget(element: $0).onScreen() }
    ).map { (WindowTarget(element: $0.key), $0.layout) }
  }
}

extension WindowTarget {
  /// The layout Flit recorded for the window, while it still stands where Flit left it and is
  /// on screen; nil, and the record dropped, once it was changed.
  func confirmedLayout() -> SideLayout? {
    Self.sides.confirmed(
      element, current: { WindowTarget(element: $0).frame() },
      onScreen: { WindowTarget(element: $0).onScreen() })
  }

  /// Carries out a confirmed choice of the split layout panel. The window goes to its side at
  /// its share; the window chosen for the other side, or else the one Flit last put there, takes
  /// the rest. Each keeps the width its application insists on, and what cannot fit is put back
  /// as with the side commands.
  func applyLayout(
    _ choice: LayoutChoice<LayoutWindow>.Selection, candidate: LayoutCandidate<LayoutWindow>?,
    before: CGRect, screens: [ScreenArea], options: WindowOptions
  ) async -> String? {
    guard
      let index = ScreenArea.best(screens, for: before), let start = frame(), start.isNear(before),
      stillFocused(), writable(kAXPositionAttribute), writable(kAXSizeAttribute)
    else { return Strings.layoutTargetGone }
    let screen = screens[index]
    let available = screen.visible.width - 2 * options.edge - options.gap
    let asked = choice.ratio.width(of: available)
    guard asked >= 1, available - asked >= 1, Self.active.insert(element).inserted else {
      return Strings.unsupported
    }
    defer { Self.active.remove(element) }
    let known = Self.sides.layout(element)
    var other: (target: WindowTarget, before: CGRect, minimum: CGFloat?)?
    if let candidate {
      // Still the window it was: under its own number, in the process it was listed in, where
      // its application reports it now, and the same window of that application as when it was
      // listed. Nothing is moved on a guess.
      let listed = LayoutWindows.windows(of: candidate.pid)
      guard
        let found = LayoutCandidates.resolve(
          candidate, onScreen: LayoutWindows.onScreen(), windows: { _ in listed },
          started: ProcessIdentity.started, claimed: LayoutClaims.element(candidate.key)),
        !Self.active.contains(found)
      else { return Strings.layoutOtherGone }
      let element = WindowTarget(element: found)
      guard let frame = element.frame(), element.writable(kAXPositionAttribute),
        element.writable(kAXSizeAttribute)
      else { return Strings.layoutOtherGone }
      other = (element, frame, Self.sides.layout(element.element)?.minimum)
    } else if let pair = partner(on: screen, of: choice.side) {
      // The other side keeps the window Flit put there, and it follows as with a side command.
      other = (pair.target, pair.layout.frame, pair.layout.minimum)
    }
    switch Splitter.step(
      side: choice.side, asked: asked, available: available, driving: self, partner: other?.target,
      partnerMinimum: other?.minimum, screen: screen, options: options, link: other != nil)
    {
    case .crowded:
      return Strings.splitCrowded
    case .failed:
      return Strings.unsupported
    case .applied(let driving, let shared):
      let share = available - driving.width
      Self.sides.record(
        element,
        SideLayout(
          side: choice.side, screen: screen, frame: driving, asked: asked,
          minimum: driving.width > asked + 2 ? driving.width : known?.minimum))
      if known == nil { Self.remember(element, before: before, command: choice.side, on: screen) }
      if let other {
        // The window chosen for the other side is of the pair, moved there or found standing
        // there already: one that needed no move would otherwise be left out of it.
        let placed = shared ?? other.target.frame().flatMap {
          Splitter.inPlace($0, on: choice.side.across, width: share, screen: screen, edge: options.edge)
            ? $0 : nil
        }
        if let placed {
          Self.sides.record(
            other.target.element,
            SideLayout(
              side: choice.side.across, screen: screen, frame: placed, asked: share,
              minimum: placed.width > share + 2 ? placed.width : other.minimum))
          if Self.undo.frames[other.target.element] == nil {
            Self.remember(other.target.element, before: other.before, command: choice.side.across, on: screen)
          }
        }
      }
      Self.cycle = nil
      return nil
    }
  }
}

extension WindowTarget: SplitPane {
  var current: CGRect? { frame() }

  /// Whether the window is had where a frame has it on a side: as near as the grid its
  /// application keeps it on allows.
  private func atGrid(_ rect: CGRect) -> (CGRect) -> Bool { { $0.isNear(rect, by: Asking.onGrid) } }

  func place(_ side: WindowCommand, width: CGFloat, screen: ScreenArea, options: WindowOptions) -> CGRect? {
    let before = frame()
    let region = screen.visible.insetBy(dx: options.edge, dy: options.edge)
    // The width and height asked for, within two points: a frame as wide or wider is not
    // evidence that the window has taken what was written, as long as it has not changed.
    func took(_ frame: CGRect) -> Bool {
      abs(frame.width - width) <= 2 && abs(frame.height - region.height) <= 2
    }
    // The width is asked for first; a window that keeps another width, wider or narrower as its
    // application insists, is anchored again by the one it keeps. Each reading waits for the
    // window to take what was written: an application may resize its window on a later turn of
    // its own, or keep its frame near where it was asked, not at.
    guard side.isSide, width > 0,
      let asked = screen.anchored(side, size: CGSize(width: width, height: region.height), edge: options.edge),
      let actual = Asking.asking(self, asked, resize: true, until: took), abs(actual.height - region.height) <= 2,
      let anchor = screen.anchored(side, size: actual.size, edge: options.edge),
      let settled = Asking.asking(self, anchor, resize: false, until: atGrid(anchor)), atGrid(anchor)(settled)
    else {
      if let before { _ = write(before, resize: true) }
      return nil
    }
    return settled
  }

  func putBack(_ rect: CGRect) -> Bool {
    Asking.asking(self, rect, resize: true, until: atGrid(rect)).map(atGrid(rect)) == true
  }

  /// One step of a side cycle for a window with a partner on the other side of its screen:
  /// the two share the width, each keeping the width its application insists on. Linked, the
  /// partner always takes the rest; otherwise it moves only when a width is forced.
  func applySplit(
    _ start: WindowCycle<AXUIElement>, partner other: WindowTarget, layout: SideLayout, before: CGRect,
    link: Bool, unfocused: Bool = false
  ) async -> String? {
    let region = start.screen.visible.insetBy(dx: start.edge, dy: start.edge)
    let available = region.width - start.gap
    guard let otherBefore = other.frame(), other.writable(kAXPositionAttribute),
      other.writable(kAXSizeAttribute)
    else {
      // A partner that cannot be moved leaves the window to cycle on its own.
      return await applyCycle(start, before: before, animate: false, unfocused: unfocused)
    }
    let options = WindowOptions(edge: start.edge, gap: start.gap, sideWidths: start.widths, centerWidths: .center)
    let known = Self.sides.layout(element)
    var cycle = start
    var seen = Set<CGFloat>()
    for offset in 0..<3 {
      cycle.step = start.step + offset
      guard
        let target = cycle.screen.target(
          cycle.command, original: before, edge: cycle.edge, gap: cycle.gap,
          step: cycle.step, widths: cycle.widths)
      else { break }
      guard seen.insert(target.width).inserted else { continue }
      let width = Splitter.width(
        asked: target.width, available: available, partnerMinimum: layout.minimum)
      // The step is the layout already there. Only the width would not do: a window moved by
      // hand that kept its width is not on its side, and is placed there.
      if Splitter.stepInPlace(
        before, side: cycle.command, width: width, screen: cycle.screen, edge: cycle.edge,
        other: otherBefore, available: available, link: link)
      {
        if start.step == 0 {
          Self.cycle = cycle
          return nil
        }
        continue
      }
      guard unfocused || stillFocused() else { return Strings.missingWindow }
      switch Splitter.step(
        side: cycle.command, asked: target.width, available: available, driving: self, partner: other,
        partnerMinimum: layout.minimum, screen: cycle.screen, options: options, link: link)
      {
      case .crowded:
        return Strings.splitCrowded
      case .failed:
        // Both are back where they were. The window takes the step on its own, as it would with
        // none on the other side: a step the other window could not follow ends the pair.
        guard let now = frame(), now.isNear(before) else { return Strings.unsupported }
        let alone = await applyCycle(start, before: before, animate: false, unfocused: unfocused)
        if alone == nil { Self.sides.remove(other.element) }
        return alone
      case .applied(let driving, let shared):
        cycle.actual = driving
        Self.cycle = cycle
        let kept = Self.sides.layout(element)?.minimum
        Self.sides.record(
          element,
          SideLayout(
            side: cycle.command, screen: cycle.screen, frame: driving, asked: target.width,
            minimum: driving.width > target.width + 2 ? driving.width : kept))
        if known == nil {
          Self.remember(element, before: cycle.original, command: cycle.command, on: cycle.screen)
        }
        if let shared {
          let share = available - driving.width
          Self.sides.record(
            other.element,
            SideLayout(
              side: cycle.command.across, screen: cycle.screen, frame: shared, asked: share,
              minimum: shared.width > share + 2 ? shared.width : layout.minimum))
          // The partner goes back to where it was before Flit laid it out, as before this step.
          if Self.undo.frames[other.element] == nil {
            Self.remember(other.element, before: otherBefore, command: cycle.command.across, on: cycle.screen)
          }
        }
        return nil
      }
    }
    // No distinct width remains. Keep the previous layout and its undo entry.
    if seen.isEmpty { return Strings.unsupported }
    Self.cycle = start
    return nil
  }
}
