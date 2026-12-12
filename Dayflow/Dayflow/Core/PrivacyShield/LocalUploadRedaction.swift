import CoreGraphics
import Foundation

/// Local-only, best-effort redaction of outgoing Gemini and Gemma content.
/// Never modifies the recording or calls a provider to classify text.
enum LocalUploadRedaction {
  static let offlineKey = "blockCloudAnalysis"
  static var enabled: Bool { DayflowLocalPolicy.isEnabled }

  enum Blocked: LocalizedError {
    case offline, detection
    var errorDescription: String? {
      switch self {
      case .offline: return "Privacy Shield blocked cloud analysis. Allow filtered uploads in the timeline footer to resume."
      case .detection: return "Privacy Shield could not check this content. Upload blocked."
      }
    }
  }

  static func checkCloudAccess(offline: Bool = enabled && UserDefaults.standard.bool(forKey: offlineKey)) throws {
    if offline { throw Blocked.offline }
  }

  private static let sensitive = try! NSRegularExpression(pattern: [
    #"[A-Z0-9._%+-]{1,100}\s*@\s*[A-Z0-9.-]+\.[A-Z]{2,}"#,
    #"(?<!\d)(?:\d[ .()-]?){9,19}(?!\d)"#,
    #"\+?\d{0,3}[\s.-]*\(?\d{3}\)?[\s.-]+\d{3}[\s.-]+\d{4}"#,
    #"(?:sk-|AIza|gh[pousr]_|github_pat_|xox[baprs]-|AKIA)[a-z0-9_-]{8,}"#,
    #"eyJ[a-z0-9_-]+\.[a-z0-9_-]+\.[a-z0-9_-]+"#,
    #"(?:passphrase|password|passwd|passcode|api[ _-]?key|secret|token|access[ _-]?token|bearer|verification code|one[ -]?time code|recovery code|account number|private key|seed phrase|cvv|cvc)\b"#,
    #"\b[a-z][a-z0-9+.-]{0,30}://[^/\s]+:[^/\s]+@"#,
    #"(?=[a-z0-9_+/=-]{32})[a-z0-9_+/=-]{0,31}[a-z0-9][a-z0-9_+/=-]{16,}"#,
  ].joined(separator: "|"), options: [.caseInsensitive])

  static func matches(_ text: String) -> Bool {
    sensitive.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
  }

  // Inspect message content and tool results, leaving media, schema and signatures intact.
  static func requestData(_ body: [String: Any], redact: Bool = enabled) throws -> Data {
    try checkCloudAccess()
    guard redact else { return try JSONSerialization.data(withJSONObject: body) }
    let personal = try LocalPersonalData()
    func scrub(_ value: Any) -> Any {
      if let text = value as? String {
        if SensitiveScreen.contains(text) { return "[private screen]" }
        var hideNext = false
        return text.components(separatedBy: .newlines).map { line in
          let sensitive = matches(line) || personal.matches(line)
          let trimmed = line.trimmingCharacters(in: .whitespaces)
          let hide = sensitive || hideNext
          if !trimmed.isEmpty {
            hideNext = sensitive && (trimmed.hasSuffix(":") || trimmed.hasSuffix("="))
          }
          return hide ? "[redacted]" : line
        }.joined(separator: "\n")
      }
      if let array = value as? [Any] { return array.map(scrub) }
      if let object = value as? [String: Any] {
        var result = object
        for (key, item) in object {
          if ["inline_data", "file_data", "thoughtSignature", "thought_signature"].contains(key) {
            continue
          }
          result[key] = matches(key) || SensitiveScreen.contains(key) ? "[redacted]" : scrub(item)
        }
        return result
      }
      return value
    }
    var safe = body
    for key in ["contents", "systemInstruction", "system_instruction"] {
      if let value = body[key] { safe[key] = scrub(value) }
    }
    return try JSONSerialization.data(withJSONObject: safe)
  }

  static func masked(
    _ image: CGImage,
    recognizer: ClaudeFrameTextRecognizing = AppleVisionClaudeFrameTextRecognizer()
  ) throws -> CGImage {
    let lines: [ClaudeRecognizedTextBlock]
    do { lines = try recognizer.recognizeText(in: image) }
    catch { throw Blocked.detection }
    let personal = try LocalPersonalData()
    let hideAll = lines.isEmpty || SensitiveScreen.contains(lines.map(\.text).joined(separator: " "))
    let flagged = hideAll ? [] : lines.filter { matches($0.text) || personal.matches($0.text) }
    guard hideAll || !flagged.isEmpty else { return image }

    let width = image.width
    let height = image.height
    guard let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { throw Blocked.detection }

    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    if hideAll {
      // An unreadable screen should preserve video timing without exposing its pixels.
      context.fill(bounds)
    } else {
      context.draw(image, in: bounds)
      for line in flagged {
        let box = line.boundingBox
        guard box.height > 0, box.y >= 0, box.y < 1 else {
          throw Blocked.detection
        }
        // Vision often splits a label and value. Cover the row and the field below it.
        let h = box.height * bounds.height
        let y = box.y * bounds.height
        context.fill(CGRect(x: 0, y: y - 2 * h - 5, width: bounds.width, height: 3 * h + 10).integral)
      }
    }
    guard let output = context.makeImage() else { throw Blocked.detection }
    return output
  }
}
