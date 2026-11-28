import CoreGraphics
import Testing
@testable import ScreenshotQuickMarkupCore

@Suite("Markup geometry")
struct MarkupGeometryTests {
    @Test("Rectangle normalization supports every drag direction", arguments: [
        (CGPoint(x: 10, y: 20), CGPoint(x: 30, y: 40)),
        (CGPoint(x: 30, y: 20), CGPoint(x: 10, y: 40)),
        (CGPoint(x: 10, y: 40), CGPoint(x: 30, y: 20)),
        (CGPoint(x: 30, y: 40), CGPoint(x: 10, y: 20))
    ])
    func normalizedRect(start: CGPoint, end: CGPoint) {
        let rect = MarkupGeometry.normalizedRect(from: start, to: end)

        #expect(rect == CGRect(x: 10, y: 20, width: 20, height: 20))
    }

    @Test("Preview scale preserves useful small-image scale")
    func previewScaleForSmallImage() {
        let scale = MarkupGeometry.previewScale(
            for: CGSize(width: 100, height: 100),
            viewportSize: CGSize(width: 1_000, height: 800)
        )

        #expect(scale == 4)
    }

    @Test("Preview scale fits large images")
    func previewScaleForLargeImage() {
        let scale = MarkupGeometry.previewScale(
            for: CGSize(width: 2_000, height: 1_000),
            viewportSize: CGSize(width: 1_120, height: 640)
        )

        #expect(scale == 0.5)
    }

    @Test("Preview scale never falls below quarter size")
    func previewScaleFloor() {
        let scale = MarkupGeometry.previewScale(
            for: CGSize(width: 10_000, height: 10_000),
            viewportSize: CGSize(width: 100, height: 100)
        )

        #expect(scale == 0.25)
    }

    @Test("Crop conversion flips Y and applies independent display scales")
    func captureCropConversion() {
        let crop = MarkupGeometry.captureCropRect(
            selection: CGRect(x: 100, y: 50, width: 200, height: 100),
            screenSize: CGSize(width: 1_000, height: 500),
            imagePixelSize: CGSize(width: 2_000, height: 1_500)
        )

        #expect(crop == CGRect(x: 200, y: 1_050, width: 400, height: 300))
    }

    @Test("Crop conversion standardizes and clamps selection")
    func captureCropClamping() {
        let crop = MarkupGeometry.captureCropRect(
            selection: CGRect(x: 75, y: 75, width: -100, height: -100),
            screenSize: CGSize(width: 100, height: 100),
            imagePixelSize: CGSize(width: 200, height: 200)
        )

        #expect(crop == CGRect(x: 0, y: 50, width: 150, height: 150))
    }

    @Test("Crop conversion expands fractional pixels outward")
    func captureCropIntegralPixels() {
        let crop = MarkupGeometry.captureCropRect(
            selection: CGRect(x: 0.25, y: 0.25, width: 1, height: 1),
            screenSize: CGSize(width: 10, height: 10),
            imagePixelSize: CGSize(width: 10, height: 10)
        )

        #expect(crop == CGRect(x: 0, y: 8, width: 2, height: 2))
    }

