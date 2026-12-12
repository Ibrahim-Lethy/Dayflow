import AppKit
import AVFoundation
import XCTest

@testable import Dayflow

final class LocalUploadRedactionTests: XCTestCase {
  func testMatchingAndRequestContent() throws {
    for sample in [
      "person@example.org", "+1 (555) 123-7890", "4111 1111 1111 1111",
      "api_key = example", "Password: test", "Bearer example", "sk-example12345",
      "postgres://user:pass@localhost", "123-45-6789",
    ] {
      XCTAssertTrue(LocalUploadRedaction.matches(sample), sample)
    }
    XCTAssertFalse(LocalUploadRedaction.matches("Read the weekly report at 9 AM"))
    let body: [String: Any] = [
      "contents": [["parts": [
        ["text": "Work notes\nPassword:\nshortValue\nBack to work"],
        ["functionResponse": ["response": ["rows": [["title": "person@example.org"]]]]],
        ["file_data": ["file_uri": "https://example.org/1234567890"]],
        ["inline_data": ["data": "1234567890"]],
      ]]],
      "systemInstruction": ["parts": [["text": "Contact person@example.org"]]],
      "generationConfig": ["maxOutputTokens": 8192],
    ]
    let safe = String(decoding: try LocalUploadRedaction.requestData(body, redact: true), as: UTF8.self)
    XCTAssertFalse(safe.contains("person@example.org"))
    XCTAssertFalse(safe.contains("shortValue"))
    XCTAssertTrue(safe.contains("Work notes"))
    XCTAssertTrue(safe.contains("Back to work"))
    XCTAssertTrue(safe.contains("1234567890"))
    XCTAssertTrue(safe.contains("8192"))
    let raw = String(decoding: try LocalUploadRedaction.requestData(body, redact: false), as: UTF8.self)
    XCTAssertTrue(raw.contains("person@example.org"))
  }

  private struct Stub: ClaudeFrameTextRecognizing {
    var fail = false
    var text: String?
    func recognizeText(in image: CGImage) throws -> [ClaudeRecognizedTextBlock] {
      if fail { throw VideoProcessingError.invalidImageData }
      guard let text else { return [] }
      return [.init(text: text, confidence: 1, boundingBox: .init(x: 0, y: 0.8, width: 0.5, height: 0.1))]
    }
  }

  private func fixture() throws -> CGImage {
    let context = try XCTUnwrap(CGContext(
      data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 800, height: 400))
    for (text, y) in [("Password: example123", 310), ("Weekly report", 50)] {
      let line = CTLineCreateWithAttributedString(NSAttributedString(
        string: text, attributes: [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.black]))
      context.textPosition = CGPoint(x: 50, y: y)
      CTLineDraw(line, context)
    }
    return try XCTUnwrap(context.makeImage())
  }

  private func brightness(_ image: CGImage, top: Int) throws -> Int {
    let sample = try XCTUnwrap(image.cropping(to: CGRect(x: 700, y: top, width: 1, height: 1)))
    let pixel = try XCTUnwrap(NSBitmapImageRep(cgImage: sample).colorAt(x: 0, y: 0))
    return Int(try XCTUnwrap(pixel.usingColorSpace(.deviceRGB)).redComponent * 255)
  }

  func testUnreadableFrameGoesBlackAndVisionFailureThrows() throws {
    let image = try fixture()
    let black = try LocalUploadRedaction.masked(image, recognizer: Stub())
    XCTAssertEqual(try brightness(black, top: 320), 0)
    XCTAssertThrowsError(try LocalUploadRedaction.masked(image, recognizer: Stub(fail: true)))
  }

  func testVisionMasksSensitiveRowInJPEGAndVideoAndLeavesOriginalAlone() async throws {
    let image = try fixture()
    let masked = try LocalUploadRedaction.masked(image)
    let jpeg = try XCTUnwrap(Screenshot.jpegData(from: masked, maxHeight: 720, quality: 0.7))
    let decoded = try XCTUnwrap(NSBitmapImageRep(data: jpeg)?.cgImage)
    XCTAssertLessThan(try brightness(decoded, top: 78), 20)
    XCTAssertGreaterThan(try brightness(decoded, top: 330), 230)
    XCTAssertGreaterThan(try brightness(image, top: 78), 230)

    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let source = url.appendingPathExtension("jpg")
    let output = url.appendingPathExtension("mp4")
    defer {
      try? FileManager.default.removeItem(at: source)
      try? FileManager.default.removeItem(at: output)
    }
    try XCTUnwrap(Screenshot.jpegData(from: image, maxHeight: 720, quality: 1)).write(to: source)
    let shot = Screenshot(
      id: 1, capturedAt: 1234, filePath: source.path, fileSize: nil,
      idleSecondsAtCapture: nil, isDeleted: false)
    try await VideoProcessingService().generateVideoFromScreenshots(
      screenshots: [shot], outputURL: output, redactForUpload: true)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: output))
    let frame = try await generator.image(at: .zero).image
    XCTAssertLessThan(try brightness(frame, top: 78), 20)
    XCTAssertGreaterThan(try brightness(frame, top: 330), 230)
  }

  func testPrivateSitesHideEveryPixelAndToolDetailsOnRetry() throws {
    let image = try fixture()
    for sample in ["secure.rbcroyalbank.com", "Patient portal", "Available balance and transactions", "Sign in to banking", "mychart.org"] {
      XCTAssertTrue(SensitiveScreen.contains(sample))
      let masked = try LocalUploadRedaction.masked(image, recognizer: Stub(text: sample))
      XCTAssertEqual(try brightness(masked, top: 330), 0)
      for _ in 0..<2 {
        let body = ["contents": [["functionResponse": ["response": ["title": sample + "\nPRIVATE_CANARY"]]]]]
        let data = try LocalUploadRedaction.requestData(body, redact: true)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE_CANARY"))
      }
    }
    XCTAssertThrowsError(try LocalUploadRedaction.checkCloudAccess(offline: true))
    XCTAssertNoThrow(try LocalUploadRedaction.checkCloudAccess(offline: false))
  }

  func testSyntheticComparison() throws {
    let sensitive = ["Barack Obama visited today", "123 Main Street, Seattle, WA 98101",
      "Password: example", "user@example.com", "secure.td.com", "Savings account transactions"]
    let ordinary = ["Weekly report", "Back to work", "File transfer", "Design review", "Run tests"]
    let personal = try LocalPersonalData()
    for model in [false, true] {
      let start = Date()
      func detected(_ text: String) -> Bool {
        LocalUploadRedaction.matches(text) || (model && (SensitiveScreen.contains(text) || personal.matches(text)))
      }
      let misses = sensitive.filter { !detected($0) }
      let falsePositives = ordinary.filter(detected)
      print("Privacy sample model=\(model) misses=\(misses.count) false positives=\(falsePositives.count) ms=\(-start.timeIntervalSinceNow * 1000)")
      if model {
        XCTAssertEqual(misses, [])
        XCTAssertEqual(falsePositives, [])
      }
    }
  }
}
