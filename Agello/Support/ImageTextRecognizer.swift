import Foundation
import ImageIO
import Vision

/// Automatic conditional Vision OCR assist for attached images (MS-34).
///
/// Runs accurate, language-detecting ``VNRecognizeTextRequest`` off the main actor on attached
/// image data so charts, receipts, screenshots, and dense documents supply crisp text alongside
/// the model's visual soft tokens. Pure scenery or portrait photos with fewer than
/// ``minimumNonWhitespaceCharacters`` recognized characters return `nil` and incur zero token
/// overhead. Any injected OCR text is spotlighted via ``UntrustedContext/wrapFitted(_:source:limits:)``
/// so Gemma control tokens are neutralized, ``TurnSecurityContext`` records `"image_ocr"`, and
/// persistent memory extraction strips it automatically.
enum ImageTextRecognizer: Sendable {
  /// Minimum non-whitespace characters required before OCR text is appended to the prompt.
  /// Pure scenery and portrait photos below this threshold incur zero token overhead.
  static let minimumNonWhitespaceCharacters = 12

  /// Default estimated-token cap for spotlighted OCR text appended to the prompt.
  static let defaultTokenBudget = 1_500

  /// Source label recorded in `<untrusted_data source="image_ocr">` and ``TurnSecurityContext``.
  static let untrustedSource = "image_ocr"

  private static let promptLabel =
    "Text detected in the attached image (use alongside the image itself):"

  /// Extracts normalized text from `imageData` using Vision off the main actor.
  /// Returns `nil` for empty/unreadable data or images with fewer than
  /// ``minimumNonWhitespaceCharacters`` non-whitespace characters.
  static func recognizeText(in imageData: Data) async -> String? {
    guard !imageData.isEmpty, !Task.isCancelled else { return nil }
    let work = Task.detached(priority: .userInitiated) {
      recognizeTextSync(in: imageData)
    }
    return await withTaskCancellationHandler {
      await work.value
    } onCancel: {
      work.cancel()
    }
  }

  /// Conditionally appends spotlighted OCR text extracted from `imageData` to `prompt`.
  /// Returns `prompt` unchanged (with zero token overhead and no taint) when `imageData` is `nil`
  /// or yields fewer than ``minimumNonWhitespaceCharacters`` non-whitespace characters.
  static func augmentPrompt(
    _ prompt: String, imageData: Data?, tokenBudget: Int = defaultTokenBudget
  ) async -> String {
    guard let imageData else { return prompt }
    let extracted = await recognizeText(in: imageData)
    return formatAugmentedPrompt(prompt, extractedText: extracted, tokenBudget: tokenBudget)
  }

  /// Pure synchronous prompt formatter for conditional OCR augmentation.
  /// Applies the ``minimumNonWhitespaceCharacters`` threshold, spotlighting via
  /// ``UntrustedContext/wrapFitted(_:source:limits:)`` (neutralizing Gemma control tokens,
  /// escaping tag breakouts, marking ``TurnSecurityContext`` tainted, and fitting inside
  /// `tokenBudget` without clipping `</untrusted_data>`).
  static func formatAugmentedPrompt(
    _ prompt: String, extractedText: String?, tokenBudget: Int = defaultTokenBudget
  ) -> String {
    guard let raw = extractedText, let cleaned = normalize(raw) else { return prompt }
    let limits = ToolBudget.Limits(maxResultTokens: max(1, tokenBudget), maxCalls: 1)
    let wrapped = UntrustedContext.wrapFitted(cleaned, source: untrustedSource, limits: limits)
    if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return "\(promptLabel)\n\(wrapped)"
    }
    return "\(prompt)\n\n\(promptLabel)\n\(wrapped)"
  }

  // MARK: - Private

  private static func recognizeTextSync(in imageData: Data) -> String? {
    guard !Task.isCancelled else { return nil }
    let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
    guard let source = CGImageSourceCreateWithData(imageData as CFData, sourceOptions as CFDictionary),
      CGImageSourceGetCount(source) > 0
    else { return nil }

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.automaticallyDetectsLanguage = true

    let handler = VNImageRequestHandler(data: imageData, options: [:])
    do {
      try handler.perform([request])
    } catch {
      Log.engine.debug("image OCR skipped: \(LogText.errorKind(error), privacy: .public)")
      return nil
    }
    guard !Task.isCancelled else { return nil }

    let lines = (request.results ?? []).compactMap { observation -> String? in
      let candidate = observation.topCandidates(1).first?.string
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let candidate, !candidate.isEmpty else { return nil }
      return candidate
    }
    return normalize(lines.joined(separator: "\n"))
  }

  /// Trims each line, drops blank lines, and enforces ``minimumNonWhitespaceCharacters``.
  private static func normalize(_ raw: String) -> String? {
    let lines = raw
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !lines.isEmpty else { return nil }
    let joined = lines.joined(separator: "\n")
    let nonWhitespaceCount = joined.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) }
    guard nonWhitespaceCount >= minimumNonWhitespaceCharacters else { return nil }
    return joined
  }
}
