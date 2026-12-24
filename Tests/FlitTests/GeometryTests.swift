import Foundation
import Testing

@testable import Flit

@Test func visibleAreaLayout() throws {
  let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
  let usable = CGRect(x: 0, y: 25, width: 1440, height: 825)
  let screen = ScreenArea(frame: bounds, visible: usable)
  let original = CGRect(x: 20, y: 60, width: 400, height: 320)
  #expect(screen.target(.maximize, original: original) == usable)
  let left = try #require(screen.target(.left, original: original, edge: 10, gap: 8))
  let right = try #require(screen.target(.right, original: original, edge: 10, gap: 8))
  #expect(left.minX == 10 && left.minY == 35)
  #expect(right.maxX == 1430 && right.maxY == 840)
  #expect(right.minX - left.maxX == 8)
  let top = try #require(screen.target(.top, original: original))
  let bottom = try #require(screen.target(.bottom, original: original))
  #expect(top.maxY == bottom.minY)
  #expect(top.height + bottom.height == usable.height)
  let center = try #require(screen.target(.center, original: original))
  #expect(center.size == original.size && abs(center.midY - usable.midY) <= 0.5)
}

@Test func perWindowRestore() {
  var undo = UndoFrames<String>()
  let a = CGRect(x: 50, y: 50, width: 500, height: 500)
  let b = CGRect(x: 20, y: 30, width: 300, height: 300)
  undo.success("one", original: a, command: .left)
  undo.success("two", original: b, command: .center)
  #expect(undo.frames["one"] == a)
  undo.success("one", original: b, command: .restore)
  #expect(undo.frames["one"] == nil)
  #expect(undo.frames["two"] == b)
  undo.remove("two")
  #expect(undo.frames.isEmpty)
}

@Test func englishCommand() {
  let result = Fuzzy.search(WindowCommand.supported.map(\.row), query: "left half")
  #expect(result.first?.id == WindowCommand.left.id)
}

@Test func multipleDisplays() throws {
  let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
  let above = CGRect(x: 0, y: 1080, width: 1280, height: 800)
  let screens = [left, above].map { bounds -> ScreenArea in
    let ax = ScreenArea.flip(bounds, primaryTop: 1080)
    return ScreenArea(frame: ax, visible: ax)
  }
  #expect(screens[1].frame.minY == -800)
  #expect(ScreenArea.flip(screens[1].frame, primaryTop: 1080) == above)
  let original = CGRect(x: -1920, y: 0, width: 960, height: 540)
  #expect(ScreenArea.best(screens, for: original) == 0)
  let moved = screens[0].move(original, to: screens[1])
  #expect(moved == CGRect(x: 0, y: -800, width: 640, height: 360))
  let back = screens[1].move(moved, to: screens[0])
  #expect(back.origin == original.origin && back.size == moved.size)
  let thirds = try [WindowCommand.thirdLeft, .thirdMiddle, .thirdRight].map { cmd in
    try #require(screens[1].target(cmd, original: moved, edge: 8, gap: 4))
  }
  #expect(thirds[0].maxX + 4 == thirds[1].minX)
  #expect(thirds[1].maxX + 4 == thirds[2].minX)
  #expect(thirds[2].maxX == 1272)
  let quarters = try [WindowCommand.topLeft, .topRight, .bottomLeft, .bottomRight].map { cmd in
    try #require(screens[0].target(cmd, original: original))
  }
  #expect(quarters[0] == original)
  #expect(quarters[3].origin == CGPoint(x: -960, y: 540))
  #expect(screens[0].target(.maxWidth, original: original)?.height == original.height)
  #expect(screens[0].target(.maxHeight, original: original)?.width == original.width)
  #expect(Set(WindowCommand.supported.map(\.id)).count == Strings.windowCommands.count)
}

