import CoreGraphics
import Foundation
import Vision

enum TextRecognizer {
    static func recognizeText(
        in image: CGImage,
        languages: [String] = ["ko-KR", "en-US"]
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = languages

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])

            let lines = (request.results ?? [])
                .compactMap { observation -> String? in
                    observation.topCandidates(1).first?.string
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .filter { !$0.isEmpty }
            return lines.joined(separator: "\n")
        }.value
    }
}
