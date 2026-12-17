import SwiftUI

struct LauncherLayoutSection: View {
  @State private var current = LauncherPreferences.read()

  var body: some View {
    let values = Binding(
      get: { current },
      set: { value in
        current = value
        value.save()
      })
    Section {
      adjustment(
        Strings.horizontalOffset, value: values.horizontal, range: LauncherPreferences.offsets,
        start: "arrow.left", end: "arrow.right",
        detail: Strings.offset(current.horizontal, horizontal: true))
      adjustment(
        Strings.verticalOffset, value: values.vertical, range: LauncherPreferences.offsets,
        start: "arrow.down", end: "arrow.up",
        detail: Strings.offset(current.vertical, horizontal: false))
      adjustment(
        Strings.visibleRows, value: values.rows, range: LauncherPreferences.rowCounts,
        start: "minus", end: "plus", detail: Strings.rowCount(current.rows))
    } header: {
      HStack {
        SectionTitle(text: Strings.launcherLayout, symbol: "rectangle.center.inset.filled")
        Spacer()
        Button(Strings.reset) { values.wrappedValue = LauncherPreferences() }
          .controlSize(.small).disabled(current == LauncherPreferences())
      }
    } footer: {
      Text(Strings.layoutHint)
    }
  }

  private func adjustment(
    _ title: String, value: Binding<Int>, range: ClosedRange<Int>,
    start: String, end: String, detail: String
  ) -> some View {
    HStack(spacing: 10) {
      Text(title)
      Image(systemName: start).frame(width: 14).foregroundStyle(.secondary).accessibilityHidden(
        true)
      Slider(
        value: Binding(
          get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
        in: Double(range.lowerBound)...Double(range.upperBound)
      ) { Text(title) }
      .labelsHidden().accessibilityValue(detail)
      Image(systemName: end).frame(width: 14).foregroundStyle(.secondary).accessibilityHidden(true)
      Text(detail).monospacedDigit().frame(width: 68, alignment: .trailing)
      Stepper(title, value: value, in: range).labelsHidden().accessibilityValue(detail)
    }
  }
}
