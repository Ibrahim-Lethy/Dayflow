import Foundation
import NaturalLanguage

/// A small Bernoulli text classifier. Derive the log likelihood ratios once from
/// equally sized synthetic corpora. Only positive evidence counts (screens often
/// show unrelated windows). No user text is retained or used for training.
enum SensitiveScreen {
  private static let sensitive = [
    "banking checking savings account balance transactions transfer",
    "online banking chequing account available balance deposit",
    "accounts payment transactions debit credit balance statements",
    "mortgage loan payment account interest principal",
    "send money transfer funds recipient interac e-transfer",
    "portfolio holdings investments stocks brokerage balance",
    "patient portal medical records appointments prescriptions",
    "patient health records results lab medications diagnosis",
    "tax return income refund assessment benefits payroll",
    "wallet crypto funds recovery phrase private keys",
    "vault passwords login authentication verification passkey",
    "sleep stages workout exercise heart rate Zepp",
  ]
  private static let ordinary = [
    "user account settings preferences profile",
    "online help send feedback",
    "balance work life project",
    "file transfer upload download",
    "design portfolio review",
    "calendar meetings appointments",
    "database records search results",
    "unit test results verification",
    "repository pull request return",
    "project status update review",
    "login button layout",
    "credit author documentation",
  ]

  static let weights: [String: Double] = {
    func counts(_ documents: [String]) -> [String: Int] {
      var counts: [String: Int] = [:]
      for document in documents {
        for word in tokens(document) { counts[word, default: 0] += 1 }
      }
      return counts
    }
    let positive = counts(sensitive), negative = counts(ordinary)
    return positive.reduce(into: [:]) { result, entry in
      result[entry.key] = max(0, log(Double(entry.value + 1) / Double(negative[entry.key, default: 0] + 1)))
    }
  }()

  private static func tokens(_ text: String) -> Set<String> {
    Set(text.lowercased().split { !$0.isLetter }.map(String.init))
  }

  private static let domain = try! NSRegularExpression(pattern: #"(?i)\b(?:[a-z0-9-]+\.)+[a-z]{2,}\b"#)
  private static let marker = try! NSRegularExpression(
    pattern: #"(?i)\b(?:banking|bank|chequing|e-?transfer|direct deposit|patient portal|medical records|tax return|password manager|private browsing|incognito|zepp|google health|dayflow local)\b"#)

  static func contains(_ text: String) -> Bool {
    let range = NSRange(text.startIndex..., in: text)
    if marker.firstMatch(in: text, range: range) != nil { return true }
    let custom = BrowserPrivacyPreferences.customBlockedDomains()
    for match in domain.matches(in: text, range: range) {
      let host = (text as NSString).substring(with: match.range)
      if SiteCategoryCatalog.category(forURLString: host) != nil
        || SiteCategoryCatalog.matchesAnyCustomDomain(urlString: host, customDomains: custom) {
        return true
      }
    }
    return tokens(text).reduce(0) { $0 + weights[$1, default: 0] } >= 1.35
  }
}

struct LocalPersonalData {
  private let tagger = NLTagger(tagSchemes: [.nameType])
  private let addresses: NSDataDetector

  init() throws {
    guard NLTagger.availableTagSchemes(for: .word, language: .english).contains(.nameType),
      let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue)
    else { throw LocalUploadRedaction.Blocked.detection }
    addresses = detector
  }

  func matches(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    let range = text.startIndex..<text.endIndex
    if addresses.firstMatch(in: text, range: NSRange(range, in: text)) != nil { return true }
    tagger.string = text
    tagger.setLanguage(.english, range: range)
    var found = false
    tagger.enumerateTags(in: range, unit: .word, scheme: .nameType, options: [.omitWhitespace, .joinNames]) {
      tag, _ in
      found = tag == .personalName
      return !found
    }
    return found
  }
}
