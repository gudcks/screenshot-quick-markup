import AppKit
import Foundation
import Testing
@testable import ScreenshotQuickMarkup

@Suite("Session store", .serialized)
@MainActor
struct SessionStoreTests {
    init() {
        _ = NSApplication.shared
    }

    @Test("Round-trips Retina image dimensions, all annotation variants, and crop rect")
    func roundTripSession() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = SessionStore(directory: directory)
        let sessionID = UUID()
        let image = try makeRetinaImage(logicalSize: NSSize(width: 200, height: 100), pixelSize: (400, 200))
        let annotations: [Annotation] = [
            .stroke(points: [NSPoint(x: 10, y: 10), NSPoint(x: 40, y: 20)], color: .systemRed, width: 4, alpha: 1),
            .shape(kind: .arrow, start: NSPoint(x: 20, y: 30), end: NSPoint(x: 80, y: 60), color: .systemBlue, width: 3),
            .mosaic(start: NSPoint(x: 30, y: 20), end: NSPoint(x: 70, y: 50), strength: 6),
            .redaction(start: NSPoint(x: 90, y: 10), end: NSPoint(x: 140, y: 40)),
            .marker(number: 3, center: NSPoint(x: 55, y: 45), color: .systemGreen),
            .checkmark(center: NSPoint(x: 65, y: 55), color: .systemPurple),
            .text("Saved note", origin: NSPoint(x: 25, y: 70), color: .white, fontSize: 22, background: false)
        ]
        let cropRect = NSRect(x: 10, y: 10, width: 150, height: 80)

        store.saveSession(id: sessionID, image: image, annotations: annotations, cropRect: cropRect)

        let loaded = store.loadSessions()
        #expect(loaded.count == 1)
        let restored = try #require(loaded.first)
        #expect(restored.id == sessionID)
        #expect(restored.image.size == NSSize(width: 200, height: 100))
        #expect(AnnotationRenderer(image: restored.image).nativePixelSize == NSSize(width: 400, height: 200))
        #expect(restored.cropRect == cropRect)
        #expect(restored.annotations.count == annotations.count)
        #expect(restored.annotations[3] == annotations[3])
        #expect(restored.annotations[4].tool == .marker)
        #expect(restored.annotations[6].textBackground == false)

        store.removeSession(id: sessionID)
        #expect(store.loadSessions().isEmpty)
    }

    @Test("Skips corrupt session files while keeping valid ones and clears all on request")
    func corruptFileResilienceAndClearAll() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = SessionStore(directory: directory)
        let validID = UUID()
        let image = try makeRetinaImage(logicalSize: NSSize(width: 100, height: 80), pixelSize: (100, 80))
        store.saveSession(id: validID, image: image, annotations: [], cropRect: nil)

        let corruptURL = directory.appendingPathComponent("corrupt.json")
        try Data("not json".utf8).write(to: corruptURL)

        let loaded = store.loadSessions()
        #expect(loaded.count == 1)
        #expect(loaded[0].id == validID)

        store.removeAllSessions()
        #expect(store.loadSessions().isEmpty)
    }

    private func makeRetinaImage(logicalSize: NSSize, pixelSize: (Int, Int)) throws -> NSImage {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSize.0,
            pixelsHigh: pixelSize.1,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let image = NSImage(size: logicalSize)
        image.addRepresentation(bitmap)
        return image
    }
}