@Test func dockBoundary() {
  let builtIn = ScreenArea.fromAppKit(
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visible: CGRect(x: 0, y: 60, width: 1512, height: 889), primaryTop: 982)
  let external = ScreenArea.fromAppKit(
    frame: CGRect(x: -536, y: 982, width: 2560, height: 1440),
    visible: CGRect(x: -536, y: 982, width: 2560, height: 1410), primaryTop: 982)
  #expect(builtIn.visible == CGRect(x: 0, y: 33, width: 1512, height: 888))
  #expect(external.visible == CGRect(x: -536, y: -1410, width: 2560, height: 1410))
  #expect(builtIn.target(.left, original: .zero) == CGRect(x: 0, y: 33, width: 756, height: 888))
  #expect(builtIn.target(.bottom, original: .zero)?.maxY == 921)
}

@Test func sixthsAndExactFrames() throws {
  let bounds = CGRect(x: -3000, y: -2000, width: 3000, height: 2000)
  let area = ScreenArea(frame: bounds, visible: bounds)
  let cmds: [WindowCommand] = [.sixthTL, .sixthTC, .sixthTR, .sixthBL, .sixthBC, .sixthBR]
  let cells = try cmds.map { try #require(area.target($0, original: .zero, edge: 10, gap: 8)) }
  #expect(cells[0].minX == -2990 && cells[0].minY == -1990)
  #expect(cells[5].maxX == -10 && cells[5].maxY == -10)
  for i in 0..<3 { #expect(cells[i].maxY + 8 == cells[i + 3].minY) }
  for i in [0, 1, 3, 4] { #expect(cells[i].maxX + 8 == cells[i + 1].minX) }
  #expect(area.target(.reasonable, original: bounds)?.size == CGSize(width: 1025, height: 900))
  #expect(WindowCommand.moveExact.exactFrame(["-500", "20"], original: bounds)?.minX == -500)
  #expect(WindowCommand.resizeExact.exactFrame(["0", "40"], original: bounds) == nil)
  #expect(WindowCommand.resizeExact.exactFrame(["640", "480"], original: bounds)?.width == 640)
}

@Test func legacyWindowGridUsesTheSameBands() throws {
  let bounds = CGRect(x: -1100, y: -700, width: 1003, height: 709)
  let screen = ScreenArea(frame: bounds, visible: bounds)
  let columns: [WindowCommand] = [.thirdLeft, .thirdMiddle, .thirdRight]
  let sixths: [[WindowCommand]] = [[.sixthTL, .sixthTC, .sixthTR], [.sixthBL, .sixthBC, .sixthBR]]
  for gap: CGFloat in [0, 6, 17] {
    func target(_ command: WindowCommand) throws -> CGRect {
      try #require(screen.target(command, original: bounds, edge: 7, gap: gap))
    }
    for (index, command) in [WindowCommand.top, .bottom].enumerated() {
      let row = try target(command)
      for (column, sixth) in zip(columns, sixths[index]) {
        let expected = try target(column).intersection(row)
        #expect(try target(sixth) == expected)
      }
      let left = try target(index == 0 ? .topLeft : .bottomLeft)
      let right = try target(index == 0 ? .topRight : .bottomRight)
      #expect(left.union(right) == row)
      #expect(right.minX - left.maxX == gap)
      #expect(left.width == floor((row.width - gap) / 2))
    }
  }
  #expect(screen.target(.sixthTC, original: bounds, gap: 501) == nil)
}

@Test func fourPressesAcrossDisplays() throws {
  let options = WindowOptions(edge: 10, gap: 12)
  for bounds in [CGRect(x: -1220, y: 28, width: 1220, height: 890),
                 CGRect(x: 0, y: -1000, width: 1520, height: 941)] {
    let screen = ScreenArea(frame: bounds, visible: bounds)
    let region = bounds.insetBy(dx: options.edge, dy: options.edge)
    let short = CGRect(x: bounds.minX + 63, y: bounds.minY + 51, width: 411, height: 204)
    for command in [WindowCommand.left, .right, .fixedCenter] {
      var before = short
      var last: WindowCycle<Int>?
      var undo = UndoFrames<Int>()
      let unit = (region.width - options.gap) / 6
      let widths = command == .fixedCenter
        ? [0.6, 0.5, 0.8, 0.6].map { round(region.width * $0) }
        : [3, 2, 4, 3].map { unit * CGFloat($0) }
      for width in widths {
        var cycle = try #require(WindowCycle(previous: last, key: 1, command: command,
          screen: screen, options: options, before: before))
        let result = try #require(screen.target(command, original: before,
          edge: options.edge, gap: options.gap, step: cycle.step))
        #expect(result.width == width)
        #expect(result.minY == region.minY && result.maxY == region.maxY)
        if command == .left { #expect(result.minX == region.minX) }
        if command == .right { #expect(result.maxX == region.maxX) }
        if command == .fixedCenter { #expect(result.midX == region.midX) }
        cycle.actual = result
        last = cycle
        before = result
        undo.success(1, original: cycle.original, command: command)
        #expect(undo.frames[1] == short)
      }
      undo.success(1, original: before, command: .restore)
      #expect(undo.frames.isEmpty)
    }
    #expect(screen.target(.center, original: short)?.size == short.size)
  }
}

@Test func cycleConstraintsAndResets() throws {
  let bounds = CGRect(x: -999, y: 27, width: 999, height: 711)
  let screen = ScreenArea(displayID: 1, frame: bounds, visible: bounds)
  let original = bounds.insetBy(dx: 90, dy: 100)
  let size = CGSize(width: 550, height: 711)
  let actual = try #require(screen.anchored(.right, size: size, edge: 0))
  #expect(actual.maxX == bounds.maxX)
  let centered = try #require(screen.anchored(.fixedCenter, size: size, edge: 0))
  #expect(abs(centered.midX - bounds.midX) <= 0.5)
  #expect(screen.anchored(.left, size: CGSize(width: 1000, height: 711), edge: 0) == nil)
  var first = try #require(WindowCycle(previous: nil, key: 1, command: .right,
    screen: screen, options: .init(), before: original))
  first.actual = actual
  func next(_ command: WindowCommand = .right, key: Int = 1, id: UInt32 = 1, dx: CGFloat = 0)
    -> WindowCycle<Int>? {
    var area = screen
    area.displayID = id
    return WindowCycle(previous: first, key: key, command: command, screen: area,
      options: .init(), before: actual.offsetBy(dx: dx, dy: 0))
  }
  #expect(next(dx: 1)?.step == 1)
  #expect(next(dx: -10)?.step == 0)
  #expect(next(dx: -10)?.original == actual.offsetBy(dx: -10, dy: 0))
  #expect(next(.left)?.step == 0)
  #expect(next(.fixedCenter)?.step == 0)
  #expect(next(key: 2)?.step == 0)
  #expect(next(id: 2)?.step == 0)
  #expect(next(.maximize) == nil)
  for step in 0..<3 {
    let left = try #require(screen.target(.left, original: original, gap: 8, step: step))
    let right = try #require(screen.target(.right, original: original, gap: 8, step: [0,2,1][step]))
    #expect(right.minX - left.maxX == 8)
  }
}

