import AppKit
import Foundation
import SwiftUI

extension MainView {
  func performCalendarEdit(_ activity: TimelineActivity, _ edit: CalendarEdit) {
    guard let id = activity.recordId, !calendarEditInProgress else { return }
    let start = activity.startTime
    let end = activity.endTime
    let storedRange = activity.storedTimeRange
    calendarEditInProgress = true
    Task {
      defer { calendarEditInProgress = false }
      do {
        let undo = try await Task.detached(priority: .userInitiated) {
          try StorageManager.shared.editCalendarCard(
            id: id, expectedStart: start, expectedEnd: end, storedRange: storedRange, edit: edit)
        }.value
        calendarUndo.append(undo)
        clearTimelineSelection()
      } catch {
        calendarEditError = error.localizedDescription
      }
      refreshActivitiesTrigger &+= 1
    }
  }

  func undoCalendarEdit() {
    guard let edit = calendarUndo.last, !calendarEditInProgress else { return }
    calendarEditInProgress = true
    Task {
      defer { calendarEditInProgress = false }
      do {
        try await Task.detached(priority: .userInitiated) {
          try StorageManager.shared.undoCalendarEdit(edit)
        }.value
        calendarUndo.removeLast()
        clearTimelineSelection()
      } catch {
        calendarEditError = error.localizedDescription
        if let eventError = error as? TimelineEventError,
          eventError == .cardNotFound || eventError == .changedCard
        {
          calendarUndo.removeLast()
        }
      }
      refreshActivitiesTrigger &+= 1
    }
  }

  func presentNewTimelineEvent(near preferredStart: Date? = nil) {
    let anchor = preferredStart ?? selectedDate
    let range = TimelineEventRules.snappedThirtyMinuteRange(
      on: anchor, near: preferredStart)
    guard range.end <= Date() else { return }
    timelineEventEditor = TimelineEventEditorState(
      recordId: nil,
      activity: nil,
      title: "",
      category: defaultManualEventCategory,
      start: range.start,
      end: range.end
    )
  }

  func presentTimelineEventEditor(for activity: TimelineActivity) {
    timelineEventEditor = TimelineEventEditorState(
      recordId: activity.recordId,
      activity: activity,
      title: activity.title,
      category: activity.category,
      start: activity.startTime,
      end: activity.endTime
    )
  }

  private var defaultManualEventCategory: String {
    categoryStore.categories.first {
      !$0.isIdle && $0.name.caseInsensitiveCompare("Personal") == .orderedSame
    }?.name ?? categoryStore.categories.first(where: { !$0.isIdle })?.name ?? "Personal"
  }

  func saveTimelineEvent(
    state: TimelineEventEditorState,
    title: String,
    category: String,
    start: Date,
    end: Date,
    projectTags: [String],
    projectRule: ProjectRuleMatch?
  ) async throws {
    let recordId = state.recordId
    let preserveStoredTime = start == state.start && end == state.end
    let savedTags = projectRule != nil || projectTags != (state.activity?.projectTags ?? [])
      ? projectTags : nil
    _ = try await Task.detached(priority: .userInitiated) {
      if let recordId {
        try StorageManager.shared.updateUserTimelineCard(
          id: recordId, title: title, category: category, start: start, end: end,
          projectTags: savedTags, projectRule: projectRule, preserveStoredTime: preserveStoredTime)
        return recordId
      }
      return try StorageManager.shared.createUserTimelineCard(
        title: title, category: category, start: start, end: end, projectTags: projectTags)
    }.value

    if let activity = state.activity {
      selectedActivity = activity.withUserEdit(
        title: title.trimmingCharacters(in: .whitespacesAndNewlines),
        category: category,
        start: start,
        end: end,
        projectTags: projectTags
      )
    }
    refreshActivitiesTrigger &+= 1
  }

