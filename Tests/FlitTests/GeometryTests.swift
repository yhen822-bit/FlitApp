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
  let result = Fuzzy.search(WindowCommand.allCases.map(\.row), query: "left half")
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
  #expect(Set(WindowCommand.allCases.map(\.id)).count == Strings.windowCommands.count)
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
