import SwiftUI

struct ProcessingQueueButton: View {
  var onBatchFinished: () -> Void
  @State private var isPresented = false

  var body: some View {
    Button {
      isPresented = true
    } label: {
      Image(systemName: "list.bullet.rectangle")
        .frame(width: 28, height: 30)
    }
    .buttonStyle(.plain)
    .help("Open processing queue")
    .accessibilityLabel("Open processing queue")
    .sheet(isPresented: $isPresented) {
      ProcessingQueueView(onBatchFinished: onBatchFinished)
        .frame(width: 620, height: 470)
    }
  }
}

private struct ProcessingQueueView: View {
  var onBatchFinished: () -> Void
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject private var retryCoordinator: RetryCoordinator
  @State private var items: [ProcessingQueueItem] = []
  @State private var isLoading = true
  @State private var loadFailed = false
  @State private var retryError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Processing Queue").font(.title2.weight(.semibold))
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }

      if isLoading {
        ProgressView("Loading batches…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if loadFailed {
        ContentUnavailableView("Couldn’t read the queue", systemImage: "exclamationmark.triangle")
      } else if items.isEmpty {
        ContentUnavailableView("Queue is empty", systemImage: "list.bullet.rectangle")
      } else {
        List(items) { item in
          batchRow(item)
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
      }
    }
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .task {
      while !Task.isCancelled {
        await reload()
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
      }
    }
    .alert("Retry", isPresented: Binding(
      get: { retryError != nil }, set: { if !$0 { retryError = nil } }
    )) {
      Button("OK", role: .cancel) { retryError = nil }
    } message: {
      Text(retryError ?? "")
    }
  }

  private func batchRow(_ item: ProcessingQueueItem) -> some View {
    HStack(alignment: .center) {
      VStack(alignment: .leading, spacing: 4) {
        Text(item.start.formatted(date: .abbreviated, time: .shortened)
          + " – " + item.end.formatted(
            date: Calendar.current.isDate(item.start, inSameDayAs: item.end) ? .omitted : .abbreviated,
            time: .shortened))
          .font(.headline)
        Text(retryCoordinator.isActive(batchId: item.id) ? "Processing" : item.status.rawValue)
        if let detail = item.detail, !retryCoordinator.isActive(batchId: item.id) {
          Text(detail).foregroundStyle(.secondary)
        }
        Text(item.recordingStatus.rawValue).foregroundStyle(.secondary)
        if let retry = item.nextRetry, !retryCoordinator.isActive(batchId: item.id) {
          Text("Next retry after \(retry.formatted(date: .abbreviated, time: .shortened))")
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      if item.canRetry || retryCoordinator.isActive(batchId: item.id) {
        Button("Retry") { retry(item) }
          .disabled(retryCoordinator.isRunning)
      }
    }
    .padding(.vertical, 5)
  }

  private func reload() async {
    do {
      let snapshot = try await AnalysisManager.shared.processingQueueSnapshot()
      guard !Task.isCancelled else { return }
      items = snapshot
      loadFailed = false
    } catch {
      guard !Task.isCancelled else { return }
      loadFailed = true
    }
    isLoading = false
  }

  private func retry(_ item: ProcessingQueueItem) {
    retryCoordinator.startRetry(batchId: item.id) { result in
      if case .failure = result {
        retryError = "Dayflow couldn’t complete this retry. The queue shows the latest batch status."
      }
      onBatchFinished()
      Task { await reload() }
    }
  }
}
