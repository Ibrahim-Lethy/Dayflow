import Foundation

struct ProcessingQueueBatch: Sendable {
  let id: Int64
  let start: Date
  let end: Date
  let status: String
  let reason: String?
  let statusCardTitle: String?
  let recordedSeconds: Int?

  func queueItem(
    inFlight: Bool, isOnline: Bool, dailyQuotaUntil: Date?, scheduledRetry: Date?,
    minimumRecordingDuration: Int, now: Date
  ) -> ProcessingQueueItem {
    let wasOffline = statusCardTitle == "Waiting for internet"
      || reason?.hasPrefix("Waiting: this Mac is offline") == true
    let interrupted = statusCardTitle == "Waiting to retry"
      || reason?.hasPrefix("Waiting: this Mac went to sleep or lost its connection") == true
    let waitingForConnection = !isOnline && (wasOffline || interrupted)
    let quotaReset = dailyQuotaUntil.flatMap { $0 > now ? $0 : nil }
    let status: ProcessingQueueItem.Status
    let detail: String?

    if inFlight {
      status = .processing
      detail = nil
    } else if self.status == "pending" {
      status = .pending
      detail = nil
    } else if quotaReset != nil {
      status = .waiting
      detail = "Gemini reached its daily usage limit."
    } else if waitingForConnection {
      status = .waiting
      detail = "The Mac is offline."
    } else if wasOffline || interrupted {
      status = .waiting
      detail = wasOffline ? "Connection restored. Ready to retry." : "The previous attempt was interrupted."
    } else if let statusCardTitle, statusCardTitle.hasPrefix("Waiting") {
      status = .waiting
      detail = statusCardTitle
    } else {
      status = .failed
      detail = self.status == "processing" ? "The previous attempt stopped before it finished." : nil
    }

    let hasEnoughRecording = (recordedSeconds ?? -1) >= minimumRecordingDuration
    let nextRetry: Date?
    if inFlight || waitingForConnection || !hasEnoughRecording || self.status == "pending" {
      nextRetry = nil
    } else {
      nextRetry = quotaReset ?? scheduledRetry.flatMap { $0 > now ? $0 : nil }
    }
    return ProcessingQueueItem(
      id: id, start: start, end: end, status: status, detail: detail,
      nextRetry: nextRetry,
      recordingStatus: recordedSeconds == nil ? .unavailable : hasEnoughRecording ? .available : .insufficient,
      canRetry: !inFlight && self.status != "failed_empty" && hasEnoughRecording
        && quotaReset == nil && !waitingForConnection)
  }
}

struct ProcessingQueueItem: Identifiable, Sendable {
  enum Status: String, Sendable {
    case pending = "Pending"
    case processing = "Processing"
    case waiting = "Waiting"
    case failed = "Failed"
  }

  enum RecordingStatus: String, Sendable {
    case available = "Recordings available"
    case insufficient = "Too little recording remains to retry"
    case unavailable = "Recordings unavailable"
  }

  let id: Int64
  let start: Date
  let end: Date
  let status: Status
  let detail: String?
  let nextRetry: Date?
  let recordingStatus: RecordingStatus
  let canRetry: Bool
}

enum ProcessingQueueRetryError: LocalizedError {
  case unavailable

  var errorDescription: String? {
    "This batch can’t be retried now. Check its current status and recordings."
  }
}
