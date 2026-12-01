import GRDB
import XCTest

@testable import Dayflow

final class CalendarEditingTests: XCTestCase {
  func testMovePreservesDurationAndAllowsOverlapAcrossFourAM() throws {
    let storage = makeStorage()
    let fourAM = Date(timeIntervalSince1970: 1_700_000_000)
      .getDayInfoFor4AMBoundary().startOfDay
    let start = fourAM.addingTimeInterval(-900)
    let end = fourAM.addingTimeInterval(900)
    let id = try storage.createUserTimelineCard(title: "Entry", category: "Work", start: start, end: end)
    let movedStart = fourAM.addingTimeInterval(300)
    let movedEnd = movedStart.addingTimeInterval(end.timeIntervalSince(start))
    let overlap = try storage.createUserTimelineCard(
      title: "Overlap", category: "Work", start: fourAM, end: movedEnd)

    let undo = try storage.editCalendarCard(
      id: id, expectedStart: start, expectedEnd: end,
      edit: .changeTime(start: movedStart, end: movedEnd))
    let cards = storage.fetchTimelineCards(forDay: fourAM.getDayInfoFor4AMBoundary().dayString)
    XCTAssertEqual(Set(cards.compactMap(\.recordId)), [id, overlap])
    XCTAssertEqual(cards.first { $0.recordId == id }?.startTs, Int(movedStart.timeIntervalSince1970))
    XCTAssertEqual(cards.first { $0.recordId == id }?.endTs, Int(movedEnd.timeIntervalSince1970))
    try storage.undoCalendarEdit(undo)
    XCTAssertEqual(storage.fetchTimelineCards(forDay: start.getDayInfoFor4AMBoundary().dayString)
      .first?.startTs, Int(start.timeIntervalSince1970))
  }

  func testSplitAndMergeAreAtomicAndUndoable() throws {
    let storage = makeStorage()
    let end = Date(timeIntervalSince1970: 1_700_000_000)
    let start = end.addingTimeInterval(-1800)
    let split = start.addingTimeInterval(900)
    let id = try storage.createUserTimelineCard(title: "Entry", category: "Work", start: start, end: end)
    func cards() -> [TimelineCard] {
      storage.fetchTimelineCardsByTimeRange(from: start, to: end)
    }
    XCTAssertThrowsError(try storage.editCalendarCard(
      id: id, expectedStart: start, expectedEnd: end, edit: .split(at: end)))
    XCTAssertEqual(cards().count, 1)

    let splitUndo = try storage.editCalendarCard(
      id: id, expectedStart: start, expectedEnd: end, edit: .split(at: split))
    XCTAssertEqual(cards().map(\.startTs), [start, split].map { Int($0.timeIntervalSince1970) })
    let mergeUndo = try storage.editCalendarCard(
      id: id, expectedStart: start, expectedEnd: split, edit: .mergeWithNext)
    XCTAssertEqual(cards().count, 1)
    XCTAssertEqual(cards().first?.endTs, Int(end.timeIntervalSince1970))
    try storage.undoCalendarEdit(mergeUndo)
    XCTAssertEqual(cards().count, 2)
    try storage.undoCalendarEdit(splitUndo)
    XCTAssertEqual(cards().count, 1)
    XCTAssertEqual(cards().first?.endTs, Int(end.timeIntervalSince1970))
  }

  func testResizeAndAmbiguousMergeLeaveOverlappingNeighborsAlone() throws {
    let storage = makeStorage()
    let start = Date(timeIntervalSince1970: 1_700_000_040)
    let originalEnd = start.addingTimeInterval(600)
    let resizedEnd = originalEnd.addingTimeInterval(300)
    let otherEnd = resizedEnd.addingTimeInterval(600)
    let id = try storage.createUserTimelineCard(
      title: "Entry", category: "Work", start: start, end: originalEnd)
    for title in ["First neighbor", "Second neighbor"] {
      _ = try storage.createUserTimelineCard(
        title: title, category: "Work", start: resizedEnd, end: otherEnd)
    }

    let resize = try storage.editCalendarCard(id: id, expectedStart: start, expectedEnd: originalEnd,
      edit: .changeTime(start: start, end: resizedEnd))
    XCTAssertThrowsError(try storage.editCalendarCard(
      id: id, expectedStart: start, expectedEnd: resizedEnd, edit: .mergeWithNext)
    ) { XCTAssertEqual($0 as? TimelineEventError, .noUniqueNeighbor) }
    XCTAssertEqual(storage.fetchTimelineCardsByTimeRange(from: start, to: otherEnd).count, 3)
    try storage.undoCalendarEdit(resize)
    XCTAssertEqual(storage.fetchTimelineCardsByTimeRange(from: start, to: otherEnd)
      .first?.endTs, Int(originalEnd.timeIntervalSince1970))
  }

  func testReprocessingKeepsEditedCardAndSubtractsItsRangesFromAIOutput() throws {
    let storage = makeStorage()
    let start = Date(timeIntervalSince1970: 1_700_000_040)
    let end = start.addingTimeInterval(600)
    let movedStart = end.addingTimeInterval(300)
    let movedEnd = movedStart.addingTimeInterval(600)
    let zone = Calendar.current.timeZone
    let batch = try storage.db.write { db in
      try db.execute(sql: """
        INSERT INTO analysis_batches(batch_start_ts, batch_end_ts, status) VALUES (?, ?, 'completed')
        """, arguments: [Int(start.timeIntervalSince1970), Int(movedEnd.timeIntervalSince1970)])
      return db.lastInsertedRowID
    }
    func output(_ start: Date, _ end: Date) -> TimelineCardShell {
      TimelineCardShell(startTimestamp: ClockTime.label(for: start, in: zone),
        endTimestamp: ClockTime.label(for: end, in: zone), category: "Work", subcategory: "",
        title: "AI", summary: "", detailedSummary: "", distractions: nil, appSites: nil)
    }
    let initial = storage.replaceTimelineCardsInRange(
      from: start, to: movedEnd, with: [output(start, end)], batchId: batch)
    let id = try XCTUnwrap(initial.insertedIds.first)
    _ = try storage.editCalendarCard(id: id, expectedStart: start, expectedEnd: end,
      edit: .changeTime(start: movedStart, end: movedEnd))
    _ = storage.deleteTimelineCards(forBatchIds: [batch])
    let replay = storage.replaceTimelineCardsInRange(
      from: start, to: movedEnd, with: [output(start, movedEnd)], batchId: batch)
    XCTAssertEqual(replay.insertedIds.count, 1)
    let cards = storage.fetchTimelineCardsByTimeRange(from: start, to: movedEnd)
    XCTAssertEqual(cards.map(\.startTs), [end, movedStart].map { Int($0.timeIntervalSince1970) })
    XCTAssertEqual(cards.last?.recordId, id)
    XCTAssertTrue(cards.last?.isUserModified == true)
  }

  private func makeStorage() -> StorageManager {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DayflowCalendarTests-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    return StorageManager(baseDirectory: directory, startSchedulers: false)
  }
}