@Test func customWidthsPersistAndValidate() throws {
  let name = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  var options = WindowOptions()
  options.loadWidths(defaults)
  #expect(options.sideWidths.sequence == "50% → 33⅓% → 66⅔%")
  #expect(options.centerWidths.sequence == "60% → 50% → 80%")
  for bad in ["", "0,25,30", "101,20,40", "30,40", "30,40,50,60", "30,x,60", "10.2,20,30"] {
    defaults.set(bad, forKey: WindowWidths.sideKey)
    options.loadWidths(defaults)
    #expect(options.sideWidths == .side)
    #expect(defaults.string(forKey: WindowWidths.sideKey) == bad)
  }
  let side = try #require(WindowWidths([" 90", "1", "100"]))
  let center = try #require(WindowWidths(["45", "85", "45"]))
  defaults.set(side.stored, forKey: WindowWidths.sideKey)
  defaults.set(center.stored, forKey: WindowWidths.centerKey)
  options.loadWidths(defaults)
  #expect(options.sideWidths.sequence == "90% → 1% → 100%")
  #expect(options.centerWidths == center)
  defaults.set(WindowWidths.side.stored, forKey: WindowWidths.sideKey)
  options.loadWidths(defaults)
  #expect(options.sideWidths == .side)
  #expect(options.centerWidths == center)
}

