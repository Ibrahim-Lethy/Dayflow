import Foundation

extension TimelineCard {
  var isManualEvent: Bool { batchId == nil && isUserModified }

  var awayActivity: AwayActivity? {
    guard isManualEvent else { return nil }
    return projectTags?.compactMap(AwayActivity.matching).first ?? AwayActivity.matching(title)
  }
}

struct WeeklyTimeBudget: Sendable {
  // First active kind wins. Explicit away events take precedence over overlapping Mac cards.
  enum Kind: String, CaseIterable, Sendable {
    case sleep = "Sleep"
    case exercise = "Exercise"
    case away = "Away"
    case manual = "Other manual"
    case mac = "Mac"
    case gap = "Untracked"
  }

  private(set) var seconds: [Kind: Int] = [:]
  var elapsed: Int { seconds.values.reduce(0, +) }
  var tracked: Int { elapsed - seconds[.gap, default: 0] }

  init(cards: [TimelineCard], categories: [TimelineCategory], range: WeeklyDateRange, until: Date) {
    let start = Int(range.weekStart.timeIntervalSince1970)
    let end = Int(min(until, range.weekEnd).timeIntervalSince1970)
    guard end > start else { return }
    var ignored: Set<String> = ["idle", "system"]
    for category in categories where category.isIdle || category.isSystem {
      ignored.insert(category.name.lowercased())
    }

    var edges: [(time: Int, kind: Kind, delta: Int)] = []
    for card in cards {
      guard let from = card.startTs, let to = card.endTs,
        max(start, from) < min(end, to), !ignored.contains(card.category.lowercased())
      else { continue }
      let kind: Kind
      switch card.awayActivity {
      case .sleep: kind = .sleep
      case .exercise: kind = .exercise
      case .away: kind = .away
      case nil: kind = card.isManualEvent ? .manual : .mac
      }
      edges.append((max(start, from), kind, 1))
      edges.append((min(end, to), kind, -1))
    }

    var active: [Kind: Int] = [:]
    var cursor = start
    for edge in edges.sorted(by: { $0.time < $1.time }) {
      if edge.time > cursor {
        let kind = Kind.allCases.first { active[$0, default: 0] > 0 } ?? .gap
        seconds[kind, default: 0] += edge.time - cursor
        cursor = edge.time
      }
      active[edge.kind, default: 0] += edge.delta
    }
    seconds[.gap, default: 0] += end - cursor
  }
}
