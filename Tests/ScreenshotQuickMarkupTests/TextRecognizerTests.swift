import AppKit
import Testing
@testable import ScreenshotQuickMarkup

@Suite("Text recognition", .serialized)
@MainActor
struct TextRecognizerTests {
    init() {
        _ = NSApplication.shared
    }

    @Test("Recognizes clear text on device using Vision")
    func recognizesSyntheticText() async throws {
        let image = try makeTextBitmap(lines: ["Quick Markup 2026"])
        let renderer = AnnotationRenderer(image: image)
        let cgImage = try #require(renderer.renderedCGImageForOCR(annotations: []))

        let recognized = try await TextRecognizer.recognizeText(in: cgImage, languages: ["en-US"])
        #expect(recognized.contains("Quick Markup 2026"))
    }

    @Test("Redacted areas are omitted from OCR output")
    func ocrRespectsRedaction() async throws {
        let image = try makeTextBitmap(lines: ["PUBLIC LINE", "SECRET TOKEN"])
        let renderer = AnnotationRenderer(image: image)
        // Cover bottom half where "SECRET TOKEN" is drawn.
        let redaction = Annotation.redaction(
            start: NSPoint(x: 0, y: 110),
            end: NSPoint(x: 640, y: 240)
        )
        let cgImage = try #require(renderer.renderedCGImageForOCR(annotations: [redaction]))

        let recognized = try await TextRecognizer.recognizeText(in: cgImage, languages: ["en-US"])
        #expect(recognized.contains("PUBLIC"))
        #expect(!recognized.contains("SECRET"))
    }

    private func makeTextBitmap(lines: [String]) throws -> NSImage {
        let width = 640
        let height = 240
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: false)
        defer { NSGraphicsContext.current = previous }

        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 42, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        for (index, line) in lines.enumerated() {
            let y: CGFloat = lines.count == 1 ? 92 : (index == 0 ? 150 : 40)
            line.draw(at: NSPoint(x: 48, y: y), withAttributes: attributes)
        }

        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(bitmap)
        return image
    }
}