@Test func customWidthsResetAndAnchor() throws {
  let region = CGRect(x: -1200, y: 20, width: 1200, height: 831)
  let screen = ScreenArea(frame: region, visible: region)
  let before = region.insetBy(dx: 123, dy: 200)
  let widths = try #require(WindowWidths(["80", "25", "40"]))
  for command in [WindowCommand.left, .right, .fixedCenter] {
    var options = WindowOptions(sideWidths: widths, centerWidths: widths)
    var cycle: WindowCycle<Int>?
    var frame = before
    for expected in [960, 300, 480, 960] {
      var next = try #require(WindowCycle(previous: cycle, key: 1, command: command,
        screen: screen, options: options, before: frame))
      frame = try #require(screen.target(command, original: frame, step: next.step, widths: next.widths))
      #expect(frame.width == CGFloat(expected))
      #expect(frame.height == region.height)
      if command == .left { #expect(frame.minX == region.minX) }
      if command == .right { #expect(frame.maxX == region.maxX) }
      if command == .fixedCenter { #expect(frame.midX == region.midX) }
      #expect(next.original == before)
      next.actual = frame
      cycle = next
    }
    options.sideWidths = .side
    options.centerWidths = .center
    let reset = try #require(WindowCycle(previous: cycle, key: 1, command: command,
      screen: screen, options: options, before: frame))
    #expect(reset.step == 0 && reset.original == frame)
  }
}

@Test func sideStepsMeetExactlyAcrossWidths() throws {
  // The widest and the narrowest step add up to the whole available width, at every width,
  // gap and edge margin and in either order: the left takes the floor and the right the
  // ceiling of the same available width, so nothing overlaps and nothing is left over but
  // the configured gap. Only the two widest overlap, and the two narrowest leave apart, by
  // one third of the available width.
  var first: String?
  for available in 3...2200 {
    for (edge, gap) in [(0, 0), (0, 1), (1, 1), (3, 7), (8, 8), (10, 0)] {
      let width = CGFloat(available) + 2 * CGFloat(edge) + CGFloat(gap)
      let bounds = CGRect(x: -137, y: 27, width: width, height: 900)
      let screen = ScreenArea(frame: bounds, visible: bounds)
      func frame(_ command: WindowCommand, _ step: Int) -> CGRect {
        screen.target(command, original: bounds, edge: CGFloat(edge), gap: CGFloat(gap), step: step)!
      }
      func wide(_ command: WindowCommand) -> CGFloat { frame(command, 2).width }
      for (left, right) in [(2, 1), (1, 2), (0, 0)] {
        let seam = frame(.right, right).minX - frame(.left, left).maxX
        if seam != CGFloat(gap), first == nil {
          first = "available \(available), edge \(edge), gap \(gap), steps \(left) and \(right): seam \(seam)"
        }
      }
      let overlap = frame(.left, 2).maxX - frame(.right, 2).minX
      let apart = frame(.right, 1).minX - frame(.left, 1).maxX
      // One third of the available width, less and more the gap.
      if overlap + CGFloat(gap) != apart - CGFloat(gap) || apart - CGFloat(gap) <= 0
        || overlap != wide(.left) + wide(.right) - CGFloat(available) - CGFloat(gap),
        first == nil
      {
        first = "available \(available), edge \(edge), gap \(gap): widest overlap \(overlap), narrowest apart \(apart)"
      }
      for command in [WindowCommand.left, .right] {
        for step in 0..<3 {
          let rect = frame(command, step)
          if rect.minY != bounds.minY + CGFloat(edge) || rect.maxY != bounds.maxY - CGFloat(edge),
            first == nil
          {
            first = "available \(available), edge \(edge): \(command) step \(step) is not full height: \(rect)"
          }
        }
      }
    }
  }
  #expect(first == nil, "\(first ?? "no mismatch")")
  // Custom steps meet the same way when the widest and the narrowest add up to a hundred.
  for (fields, low, high) in [(["50", "40", "60"], 0.0, 0.0), (["50", "45", "60"], 0.05, 0.05)] {
    let widths = try #require(WindowWidths(fields))
    for available in stride(from: 100, through: 4000, by: 37) {
      let bounds = CGRect(x: -50, y: 30, width: CGFloat(available), height: 989)
      let area = ScreenArea(frame: bounds, visible: bounds)
      let left = try #require(area.target(.left, original: bounds, step: 2, widths: widths))
      let right = try #require(area.target(.right, original: bounds, step: 1, widths: widths))
      let overlap = left.maxX - right.minX
      #expect(overlap >= (low * CGFloat(available)).rounded(.down) && overlap <= (high * CGFloat(available)).rounded(.up))
    }
  }
  // A window that refuses to go as narrow as the step asks is placed by its own width, which
  // is what reaches into the other side; a width beyond the screen is refused.
  let bounds = CGRect(x: 0, y: 30, width: 1920, height: 989)
  let area = ScreenArea(frame: bounds, visible: bounds)
  let widest = try #require(area.target(.left, original: .zero, step: 2))
  let asked = try #require(area.target(.right, original: .zero, step: 1))
  #expect(asked.width == 640)
  let narrow = try #require(area.anchored(.right, size: CGSize(width: 700, height: asked.height), edge: 0))
  #expect(narrow.minX == 1220 && widest.maxX - narrow.minX == 60)
  #expect(area.anchored(.right, size: CGSize(width: 2000, height: asked.height), edge: 0) == nil)
}

