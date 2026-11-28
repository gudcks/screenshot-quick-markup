import CoreGraphics

/// Pure geometry operations shared by screenshot capture and markup editing.
public enum MarkupGeometry {
    /// Returns the rectangle spanning two points, regardless of drag direction.
    public static func normalizedRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    /// Calculates the editor's fit scale while keeping small images useful to edit.
    public static func previewScale(for imageSize: CGSize, viewportSize: CGSize) -> CGFloat {
        let imageWidth = positiveFiniteValue(imageSize.width, fallback: 1)
        let imageHeight = positiveFiniteValue(imageSize.height, fallback: 1)
        let viewportWidth = finiteValue(viewportSize.width, fallback: 0)
        let viewportHeight = finiteValue(viewportSize.height, fallback: 0)

        let fitScale = min(
            (viewportWidth - 120) / imageWidth,
            (viewportHeight - 140) / imageHeight
        )
        let minimumUsefulScale = max(
            1,
            min(4, min(560 / imageWidth, 420 / imageHeight))
        )

        if fitScale >= minimumUsefulScale {
            return minimumUsefulScale
        }
        if fitScale >= 1 {
            return fitScale
        }
        return max(0.25, fitScale)
    }

    /// Converts a selection in bottom-left-origin screen points to top-left-origin image pixels.
    ///
    /// The result expands fractional pixels outward and is clamped to the image bounds.
    /// Returns `nil` when dimensions are invalid or the selection does not overlap the screen.
    public static func captureCropRect(
        selection: CGRect,
        screenSize: CGSize,
        imagePixelSize: CGSize
    ) -> CGRect? {
        guard isPositiveFinite(screenSize.width),
              isPositiveFinite(screenSize.height),
              isPositiveFinite(imagePixelSize.width),
              isPositiveFinite(imagePixelSize.height),
              isFinite(selection)
        else {
            return nil
        }

        let screenBounds = CGRect(origin: .zero, size: screenSize)
        let boundedSelection = selection.standardized.intersection(screenBounds)
        guard !boundedSelection.isNull, !boundedSelection.isEmpty else { return nil }

        let scaleX = imagePixelSize.width / screenSize.width
        let scaleY = imagePixelSize.height / screenSize.height
        let pixelRect = CGRect(
            x: boundedSelection.minX * scaleX,
            y: (screenSize.height - boundedSelection.maxY) * scaleY,
            width: boundedSelection.width * scaleX,
            height: boundedSelection.height * scaleY
        ).integral
        let imageBounds = CGRect(origin: .zero, size: imagePixelSize)
        let clampedRect = pixelRect.intersection(imageBounds)
        guard !clampedRect.isNull, !clampedRect.isEmpty else { return nil }
        return clampedRect
    }

    /// Returns the shortest Euclidean distance from a point to a finite line segment.
    public static func distance(from point: CGPoint, toSegmentFrom start: CGPoint, to end: CGPoint) -> CGFloat {
        let segmentX = end.x - start.x
        let segmentY = end.y - start.y
        let lengthSquared = segmentX * segmentX + segmentY * segmentY
        guard lengthSquared > 0, lengthSquared.isFinite else {
            return hypot(point.x - start.x, point.y - start.y)
        }

        let projection = (
            (point.x - start.x) * segmentX
                + (point.y - start.y) * segmentY
        ) / lengthSquared
        let t = min(1, max(0, projection))
        let closest = CGPoint(x: start.x + t * segmentX, y: start.y + t * segmentY)
        return hypot(point.x - closest.x, point.y - closest.y)
    }

    /// Expands a standardized rectangle equally in every direction.
    public static func expanded(_ rect: CGRect, by amount: CGFloat) -> CGRect {
        rect.standardized.insetBy(dx: -max(0, amount), dy: -max(0, amount))
    }

    /// Tests a point against a rectangle with an optional hit tolerance.
    public static func contains(_ point: CGPoint, in rect: CGRect, tolerance: CGFloat = 0) -> Bool {
        expanded(rect, by: tolerance).contains(point)
    }

    /// Clamps a proposed translation without worsening existing overflow.
    ///
    /// Oversized content may move between aligning its leading and trailing edges.
    public static func clampedTranslationDelta(
        minimum: CGFloat,
        maximum: CGFloat,
        limit: CGFloat,
        proposed: CGFloat
    ) -> CGFloat {
        guard minimum.isFinite,
              maximum.isFinite,
              limit.isFinite,
              proposed.isFinite,
              limit >= 0,
              maximum >= minimum
        else {
            return 0
        }

        if maximum - minimum > limit {
            return min(-minimum, max(limit - maximum, proposed))
        }
        if minimum < 0 {
            return min(limit - maximum, max(0, proposed))
        }
        if maximum > limit {
            return min(0, max(-minimum, proposed))
        }
        return min(limit - maximum, max(-minimum, proposed))
    }

    /// Clamps a point inside the standardized bounds of `rect`.
    public static func clampedPoint(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        let standardized = rect.standardized
        guard isFinite(standardized) else {
            return CGPoint(
                x: finiteValue(point.x, fallback: 0),
                y: finiteValue(point.y, fallback: 0)
            )
        }
        let x = point.x.isFinite ? min(standardized.maxX, max(standardized.minX, point.x)) : standardized.minX
        let y = point.y.isFinite ? min(standardized.maxY, max(standardized.minY, point.y)) : standardized.minY
        return CGPoint(x: x, y: y)
    }

