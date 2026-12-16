import Foundation
import Testing

@testable import Flit

@MainActor
private final class PermissionFixture {
  var trusted = true
  var allowed = false
  var requests = 0
  var response = false

  func launch() -> ControlPermissions {
    ControlPermissions(
      checkAX: { self.trusted }, checkPost: { self.allowed },
      requestPost: {
        self.requests += 1
        return self.response
      })
  }
}

@MainActor @Test func deniedPasteOnlyPromptsOnExplicitFirstRequest() {
  let system = PermissionFixture()
  let permissions = system.launch()
  #expect(permissions.accessibility)
  #expect(!permissions.refresh())
  #expect(system.requests == 0)
  permissions.requestPaste()
  permissions.requestPaste()
  #expect(!permissions.refresh())
  #expect(system.requests == 1)
  #expect(permissions.requested)
}

@MainActor @Test func delayedGrantAndRevocationUseCurrentPreflight() {
  let system = PermissionFixture()
  system.response = true
  let permissions = system.launch()
  permissions.requestPaste()
  #expect(!permissions.postEvents)
  system.allowed = true
  system.trusted = false
  #expect(permissions.refresh())
  #expect(permissions.postEvents && !permissions.accessibility)
  system.allowed = false
  #expect(!permissions.refresh())
  #expect(!permissions.postEvents)
  #expect(system.requests == 1)
}

@MainActor @Test func relaunchChecksAgainWithoutRequesting() {
  let system = PermissionFixture()
  let first = system.launch()
  first.requestPaste()
  #expect(!first.postEvents)
  system.allowed = true
  let second = system.launch()
  #expect(second.postEvents && !second.requested)
  second.requestPaste()
  #expect(system.requests == 1)
}

@Test func privacySettingsBySystemVersion() {
  func route(_ major: Int, _ minor: Int, _ patch: Int) -> ControlSettings {
    ControlSettings(.init(majorVersion: major, minorVersion: minor, patchVersion: patch))
  }
  #expect(route(14, 0, 0) == .accessibility)
  #expect(route(26, 7, 4).destination.contains("Privacy_Accessibility"))
  #expect(route(27, 0, 0) == .deviceControl)
  #expect(route(27, 2, 1) == .deviceControl)
  #expect(route(27, 3, 0) == .split)
  #expect(route(27, 2, 1).destination == route(27, 3, 0).destination)
  #expect(!route(27, 2, 1).destination.contains("Privacy_Accessibility"))
}
