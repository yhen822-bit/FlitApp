import AppKit
import SwiftUI

/// Images of the split layout panel for invented windows, in both appearances. Nothing is shown:
/// the views are drawn off screen and written as PNG, and no window is ordered anywhere.
enum LayoutPanelRenderer {
  /// Windows of the window server's list that never existed: numbers, applications, titles and
  /// places made up for the pictures.
  static let invented: [LayoutCandidate<LayoutWindow>] = [
    LayoutCandidate(
      key: LayoutWindow(pid: 4101, id: 71), windowID: 71, pid: 4101, application: "Safari",
      title: "合成页面 — 第 1 页", frame: CGRect(x: 1040, y: 120, width: 760, height: 600)),
    LayoutCandidate(
      key: LayoutWindow(pid: 4102, id: 72), windowID: 72, pid: 4102, application: "文本编辑",
      title: "合成文稿.txt", frame: CGRect(x: 200, y: 640, width: 620, height: 340)),
    LayoutCandidate(
      key: LayoutWindow(pid: 4101, id: 73), windowID: 73, pid: 4101, application: "Safari",
      title: "合成页面 — 第 1 页", frame: CGRect(x: 160, y: 90, width: 900, height: 700)),
    LayoutCandidate(
      key: LayoutWindow(pid: 4103, id: 74), windowID: 74, pid: 4103, application: "备忘录",
      title: "合成笔记", frame: CGRect(x: 520, y: 400, width: 540, height: 420)),
  ]

