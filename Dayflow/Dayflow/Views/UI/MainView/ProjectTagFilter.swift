import SwiftUI

struct ProjectTagFilter: View {
  @Binding var selection: String?
  let refresh: Int
  @State private var tags: [String] = []

  var body: some View {
    Menu {
      Picker("Project tags", selection: $selection) {
        Text("All entries").tag(nil as String?)
        ForEach(tags, id: \.self) { tag in
          Text(tag).tag(Optional(tag))
        }
      }
    } label: {
      Label(selection ?? "Project Tags", systemImage: "tag")
        .lineLimit(1)
    }
    .fixedSize()
    .task(id: refresh) {
      let available = await Task.detached(priority: .utility) {
        StorageManager.shared.fetchProjectTags()
      }.value
      guard !Task.isCancelled else { return }
      tags = available
      if let selection, !tags.contains(selection) {
        self.selection = tags.first { $0.caseInsensitiveCompare(selection) == .orderedSame }
      }
    }
  }
}