  func handleCategoryChange(to category: TimelineCategory, for activity: TimelineActivity) {
    let newName = category.name.trimmingCharacters(in: .whitespacesAndNewlines)

    // Optimistically update the selected activity so the UI reflects the change immediately.
    selectedActivity = activity.withCategory(newName)

    // Ask the timeline list to refresh so other cards stay in sync.
    refreshActivitiesTrigger &+= 1

    guard let recordId = activity.recordId else { return }

    // Persist the change off the main actor to avoid blocking UI interactions.
    Task.detached(priority: .userInitiated) {
      StorageManager.shared.updateTimelineCardCategory(cardId: recordId, category: newName)
    }
  }

  func handleTitleChange(to newTitle: String, for activity: TimelineActivity) {
    let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }

    // Optimistically update the selected activity so the UI reflects the change immediately.
    selectedActivity = activity.withTitle(trimmed)

    // Ask the timeline list to refresh so other cards stay in sync.
    refreshActivitiesTrigger &+= 1

    guard let recordId = activity.recordId else { return }

    // Persist the change off the main actor to avoid blocking UI interactions.
    Task.detached(priority: .userInitiated) {
      StorageManager.shared.updateTimelineCardTitle(cardId: recordId, title: trimmed)
    }
  }

  func handleTimelineRating(_ direction: TimelineRatingDirection) {
    guard let activity = selectedActivity else { return }

    feedbackActivitySnapshot = activity
    feedbackDirection = direction
    feedbackMessage = ""
    feedbackShareLogs = true
    feedbackMode = .form

    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
      feedbackModalVisible = true
    }

    let props = timelineFeedbackAnalyticsPayload(for: activity, direction: direction)
    AnalyticsService.shared.capture("timeline_summary_rated", props)
  }

  func handleFeedbackSubmit() {
    let trimmed = feedbackMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let activity = feedbackActivitySnapshot,
      let direction = feedbackDirection
    else { return }

    var props = timelineFeedbackAnalyticsPayload(for: activity, direction: direction)
    props["feedback_message_length"] = trimmed.count
    props["share_logs_enabled"] = feedbackShareLogs
    if !trimmed.isEmpty {
      props["feedback_message"] = trimmed
    }

    AnalyticsService.shared.capture("timeline_summary_feedback_submitted", props)
    feedbackMessage = ""
    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
      feedbackMode = .thanks
    }
  }

  func dismissFeedbackModal(animated: Bool = true) {
    guard feedbackModalVisible else { return }

    let reset = {
      feedbackModalVisible = false
      feedbackDirection = nil
      feedbackActivitySnapshot = nil
      feedbackMessage = ""
      feedbackMode = .form
    }

    if animated {
      withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
        reset()
      }
    } else {
      reset()
    }
  }

  func loadWeeklyTrackedMinutes(trigger: String = "unspecified") {
    let requestedWeekRange = timelineWeekRange
    let requestedWeekStartDay = dayString(requestedWeekRange.weekStart)
    timelinePerfLog(
      "weeklyTrackedMinutes.schedule trigger=\(trigger) week=\(requestedWeekStartDay)"
    )

    Task.detached(priority: .userInitiated) {
      let fetchStart = CFAbsoluteTimeGetCurrent()
      let minutes = StorageManager.shared.fetchTotalMinutesTracked(
        from: requestedWeekRange.weekStart,
        to: requestedWeekRange.weekEnd
      )
      let fetchMs = Int((CFAbsoluteTimeGetCurrent() - fetchStart) * 1000)

      await MainActor.run {
        let currentWeekRange = timelineWeekRange
        guard currentWeekRange == requestedWeekRange else {
          let currentWeekStartDay = dayString(currentWeekRange.weekStart)
          timelinePerfLog(
            "weeklyTrackedMinutes.discardStale trigger=\(trigger) requestedWeek=\(requestedWeekStartDay) currentWeek=\(currentWeekStartDay) fetch_ms=\(fetchMs)"
          )
          return
        }

        let commitStart = CFAbsoluteTimeGetCurrent()
        weeklyTrackedMinutes = minutes
        let commitMs = Int((CFAbsoluteTimeGetCurrent() - commitStart) * 1000)
        timelinePerfLog(
          "weeklyTrackedMinutes.complete trigger=\(trigger) week=\(requestedWeekStartDay) minutes=\(Int(minutes.rounded())) fetch_ms=\(fetchMs) commit_ms=\(commitMs)"
        )
      }
    }
  }

  func updateCardsToReviewCount(trigger: String = "unspecified") {
    reviewCountTask?.cancel()
    let timelineDate = timelineDisplayDate(from: selectedDate, now: Date())
    let dayString = DateFormatter.yyyyMMdd.string(from: timelineDate)

    timelinePerfLog("reviewCount.schedule trigger=\(trigger) day=\(dayString)")

    reviewCountTask = Task.detached(priority: .userInitiated) {
      let fetchStart = CFAbsoluteTimeGetCurrent()
      let count = StorageManager.shared.fetchUnreviewedTimelineCardCount(
        forDay: dayString, coverageThreshold: 0.8)
      let hasAnyReviewRating = StorageManager.shared.hasAnyTimelineReviewRating()
      let hasRecentReviewRating = StorageManager.shared.hasReviewRatingInRecentTimelineDays(days: 7)
      let fetchMs = Int((CFAbsoluteTimeGetCurrent() - fetchStart) * 1000)

      guard !Task.isCancelled else { return }

      await MainActor.run {
        let currentDayString = DateFormatter.yyyyMMdd.string(
          from: timelineDisplayDate(from: selectedDate, now: Date())
        )
        guard currentDayString == dayString else {
          timelinePerfLog(
            "reviewCount.discardStale trigger=\(trigger) requestedDay=\(dayString) currentDay=\(currentDayString) fetch_ms=\(fetchMs)"
          )
          return
        }

        let commitStart = CFAbsoluteTimeGetCurrent()
        cardsToReviewCount = count
        hasAnyTimelineReviewRating = hasAnyReviewRating
        hasRecentTimelineReviewRating = hasRecentReviewRating
        let commitMs = Int((CFAbsoluteTimeGetCurrent() - commitStart) * 1000)
        timelinePerfLog(
          "reviewCount.complete trigger=\(trigger) day=\(dayString) count=\(count) hasAnyReviewRating=\(hasAnyReviewRating) hasRecentReviewRating=\(hasRecentReviewRating) fetch_ms=\(fetchMs) commit_ms=\(commitMs)"
        )
      }
    }
  }

  func copyTimelineToClipboard() {
    guard copyTimelineState != .copying else { return }

    copyTimelineTask?.cancel()

    withAnimation(.snappy(duration: 0.3)) {
      copyTimelineState = .copying
    }

    copyTimelineTask = Task {
      defer {
        Task { @MainActor in
          if copyTimelineState == .copying {
            withAnimation(.snappy(duration: 0.3)) {
              copyTimelineState = .idle
            }
          }
          copyTimelineTask = nil
        }
      }

      let clipboardText: String
      let analyticsProps: [String: Any]

      switch timelineMode {
      case .day:
        let timelineDate = timelineDisplayDate(from: selectedDate, now: Date())
        let day = dayString(timelineDate)
        let cards = StorageManager.shared.fetchTimelineCards(forDay: day)
        clipboardText = TimelineClipboardFormatter.makeClipboardText(
          for: timelineDate,
          cards: cards
        )
        analyticsProps = [
          "timeline_mode": timelineMode.rawValue,
          "timeline_day": day,
          "activity_count": cards.count,
        ]

      case .week:
        let weekRange = timelineWeekRange
        let cards = StorageManager.shared.fetchTimelineCardsByTimeRange(
          from: weekRange.weekStart,
          to: weekRange.weekEnd
        )
        clipboardText = TimelineClipboardFormatter.makeClipboardText(
          for: weekRange,
          cards: cards
        )
        analyticsProps = [
          "timeline_mode": timelineMode.rawValue,
          "week_start": dayString(weekRange.weekStart),
          "week_end": dayString(weekRange.weekEnd),
          "activity_count": cards.count,
        ]
      }

      guard !Task.isCancelled else { return }

      await MainActor.run {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(clipboardText, forType: .string)

        withAnimation(.snappy(duration: 0.3)) {
          copyTimelineState = .copied
        }
      }

      AnalyticsService.shared.capture("timeline_copied", analyticsProps)

      try? await Task.sleep(nanoseconds: 2_000_000_000)
      guard !Task.isCancelled else { return }

      await MainActor.run {
        withAnimation(.snappy(duration: 0.3)) {
          copyTimelineState = .idle
        }
      }
    }
  }

  func handleTimelineDelete() {
    guard let activity = selectedActivity,
      let recordId = activity.recordId
    else { return }

    deleteTimelineTask?.cancel()
    let selectedActivityId = activity.id
    let selectedDay = dayString(selectedDate)

    var requestedProps: [String: Any] = [
      "timeline_selected_day": selectedDay,
      "activity_record_id": Int(recordId),
      "activity_title": activity.title,
      "activity_has_video_summary": activity.videoSummaryURL != nil,
    ]
    if let batchId = activity.batchId {
      requestedProps["activity_batch_id"] = Int(batchId)
    }
    AnalyticsService.shared.capture("timeline_activity_delete_requested", requestedProps)

    deleteTimelineTask = Task.detached(priority: .userInitiated) {
      defer {
        Task { @MainActor in
          deleteTimelineTask = nil
        }
      }

      let deletedVideoPath = StorageManager.shared.deleteTimelineCard(recordId: recordId)
      guard !Task.isCancelled else { return }

      if let deletedVideoPath {
        if let fileURL = URL(string: deletedVideoPath), fileURL.isFileURL {
          try? FileManager.default.removeItem(at: fileURL)
        } else {
          try? FileManager.default.removeItem(atPath: deletedVideoPath)
        }
      }

      await MainActor.run {
        if selectedActivity?.id == selectedActivityId {
          clearTimelineSelection()
        }
        refreshActivitiesTrigger &+= 1
      }

      var deletedProps: [String: Any] = [
        "timeline_selected_day": selectedDay,
        "activity_record_id": Int(recordId),
        "activity_title": activity.title,
        "deleted_video_summary": deletedVideoPath != nil,
      ]
      if let batchId = activity.batchId {
        deletedProps["activity_batch_id"] = Int(batchId)
      }
      AnalyticsService.shared.capture("timeline_activity_deleted", deletedProps)
    }
  }

  func timelineFeedbackAnalyticsPayload(
    for activity: TimelineActivity, direction: TimelineRatingDirection
  ) -> [String: Any] {
    var props: [String: Any] = [
      "thumb_direction": direction.rawValue,
      "timeline_selected_day": dayString(selectedDate),
      "activity_title": activity.title,
      "activity_summary": activity.summary,
      "activity_detailed_summary": activity.detailedSummary,
      "activity_category": activity.category,
      "activity_subcategory": activity.subcategory,
      "activity_start_ts": iso8601Formatter.string(from: activity.startTime),
      "activity_end_ts": iso8601Formatter.string(from: activity.endTime),
      "activity_duration_seconds": Int(activity.endTime.timeIntervalSince(activity.startTime)),
      "activity_day_bucket": AnalyticsService.shared.dayString(activity.startTime),
      "activity_has_screenshot": activity.screenshot != nil,
      "activity_has_video_summary": activity.videoSummaryURL != nil,
      "timeline_share_logs_default": true,
    ]

    if let recordId = activity.recordId {
      props["activity_record_id"] = Int(recordId)
    }
    if let batchId = activity.batchId {
      props["activity_batch_id"] = Int(batchId)
    }
    if let videoURL = activity.videoSummaryURL {
      props["activity_video_summary_url"] = videoURL
    }
    if let appSites = activity.appSites {
      if let primary = appSites.primary {
        props["activity_primary_site"] = primary
      }
      if let secondary = appSites.secondary {
        props["activity_secondary_site"] = secondary
      }
    }
    if let distractions = activity.distractions, !distractions.isEmpty {
      props["activity_distractions_count"] = distractions.count
      let preview = distractions.prefix(3).map { "\($0.title):\($0.summary)" }.joined(
        separator: " || ")
      props["activity_distractions_preview"] = preview
    } else {
      props["activity_distractions_count"] = 0
    }

    props["activity_summary_length"] = activity.summary.count
    props["activity_detailed_summary_length"] = activity.detailedSummary.count

    return props
  }
}