/// Three displays as window management sees them, in points, the top left of the main display at
/// the origin and y downwards: a laptop at twice the scale, a 4K panel left of it set to more
/// space (one and a half, 2560 by 1440 points) and a 1080p panel right of it at one. Their tops
/// are level. This machine has one display: these are made up, as every frame below is.
private func displays() -> (laptop: ScreenArea, wide: ScreenArea, plain: ScreenArea) {
  let laptop = ScreenArea(
    displayID: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visible: CGRect(x: 0, y: 25, width: 1512, height: 957))
  let wide = ScreenArea(
    displayID: 2, frame: ScreenArea.flip(CGRect(x: -2560, y: -458, width: 2560, height: 1440), primaryTop: 982),
    visible: ScreenArea.flip(CGRect(x: -2560, y: -458, width: 2560, height: 1440), primaryTop: 982))
  let plain = ScreenArea(
    displayID: 3, frame: ScreenArea.flip(CGRect(x: 1512, y: -98, width: 1920, height: 1080), primaryTop: 982),
    visible: ScreenArea.flip(CGRect(x: 1512, y: -98, width: 1920, height: 1080), primaryTop: 982))
  #expect(wide.frame == CGRect(x: -2560, y: 0, width: 2560, height: 1440))
  #expect(plain.frame == CGRect(x: 1512, y: 0, width: 1920, height: 1080))
  return (laptop, wide, plain)
}

@Test func carriedBetweenDisplaysLeftAndRight() throws {
  let (laptop, wide, plain) = displays()
  // The lower right quarter of the panel left of the laptop, in negative coordinates.
  let quarter = CGRect(x: -1280, y: 720, width: 1280, height: 720)
  #expect(ScreenArea.best([laptop, plain, wide], for: quarter) == 2)
  let moved = wide.move(quarter, to: laptop)
  // Smaller by the lesser share of the two usable areas, its own proportion kept, at the same
  // corner of the laptop: half the width of each.
  #expect(moved == CGRect(x: 756, y: 557, width: 756, height: 425))
  #expect(laptop.visible.maxX - moved.maxX == 0 && laptop.visible.maxY - moved.maxY == 0)
  #expect(moved.width / laptop.visible.width == quarter.width / wide.visible.width)
  #expect(abs(moved.height / moved.width - quarter.height / quarter.width) < 0.001)
  // Back it is not made larger: it keeps its size at the same corner of the panel.
  let back = laptop.move(moved, to: wide)
  #expect(back == CGRect(x: -756, y: 1015, width: 756, height: 425))
  let across = laptop.move(moved, to: plain)
  #expect(across == CGRect(x: 2676, y: 655, width: 756, height: 425))
  // Within the edge margin of the screen it goes to.
  let inside = wide.move(quarter, to: laptop, edge: 10)
  #expect(inside.maxX == laptop.visible.maxX - 10 && inside.maxY == laptop.visible.maxY - 10)
  #expect(ScreenArea.best([laptop, plain], for: across) == 1)
}

