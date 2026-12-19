# Selection capture integration

Keep the service and triggers alive on the main actor. Show a nonactivating panel, clear its model and cancel outstanding actions on invalidation, and call triggers.stop() before releasing the owner. Capture never requests permission. Refresh trigger configuration when permission or preferences change.

```swift
let capture = SelectionCaptureService()
capture.excludedBundleIDs = excludedIDs
capture.maximumLength = 4096
capture.onInvalidated = { [weak panel] in panel?.dismissAndClear() }
let triggers = SelectionTriggers(service: capture) { [weak panel] snapshot, reason in
  guard let snapshot else { return }
  panel?.present(snapshot, at: snapshot.anchor)
}
triggers.configure(mouse: mouseEnabled, doubleOption: doubleOptionEnabled)
// Existing Hotkeys recorder and Carbon dispatch
keys.assign(shortcut, to: SelectionTriggers.hotkeyID)
if id == SelectionTriggers.hotkeyID && keys.recording == nil { triggers.hotkey() }
```

Run assign only on user edits. Hotkeys.start() registers saved values. Disable dispatch when the feature is off. Use triggers.cancel() on dismissal. Both optional monitors start off. Mouse selection requires three points of drag and a 300 ms delay. Double Option uses two taps up to 250 ms each within 400 ms of each other. It compares aggregate key counts without monitoring typed keys.

For direct invocation use await capture.capture(). SelectionSnapshot exposes text, anchor in AppKit screen points and isEditable. Its token is private. Only offer await capture.replace(snapshot, with: result) for editable snapshots. Any attempt on the current snapshot consumes it. Never retry a failed write or synthesize paste. Keep text out of logs, persistence, launcher learning, and automatic external requests.

## Boundaries

- Default lifetime is 30 seconds. Both input and replacement limits use UTF-16 units. App deactivation invalidates immediately. Within one app, window, control, selection range and exact text are checked at replacement. There is no continuous observation of selection or transient focus changes within one app.
- AX requests use a 150 ms per-message timeout on AXWorker. AX offers no atomic compare-and-set. A target may change after the final check or apply a setter that times out. Only controls exposing a verified window and selected range are supported. Sensitive-field detection relies on the target reporting the secure subrole and macOS secure input. Missing range bounds fall back to the pointer at capture.
- Compatibility copy stays unavailable even for explicit invocation. NSPasteboard lacks a conditional restore operation. A changeCount check followed by clearContents can destroy a concurrent copy. Board.ownCount suppresses Flit writes in Clipboard.poll(), but cannot reliably identify a foreign app's copy. Do not issue Command-C. A future compatible transport must isolate sensitive content and guarantee ownership through restoration before enabling it. Use Board.copy only for a separate explicit user copy action.

## Verification

On arm64 Swift 6.3.3 with cached dependencies and GIT_ALLOW_PROTOCOL=file, swift build --disable-automatic-resolution -j 2 exited 0. swift test --disable-automatic-resolution -j 2 --filter SelectionCaptureTests exited 0 with six passing synthetic tests in 1.167 s. Earlier builds encountered source edits during compilation and a Swift Testing macro rejecting a mutating call. Evaluating the call before the assertion and rerunning after edits resolved both.

No UI preview, packaging, live AX, physical multi-display, permission, clipboard, actual keyboard/mouse or macOS 14 checks were performed. Integration should test a nonactivating panel, secure field rejection, switching windows before replacement and moving the source above or left of the primary display using disposable content.
