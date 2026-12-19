import SwiftUI

// Present a fresh instance for each cropped screenshot or final stitched image.
struct ShotRedactionReview: View {
  @State private var draft: ShotRedaction
  @State private var zoom: CGFloat = 1
  @State private var busy: Bool
  @State private var message = ""
  @State private var export: Task<Void, Never>?
  @State private var closed = false
  @GestureState private var drag: CGRect?
  let finish: (ShotRedaction.Result?) -> Void

  init(_ draft: ShotRedaction, recognize: Bool = true,
       finish: @escaping (ShotRedaction.Result?) -> Void) {
    _draft = State(initialValue: draft)
    _busy = State(initialValue: recognize)
    self.finish = finish
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("本地脱敏").font(.headline)
        Spacer()
        Text("缩放")
        Slider(value: $zoom, in: 0.25...4).frame(width: 110)
      }
      Text("手机、邮箱和身份证号按整行标记，可能误识别或漏识别。请逐项核对，在图上拖动补框。")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 10) {
        GeometryReader { proxy in
          let scale = min(1, proxy.size.width / draft.bounds.width) * zoom
          ScrollView([.horizontal, .vertical]) {
            canvas(scale)
          }
          .background(.quaternary)
        }
        ScrollView {
          LazyVStack(alignment: .leading) {
            ForEach(Array(draft.candidates.enumerated()), id: \.element.id) { index, item in
              Toggle(isOn: Binding(get: { item.selected }, set: { _ in draft.toggle(item.id) })) {
                Text(item.manual ? "手动框 \(index + 1)" : "候选 \(index + 1)")
              }.toggleStyle(.checkbox)
            }
          }
        }.frame(width: 120)
      }.disabled(busy)
      HStack {
        if busy {
          ProgressView().controlSize(.small)
          Text(export == nil ? "正在本机识别…" : "正在遮盖…")
        } else if !message.isEmpty {
          Text(message)
        } else {
          Text("已选 \(draft.candidates.filter(\.selected).count) 项")
        }
        Spacer()
        Button("取消") {
          closed = true
          export?.cancel()
          finish(nil)
        }.keyboardShortcut(.cancelAction)
        Button("确认遮盖", action: apply)
          .buttonStyle(.borderedProminent)
          .disabled(busy || !draft.candidates.contains(where: \.selected))
      }
    }
    .padding(16)
    .frame(minWidth: 540, minHeight: 350)
    .task {
      guard busy, export == nil else { return }
      do {
        let scanned = try await draft.scan()
        guard !Task.isCancelled, !closed else { return }
        draft = scanned
        if scanned.candidates.isEmpty { message = "未发现候选，请手动核对。" }
      } catch {
        guard !Task.isCancelled, !closed else { return }
        message = "识别失败，请手动补框。"
      }
      busy = false
    }
    .onDisappear { closed = true; export?.cancel() }
  }

  private func canvas(_ scale: CGFloat) -> some View {
    Image(decorative: draft.source, scale: 1)
      .resizable()
      .frame(width: draft.bounds.width * scale, height: draft.bounds.height * scale)
      .overlay(alignment: .topLeading) {
        ZStack(alignment: .topLeading) {
          Color.clear
          ForEach(Array(draft.candidates.enumerated()), id: \.element.id) { index, item in
            let rect = draft.preview(item.rect, scale: scale)
            let color: Color = item.selected ? .blue : .orange
            Rectangle().fill(color.opacity(item.selected ? 0.32 : 0.04))
              .overlay(Rectangle().strokeBorder(color, lineWidth: 2))
              .frame(width: rect.width, height: rect.height)
              .overlay(alignment: .topLeading) {
                Text("\(index + 1)").font(.caption.bold()).padding(2)
                  .foregroundStyle(.white).background(.black).fixedSize()
              }
              .offset(x: rect.minX, y: rect.minY)
          }
          if let drag {
            Rectangle().stroke(Color.accentColor, lineWidth: 2)
              .frame(width: drag.width, height: drag.height)
              .offset(x: drag.minX, y: drag.minY)
          }
        }
      }
      .clipped()
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 2).updating($drag) { value, state, _ in
        state = box(value)
      }.onEnded { value in
        draft.add(box(value), scale: scale)
        message = ""
      })
  }

  private func box(_ value: DragGesture.Value) -> CGRect {
    CGRect(origin: value.startLocation, size: value.translation).standardized
  }

  private func apply() {
    busy = true
    export = Task {
      do {
        let result = try await draft.confirm()
        guard !Task.isCancelled, !closed else { return }
        closed = true
        finish(result)
      } catch {
        guard !Task.isCancelled, !closed else { return }
        message = "遮盖失败，未导出图片。"
        busy = false
        export = nil
      }
    }
  }
}
