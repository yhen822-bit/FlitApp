import AppKit
import ApplicationServices

/// A window as the window server lists it on screen: the current desktop of every display,
/// front first.
struct OnScreenWindow: Equatable, Sendable {
  let id: CGWindowID
  let pid: pid_t
  let owner: String
  let bounds: CGRect
  let layer: Int
}

/// What accessibility reports of a window.
struct WindowFacts: Equatable, Sendable {
  var frame: CGRect
  var title: String
  var standard: Bool
  var minimized: Bool
  var fullScreen: Bool
  var adjustable: Bool
}

/// A window by the number the window server gives it, and the process that shows it by when it
/// started: what a choice keeps, and all it keeps. The start is what tells a process from
/// another that has its number since.
struct LayoutWindow: Hashable, Sendable {
  let pid: pid_t
  let id: CGWindowID
  /// When the process showing the window started; nil when that was not read.
  let started: UInt64?

  init(pid: pid_t, id: CGWindowID, started: UInt64? = nil) {
    self.pid = pid
    self.id = id
    self.started = started
  }
}

/// Which windows may take the other side of a screen, from what the window server lists and
/// what accessibility says of each. A window is offered only when both agree on which one it
/// is; nothing is offered on a guess.
enum LayoutCandidates {
  /// Narrower than this is a panel or a proxy, not a window to lay out.
  static let leastSide: CGFloat = 80

  /// One window of the list with the window of its application that accessibility reports
  /// standing exactly there.
  struct Match<Key> {
    let onScreen: OnScreenWindow
    let key: Key
    let facts: WindowFacts
  }

  /// The windows on one screen, in the order they are seen, that are ordinary windows which can
  /// be moved and resized and are the one window of their application standing where they are.
  /// `excluded` holds the window the command is run on; `only` limits the list to one
  /// application, as a check session does.
  static func qualify<Key: Hashable>(
    onScreen: [OnScreenWindow], screens: [ScreenArea], screen: Int, own pid: pid_t, only: pid_t?,
    excluded: Set<Key>, windows: (pid_t) -> [Key: WindowFacts]
  ) -> [Match<Key>] {
    var result: [Match<Key>] = []
    var taken: Set<Key> = []
    for window in onScreen {
      guard
        window.layer == 0, window.pid != 0, window.pid != pid, only == nil || only == window.pid,
        window.bounds.width >= leastSide, window.bounds.height >= leastSide,
        ScreenArea.best(screens, for: window.bounds) == screen,
        let match = standing(window, excluded: excluded, windows: windows),
        fits(match.facts), !taken.contains(match.key)
      else { continue }
      taken.insert(match.key)
      result.append(Match(onScreen: window, key: match.key, facts: match.facts))
    }
    return result
  }

  /// The one window of an application that stands where the list has a window. Two at the same
  /// place cannot be told apart, and so are none.
  static func standing<Key: Hashable>(
    _ window: OnScreenWindow, excluded: Set<Key>, windows: (pid_t) -> [Key: WindowFacts]
  ) -> (key: Key, facts: WindowFacts)? {
    let matches = windows(window.pid).filter {
      !excluded.contains($0.key) && $0.value.frame.isNear(window.bounds)
    }
    return matches.count == 1 ? matches.first.map { (key: $0.key, facts: $0.value) } : nil
  }

  /// The windows a session may offer to a page that splits, saves or places a layout. An
  /// inspection session offers those of the processes its harness named alone: however few
  /// windows of an application a layout names are on the screen, one that nobody started for
  /// the run is never had for a place, nor listed for a side. A process is named by its number
  /// and by when it started: a window of another that has the number since is not offered
  /// either, and nor is one whose process cannot be read. Outside an inspection session every
  /// window is offered.
  static func named(
    _ candidates: [LayoutCandidate<LayoutWindow>], by processes: Set<ProcessIdentity>?
  ) -> [LayoutCandidate<LayoutWindow>] {
    guard let processes else { return candidates }
    return candidates.filter { candidate in
      guard let started = candidate.key.started else { return false }
      return processes.contains(ProcessIdentity(pid: candidate.pid, started: started))
    }
  }

  /// Whether accessibility can place a window on a side.
  static func fits(_ facts: WindowFacts) -> Bool {
    facts.standard && !facts.minimized && !facts.fullScreen && facts.adjustable
  }