    /// Standardizes and clamps a crop rectangle to `bounds`, enforcing a minimum size.
    public static func clampedCropRect(
        _ rect: CGRect,
        within bounds: CGRect,
        minimumSize: CGSize = CGSize(width: 8, height: 8)
    ) -> CGRect? {
        guard isFinite(rect),
              isFinite(bounds),
              isPositiveFinite(minimumSize.width),
              isPositiveFinite(minimumSize.height)
        else {
            return nil
        }

        let clamped = rect.standardized.intersection(bounds.standardized)
        guard !clamped.isNull,
              !clamped.isEmpty,
              clamped.width >= minimumSize.width,
              clamped.height >= minimumSize.height
        else {
            return nil
        }
        return clamped
    }

    /// Converts a top-left-origin logical crop rectangle into integral pixel coordinates.
    public static func pixelCropRect(
        cropRect: CGRect,
        imageSize: CGSize,
        outputPixelSize: CGSize
    ) -> CGRect? {
        guard isFinite(cropRect),
              isPositiveFinite(imageSize.width),
              isPositiveFinite(imageSize.height),
              isPositiveFinite(outputPixelSize.width),
              isPositiveFinite(outputPixelSize.height)
        else {
            return nil
        }

        let bounded = cropRect.standardized.intersection(CGRect(origin: .zero, size: imageSize))
        guard !bounded.isNull, !bounded.isEmpty else { return nil }

        let scaleX = outputPixelSize.width / imageSize.width
        let scaleY = outputPixelSize.height / imageSize.height
        let pixelRect = CGRect(
            x: bounded.minX * scaleX,
            y: bounded.minY * scaleY,
            width: bounded.width * scaleX,
            height: bounded.height * scaleY
        ).integral
        let pixelBounds = CGRect(origin: .zero, size: outputPixelSize)
        let clamped = pixelRect.intersection(pixelBounds)
        guard !clamped.isNull, !clamped.isEmpty else { return nil }
        return clamped
    }

    /// Converts a Quartz/ScreenCaptureKit global top-left rect into AppKit bottom-left screen coordinates.
    public static func screenRect(fromQuartzRect quartzRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        let normalized = quartzRect.standardized
        guard isFinite(normalized), primaryScreenHeight.isFinite else { return .zero }
        return CGRect(
            x: normalized.minX,
            y: primaryScreenHeight - normalized.maxY,
            width: normalized.width,
            height: normalized.height
        )
    }

    /// Maps a Quartz global rect into a screen-local overlay rect (bottom-left origin), clipped to that screen.
    public static func localOverlayRect(
        fromQuartzRect quartzRect: CGRect,
        primaryScreenHeight: CGFloat,
        screenFrame: CGRect
    ) -> CGRect? {
        guard isFinite(quartzRect),
              isPositiveFinite(primaryScreenHeight),
              isFinite(screenFrame),
              isPositiveFinite(screenFrame.width),
              isPositiveFinite(screenFrame.height)
        else {
            return nil
        }

        let appKitRect = screenRect(fromQuartzRect: quartzRect, primaryScreenHeight: primaryScreenHeight)
        let localRect = CGRect(
            x: appKitRect.minX - screenFrame.minX,
            y: appKitRect.minY - screenFrame.minY,
            width: appKitRect.width,
            height: appKitRect.height
        )
        let clipped = localRect.intersection(CGRect(origin: .zero, size: screenFrame.size))
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        return clipped
    }

    /// Constrains a rectangle or ellipse drag endpoint to a square/circle while keeping drag direction.
    public static func constrainedShapeEnd(from start: CGPoint, to end: CGPoint) -> CGPoint {
        guard start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else {
            return CGPoint(
                x: finiteValue(start.x, fallback: 0),
                y: finiteValue(start.y, fallback: 0)
            )
        }
        let dx = end.x - start.x
        let dy = end.y - start.y
        let side = max(abs(dx), abs(dy))
        let signX: CGFloat = dx < 0 ? -1 : 1
        let signY: CGFloat = dy < 0 ? -1 : 1
        return CGPoint(x: start.x + signX * side, y: start.y + signY * side)
    }

    /// Snaps an arrow endpoint to the nearest 45-degree increment while preserving length.
    public static func snappedArrowEnd(from start: CGPoint, to end: CGPoint) -> CGPoint {
        guard start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else {
            return CGPoint(
                x: finiteValue(start.x, fallback: 0),
                y: finiteValue(start.y, fallback: 0)
            )
        }
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0, length.isFinite else { return end }
        let step = CGFloat.pi / 4
        let snappedAngle = (atan2(dy, dx) / step).rounded() * step
        return CGPoint(
            x: start.x + length * cos(snappedAngle),
            y: start.y + length * sin(snappedAngle)
        )
    }

    private static func isFinite(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite
            && rect.origin.y.isFinite
            && rect.size.width.isFinite
            && rect.size.height.isFinite
    }

    private static func isPositiveFinite(_ value: CGFloat) -> Bool {
        value.isFinite && value > 0
    }

    private static func positiveFiniteValue(_ value: CGFloat, fallback: CGFloat) -> CGFloat {
        isPositiveFinite(value) ? value : fallback
    }

    private static func finiteValue(_ value: CGFloat, fallback: CGFloat) -> CGFloat {
        value.isFinite ? value : fallback
    }
}
