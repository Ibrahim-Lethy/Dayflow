import XCTest

@testable import Dayflow

final class WeeklyTimeBudgetTests: XCTestCase {
  private let week = WeeklyDateRange.containing(Date(timeIntervalSince1970: 1_700_000_000))

  private func card(
    _ from: Int, _ to: Int, title: String = "Work", tag: String? = nil, manual: Bool = false,
    category: String = "Personal"
  ) -> TimelineCard {
    let start = Int(week.weekStart.timeIntervalSince1970)
    return TimelineCard(
      recordId: 1, batchId: manual ? nil : 1, startTimestamp: "", endTimestamp: "",
      category: category, subcategory: "", title: title, summary: "", detailedSummary: "",
      day: "", distractions: nil, videoSummaryURL: nil, otherVideoSummaryURLs: nil, appSites: nil,
      startTs: start + from * 60, endTs: start + to * 60, isUserModified: true,
      projectTags: tag.map { [$0] })
  }

  func testOverlapsAndEarlyMorningCountOnceThroughCurrentTime() {
    let cards = [
      card(0, 100), card(20, 100, tag: "Sleep"),
      card(-60, 30, title: "Sleep", manual: true),
      card(20, 40, tag: "exercise", manual: true),
      card(60, 75, tag: "Away", manual: true),
      card(75, 85, manual: true),
      card(100, 120, category: "Idle"), card(100, 120, category: "System"),
      card(130, 190),
    ]
    let budget = WeeklyTimeBudget(
      cards: cards.reversed(), categories: [], range: week, until: week.weekStart.addingTimeInterval(7200))
    XCTAssertEqual(budget.seconds, [
      .sleep: 1800, .exercise: 600, .away: 900, .manual: 600, .mac: 2100, .gap: 1200,
    ])
    XCTAssertEqual(budget.tracked, 6000)
    XCTAssertEqual(budget.elapsed, 7200)
  }

  func testEmptyDSTWeekUsesRealElapsedTimeAndClipsAtEnd() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Edmonton"))
    calendar.firstWeekday = 2
    let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 5)))
    let range = WeeklyDateRange.containing(date, calendar: calendar)
    let budget = WeeklyTimeBudget(cards: [], categories: [], range: range, until: .distantFuture)
    XCTAssertEqual(budget.elapsed, 167 * 3600)
    XCTAssertEqual(budget.seconds[.gap], budget.elapsed)
  }
}
