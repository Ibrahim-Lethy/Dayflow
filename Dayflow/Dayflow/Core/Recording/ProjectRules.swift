import Foundation
import GRDB

struct ProjectRuleMatch: Hashable, Sendable {
  enum Kind: String, Sendable {
    case workspace, website, app
  }

  let kind: Kind
  let value: String

  var label: String {
    switch kind {
    case .workspace: return "Workspace: \(value)"
    case .website: return "Website: \(value)"
    case .app: return "App: \(value)"
    }
  }

  static func candidates(for appSites: AppSites?) -> [Self] {
    var matches: [Self] = []
    if let workspace = appSites?.workspace?.trimmingCharacters(in: .whitespacesAndNewlines),
      !workspace.isEmpty
    {
      matches.append(Self(kind: .workspace, value: workspace))
    }

    for raw in [appSites?.primary, appSites?.secondary].compactMap({ $0 }) {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      let value = trimmed.lowercased()
      guard !value.isEmpty else { continue }
      let url = URLComponents(string: value.contains("://") ? value : "https://\(value)")
      let looksLikeAppBundle = value.hasSuffix(".app") && trimmed != value
        && !value.contains("://")
      if let host = url?.host, host.contains("."), !looksLikeAppBundle,
        !host.contains(where: \.isWhitespace)
      {
        matches.append(Self(kind: .website, value: host.hasPrefix("www.") ? String(host.dropFirst(4)) : host))
      } else {
        matches.append(Self(kind: .app, value: value.hasSuffix(".app") ? String(value.dropLast(4)) : value))
      }
    }
    var seen: Set<Self> = []
    // Stable order within each kind retains primary before secondary.
    return (matches.filter { $0.kind == .workspace }
      + matches.filter { $0.kind == .website }
      + matches.filter { $0.kind == .app }).filter { seen.insert($0).inserted }
  }
}

extension StorageManager {
  static func normalizedProjectTags(_ values: [String]) -> [String] {
    var seen: Set<String> = []
    return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
  }

  func fetchProjectTags() -> [String] {
    (try? timedRead("fetchProjectTags") { db in
      try String.fetchAll(db, sql: """
        SELECT j.value FROM timeline_cards AS c,
          json_each(CASE WHEN json_valid(c.metadata) THEN c.metadata END, '$.projectTags') AS j
        WHERE c.is_deleted = 0 AND j.type = 'text'
        GROUP BY j.value COLLATE NOCASE
        ORDER BY j.value COLLATE NOCASE
        """)
    }) ?? []
  }

  func saveProjectCorrection(
    id: Int64, category: String, tags: [String], rule: ProjectRuleMatch?, in db: Database
  ) throws {
    guard let row = try Row.fetchOne(db, sql: """
      SELECT metadata FROM timeline_cards WHERE id = ? AND is_deleted = 0
      """, arguments: [id])
    else { throw TimelineEventError.cardNotFound }

    let data = (row["metadata"] as String?).map { Data($0.utf8) }
    var metadata = Self.projectMetadata(from: data)
    if let rule, !ProjectRuleMatch.candidates(for: metadata.appSites).contains(rule) {
      throw ProjectRuleError.sourceChanged
    }
    metadata.projectTags = Self.normalizedProjectTags(tags)
    try db.execute(sql: "UPDATE timeline_cards SET metadata = ? WHERE id = ?", arguments: [
      String(decoding: try JSONEncoder().encode(metadata), as: UTF8.self), id,
    ])
    if let rule {
      try db.execute(sql: """
        INSERT INTO timeline_project_rules(kind, source, category, tags)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(kind, source) DO UPDATE SET category = excluded.category, tags = excluded.tags
        """, arguments: [
          rule.kind.rawValue, rule.value, category,
          String(decoding: try JSONEncoder().encode(metadata.projectTags ?? []), as: UTF8.self),
        ])
    }
  }

  func applyProjectRules(to ids: [Int64], in db: Database) throws {
    guard !ids.isEmpty else { return }
    let decoder = JSONDecoder()
    let rows = try Row.fetchAll(db, sql: "SELECT kind, source, category, tags FROM timeline_project_rules")
    var rules: [ProjectRuleMatch: (category: String, tags: [String])] = [:]
    for row in rows {
      guard let kind = ProjectRuleMatch.Kind(rawValue: row["kind"]) else { continue }
      let tags: String = row["tags"]
      rules[ProjectRuleMatch(kind: kind, value: row["source"])] = (
        row["category"], try decoder.decode([String].self, from: Data(tags.utf8)))
    }
    guard !rules.isEmpty else { return }

    for id in ids {
      guard let raw = try String.fetchOne(db, sql: """
        SELECT metadata FROM timeline_cards WHERE id = ? AND category != 'System'
          AND is_user_modified = 0 AND is_deleted = 0
        """, arguments: [id]) else { continue }
      var metadata = Self.projectMetadata(from: Data(raw.utf8))
      guard let rule = ProjectRuleMatch.candidates(for: metadata.appSites)
        .compactMap({ rules[$0] }).first else { continue }
      metadata.projectTags = rule.tags
      try db.execute(sql: "UPDATE timeline_cards SET category = ?, metadata = ? WHERE id = ?", arguments: [
        rule.category, String(decoding: try JSONEncoder().encode(metadata), as: UTF8.self), id,
      ])
    }
  }

  private static func projectMetadata(from data: Data?) -> TimelineMetadata {
    let decoder = JSONDecoder()
    if let data, let metadata = try? decoder.decode(TimelineMetadata.self, from: data) {
      return metadata
    }
    let legacy = data.flatMap { try? decoder.decode([Distraction].self, from: $0) }
    return TimelineMetadata(distractions: legacy, appSites: nil, isBackupGenerated: nil, idle: nil)
  }
}

private enum ProjectRuleError: LocalizedError {
  case sourceChanged
  var errorDescription: String? { "The entry’s rule source changed. Reopen the entry and try again." }
}