@Test func carriedBetweenOnePanelAtTwoScales() {
  // The same 3840 by 2160 panel at twice the scale has 1920 by 1080 points, and set to more
  // space, one and a half, 2560 by 1440. A frame is carried by its share of the points, so it
  // covers the same part of the panel at either.
  let panel = CGRect(x: 0, y: 0, width: 1920, height: 1080)
  let dense = ScreenArea(frame: panel, visible: panel)
  let roomy = ScreenArea(
    displayID: 8, frame: CGRect(x: -2560, y: 0, width: 2560, height: 1440),
    visible: CGRect(x: -2560, y: 0, width: 2560, height: 1440))
  let half = CGRect(x: -2560 + 256, y: 144, width: 1280, height: 720)
  let smaller = roomy.move(half, to: dense)
  #expect(smaller == CGRect(x: 192, y: 108, width: 960, height: 540))
  #expect(smaller.width / dense.frame.width == half.width / roomy.frame.width)
  #expect(smaller.minX / dense.frame.width == (half.minX - roomy.frame.minX) / roomy.frame.width)
  let larger = dense.move(smaller, to: roomy)
  #expect(larger == CGRect(x: -2560 + 320, y: 180, width: 960, height: 540))
}

@Test func leastSizeOfACarriedWindow() {
  let panel = CGRect(x: 0, y: 0, width: 1920, height: 1080)
  let dense = ScreenArea(frame: panel, visible: panel)
  let large = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
  let roomy = ScreenArea(frame: large, visible: large)
  // Three quarters of the panel each way: a quarter less of it on the denser scale.
  let before = CGRect(x: -2560, y: 0, width: 1920, height: 1080)
  #expect(roomy.move(before, to: dense) == CGRect(x: 0, y: 0, width: 1440, height: 810))
  // The application keeps the window at 1600 by 900: that goes where the shares have it.
  let kept = dense.carrying(before, from: roomy, kept: CGSize(width: 1600, height: 900))
  #expect(kept == CGRect(x: 0, y: 0, width: 1600, height: 900))
  let far = CGRect(x: -2560 + 640, y: 360, width: 1920, height: 1080)
  #expect(dense.carrying(far, from: roomy, kept: CGSize(width: 1600, height: 900))
    == CGRect(x: 320, y: 180, width: 1600, height: 900))
  // A size the screen has no room for is not carried.
  #expect(dense.carrying(before, from: roomy, kept: CGSize(width: 2000, height: 900)) == nil)
  #expect(dense.carrying(before, from: roomy, kept: CGSize(width: 1600, height: 1083)) == nil)
  // Nor one the edge margin leaves no room for; two points over are the rounding of points.
  let within = dense.carrying(before, from: roomy, edge: 8, kept: CGSize(width: 1904, height: 1064))
  #expect(within == CGRect(x: 8, y: 8, width: 1904, height: 1064))
  #expect(dense.carrying(before, from: roomy, edge: 8, kept: CGSize(width: 1906, height: 1064)) != nil)
  #expect(dense.carrying(before, from: roomy, edge: 8, kept: CGSize(width: 1907, height: 1064)) == nil)
  #expect(dense.carrying(far, from: roomy, edge: 8, kept: CGSize(width: 1904, height: 1064))
    == CGRect(x: 8, y: 8, width: 1904, height: 1064))
}

