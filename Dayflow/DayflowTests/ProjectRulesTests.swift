import GRDB
import XCTest

@testable import Dayflow

final class ProjectRulesTests: XCTestCase {
  func testRulesUseWorkspaceThenWebsiteThenAppAndKeepManualTags() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DayflowProjectRulesTests-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    let storage = StorageManager(baseDirectory: directory, startSchedulers: false)
    let start = Date(timeIntervalSince1970: 1_700_000_040)
    let end = start.addingTimeInterval(900)
    let zone = Calendar.current.timeZone
    let batch = try storage.db.write { db in
      try db.execute(sql: """
        INSERT INTO analysis_batches(batch_start_ts, batch_end_ts, status)
        VALUES (?, ?, 'completed')
        """, arguments: [Int(start.timeIntervalSince1970), Int(end.timeIntervalSince1970)])
      return db.lastInsertedRowID
    }
    let app = "Safari"
    let site = "https://www.example.com/project"
    let metadata = AppSites(primary: app, secondary: site, workspace: "Dayflow")
    let matches = ProjectRuleMatch.candidates(for: metadata)
    XCTAssertEqual(matches.map(\.kind), [.workspace, .website, .app])
    XCTAssertEqual(matches.map(\.value), ["Dayflow", "example.com", "safari"])

    func generate(_ appSites: AppSites) throws -> Int64 {
      let card = TimelineCardShell(startTimestamp: ClockTime.label(for: start, in: zone),
        endTimestamp: ClockTime.label(for: end, in: zone), category: "Original", subcategory: "",
        title: "AI", summary: "Original summary", detailedSummary: "", distractions: nil,
        appSites: appSites)
      let result = storage.replaceTimelineCardsInRange(from: start, to: end, with: [card], batchId: batch)
      return try XCTUnwrap(result.insertedIds.first)
    }

    let original = try generate(metadata)
    for (match, tag) in zip(matches, ["Workspace", "Website", "App"]) {
      try storage.updateUserTimelineCard(id: original, title: "Corrected", category: "Work",
        start: start, end: end, projectTags: [tag], projectRule: match)
    }
    try storage.updateUserTimelineCard(id: original, title: "Corrected", category: "Personal",
      start: start, end: end, projectTags: [" Manual ", "manual", "Second"])

    let cases = [
      (metadata, "Workspace"),
      (AppSites(primary: app, secondary: site), "Website"),
      (AppSites(primary: app, secondary: nil), "App"),
    ]
    for (appSites, tag) in cases {
      let generated = try generate(appSites)
      let cards = storage.fetchTimelineCardsByTimeRange(from: start, to: end)
      XCTAssertEqual(cards.first { $0.recordId == generated }?.projectTags, [tag])
      XCTAssertEqual(cards.first { $0.recordId == generated }?.category, "Work")
      XCTAssertEqual(cards.first { $0.recordId == original }?.projectTags, ["Manual", "Second"])
      XCTAssertEqual(cards.first { $0.recordId == original }?.category, "Personal")
      XCTAssertEqual(cards.first { $0.recordId == original }?.summary, "Original summary")
    }
    XCTAssertEqual(storage.fetchProjectTags(), ["App", "Manual", "Second"])

    try storage.updateUserTimelineCard(id: original, title: "Corrected", category: "Personal",
      start: start.addingTimeInterval(3_600), end: end.addingTimeInterval(3_600), projectTags: [],
      preserveStoredTime: true)
    _ = try generate(metadata)
    let corrected = storage.fetchTimelineCardsByTimeRange(from: start, to: end)
      .first { $0.recordId == original }
    XCTAssertEqual(corrected?.projectTags, [])
    XCTAssertEqual(corrected?.startTs, Int(start.timeIntervalSince1970))
  }

  func testExistingMetadataAndPrimaryWebsiteOrder() throws {
    let data = Data(#"{"primary":"first.example","secondary":"second.example"}"#.utf8)
    let legacy = try JSONDecoder().decode(AppSites.self, from: data)
    XCTAssertNil(legacy.workspace)
    XCTAssertEqual(ProjectRuleMatch.candidates(for: legacy).map(\.value),
      ["first.example", "second.example"])
    let oldCardData = Data(#"{"appSites":{"primary":"Mail"}}"#.utf8)
    XCTAssertNil(try JSONDecoder().decode(TimelineMetadata.self, from: oldCardData).projectTags)
  }
}
