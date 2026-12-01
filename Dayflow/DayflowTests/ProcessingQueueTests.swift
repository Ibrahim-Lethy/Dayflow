import XCTest

@testable import Dayflow

final class ProcessingQueueTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_700_000_000)

  func testDailyQuotaWaitsUntilResetAndThenBecomesEligible() {
    let reset = now.addingTimeInterval(3_600)
    let batch = makeBatch(status: "failed", title: nil)
    let before = batch.queueItem(inFlight: false, isOnline: true, dailyQuotaUntil: reset,
      scheduledRetry: nil, minimumRecordingDuration: 300, now: now)
    XCTAssertEqual(before.status, .waiting)
    XCTAssertEqual(before.nextRetry, reset)
    XCTAssertFalse(before.canRetry)
    let after = batch.queueItem(inFlight: false, isOnline: true, dailyQuotaUntil: reset,
      scheduledRetry: nil, minimumRecordingDuration: 300, now: reset)
    XCTAssertNil(after.nextRetry)
    XCTAssertTrue(after.canRetry)
  }

  func testOfflineRecoveryAndInFlightRetryExclusion() {
    let batch = makeBatch(status: "failed", title: "Waiting for internet")
    let offline = batch.queueItem(inFlight: false, isOnline: false, dailyQuotaUntil: nil,
      scheduledRetry: now.addingTimeInterval(300), minimumRecordingDuration: 300, now: now)
    XCTAssertEqual(offline.status, .waiting)
    XCTAssertNil(offline.nextRetry)
    XCTAssertFalse(offline.canRetry)
    let restored = batch.queueItem(inFlight: false, isOnline: true, dailyQuotaUntil: nil,
      scheduledRetry: nil, minimumRecordingDuration: 300, now: now)
    XCTAssertTrue(restored.canRetry)

    let retrying = batch.queueItem(inFlight: true, isOnline: true, dailyQuotaUntil: nil,
      scheduledRetry: nil, minimumRecordingDuration: 300, now: now)
    XCTAssertEqual(retrying.status, .processing)
    XCTAssertFalse(retrying.canRetry)
  }

  func testQueueReadsLocalRecordingFilesAndMarksExpiredBatchesIneligible() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DayflowProcessingQueueTests-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    let storage = StorageManager(baseDirectory: directory, startSchedulers: false)
    let file = directory.appendingPathComponent("recording.mp4")
    try Data().write(to: file)
    let start = now.addingTimeInterval(-900)
    let shots = try [start, now].map { date in
      try XCTUnwrap(storage.saveScreenshot(
        segmentPath: file.path, frameIndex: 0, capturedAt: date, idleSecondsAtCapture: nil))
    }
    let id = try XCTUnwrap(storage.saveBatchWithScreenshots(
      startTs: Int(start.timeIntervalSince1970), endTs: Int(now.timeIntervalSince1970),
      screenshotIds: shots))
    let queued = try XCTUnwrap(storage.processingQueueBatches(batchId: id).first)
    XCTAssertEqual(queued.recordedSeconds, 900)
    XCTAssertEqual(queued.queueItem(inFlight: false, isOnline: true, dailyQuotaUntil: nil,
      scheduledRetry: nil, minimumRecordingDuration: 300, now: now).status, .pending)

    storage.updateBatch(id, status: "failed")
    try FileManager.default.removeItem(at: file)
    let missing = try XCTUnwrap(storage.processingQueueBatches(batchId: id).first)
    let failed = missing.queueItem(inFlight: false, isOnline: true, dailyQuotaUntil: nil,
      scheduledRetry: now.addingTimeInterval(300), minimumRecordingDuration: 300, now: now)
    XCTAssertEqual(failed.status, .failed)
    XCTAssertEqual(failed.recordingStatus, .unavailable)
    XCTAssertNil(failed.nextRetry)
    XCTAssertFalse(failed.canRetry)
  }

  private func makeBatch(status: String, title: String?) -> ProcessingQueueBatch {
    ProcessingQueueBatch(id: 1, start: now.addingTimeInterval(-900), end: now,
      status: status, reason: nil, statusCardTitle: title, recordedSeconds: 900)
  }
}