@Test func frameOutOfEveryScreen() {
  let (laptop, wide, plain) = displays()
  let onWide = CGRect(x: -1280, y: 720, width: 1280, height: 720)
  #expect(!ScreenArea.offScreen(onWide, among: [laptop, plain, wide]))
  // The panel is unplugged: nothing is under the window.
  #expect(ScreenArea.offScreen(onWide, among: [laptop, plain]))
  // More than a corner of it on the laptop has it on screen: 24 points of it, not 23.
  #expect(!ScreenArea.offScreen(CGRect(x: -1200, y: 720, width: 1280, height: 720), among: [laptop, plain]))
  #expect(!ScreenArea.offScreen(CGRect(x: -1256, y: 720, width: 1280, height: 720), among: [laptop, plain]))
  #expect(ScreenArea.offScreen(CGRect(x: -1257, y: 720, width: 1280, height: 720), among: [laptop, plain]))
  #expect(ScreenArea.offScreen(CGRect(x: 300, y: -500, width: 300, height: 200), among: [laptop, plain]))
  #expect(ScreenArea.offScreen(onWide, among: []))
}

@Test func putBackAfterADisplayIsUnplugged() throws {
  let (laptop, wide, plain) = displays()
  let saved = CGRect(x: -2460, y: 60, width: 1200, height: 800)
  // While the panel is there, a frame of it is put back as it was.
  #expect(ScreenArea.restored(saved, from: wide, among: [laptop, plain, wide]) == saved)
  // Unplugged, no screen covers where it lay: the nearest one, the laptop, takes its place,
  // and the frame goes by the same shares of the usable areas.
  let offered = try #require(ScreenArea.restored(saved, from: wide, among: [laptop, plain]))
  #expect(offered == CGRect(x: 59, y: 70, width: 708, height: 472))
  #expect(laptop.visible.contains(offered))
  // As a window carried to the next display: its share of the width kept, its proportion kept.
  // Within a point, as whole points are.
  #expect(abs(offered.width / laptop.visible.width - saved.width / wide.visible.width) < 0.001)
  #expect(abs(offered.height / offered.width - saved.height / saved.width) < 0.001)
  #expect(abs(
    (offered.minX - laptop.visible.minX) / (laptop.visible.width - offered.width)
      - (saved.minX - wide.visible.minX) / (wide.visible.width - saved.width)) < 0.001)
  // Larger than the laptop has room for: no larger than that, at the same shares.
  let big = CGRect(x: -2560 + 280, y: 20, width: 2000, height: 1400)
  let fitted = try #require(ScreenArea.restored(big, from: wide, among: [laptop, plain]))
  #expect(fitted == CGRect(x: 166, y: 91, width: 1181, height: 826))
  #expect(laptop.visible.contains(fitted))
  #expect(abs(fitted.width / laptop.visible.width - big.width / wide.visible.width) < 0.001)
  // The panel set to another size where it lay: the one that covers most of where it lay.
  let smaller = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
  let resized = ScreenArea(displayID: 2, frame: smaller, visible: smaller)
  let corner = CGRect(x: -2500, y: 60, width: 300, height: 300)
  #expect(ScreenArea.restored(corner, from: wide, among: [laptop, plain, resized])
    == CGRect(x: -1920 + 45, y: 45, width: 225, height: 225))
  // A frame more than a corner of which that screen still has is put back as it was.
  #expect(ScreenArea.restored(saved, from: wide, among: [laptop, plain, resized]) == saved)
  // The laptop is the nearer of the two to where the panel lay; of two as near, the one
  // listed first.
  #expect(ScreenArea.nearest(to: wide, among: [plain, laptop]) == laptop)
  let left = ScreenArea(frame: CGRect(x: -1512, y: 0, width: 1512, height: 982), visible: .zero)
  let right = ScreenArea(frame: CGRect(x: 1512, y: 0, width: 1512, height: 982), visible: .zero)
  let gone = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visible: .zero)
  #expect(ScreenArea.nearest(to: gone, among: [right, left]) == right)
  #expect(ScreenArea.nearest(to: gone, among: [left, right]) == left)
  #expect(ScreenArea.nearest(to: gone, among: [left]) == left)
  #expect(ScreenArea.nearest(to: gone, among: []) == nil)
  // No screen at all: nothing moves.
  #expect(ScreenArea.restored(saved, from: wide, among: []) == nil)
}

