//
//  GeminiDirectProvider.swift
//  Dayflow
//

import Foundation

struct GeminiDailyQuotaError: LocalizedError {
  let retryAt: Date

  var errorDescription: String? {
    "Gemini hit its daily usage limit for the selected models. Dayflow will retry after the quota resets."
  }
}

/// Remembers, for the life of the app, which Gemini models recently refused a request for
/// quota or capacity, so the next call starts on a model that is likely to answer.
/// Without it every call walked the chain from the top and paid for the same refusals again.
final class GeminiModelCooldowns: @unchecked Sendable {
  static let shared = GeminiModelCooldowns()

  private let lock = NSLock()
  private struct Cooldown {
    let until: Date
    let isDailyQuota: Bool
  }

  // Keys stay in memory, since the API key is the only project identifier we have.
  private var cooldowns: [String: Cooldown] = [:]

  static func dailyLimit(in response: String) -> Bool {
    let body = response.lowercased()
    return body.contains("perday") || body.contains("per day") || body.contains("daily")
  }

  static func dailyReset(after now: Date) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    return calendar.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(24 * 3600)
  }

  static func cooldown(
    forStatus status: Int, responseBody: String, now: Date = Date()
  ) -> TimeInterval? {
    switch status {
    case 429:
      return dailyLimit(in: responseBody) ? dailyReset(after: now).timeIntervalSince(now) : 600
    case 503:
      return 600
    case 403, 404:
      return 3600
    default:
      return nil
    }
  }

  func mark(
    _ model: GeminiModel, apiKey: String, for duration: TimeInterval, now: Date = Date(),
    isDailyQuota: Bool = false
  ) {
    lock.lock()
    defer { lock.unlock() }
    let key = apiKey + "|" + model.rawValue
    if let prior = cooldowns[key], prior.isDailyQuota, prior.until > now { return }
    cooldowns[key] = Cooldown(until: now.addingTimeInterval(duration), isDailyQuota: isDailyQuota)
  }

  func clear(apiKey: String) {
    lock.lock()
    defer { lock.unlock() }
    let prefix = apiKey + "|"
    cooldowns = cooldowns.filter { !$0.key.hasPrefix(prefix) }
  }

  /// If all remaining models have short cooldowns, allow a probe. A daily refusal
  /// is different: that model can't help until the Pacific-time quota reset.
  func modelsToTry(
    _ models: [GeminiModel], apiKey: String, now: Date = Date()
  ) throws -> [GeminiModel] {
    lock.lock()
    defer { lock.unlock() }
    let active = models.compactMap { model -> (GeminiModel, Cooldown)? in
      guard let cooldown = cooldowns[apiKey + "|" + model.rawValue], cooldown.until > now
      else { return nil }
      return (model, cooldown)
    }
    let coolingModels = Set(active.map { $0.0 })
    let ready = models.filter { !coolingModels.contains($0) }
    if !ready.isEmpty { return ready }

    let dailyLimits = active.filter { $0.1.isDailyQuota }
    let exhausted = Set(dailyLimits.map { $0.0 })
    let candidates = models.filter { !exhausted.contains($0) }
    if candidates.isEmpty, let nextReset = dailyLimits.map({ $0.1.until }).min() {
      throw GeminiDailyQuotaError(retryAt: nextReset)
    }
    return candidates
  }
}

final class GeminiDirectProvider {
  let apiKey: String
  let fileEndpoint = "https://generativelanguage.googleapis.com/upload/v1beta/files"
  let modelPreference: GeminiModelPreference

  static let capacityErrorCodes: Set<Int> = [403, 404, 429, 503]

  struct ModelRunState {
    let models: [GeminiModel]
    private(set) var index: Int = 0

    var current: GeminiModel {
      models[min(index, models.count - 1)]
    }

    mutating func advance() -> (from: GeminiModel, to: GeminiModel)? {
      guard index < models.count - 1 else { return nil }
      let fromModel = models[index]
      index += 1
      return (fromModel, models[index])
    }
  }

  static let dailyQuotaErrorKey = "GeminiDailyQuotaExhausted"

  func modelsToTry() throws -> [GeminiModel] {
    try GeminiModelCooldowns.shared.modelsToTry(modelPreference.orderedModels, apiKey: apiKey)
  }

  /// Remember refused models and keep quota information even when Google's message omits it.
  func modelHTTPError(
    _ model: GeminiModel, status: Int, body: Data, message: String
  ) -> NSError {
    let bodyText = String(data: body, encoding: .utf8) ?? ""
    let now = Date()
    let isDaily = status == 429 && GeminiModelCooldowns.dailyLimit(in: bodyText)
    if let duration = GeminiModelCooldowns.cooldown(
      forStatus: status, responseBody: bodyText, now: now)
    {
      GeminiModelCooldowns.shared.mark(
        model, apiKey: apiKey, for: duration, now: now, isDailyQuota: isDaily)
    }
    return NSError(
      domain: "GeminiError", code: status,
      userInfo: [NSLocalizedDescriptionKey: message, Self.dailyQuotaErrorKey: isDaily])
  }

  func endpointForModel(_ model: GeminiModel) -> String {
    return
      "https://generativelanguage.googleapis.com/v1beta/models/\(model.rawValue):generateContent"
  }

  init(apiKey: String, preference: GeminiModelPreference = .default) {
    self.apiKey = apiKey.components(separatedBy: .whitespacesAndNewlines).joined()
    self.modelPreference = preference
  }
}