  /// The states the panel is drawn in, by name.
  @MainActor static var samples: [(name: String, model: LayoutPanelModel)] {
    let usable = CGRect(x: 0, y: 30, width: 1920, height: 989)
    let screen = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visible: usable)
    func model(_ choice: LayoutChoice<LayoutWindow>, _ current: String, listing: Bool = false) -> LayoutPanelModel {
      let model = LayoutPanelModel.sample(choice, current: current)
      model.listing = listing
      return model
    }
    let opening = LayoutChoice<LayoutWindow>(
      before: CGRect(x: 140, y: 188, width: 760, height: 512), screen: screen, available: usable.width,
      candidates: [], partner: nil)
    var chosen = LayoutChoice<LayoutWindow>(
      before: CGRect(x: 140, y: 188, width: 760, height: 512), screen: screen, available: usable.width,
      candidates: invented, partner: nil)
    chosen.side = .right
    chosen.ratio = SplitRatio(share: 40)
    chosen.other = invented[0].key
    var mirror = chosen
    mirror.ratio = SplitRatio(share: 30)
    mirror.other = invented[1].key
    var paired = LayoutChoice<LayoutWindow>(
      before: CGRect(x: 0, y: 30, width: 1280, height: 989), screen: screen, available: usable.width,
      candidates: invented, partner: invented[3].key, side: .left)
    paired.ratio = SplitRatio(share: 60)
    let alone = LayoutChoice<LayoutWindow>(
      before: CGRect(x: 140, y: 188, width: 760, height: 512), screen: screen, available: usable.width,
      candidates: [], partner: nil, side: .right)
    let bundles = ["com.apple.Safari", "com.apple.TextEdit", "com.apple.Safari", "com.apple.Notes"]
    let candidates = zip(invented, bundles).map { window, bundle in
      PresetCandidate(window: window, bundle: bundle)
    }
    // Saving: the document and a page of the browser are chosen for the layout, two more are not.
    let saving = LayoutPanelModel.saving(screen: screen, screens: [screen], presets: layouts)
    saving.offer(candidates, current: invented[1].frame)
    saving.toggle(invented[0].key)
    // Placing: three layouts saved, the keys on the first.
    let placing = LayoutPanelModel.placing(screen: screen, screens: [screen], presets: layouts)
    placing.offer(candidates, current: invented[1].frame)
    // Its places: the page was given the first before, and is had for it; the document is the
    // one window of its application on the screen, and still is to be named.
    let settling = LayoutPanelModel.placing(
      screen: screen, screens: [screen], presets: layouts, memories: [layouts[0].id: [0: candidates[0].id]])
    settling.offer([candidates[0], candidates[1], candidates[2]], current: invented[1].frame)
    settling.open(0)
    // No layout saved: the page is the same size, with the screen and nothing on it.
    let none = LayoutPanelModel.placing(screen: screen, screens: [screen], presets: [])
    none.offer(candidates, current: invented[1].frame)
    return [
      ("opening", model(opening, "", listing: true)),
      ("chosen", model(chosen, "合成文稿")),
      ("mirror", model(mirror, "合成文稿")),
      ("paired", model(paired, "Safari")),
      ("alone", model(alone, "文本编辑")),
      ("saving", saving),
      ("presets", placing),
      ("places", settling),
      ("none", none),
    ]
  }

  /// Layouts saved for the pictures, of the applications invented above and of one that is
  /// nowhere: a page beside the document, and two of a kind with the notes.
  static let layouts: [LayoutPreset] = [
    LayoutPreset(
      name: "写作", screen: ScreenArea(
        frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visible: CGRect(x: 0, y: 30, width: 1920, height: 989)),
      slots: [
        LayoutSlot(application: "com.apple.Safari", frame: CGRect(x: 0, y: 30, width: 960, height: 989), in: CGRect(x: 0, y: 30, width: 1920, height: 989)),
        LayoutSlot(application: "com.apple.TextEdit", frame: CGRect(x: 960, y: 30, width: 960, height: 989), in: CGRect(x: 0, y: 30, width: 1920, height: 989)),
      ]),
    LayoutPreset(
      name: "三窗", screen: ScreenArea(
        frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visible: CGRect(x: 0, y: 30, width: 1920, height: 989)),
      slots: [
        LayoutSlot(application: "com.apple.Safari", frame: CGRect(x: 0, y: 30, width: 768, height: 989), in: CGRect(x: 0, y: 30, width: 1920, height: 989)),
        LayoutSlot(application: "com.apple.Notes", frame: CGRect(x: 768, y: 30, width: 576, height: 989), in: CGRect(x: 0, y: 30, width: 1920, height: 989)),
        LayoutSlot(application: "com.apple.TextEdit", frame: CGRect(x: 1344, y: 30, width: 576, height: 989), in: CGRect(x: 0, y: 30, width: 1920, height: 989)),
      ]),
    LayoutPreset(
      name: "双页", screen: ScreenArea(
        frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visible: CGRect(x: 0, y: 30, width: 1920, height: 989)),
      slots: [
        LayoutSlot(application: "com.apple.Safari", frame: CGRect(x: 0, y: 30, width: 960, height: 989), in: CGRect(x: 0, y: 30, width: 1920, height: 989)),
        LayoutSlot(application: "com.apple.Safari", frame: CGRect(x: 960, y: 30, width: 960, height: 989), in: CGRect(x: 0, y: 30, width: 1920, height: 989)),
      ]),
  ]

  /// The preview of a snap over a screen that never was: a window on its way to the left
  /// edge, and the picture of where it would go.
  private struct SnapSample: View {
    let text: String
    var body: some View {
      let screen = ScreenArea(
        frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
        visible: CGRect(x: 0, y: 30, width: 1920, height: 989))
      let preview = SnapTarget(command: .left, screen: screen).frame(edge: 0, gap: 0, widths: nil)!
      let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
      ZStack(alignment: .topLeading) {
        Rectangle().fill(Color(nsColor: .underPageBackgroundColor))
        shape.fill(Color(nsColor: .windowBackgroundColor))
          .overlay(shape.strokeBorder(.primary.opacity(0.25), lineWidth: 1))
          .frame(width: 760, height: 512)
          .offset(x: 180, y: 300)
        SnapPreviewShape(text: text)
          .frame(width: preview.width, height: preview.height)
          .offset(x: preview.minX, y: preview.minY)
      }
      .frame(width: screen.frame.width, height: screen.frame.height)
    }
  }

  /// Writes `snap-appearance.png`: the preview over a made-up screen, in both appearances.
  @MainActor static func renderSnap(to folder: URL) throws -> [String] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var written: [String] = []
    for (appearance, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
      guard let look = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua) else { continue }
      let renderer = ImageRenderer(
        content: SnapSample(text: Strings.snapRelease(WindowCommand.left.title))
          .environment(\.colorScheme, scheme))
      renderer.scale = 1
      var image: NSImage?
      look.performAsCurrentDrawingAppearance { image = renderer.nsImage }
      guard let image, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
        let png = bitmap.representation(using: .png, properties: [:])
      else { continue }
      let name = "snap-\(appearance).png"
      try png.write(to: folder.appending(path: name))
      written.append(name)
    }
    return written
  }

  /// Writes a picture of every page in both appearances, and returns their names. The page is
  /// drawn by the view that shows it in the panel, without a window: the field of the name is
  /// an AppKit view, which a picture taken from the SwiftUI content alone leaves out.
  @MainActor static func render(to folder: URL) throws -> [String] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var written: [String] = []
    for (appearance, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      guard let look = NSAppearance(named: name) else { continue }
      for sample in samples {
        // The look of the view is the look the content draws in.
        let host = LayoutPanelHost(rootView: LayoutPanelContent(model: sample.model, press: { _ in }))
        host.appearance = look
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let width = Int(host.bounds.width), height = Int(host.bounds.height)
        // Twice the points, as a Retina screen has it, over the color of a window.
        guard let bitmap = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
          bitsPerPixel: 0)
        else { continue }
        bitmap.size = CGSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.windowBackgroundColor.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { continue }
        let file = "\(sample.name)-\(appearance).png"
        try png.write(to: folder.appending(path: file))
        written.append(file)
      }
    }
    return written
  }
}
