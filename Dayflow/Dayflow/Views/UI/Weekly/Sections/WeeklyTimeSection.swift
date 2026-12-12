import SwiftUI

struct WeeklyTimeSection: View {
  let current: WeeklyTimeBudget
  let previous: WeeklyTimeBudget
  let isPartialWeek: Bool

  private func duration(_ seconds: Int) -> String {
    WeeklyDashboardBuilder.durationText(seconds / 60)
  }

  private func color(_ kind: WeeklyTimeBudget.Kind) -> Color {
    switch kind {
    case .sleep: .indigo
    case .exercise: .green
    case .away: .teal
    case .manual: .pink
    case .mac: WeeklyPalette.accent
    case .gap: WeeklyPalette.swatchNeutral
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Time accounted for").font(.title3.weight(.semibold))
        Spacer()
        Text("\(duration(current.tracked)) of \(duration(current.elapsed))")
          .monospacedDigit()
      }

      GeometryReader { proxy in
        HStack(spacing: 0) {
          ForEach(WeeklyTimeBudget.Kind.allCases, id: \.self) { kind in
            color(kind).frame(width: proxy.size.width * CGFloat(current.seconds[kind, default: 0])
              / CGFloat(max(1, current.elapsed)))
          }
        }
        .clipShape(Capsule())
      }
      .frame(height: 12)
      .accessibilityHidden(true)

      Grid(horizontalSpacing: 24, verticalSpacing: 8) {
        GridRow {
          Text("Activity").frame(maxWidth: .infinity, alignment: .leading)
          Text(isPartialWeek ? "Week to date" : "Selected week")
          Text(isPartialWeek ? "Same time last week" : "Previous week")
        }
        .foregroundStyle(WeeklyPalette.secondaryText)
        ForEach(WeeklyTimeBudget.Kind.allCases, id: \.self) { kind in
          GridRow {
            HStack {
              Circle().fill(color(kind)).frame(width: 9, height: 9)
              Text(kind.rawValue)
            }
            .gridColumnAlignment(.leading)
            Text(duration(current.seconds[kind, default: 0])).gridColumnAlignment(.trailing)
            Text(duration(previous.seconds[kind, default: 0]))
              .foregroundStyle(WeeklyPalette.secondaryText).gridColumnAlignment(.trailing)
          }
          .accessibilityElement(children: .combine)
        }
      }
      .monospacedDigit()
      Text("Weeks start Monday at 4 AM. Each minute counts once. Manual events take priority over Mac activity. Idle time without an event is untracked.")
        .font(.caption)
        .foregroundStyle(WeeklyPalette.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(WeeklyPalette.text)
    .padding(20)
    .background(WeeklyPalette.cardFill, in: RoundedRectangle(cornerRadius: 16))
    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(WeeklyPalette.cardBorder))
  }
}
