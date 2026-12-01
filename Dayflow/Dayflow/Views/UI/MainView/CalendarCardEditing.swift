import SwiftUI

extension View {
  @ViewBuilder
  func calendarCardEditing(
    _ activity: TimelineActivity, height: CGFloat, pixelsPerMinute: CGFloat,
    day: Date, column: Int = 0, dayWidth: CGFloat = 0,
    onEdit: @escaping (TimelineActivity, CalendarEdit) -> Void
  ) -> some View {
    if activity.recordId != nil && activity.category.caseInsensitiveCompare("System") != .orderedSame {
      modifier(CalendarCardEditing(
        activity: activity, height: height, pixelsPerMinute: pixelsPerMinute,
        day: day, column: column, dayWidth: dayWidth, onEdit: onEdit))
    } else {
      self
    }
  }
}

private struct CalendarCardEditing: ViewModifier {
  let activity: TimelineActivity
  let height: CGFloat
  let pixelsPerMinute: CGFloat
  let day: Date
  let column: Int
  let dayWidth: CGFloat
  let onEdit: (TimelineActivity, CalendarEdit) -> Void

  private struct DragPreview {
    let range: DateInterval
    let offset: CGSize
  }

  @GestureState private var preview: DragPreview?
  @State private var showSplit = false
  @State private var splitTime = Date()

  func body(content: Content) -> some View {
    content
      .simultaneousGesture(
        DragGesture(minimumDistance: 4)
          .updating($preview) { value, state, _ in state = dragPreview(for: value) }
          .onEnded { value in
            guard let range = dragPreview(for: value)?.range else { return }
            onEdit(activity, .changeTime(start: range.start, end: range.end))
          }
      )
      .overlay {
        if let preview {
          Text("\(preview.range.start.formatted(date: .omitted, time: .shortened)) – \(preview.range.end.formatted(date: .omitted, time: .shortened))")
            .font(.caption.monospacedDigit())
            .padding(5)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .offset(preview.offset)
            .allowsHitTesting(false)
        }
      }
      .help("Drag to move. Drag the top or bottom edge to resize.")
      .contextMenu {
        Button("Split at Time…") {
          let midpoint = (activity.startTime.timeIntervalSince1970
            + activity.endTime.timeIntervalSince1970) / 2
          splitTime = Date(timeIntervalSince1970: (midpoint / 60).rounded(.down) * 60)
          showSplit = true
        }
        .disabled(activity.endTime.timeIntervalSince(activity.startTime) < 120)
        Button("Merge with Previous") { onEdit(activity, .mergeWithPrevious) }
        Button("Merge with Next") { onEdit(activity, .mergeWithNext) }
      }
      .popover(isPresented: $showSplit) {
        VStack(alignment: .leading, spacing: 12) {
          DatePicker("Split time", selection: $splitTime,
            in: activity.startTime.addingTimeInterval(1)...activity.endTime.addingTimeInterval(-1),
            displayedComponents: [.date, .hourAndMinute])
          Button("Split Entry") {
            showSplit = false
            onEdit(activity, .split(at: splitTime))
          }
          .keyboardShortcut(.defaultAction)
        }
        .padding()
      }
  }

  private func dragPreview(for drag: DragGesture.Value) -> DragPreview? {
    let minutes = (drag.translation.height / pixelsPerMinute).rounded()
    let seconds = TimeInterval(minutes * 60)
    let edge = min(height / 4, 8)
    let bounds = day.getDayInfoFor4AMBoundary()
    let start = activity.startTime
    let end = activity.endTime
    let newStart: Date
    let newEnd: Date
    var days = 0
    if drag.startLocation.y <= edge && start >= bounds.startOfDay {
      newStart = start.addingTimeInterval(seconds)
      newEnd = end
    } else if drag.startLocation.y >= height - edge && end <= bounds.endOfDay {
      newStart = start
      newEnd = end.addingTimeInterval(seconds)
    } else {
      let columns = dayWidth > 0 ? Int((drag.translation.width / dayWidth).rounded()) : 0
      days = min(6 - column, max(-column, columns))
      guard (days != 0 || seconds != 0),
        let shifted = Calendar.current.date(byAdding: .day, value: days, to: start) else {
        return nil
      }
      newStart = shifted.addingTimeInterval(seconds)
      let duration = activity.storedTimeRange.map { TimeInterval($0.count) }
        ?? end.timeIntervalSince(start)
      newEnd = newStart.addingTimeInterval(duration)
    }
    guard (newStart != start || newEnd != end),
      (try? TimelineEventRules.validated(
        title: activity.title, category: activity.category, start: newStart, end: newEnd)) != nil
    else { return nil }
    return DragPreview(
      range: DateInterval(start: newStart, end: newEnd),
      offset: CGSize(width: CGFloat(days) * dayWidth, height: minutes * pixelsPerMinute))
  }
}
