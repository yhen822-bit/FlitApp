import AppKit

/// Tells once the screens have changed and have stopped changing: a display unplugged, moved or
/// set to another size. The notification comes several times for one change, and comes too for
/// a Dock that grows or a menu bar that changes; a screen that is gone, or lies elsewhere or at
/// another size than it did, is the change that is told of.
@MainActor final class ScreenWatch {
  /// How long the screens must have kept as they are after the last notification before they
  /// are read.
  static let still: Duration = .seconds(1)
  private var observer: NSObjectProtocol?
  private var quiet: Task<Void, Never>?
  private var known: [CGRect] = []
  private let changed: ([ScreenArea]) -> Void

  init(changed: @escaping ([ScreenArea]) -> Void) { self.changed = changed }

  func start() {
    guard observer == nil else { return }
    known = ScreenArea.now().map(\.frame)
    observer = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // On the main queue, which is the main actor.
      MainActor.assumeIsolated { self?.told() }
    }
  }

  func stop() {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    quiet?.cancel()
    quiet = nil
  }

  private func told() {
    quiet?.cancel()
    quiet = Task {
      try? await Task.sleep(for: Self.still)
      guard !Task.isCancelled else { return }
      let screens = ScreenArea.now()
      let frames = screens.map(\.frame)
      defer { known = frames }
      guard known.contains(where: { !frames.contains($0) }) else { return }
      changed(screens)
    }
  }
}
