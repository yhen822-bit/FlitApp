import AppKit

// AppKit can bypass the delegate on a second terminate(_:) while waiting for
// a reply. Coalesce requests before entering that nested termination path.
@MainActor
final class FlitApplication: NSApplication {
  private var beginQuit: (() -> Bool)?

  func coordinateQuit(_ termination: Termination, clipboard: Clipboard, updates: Updates) {
    beginQuit = { termination.scheduleQuit(clipboard: clipboard, updates: updates) }
  }

  override func terminate(_ sender: Any?) {
    guard beginQuit?() != false else { return }
    // AppKit can run a nested loop for terminateLater. Enter it outside the
    // main dispatch queue so an updater calling terminate from a Task can
    // return and the drain (including its timeout) can run on MainActor.
    let timer = Timer(timeInterval: 0, target: self, selector: #selector(performQuit),
                      userInfo: nil, repeats: false)
    RunLoop.main.add(timer, forMode: .common)
  }

  @objc private func performQuit() { super.terminate(nil) }
}

@MainActor
final class Termination {
  private let timeout: Duration
  private var waiting: Task<Void, Never>?
  private(set) var requested = false

  init(timeout: Duration = .seconds(5)) {
    self.timeout = timeout
  }

  // An external quit can ask the delegate first, then call terminate(_:)
  // after approval. Stopping admission does not schedule that final call.
  private var scheduled = false

  func scheduleQuit(clipboard: Clipboard, updates: Updates) -> Bool {
    guard waiting == nil, !scheduled else { return false }
    scheduled = true
    prepare(clipboard: clipboard, updates: updates)
    return true
  }

  private func prepare(clipboard: Clipboard, updates: Updates) {
    guard !requested else { return }
    requested = true
    clipboard.beginTermination()
    updates.suspend()
    updates.task?.cancel()
  }

  func request(
    clipboard: Clipboard, writes: PendingWrites, updates: Updates,
    reply: @escaping @MainActor (Bool) -> Void
  ) -> NSApplication.TerminateReply {
    guard waiting == nil else { return .terminateLater }
    // System termination may reach the delegate directly.
    prepare(clipboard: clipboard, updates: updates)

    func ready() -> Bool {
      clipboard.pendingOperations == 0 && writes.isEmpty && !updates.busy
    }
    guard !ready() else { return .terminateNow }

    // A write may enqueue another write. Check all owners in the same main-actor
    // turn as the reply, without joining a potentially uncooperative task.
    let deadline = ContinuousClock.now + timeout
    waiting = Task {
      while !ready() && ContinuousClock.now < deadline {
        do { try await Task.sleep(for: .milliseconds(25)) } catch { break }
      }
      let proceed = !Task.isCancelled && ready()
      waiting = nil
      if !proceed {
        clipboard.cancelTermination()
        updates.resumeAfterCancelledQuit()
        scheduled = false
        requested = false
      }
      reply(proceed)
    }
    return .terminateLater
  }

  func cancel() {
    waiting?.cancel()
  }
}
