import ApplicationServices
import Foundation
import Testing

@testable import Flit

// What an inspection session may write to, at the lowest level: every frame the product sets
// goes past one check, whichever way the write came. Named nobody, a session may set no frame
// at all. No window is shown: what is read here is the process these tests run in.

@Test @AXWorker func anInspectionSessionNamedNobodyMayActOnNoWindow() throws {
  let mine = ProcessInfo.processInfo.processIdentifier
  let started = try #require(ProcessIdentity.started(mine))
  // No name at all, an empty list, blanks, and what is not `number:start`: none names a process.
  for named in [nil, "", ",", " , ", "abc", "\(mine)", "\(mine):x", " : "] as [String?] {
    let environment = named.map { ["FLIT_INSPECTION_SNAP_PIDS": $0] } ?? [:]
    let permitted = DragSnapping.permitted(environment: environment, inspection: "a session")
    #expect(permitted == [])
    #expect(permitted.map { !DragSnapping.permitted(mine, among: $0) } == true)
  }
  // Named by number and by start, the process is the session's; by the number with another
  // start it is not, whoever has the number since.
  let own = ["FLIT_INSPECTION_SNAP_PIDS": "\(mine):\(started)"]
  let then = ["FLIT_INSPECTION_SNAP_PIDS": "\(mine):\(started &+ 1)"]
  #expect(DragSnapping.permitted(environment: own, inspection: "a session") == [ProcessIdentity(pid: mine, started: started)])
  #expect(DragSnapping.permitted(mine, among: DragSnapping.permitted(environment: own, inspection: "a session")))
  #expect(!DragSnapping.permitted(mine, among: DragSnapping.permitted(environment: then, inspection: "a session")))
  // Outside an inspection session, as the installed Flit and these tests, every process is.
  #expect(DragSnapping.permitted(environment: ["FLIT_INSPECTION_SNAP_PIDS": ""], inspection: nil) == nil)
  #expect(DragSnapping.permitted(mine, among: DragSnapping.permitted(environment: own, inspection: nil)))
  #expect(DragSnapping.sessionPermitted == nil)
  // The check every write goes past: nothing of it is asked of the window itself.
  let window = WindowTarget(pid: mine, element: AXUIElementCreateApplication(mine))
  #expect(window.mayWrite)
  print("PERMIT named nobody: \(DragSnapping.permitted(environment: [:], inspection: "a session")?.count.description ?? "every process") process; outside a session: \(DragSnapping.sessionPermitted == nil ? "every process" : "the named")")
}
