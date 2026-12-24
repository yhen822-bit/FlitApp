import CoreGraphics
import Foundation
import Testing

@testable import Flit

// A regression test for a layout one of whose windows is closed before it is placed. What it
// counts is the frames written to every window, and to a window of the same application in
// another process that the user never named for a place in particular. It asks of the product
// only what is on screen and in accessibility. No window is shown.

private let screen = ScreenArea(
  displayID: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
  visible: CGRect(x: 0, y: 30, width: 1920, height: 989))
private let text = "com.apple.TextEdit", chrome = "com.google.Chrome"
private let half = CGRect(x: 0, y: 30, width: 960, height: 989), across = CGRect(x: 960, y: 30, width: 960, height: 989)

private func candidate(_ id: UInt32, _ pid: pid_t, _ application: String, _ bundle: String, _ frame: CGRect) -> PresetCandidate {
  PresetCandidate(
    window: LayoutCandidate(
      key: LayoutWindow(pid: pid, id: id), windowID: id, pid: pid, application: application, title: "", frame: frame),
    bundle: bundle)
}

/// A window that counts the frames written to it.
@AXWorker final class IncidentWindow: LayoutPane {
  var frame: CGRect
  var writes = 0
  init(_ frame: CGRect) { self.frame = frame }
  var current: CGRect? { frame }
  func layOut(_ frame: CGRect) -> Bool {
    writes += 1
    self.frame = frame
    return true
  }
  func putBack(_ frame: CGRect) -> Bool {
    writes += 1
    self.frame = frame
    return true
  }
}

/// The layout — a document on the left, a page of the browser on the right —
/// settled for the document and for a page that is closed by the time Return comes, with the
/// windows of the application that are left on the screen. Carries the layout out as the
/// product does when the page says it is settled: every window to its place, as one change.
@AXWorker private func placeAfter(
  left: [PresetCandidate], saying what: String
) -> (settled: Bool, open: Int, writes: [UInt32: Int]) {
  let document = candidate(100, 10, "文本编辑", text, half)
  let page = candidate(101, 20, "Google Chrome", chrome, across)
  let desk = LayoutPreset(name: "Desk", screen: screen, slots: [
    LayoutSlot(application: text, frame: half, in: screen.visible),
    LayoutSlot(application: chrome, frame: across, in: screen.visible),
  ])
  var pick = PresetPick(presets: [desk], candidates: [document] + left)
  pick.open(0)
  // The places were settled for the document and for a page; that page is gone.
  pick.named = [0: document.id, 1: page.id]
  let settled = pick.settled
  let open = pick.open
  var writes: [UInt32: Int] = [:]
  var panes: [UInt32: IncidentWindow] = [:]
  for candidate in [document] + left { panes[candidate.window.windowID] = IncidentWindow(candidate.window.frame) }
  if case .apply(_, let windows) = pick.press(.confirm) {
    let moves = windows.compactMap { key -> (IncidentWindow, CGRect)? in
      guard let pane = panes[key.id] else { return nil }
      return (pane, desk.slots[windows.firstIndex(of: key) ?? 0].frame(in: screen.visible))
    }
    if case .applied = LayoutSet.place(moves) {} else { Issue.record("the layout did not go where it has it") }
  }
  for (id, pane) in panes { writes[id] = pane.writes }
  print("INCIDENT \(what): settled \(settled), \(open) place open, places \(pick.resolution.count); frames written, by window number: \(writes.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " "))")
  return (settled, open, writes)
}

@Test @AXWorker func theOnlyWindowOfAnApplicationLeftDoesNotTakeThePlaceOfThePageThatWasClosed() {
  // Both pages of the browser started for the run are closed, and its process ends with them.
  // The only window of that application left on the screen is the person's, in another process.
  let person = candidate(103, 21, "Google Chrome", chrome, CGRect(x: 300, y: 150, width: 1000, height: 700))
  let outcome = placeAfter(left: [person], saying: "the person's window alone")
  // The page asks for the window of the open place; Return moves nothing until the user names one.
  #expect(!outcome.settled && outcome.open == 1)
  #expect(outcome.writes[100] == 0 && outcome.writes[103] == 0)
}

@Test @AXWorker func anotherPageOfTheRunIsNotTakenForTheOneThatWasClosed() {
  // One page is closed; the other page of the same process is left.
  let other = candidate(102, 20, "Google Chrome", chrome, CGRect(x: 180, y: 270, width: 760, height: 480))
  let outcome = placeAfter(left: [other], saying: "the other page of the run alone")
  #expect(!outcome.settled && outcome.open == 1)
  #expect(outcome.writes[100] == 0 && outcome.writes[102] == 0)
}