  /// The windows a page lists, as its candidates are made of the matches of the screen: each
  /// kept by its number, its process and when that process started. Kept to the processes
  /// named, where any are, and only then claimed as the window of its application that answered
  /// for it now: of a window a session may not offer, nothing is kept.
  static func offered<Key: Hashable>(
    _ matches: [Match<Key>], permitted: Set<ProcessIdentity>?, started: (pid_t) -> UInt64?,
    claim: (LayoutWindow, Key) -> Void
  ) -> [(key: Key, window: LayoutCandidate<LayoutWindow>)] {
    let offered: [(key: Key, window: LayoutCandidate<LayoutWindow>)] = matches.map { match in
      (
        match.key,
        LayoutCandidate(
          key: LayoutWindow(pid: match.onScreen.pid, id: match.onScreen.id, started: started(match.onScreen.pid)),
          windowID: match.onScreen.id, pid: match.onScreen.pid, application: match.onScreen.owner,
          title: match.facts.title, frame: match.facts.frame)
      )
    }
    guard let permitted else {
      for offered in offered { claim(offered.window.key, offered.key) }
      return offered
    }
    let named = Set(named(offered.map(\.window), by: permitted).map(\.key))
    return offered.filter { named.contains($0.window.key) }.map { offered in
      claim(offered.window.key, offered.key)
      return offered
    }
  }

  /// Whether the process of a window listed before is the one under its number now. A start
  /// that was not read is not held against it.
  static func sameProcess(_ window: LayoutWindow, now started: UInt64?) -> Bool {
    window.started.map { $0 == started } ?? true
  }

  /// The window to move for a listed one, when the choice is carried out: still on screen under
  /// its own number, in the process it was listed in, still the one window of its application
  /// standing there, the very window that was listed and not another under its number, and one
  /// that still can be moved. It may have moved since; it may not have become another window.
  /// `claimed` is that window as its application told of it when it was listed; with none, or
  /// with another standing there now, nothing is moved.
  static func resolve<Key: Hashable>(
    _ candidate: LayoutCandidate<LayoutWindow>, onScreen: [OnScreenWindow],
    windows: (pid_t) -> [Key: WindowFacts], started: (pid_t) -> UInt64?, claimed: Key?
  ) -> Key? {
    guard
      let entry = onScreen.first(where: { $0.id == candidate.windowID && $0.pid == candidate.pid }),
      entry.layer == 0, let match = standing(entry, excluded: [], windows: windows),
      fits(match.facts), sameProcess(candidate.key, now: started(entry.pid)), claimed == match.key
    else { return nil }
    return match.key
  }

  /// Which of the windows a user gave the places of a layout are still those windows: under
  /// their number on screen, in the process they were given in, and the same window of its
  /// application as when they were given. One that is any else is not had for its place again:
  /// the user names a window for it.
  static func confirmed<Key: Hashable>(
    _ given: [LayoutWindow], claimed: [LayoutWindow: Key], onScreen: [OnScreenWindow],
    started: (pid_t) -> UInt64?, windows: (pid_t) -> [Key: WindowFacts]
  ) -> Set<LayoutWindow> {
    var facts: [pid_t: [Key: WindowFacts]] = [:]
    return Set(given.filter { window in
      guard
        let claim = claimed[window],
        let entry = onScreen.first(where: { $0.id == window.id && $0.pid == window.pid }),
        entry.layer == 0, sameProcess(window, now: started(window.pid))
      else { return false }
      if facts[window.pid] == nil { facts[window.pid] = windows(window.pid) }
      let known = facts[window.pid] ?? [:]
      return standing(entry, excluded: [], windows: { _ in known })?.key == claim
    })
  }
}

/// The window of its application that each window a panel listed was, for as long as Flit
/// runs. It is what tells a window the user gave a place from another that has its number
/// since: the one given is had for the place again only while it is still that window. Nothing
/// of it is written anywhere.
@AXWorker enum LayoutClaims {
  private static var elements: [LayoutWindow: AXUIElement] = [:]

  static func claim(_ window: LayoutWindow, _ element: AXUIElement) { elements[window] = element }

  static func element(_ window: LayoutWindow) -> AXUIElement? { elements[window] }

  static var all: [LayoutWindow: AXUIElement] { elements }

  /// Forgets the windows of processes that are gone, or that another process has the number of
  /// since.
  static func prune() {
    elements = elements.filter { ProcessIdentity.started($0.key.pid) == $0.key.started }
  }
}

