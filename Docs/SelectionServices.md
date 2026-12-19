# Selection services integration

All types are internal. The owner must discard stale request IDs, cancel tasks on dismissal or selection change and clear text, images, errors and results from memory. Use only after source exclusion and permission checks. Never pass selections through launcher search, ranking, link rows, icon requests, clipboard storage, logs or analytics. Show only SelectionServicesError.localizedDescription on failure.

## Translation

On Translate, assign a new SelectionServicesTranslation(text:source:target:) with explicit Locale.Language values. Mount the following background on the toolbar. Removing the request unmounts the session. Do not use text as an identity.

```swift
.background {
  if let pending {
    SelectionServicesTranslationHost(request: pending) { id, result in
      guard self.pending?.id == id else { return }
      self.translation = result
      self.pending = nil
    }
  }
}
```

macOS 14 shows an upgrade hint. On macOS 15+ availability() checks the explicit pair before configuring translationTask and again before translation. No preparation, download action, automatic detection or web fallback. Cancellation discards late output. System package changes during a session and physical OS versions require manual verification.

## Web and Finder

Keep one SelectionServicesWeb on the main actor. Initialize networkEnabled from an opt-in setting (default false). Offer only items with a SelectionServicesWeb.Grant(item), displaying the full template and host in settings with a static symbol. Only an explicit approval adds the grant to web.grants. Persist only approved Codable grants and the switch if required. On every committed catalog change call web.reconcile(links.items) and save the pruned grants. Do not reconcile against an initial loading placeholder.

```swift
// Separate button actions, never selection-change callbacks.
try web.openQuicklink(grant, in: links.items, text: selection)
try web.openAddress(address)
try await SelectionServicesLocal.reveal(path, userRequested: true)
```

Only one distinct free-text argument is supported. Repeated occurrences are allowed. Hidden links, custom application overrides, clipboard substitutions and choice fields are excluded. Explicit HTTP(S) URLs and bare IPs (HTTP) go to the default handler. Explain that browser history and server redirects are outside Flit. Finder accepts absolute local regular files or directories only. Symlinks and /Volumes are conservatively excluded. The mount snapshot and component checks cannot make a subsequent path-based Finder handoff atomic against concurrent filesystem changes.

## Screenshot OCR

In Screenshot/SelectionView.swift add an OCR action to ShotToolbar calling state.view?.export(.recognize), add recognize to Destination and include it in the existing .copy, .save PNG branch. After the existing exportID guard, before copying or completing, use the following branch with a main-actor callback supplied by the screenshot owner.

```swift
if case .recognize = destination {
  let result = try await SelectionServicesLocal.recognize(png: data)
  guard exportID == id, let controller else { return }
  controller.completeExport()
  presentReadOnlyToolbar(result.text)
  return
}
```

Keep the existing screenshot permission checks. Route OCR errors to the localized failure hint only while the export is current. Invalidate exportID on cancellation. Vision runs off the main actor and synchronous recognition may finish after cancellation. OCRResult has only text. Create a fresh read-only toolbar context with no AX target, no replacement actions and no automatic translation, copy or network request.

## Verification

Swift 6.3.3, arm64, base 7e3318d, local SwiftPM cache. Both commands exited 0.

- `swift build -j 2 --disable-automatic-resolution`
- `swift test -j 2 --disable-automatic-resolution --filter selectionServices` ran six tests in 0.284 seconds, all passed. Simulated browser, translation availability and errors, late cancellation, explicit Finder permission and mount exclusion, temporary symlink, actual Vision recognition on synthetic PNG.

Earlier runs caught a Swift 6 session isolation diagnostic, an edit during compilation and a temporary-directory fixture traversing a symlink. Retested after isolating the session in the callback and resolving the fixture via realpath. No live browser, Finder, translation, permission changes, real screen capture, application launch, preview or shared UI wiring.