@Test func recoveryIsOfferedToManagedWindowsThatAreStillThemselves() throws {
  let (laptop, wide, plain) = displays()
  // Two windows Flit laid out as a pair on the panel, each with where it stood before, and
  // where the system left them once the panel was unplugged: together, beyond every screen.
  let first = ManagedWindow(
    now: CGRect(x: -1300, y: 400, width: 900, height: 600), saved: CGRect(x: -2460, y: 60, width: 1200, height: 800),
    area: wide, same: true)
  let second = ManagedWindow(
    now: CGRect(x: -1300, y: 400, width: 900, height: 600), saved: CGRect(x: -1200, y: 60, width: 1000, height: 800),
    area: wide, same: true)
  let screens = [laptop, plain]
  let both = ScreenRecovery.offered([first, second], among: screens)
  // Each by itself, where it stood before Flit laid out the pair, on the screen that took the
  // panel's place: the one at the left of the laptop, the other at its right.
  #expect(both.map(\.frame) == [CGRect(x: 59, y: 70, width: 708, height: 472), CGRect(x: 804, y: 70, width: 590, height: 472)])
  #expect(both.allSatisfy { laptop.visible.contains($0.frame) })
  #expect(both[0].frame.maxX < both[1].frame.minX)
  #expect(both.map(\.window) == [first, second])
  // One that is no longer the window Flit moved is not offered, and the other still is.
  let other = ManagedWindow(now: second.now, saved: second.saved, area: wide, same: false)
  #expect(ScreenRecovery.offered([first, other], among: screens).map(\.window) == [first])
  // One the system already brought on screen needs no way back.
  let back = ManagedWindow(
    now: CGRect(x: 10, y: 60, width: 900, height: 600), saved: second.saved, area: wide, same: true)
  #expect(ScreenRecovery.offered([back, second], among: screens).map(\.window) == [second])
  // A corner on screen is out of screen still.
  let corner = ManagedWindow(
    now: CGRect(x: -877, y: 400, width: 900, height: 600), saved: second.saved, area: wide, same: true)
  #expect(ScreenRecovery.offered([corner], among: screens).map(\.window) == [corner])
  // No screen to go to: none is offered, and nothing would move.
  #expect(ScreenRecovery.offered([first, second], among: []).isEmpty)
}

@Test func undoKeepsTheScreenAndTheProcessOfEachWindow() {
  let (laptop, wide, _) = displays()
  let a = CGRect(x: -2460, y: 60, width: 1200, height: 800)
  let b = CGRect(x: 50, y: 50, width: 500, height: 500)
  let process = ProcessIdentity(pid: 4321, started: 99)
  var undo = UndoFrames<String>()
  undo.success("one", original: a, command: .left, on: wide, process: process)
  #expect(undo.frames["one"] == a && undo.screens["one"] == wide && undo.processes["one"] == process)
  // One not told of its screen or its process has none, and is still put back as it was.
  undo.success("two", original: b, command: .center)
  #expect(undo.frames["two"] == b && undo.screens["two"] == nil && undo.processes["two"] == nil)
  undo.success("one", original: a, command: .restore, on: laptop, process: process)
  #expect(undo.frames["one"] == nil && undo.screens["one"] == nil && undo.processes["one"] == nil)
  undo.remove("two")
  #expect(undo.frames.isEmpty && undo.screens.isEmpty && undo.processes.isEmpty)
  undo.success("three", original: b, command: .maximize, on: laptop, process: process)
  undo.clear()
  #expect(undo.frames.isEmpty && undo.screens.isEmpty && undo.processes.isEmpty)
}