/// What the window server and accessibility say, read with a limit on how long each may take.
@AXWorker enum LayoutWindows {
  /// The windows on screen now, front first. Those of another desktop are not in the list.
  static func onScreen() -> [OnScreenWindow] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    return list.compactMap { item in
      guard
        let id = (item[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
        let pid = (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
        let bounds = CGRect(dictionaryRepresentation: item[kCGWindowBounds as String] as? NSDictionary ?? [:])
      else { return nil }
      return OnScreenWindow(
        id: id, pid: pid, owner: item[kCGWindowOwnerName as String] as? String ?? "", bounds: bounds,
        layer: (item[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0)
    }
  }

  /// What accessibility reports of each window of an application. One that cannot be read is
  /// left out, so it is never mistaken for the one window standing where the list has it.
  static func windows(of pid: pid_t) -> [AXUIElement: WindowFacts] {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.2)
    var list: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success,
      let elements = list as? [AXUIElement]
    else { return [:] }
    var result: [AXUIElement: WindowFacts] = [:]
    for element in elements {
      AXUIElementSetMessagingTimeout(element, 0.2)
      if let facts = facts(WindowTarget(pid: pid, element: element)) { result[element] = facts }
    }
    return result
  }

  static func facts(_ window: WindowTarget) -> WindowFacts? {
    func attribute(_ key: String) -> CFTypeRef? {
      var value: CFTypeRef?
      AXUIElementCopyAttributeValue(window.element, key as CFString, &value)
      return value
    }
    guard let frame = window.frame() else { return nil }
    return WindowFacts(
      frame: frame,
      title: attribute(kAXTitleAttribute) as? String ?? "",
      standard: attribute(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
      minimized: attribute(kAXMinimizedAttribute) as? Bool == true,
      fullScreen: attribute("AXFullScreen") as? Bool == true,
      adjustable: window.writable(kAXPositionAttribute) && window.writable(kAXSizeAttribute))
  }

  /// What the layout panel opens with, for the window the command is run on: the windows that
  /// may take its other side, the one of them Flit last put there, the side it is on as Flit
  /// knows it, and the name of its application.
  struct Listing: Sendable {
    let candidates: [LayoutCandidate<LayoutWindow>]
    let partner: LayoutWindow?
    let side: WindowCommand?
    let current: String
    /// A window Flit put on the other side of the screen is gone or cannot be read, and none
    /// that stands is had in its place: the other side is not chosen for the user.
    let lost: Bool
    /// Those of the windows a layout was given that are still the windows they were given as.
    let confirmed: Set<LayoutWindow>
  }

  /// The windows on the screen for a page of the panel. `restrictedTo` keeps them to one
  /// process, as a check of the fixture does; `permitted` keeps them to the processes a harness
  /// named, as an inspection session does, and then a window of any other is neither listed for
  /// a side nor had for a partner. `remembering` are the windows saved layouts were given: each
  /// is told whether it is still that window. Every window listed is claimed as the window of
  /// its application that it is now.
  static func listing(
    for target: WindowTarget, before: CGRect, screens: [ScreenArea], screen: Int, restrictedTo: pid_t?,
    including: Bool = false, permitted: Set<ProcessIdentity>? = nil, remembering: [LayoutWindow] = []
  ) -> Listing {
    LayoutClaims.prune()
    let onScreen = self.onScreen()
    // The applications with a window on this screen, in the order they are seen. Each is read
    // once; one that takes long has the others wait no longer than two seconds in all.
    var pids: [pid_t] = []
    for window in onScreen {
      guard
        window.layer == 0, window.pid != 0,
        window.pid != ProcessInfo.processInfo.processIdentifier,
        restrictedTo == nil || window.pid == restrictedTo,
        ScreenArea.best(screens, for: window.bounds) == screen
      else { continue }
      if !pids.contains(window.pid) { pids.append(window.pid) }
    }
    let deadline = ContinuousClock.now + .seconds(2)
    var facts: [pid_t: [AXUIElement: WindowFacts]] = [:]
    for pid in pids where ContinuousClock.now < deadline { facts[pid] = windows(of: pid) }
    // The window the command is run on is left out for the split, which puts another window
    // on the other side, and listed for a layout that may save or place it.
    let mine = including
      ? Set<AXUIElement>()
      : Set((facts[target.pid] ?? [:]).keys.filter { CFEqual($0, target.element) })
    let matches: [LayoutCandidates.Match<AXUIElement>] = LayoutCandidates.qualify(
      onScreen: onScreen, screens: screens, screen: screen,
      own: ProcessInfo.processInfo.processIdentifier, only: restrictedTo, excluded: mine,
      windows: { facts[$0] ?? [:] })
    // The other side keeps the window Flit last put there while it still stands where it was
    // left; a window of it that is gone is no reason to choose another for the user.
    let own = WindowTarget.sides.confirmed(
      target.element, current: { WindowTarget(element: $0).frame() },
      onScreen: { WindowTarget(element: $0).onScreen() })
    var paired: AXUIElement?
    var lost = false
    if let own {
      switch WindowTarget.sides.counterpart(
        on: own.screen, of: own.side, otherThan: target.element, current: { WindowTarget(element: $0).frame() },
        onScreen: { WindowTarget(element: $0).onScreen() })
      {
      case .found(let key, _): paired = key
      case .lost: lost = true
      case .none: break
      }
    }
    let offered = LayoutCandidates.offered(matches, permitted: permitted, started: ProcessIdentity.started) {
      LayoutClaims.claim($0, $1)
    }
    let candidates = offered.map(\.window)
    let partner = paired.flatMap { paired in offered.first { CFEqual($0.key, paired) }?.window.key }
    return Listing(
      candidates: candidates, partner: partner, side: own?.side,
      current: onScreen.first { $0.pid == target.pid && $0.bounds.isNear(before) }?.owner ?? "",
      lost: lost,
      confirmed: LayoutCandidates.confirmed(
        remembering, claimed: LayoutClaims.all, onScreen: onScreen, started: ProcessIdentity.started,
        windows: { facts[$0] ?? [:] }))
  }
}
