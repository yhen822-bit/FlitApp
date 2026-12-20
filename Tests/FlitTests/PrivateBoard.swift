import AppKit
import Testing

@testable import Flit

struct PrivateBoard: TestTrait, TestScoping {
  func provideScope(
    for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
  ) async throws {
    try await withBoard(function)
  }

  @MainActor private func withBoard(_ function: @Sendable () async throws -> Void) async throws {
    let context = Board.Context(.withUniqueName())
    defer { context.board.releaseGlobally() }
    try await Board.$scoped.withValue(context) {
      try await function()
    }
  }
}

extension Trait where Self == PrivateBoard {
  static var privateBoard: Self { Self() }
}

@Test(.privateBoard) @MainActor func pasteboardContextFollowsChildTasks() async throws {
  let parent = Board.current
  let history = Clipboard()
  Board.history = history
  Board.copy("outer")
  let count = parent.changeCount
  let child = Board.Context(.withUniqueName())
  defer { child.board.releaseGlobally() }
  await Board.$scoped.withValue(child) {
    await Task { @MainActor in
      #expect(Board.current !== parent && Board.current === child.board)
      #expect(Board.history == nil && Board.ownCount == nil)
      Board.copy("inner")
      #expect(Board.current.string(forType: .string) == "inner")
      #expect(Board.ownCount == child.board.changeCount)
    }.value
  }
  #expect(Board.history === history && Board.ownCount == count)
  #expect(parent.changeCount == count && Board.current.string(forType: .string) == "outer")
}
