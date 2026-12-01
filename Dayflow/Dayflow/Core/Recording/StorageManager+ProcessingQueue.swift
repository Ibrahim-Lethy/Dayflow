import Foundation
import GRDB

extension StorageManager {
  func processingQueueBatches(batchId: Int64? = nil) throws -> [ProcessingQueueBatch] {
    let eligible = "status IN ('pending', 'processing', 'failed', 'failed_empty')"
    var arguments = StatementArguments()
    let idFilter: String
    if let batchId {
      idFilter = " AND id = ?"
      arguments += [batchId]
    } else {
      idFilter = ""
    }

    let (batches, segments) = try timedRead("processingQueueBatches") { db in
      let batches = try Row.fetchAll(db, sql: """
        SELECT b.id, b.batch_start_ts, b.batch_end_ts, b.status, b.reason,
               (SELECT c.subcategory FROM timeline_cards c
                WHERE c.batch_id = b.id AND c.is_deleted = 0
                  AND c.category = 'System' AND c.title = 'Processing failed'
                ORDER BY c.id DESC LIMIT 1) AS status_title
        FROM analysis_batches b
        WHERE \(eligible)\(idFilter)
        ORDER BY b.batch_start_ts DESC, b.id DESC
        """, arguments: arguments)
      let segments = try Row.fetchAll(db, sql: """
        SELECT bs.batch_id, s.file_path, MIN(s.captured_at) AS first_ts, MAX(s.captured_at) AS last_ts
        FROM batch_screenshots bs JOIN screenshots s ON s.id = bs.screenshot_id
        WHERE s.is_deleted = 0 AND bs.batch_id IN (
          SELECT id FROM analysis_batches WHERE \(eligible)\(idFilter))
        GROUP BY bs.batch_id, s.file_path
        """, arguments: arguments)
      return (batches, segments)
    }

    var existingFiles: [String: Bool] = [:]
    var recordingSpans: [Int64: ClosedRange<Int>] = [:]
    for segment in segments {
      let path: String = segment["file_path"]
      let exists = existingFiles[path] ?? fileMgr.fileExists(atPath: path)
      existingFiles[path] = exists
      guard exists else { continue }
      let id: Int64 = segment["batch_id"]
      let first: Int = segment["first_ts"]
      let last: Int = segment["last_ts"]
      let span = recordingSpans[id] ?? first...last
      recordingSpans[id] = min(span.lowerBound, first)...max(span.upperBound, last)
    }

    return batches.map { row in
      let id: Int64 = row["id"]
      return ProcessingQueueBatch(
        id: id, start: Date(timeIntervalSince1970: row["batch_start_ts"]),
        end: Date(timeIntervalSince1970: row["batch_end_ts"]), status: row["status"],
        reason: row["reason"], statusCardTitle: row["status_title"],
        recordedSeconds: recordingSpans[id].map { $0.upperBound - $0.lowerBound })
    }
  }
}
