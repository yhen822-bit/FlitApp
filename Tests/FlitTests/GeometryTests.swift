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
