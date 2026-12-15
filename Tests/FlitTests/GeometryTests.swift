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
