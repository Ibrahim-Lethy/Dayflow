import SwiftUI

struct TimelineEventEditorState: Identifiable {
  let id = UUID()
  let recordId: Int64?
  let activity: TimelineActivity?
  let title: String
  let category: String
  let start: Date
  let end: Date
}

struct TimelineEventEditor: View {
  let state: TimelineEventEditorState
  let categories: [TimelineCategory]
  let onSave: (String, String, Date, Date, [String], ProjectRuleMatch?) async throws -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var title: String
  @State private var category: String
  @State private var start: Date
  @State private var end: Date
  @State private var tagInput: String
  @State private var errorMessage: String?
  @State private var isSaving = false
  @FocusState private var titleFocused: Bool

  init(
    state: TimelineEventEditorState,
    categories: [TimelineCategory],
    onSave: @escaping (String, String, Date, Date, [String], ProjectRuleMatch?) async throws -> Void
  ) {
    self.state = state
    self.categories = categories
    self.onSave = onSave
    _title = State(initialValue: state.title)
    _category = State(initialValue: state.category)
    _start = State(initialValue: state.start)
    _end = State(initialValue: state.end)
    _tagInput = State(initialValue: state.activity?.projectTags.joined(separator: ", ") ?? "")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(state.recordId == nil ? "Add event" : "Edit event")
        .font(.title2.weight(.semibold))

      if state.recordId == nil {
        HStack {
          ForEach(AwayActivity.allCases, id: \.self) { activity in
            Button(activity.rawValue) { apply(activity) }
          }
        }
        .help("Fill in an editable event and its activity tag. Sleep defaults to 8 hours ending at 7 AM or earlier.")
      }

      TextField("Event title", text: $title)
        .textFieldStyle(.roundedBorder)
        .focused($titleFocused)

      Picker("Category", selection: $category) {
        ForEach(categories.filter { !$0.isIdle || $0.name == state.category }, id: \.id) { item in
          Text(item.name).tag(item.name)
        }
      }

      TextField("Project tags", text: $tagInput, prompt: Text("Separate tags with commas"))
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel("Project tags")

      DatePicker("Start", selection: $start, in: ...Date())
      DatePicker("End", selection: $end, in: ...Date())

      if end > start {
        Stepper(value: Binding(
          get: { Int(end.timeIntervalSince(start) / 60) },
          set: { start = end.addingTimeInterval(-Double($0) * 60) }
        ), in: 1...1440, step: 15) {
          Text("Duration: \(Duration.seconds(end.timeIntervalSince(start)).formatted(.units(allowed: [.hours, .minutes])))")
        }
        .help("Adjust the start while keeping the end fixed")
      }

      if let errorMessage {
        Text(errorMessage)
          .font(.caption)
          .foregroundStyle(.red)
      }

      HStack {
        let matches = ProjectRuleMatch.candidates(for: state.activity?.appSites)
        if state.recordId != nil, !matches.isEmpty {
          Menu("Save and Create Rule") {
            ForEach(matches, id: \.self) { match in
              Button(match.label) { save(rule: match) }
            }
          }
          .disabled(isSaving)
          .help("Use this category and these tags for new entries from the selected source")
        }
        Spacer()
        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(state.recordId == nil ? "Add" : "Save") { save() }
          .keyboardShortcut(.defaultAction)
          .disabled(isSaving)
      }
    }
    .padding(24)
    .frame(width: 420)
    .onAppear { titleFocused = true }
  }

  private func apply(_ activity: AwayActivity) {
    if title.isEmpty || AwayActivity.matching(title) != nil { title = activity.rawValue }
    let tags = StorageManager.normalizedProjectTags(tagInput.split(separator: ",").map(String.init))
    tagInput = (tags.filter { AwayActivity.matching($0) == nil } + [activity.rawValue])
      .joined(separator: ", ")
    let interval = activity.interval(for: DateInterval(start: state.start, end: state.end))
    start = interval.start
    end = interval.end
    errorMessage = nil
  }

  private func save(rule: ProjectRuleMatch? = nil) {
    do {
      _ = try TimelineEventRules.validated(
        title: title, category: category, start: start, end: end)
      errorMessage = nil
    } catch {
      errorMessage = error.localizedDescription
      return
    }

    isSaving = true
    Task {
      do {
        let tags = StorageManager.normalizedProjectTags(tagInput.split(separator: ",").map(String.init))
        try await onSave(title, category, start, end, tags, rule)
        dismiss()
      } catch {
        errorMessage = error.localizedDescription
        isSaving = false
      }
    }
  }
}
