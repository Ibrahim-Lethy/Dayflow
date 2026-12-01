import Foundation
import GRDB

enum CalendarEdit {
  case changeTime(start: Date, end: Date)
  case split(at: Date)
  case mergeWithPrevious
  case mergeWithNext
}

struct CalendarEditUndo {
  fileprivate var before: [CalendarCardTiming]
  fileprivate var after: [CalendarCardTiming]
}

private struct CalendarCardTiming: Equatable {
  let id: Int64
  let title: String
  let category: String
  let metadata: String?
  let start: String
  let end: String
  let startTs: Int
  let endTs: Int
  let day: String
  let offset: Int?
  let modified: Bool
  let deleted: Bool
  let originalStart: Int?
  let originalEnd: Int?

  init(_ row: Row) {
    id = row["id"]
    title = row["title"]
    category = row["category"]
    metadata = row["metadata"]
    start = row["start"]
    end = row["end"]
    startTs = row["start_ts"]
    endTs = row["end_ts"]
    day = row["day"]
    offset = row["utc_offset"]
    modified = row["is_user_modified"]
    deleted = row["is_deleted"]
    originalStart = row["calendar_original_start_ts"]
    originalEnd = row["calendar_original_end_ts"]
  }

  static func fetch(_ id: Int64, in db: Database) throws -> Self {
    guard let row = try Row.fetchOne(db, sql: """
      SELECT * FROM timeline_cards WHERE id = ? AND start_ts IS NOT NULL AND end_ts IS NOT NULL
      """, arguments: [id])
    else { throw TimelineEventError.cardNotFound }
    return Self(row)
  }

  func setTime(start: Date, end: Date, in db: Database) throws {
    _ = try TimelineEventRules.validated(title: title, category: category, start: start, end: end)
    let zone = Calendar.current.timeZone
    try db.execute(sql: """
      UPDATE timeline_cards
      SET start = ?, end = ?, start_ts = ?, end_ts = ?, day = ?, utc_offset = ?,
          is_user_modified = 1,
          calendar_original_start_ts = COALESCE(calendar_original_start_ts, start_ts),
          calendar_original_end_ts = COALESCE(calendar_original_end_ts, end_ts)
      WHERE id = ?
      """, arguments: [
        ClockTime.label(for: start, in: zone), ClockTime.label(for: end, in: zone),
        Int(start.timeIntervalSince1970), Int(end.timeIntervalSince1970),
        start.getDayInfoFor4AMBoundary().dayString, zone.secondsFromGMT(for: start), id,
      ])
  }

  func restore(in db: Database) throws {
    try db.execute(sql: """
      UPDATE timeline_cards
      SET start = ?, end = ?, start_ts = ?, end_ts = ?, day = ?, utc_offset = ?,
          is_user_modified = ?, is_deleted = ?,
          calendar_original_start_ts = ?, calendar_original_end_ts = ?
      WHERE id = ?
      """, arguments: [
        start, end, startTs, endTs, day, offset, modified, deleted, originalStart, originalEnd, id,
      ])
  }
}