    @Test("Crop conversion rejects non-overlap and invalid dimensions")
    func captureCropInvalidInput() {
        #expect(MarkupGeometry.captureCropRect(
            selection: CGRect(x: 101, y: 0, width: 10, height: 10),
            screenSize: CGSize(width: 100, height: 100),
            imagePixelSize: CGSize(width: 200, height: 200)
        ) == nil)
        #expect(MarkupGeometry.captureCropRect(
            selection: CGRect(x: 0, y: 0, width: 10, height: 10),
            screenSize: .zero,
            imagePixelSize: CGSize(width: 200, height: 200)
        ) == nil)
    }

    @Test("Point-to-segment distance handles perpendicular projection")
    func pointToSegmentDistance() {
        let distance = MarkupGeometry.distance(
            from: CGPoint(x: 5, y: 4),
            toSegmentFrom: CGPoint(x: 0, y: 0),
            to: CGPoint(x: 10, y: 0)
        )

        #expect(distance == 4)
    }

    @Test("Point-to-segment distance clamps to endpoints")
    func pointToSegmentEndpointDistance() {
        let distance = MarkupGeometry.distance(
            from: CGPoint(x: 13, y: 4),
            toSegmentFrom: CGPoint(x: 0, y: 0),
            to: CGPoint(x: 10, y: 0)
        )

        #expect(distance == 5)
    }

    @Test("Point-to-segment distance handles a zero-length segment")
    func pointToDegenerateSegmentDistance() {
        let distance = MarkupGeometry.distance(
            from: CGPoint(x: 3, y: 4),
            toSegmentFrom: .zero,
            to: .zero
        )

        #expect(distance == 5)
    }

    @Test("Expanded rectangle and tolerant hit test include nearby points")
    func rectHitTolerance() {
        let rect = CGRect(x: 10, y: 10, width: 20, height: 20)

        #expect(MarkupGeometry.expanded(rect, by: 5) == CGRect(x: 5, y: 5, width: 30, height: 30))
        #expect(MarkupGeometry.contains(CGPoint(x: 33, y: 20), in: rect, tolerance: 4))
        #expect(!MarkupGeometry.contains(CGPoint(x: 35, y: 20), in: rect, tolerance: 4))
    }

    @Test("Translation clamp respects bounds and existing overflow")
    func translationClamp() {
        #expect(MarkupGeometry.clampedTranslationDelta(
            minimum: 20,
            maximum: 60,
            limit: 100,
            proposed: 80
        ) == 40)
        #expect(MarkupGeometry.clampedTranslationDelta(
            minimum: -14,
            maximum: 14,
            limit: 100,
            proposed: 1
        ) == 1)
        #expect(MarkupGeometry.clampedTranslationDelta(
            minimum: -14,
            maximum: 14,
            limit: 100,
            proposed: -1
        ) == 0)
        #expect(MarkupGeometry.clampedTranslationDelta(
            minimum: -50,
            maximum: 150,
            limit: 100,
            proposed: 80
        ) == 50)
    }

    @Test("Clamped point restricts coordinates inside bounds")
    func clampedPoint() {
        let rect = CGRect(x: 10, y: 20, width: 100, height: 50)
        #expect(MarkupGeometry.clampedPoint(CGPoint(x: -5, y: 40), in: rect) == CGPoint(x: 10, y: 40))
        #expect(MarkupGeometry.clampedPoint(CGPoint(x: 140, y: 90), in: rect) == CGPoint(x: 110, y: 70))
        #expect(MarkupGeometry.clampedPoint(CGPoint(x: 50, y: 30), in: rect) == CGPoint(x: 50, y: 30))
    }

    @Test("Crop rect clamping standardizes, clips, and rejects undersized selections")
    func clampedCropRect() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
        #expect(MarkupGeometry.clampedCropRect(
            CGRect(x: 150, y: 80, width: -100, height: -40),
            within: bounds
        ) == CGRect(x: 50, y: 40, width: 100, height: 40))
        #expect(MarkupGeometry.clampedCropRect(
            CGRect(x: -20, y: 10, width: 60, height: 50),
            within: bounds
        ) == CGRect(x: 0, y: 10, width: 40, height: 50))
        #expect(MarkupGeometry.clampedCropRect(
            CGRect(x: 10, y: 10, width: 6, height: 20),
            within: bounds
        ) == nil)
        #expect(MarkupGeometry.clampedCropRect(
            CGRect(x: 210, y: 10, width: 50, height: 50),
            within: bounds
        ) == nil)
    }

    @Test("Pixel crop conversion scales Retina images and handles fractional edges")
    func pixelCropConversion() {
        let retina = MarkupGeometry.pixelCropRect(
            cropRect: CGRect(x: 10, y: 20, width: 50, height: 30),
            imageSize: CGSize(width: 200, height: 100),
            outputPixelSize: CGSize(width: 400, height: 200)
        )
        #expect(retina == CGRect(x: 20, y: 40, width: 100, height: 60))

        let fractional = MarkupGeometry.pixelCropRect(
            cropRect: CGRect(x: 0.2, y: 0.3, width: 9.2, height: 4.3),
            imageSize: CGSize(width: 10, height: 10),
            outputPixelSize: CGSize(width: 10, height: 10)
        )
        #expect(fractional == CGRect(x: 0, y: 0, width: 10, height: 5))

        #expect(MarkupGeometry.pixelCropRect(
            cropRect: CGRect(x: 10, y: 10, width: 10, height: 10),
            imageSize: .zero,
            outputPixelSize: CGSize(width: 100, height: 100)
        ) == nil)
    }

    @Test("Quartz global coordinates convert cleanly across multi-display layouts")
    func multiDisplayQuartzConversion() {
        // Primary display 1440x900
        let primaryScreenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let primaryWindow = MarkupGeometry.localOverlayRect(
            fromQuartzRect: CGRect(x: 100, y: 50, width: 400, height: 300),
            primaryScreenHeight: 900,
            screenFrame: primaryScreenFrame
        )
        #expect(primaryWindow == CGRect(x: 100, y: 550, width: 400, height: 300))

        // Taller secondary display positioned to the right (AppKit y = -180..1020)
        let rightScreenFrame = CGRect(x: 1440, y: -180, width: 1920, height: 1200)
        // Quartz top-left at y = -120..380 corresponds to AppKit y = 900 - 380 = 520..1020
        let rightWindow = MarkupGeometry.localOverlayRect(
            fromQuartzRect: CGRect(x: 1540, y: -120, width: 500, height: 500),
            primaryScreenHeight: 900,
            screenFrame: rightScreenFrame
        )
        #expect(rightWindow == CGRect(x: 100, y: 700, width: 500, height: 500))

        // Secondary display stacked below primary (AppKit y = -1080..0)
        let bottomScreenFrame = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        // Quartz y = 1000, height = 200 -> maxY = 1200 -> AppKit y = 900 - 1200 = -300
        let bottomWindow = MarkupGeometry.localOverlayRect(
            fromQuartzRect: CGRect(x: 200, y: 1000, width: 600, height: 200),
            primaryScreenHeight: 900,
            screenFrame: bottomScreenFrame
        )
        #expect(bottomWindow == CGRect(x: 200, y: 780, width: 600, height: 200))

        // Window on primary screen does not leak onto right screen
        #expect(MarkupGeometry.localOverlayRect(
            fromQuartzRect: CGRect(x: 100, y: 50, width: 400, height: 300),
            primaryScreenHeight: 900,
            screenFrame: rightScreenFrame
        ) == nil)
    }

    @Test("Constrained shape end produces squares preserving drag quadrant")
    func constrainedShapeEnd() {
        #expect(MarkupGeometry.constrainedShapeEnd(
            from: CGPoint(x: 50, y: 50),
            to: CGPoint(x: 90, y: 70)
        ) == CGPoint(x: 90, y: 90))
        #expect(MarkupGeometry.constrainedShapeEnd(
            from: CGPoint(x: 50, y: 50),
            to: CGPoint(x: 20, y: 10)
        ) == CGPoint(x: 10, y: 10))
        #expect(MarkupGeometry.constrainedShapeEnd(
            from: CGPoint(x: 50, y: 50),
            to: CGPoint(x: 30, y: 80)
        ) == CGPoint(x: 20, y: 80))
    }

    @Test("Snapped arrow end aligns to 45-degree angles while keeping length")
    func snappedArrowEnd() {
        let start = CGPoint(x: 100, y: 100)
        let horizontal = MarkupGeometry.snappedArrowEnd(from: start, to: CGPoint(x: 200, y: 108))
        #expect(abs(horizontal.y - 100) < 0.001)
        #expect(horizontal.x > 200)

        let diagonal = MarkupGeometry.snappedArrowEnd(from: start, to: CGPoint(x: 170, y: 160))
        #expect(abs((diagonal.x - 100) - (diagonal.y - 100)) < 0.001)
    }
}
