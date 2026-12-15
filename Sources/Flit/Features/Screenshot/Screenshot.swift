import SwiftUI
import UniformTypeIdentifiers

enum Capture {
  static func select(testWindow: Int? = nil) throws -> ShotImage? {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: "Flit.Capture." + UUID().uuidString)
    try fm.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    let file = root.appending(path: "Capture.png")
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    let selection = testWindow.map { ["-l", String($0), "-o"] } ?? ["-i"]
    task.arguments = selection + ["-x", "-t", "png", file.path]
    try task.run()
    task.waitUntilExit()
    guard fm.fileExists(atPath: file.path) else { return nil }
    return try ShotImage.load(file)
  }
}

@MainActor
final class ScreenshotController: NSObject, NSWindowDelegate {
  private var editors: [NSWindow] = []

  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    editors.removeAll { $0 === window }
  }

  static func copy(_ data: Data) throws {
    let board = Board.current
    board.clearContents()
    guard board.setData(data, forType: .png) else { throw CocoaError(.fileWriteUnknown) }
    Board.ownCount = board.changeCount
  }

  private var selecting = false
  func openPrivacy() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    {
      NSWorkspace.shared.open(url)
    }
  }

  func start() {
    guard !selecting else { return }
    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
      Dialog.message(Strings.capture, detail: Strings.captureAccess)
      openPrivacy()
      return
    }
    selecting = true
    Task {
      defer { selecting = false }
      try? await Task.sleep(for: .milliseconds(220))
      do {
        if let shot = try await Task.detached(
          priority: .userInitiated, operation: { try Capture.select() }
        ).value {
          show(shot)
        }
      } catch { Dialog.message(Strings.shotFailed) }
    }
  }

  func openImage() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.png]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task {
      do { show(try await Task.detached { try ShotImage.load(url) }.value) } catch {
        Dialog.message(Strings.shotFailed)
      }
    }
  }

  @discardableResult
  func show(_ shot: ShotImage) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 940, height: 640),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    editors.append(window)
    window.delegate = self
    window.title = Strings.screenshotTitle
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: ShotEditor(image: shot, close: { [weak window] in window?.close() }))
    window.center()
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    return window
  }
}

private struct ShotCanvas: NSViewRepresentable {
  let image: ShotImage
  let marks: [Mark]
  final class CanvasView: NSView {
    var image: ShotImage?
    var marks: [Mark] = []
    override func draw(_ dirtyRect: NSRect) {
      guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
      ctx.saveGState()
      ctx.scaleBy(x: bounds.width / image.bounds.width, y: bounds.height / image.bounds.height)
      image.draw(marks, in: ctx)
      ctx.restoreGState()
    }
  }
  func makeNSView(context: Context) -> CanvasView { CanvasView() }
  func updateNSView(_ view: CanvasView, context: Context) {
    view.image = image
    view.marks = marks
    view.needsDisplay = true
  }
}

struct ShotEditor: View {
  let image: ShotImage
  let close: () -> Void
  @State private var tool = MarkTool.arrow
  @State private var color = Color.red
  @State private var stroke: CGFloat = 4
  @State private var text = ""
  @State private var history = MarkHistory()
  @State private var draft: Mark?
  @State private var exporting = false

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        ForEach(MarkTool.allCases, id: \.self) { choice in
          Button {
            tool = choice
          } label: {
            Image(systemName: choice.symbol).frame(width: 30, height: 30)
              .background(
                tool == choice ? Color.accentColor.opacity(0.2) : .clear,
                in: RoundedRectangle(cornerRadius: 8))
          }.buttonStyle(.plain).help(Strings.tools[choice.rawValue])
            .accessibilityLabel(Strings.tools[choice.rawValue])
        }
        Divider().frame(height: 20)
        ColorPicker(Strings.ink, selection: $color, supportsOpacity: false).labelsHidden()
        Slider(value: $stroke, in: 1...12, step: 1) { Text(Strings.stroke) }.frame(width: 130)
        Spacer()
        Button {
          history.undo()
        } label: {
          Label(Strings.undoMark, systemImage: "arrow.uturn.backward")
        }
        .keyboardShortcut("z").disabled(history.marks.isEmpty)
        Button {
          history.redo()
        } label: {
          Label(Strings.redoMark, systemImage: "arrow.uturn.forward")
        }
        .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(history.undone.isEmpty)
      }.padding(14)
      if tool == .text {
        TextField(Strings.typeHere, text: $text).textFieldStyle(.roundedBorder).padding(.horizontal)
          .padding(.bottom, 10)
      }
      Divider()
      GeometryReader { proxy in
        let scale = min(
          proxy.size.width / image.bounds.width, proxy.size.height / image.bounds.height)
        ShotCanvas(image: image, marks: history.marks + [draft].compactMap { $0 })
          .frame(width: image.bounds.width * scale, height: image.bounds.height * scale)
          .contentShape(Rectangle())
          .gesture(
            DragGesture(minimumDistance: 0).onChanged { event in
              let point = CGPoint(
                x: event.location.x / scale, y: image.bounds.height - event.location.y / scale)
              if draft == nil {
                draft = Mark(
                  tool: tool, points: [point], ink: NSColor(color).cgColor, width: stroke / scale,
                  text: text)
              } else if tool == .pen {
                draft?.points.append(point)
              } else if let start = draft?.points.first {
                draft?.points = [start, point]
              }
            }.onEnded { _ in
              if let draft, draft.tool != .text || !draft.text.isEmpty { history.add(draft) }
              draft = nil
            }
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }.padding(16).background(.black.opacity(0.08))
      Divider()
      HStack {
        Text("\(image.original.width) × \(image.original.height) px").monospacedDigit()
          .foregroundStyle(.secondary)
        Spacer()
        if exporting { ProgressView().controlSize(.small) }
        Button(Strings.cancel, action: close).keyboardShortcut(.cancelAction)
        Button(Strings.save) { save() }.keyboardShortcut("s")
        Button(Strings.copy) { export(nil) }.keyboardShortcut(.defaultAction).buttonStyle(
          .borderedProminent)
      }.padding(14)
    }.frame(minWidth: 750, minHeight: 400).disabled(exporting)
  }

  private func save() {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = "Flit-" + String(Int(Date.now.timeIntervalSince1970)) + ".png"
    if panel.runModal() == .OK, let url = panel.url { export(url) }
  }

  private func export(_ url: URL?) {
    exporting = true
    let marks = history.marks
    Task {
      defer { exporting = false }
      do {
        let data = try await Task.detached(priority: .userInitiated) { [image] in
          let data = try image.png(marks)
          if let url { try data.write(to: url, options: .atomic) }
          return data
        }.value
        if url == nil {
          try ScreenshotController.copy(data)
        }
        close()
      } catch { Dialog.message(Strings.shotFailed) }
    }
  }
}