extension StorageManager {
  func editCalendarCard(
    id: Int64, expectedStart: Date, expectedEnd: Date, storedRange: Range<Int>? = nil,
    edit: CalendarEdit
  ) throws -> CalendarEditUndo {
    try timedWrite("editCalendarCard") { db in
      let card = try CalendarCardTiming.fetch(id, in: db)
      guard !card.deleted, card.category.caseInsensitiveCompare("System") != .orderedSame,
        card.startTs == (storedRange?.lowerBound ?? Int(expectedStart.timeIntervalSince1970)),
        card.endTs == (storedRange?.upperBound ?? Int(expectedEnd.timeIntervalSince1970))
      else { throw TimelineEventError.changedCard }

      var before = [card]
      var affected = [id]

      switch edit {
      case .changeTime(let start, let end):
        try card.setTime(start: start, end: end, in: db)
      case .split(let time):
        let split = Date(timeIntervalSince1970: time.timeIntervalSince1970.rounded(.down))
        try card.setTime(start: expectedStart, end: split, in: db)
        try db.execute(sql: """
          INSERT INTO timeline_cards(
            batch_id, start, end, start_ts, end_ts, day, title, summary, category,
            subcategory, detailed_summary, metadata, utc_offset, is_deleted, is_user_modified
          )
          SELECT batch_id, start, end, start_ts, end_ts, day, title, summary, category,
                 subcategory, detailed_summary, metadata, utc_offset, 1, 1
          FROM timeline_cards WHERE id = ?
          """, arguments: [id])
        let second = try CalendarCardTiming.fetch(db.lastInsertedRowID, in: db)
        before.append(second)
        affected.append(second.id)
        try second.setTime(start: split, end: expectedEnd, in: db)
        try db.execute(sql: """
          UPDATE timeline_cards
          SET is_deleted = 0, calendar_original_start_ts = start_ts, calendar_original_end_ts = end_ts
          WHERE id = ?
          """, arguments: [second.id])
      case .mergeWithPrevious, .mergeWithNext:
        let previous: Bool
        if case .mergeWithPrevious = edit { previous = true } else { previous = false }
        let boundaryColumn = previous ? "end_ts" : "start_ts"
        let neighbors = try Int64.fetchAll(db, sql: """
          SELECT id FROM timeline_cards
          WHERE \(boundaryColumn) = ? AND id != ? AND is_deleted = 0
            AND category COLLATE NOCASE != 'System' AND start_ts < end_ts
          """, arguments: [previous ? card.startTs : card.endTs, id])
        guard neighbors.count == 1, let neighborID = neighbors.first else {
          throw TimelineEventError.noUniqueNeighbor
        }
        let neighbor = try CalendarCardTiming.fetch(neighborID, in: db)
        let first = previous ? neighbor : card
        let second = previous ? card : neighbor
        try first.setTime(
          start: Date(timeIntervalSince1970: TimeInterval(first.startTs)),
          end: Date(timeIntervalSince1970: TimeInterval(second.endTs)), in: db)
        try db.execute(sql: """
          UPDATE timeline_cards
          SET is_deleted = 1, is_user_modified = 1,
              calendar_original_start_ts = COALESCE(calendar_original_start_ts, start_ts),
              calendar_original_end_ts = COALESCE(calendar_original_end_ts, end_ts)
          WHERE id = ?
          """, arguments: [second.id])
        before.append(neighbor)
        affected.append(neighborID)
      }

      return CalendarEditUndo(
        before: before, after: try affected.map { try CalendarCardTiming.fetch($0, in: db) })
    }
  }

  func undoCalendarEdit(_ edit: CalendarEditUndo) throws {
    try timedWrite("undoCalendarEdit") { db in
      for card in edit.after {
        guard try CalendarCardTiming.fetch(card.id, in: db) == card else {
          throw TimelineEventError.changedCard
        }
      }
      for card in edit.before { try card.restore(in: db) }
    }
  }

  func calendarProtectedRanges(from: Int, to: Int, in db: Database) throws -> [Range<Int>] {
    try Row.fetchAll(db, sql: """
      SELECT start_ts AS lo, end_ts AS hi FROM timeline_cards
      WHERE is_deleted = 0 AND calendar_original_start_ts IS NOT NULL AND start_ts < ? AND end_ts > ?
      UNION
      SELECT calendar_original_start_ts, calendar_original_end_ts FROM timeline_cards
      WHERE batch_id IS NOT NULL AND calendar_original_start_ts < ? AND calendar_original_end_ts > ?
      ORDER BY lo
      """, arguments: [to, from, to, from]).compactMap { row in
        let lo: Int = row["lo"]
        let hi: Int = row["hi"]
        return lo < hi ? lo..<hi : nil
      }
  }
}
