@preconcurrency import AppKit
import ScreenshotQuickMarkupCore

private enum ZoomMode {
    case fit
    case fixed(CGFloat)
}

private struct CanvasSnapshot: Equatable {
    var annotations: [Annotation]
    var cropRect: NSRect?
}

final class MarkupCanvasView: NSView, NSTextFieldDelegate {
    var onHistoryChanged: ((Bool, Bool) -> Void)?
    var onSelectionChanged: ((Bool) -> Void)?
    var onToolShortcut: ((MarkupTool) -> Void)?
    var onZoomChanged: ((Int) -> Void)?
    var onImageDropped: ((NSImage) -> Void)?
    var onCropChanged: ((NSRect?) -> Void)?
    var onDocumentChanged: (() -> Void)?

    var isEditingEnabled = true {
        didSet { if !isEditingEnabled { settleEditing() } }
    }

    var selectedAnnotation: Annotation? {
        guard let index = selectedAnnotationIndex, annotations.indices.contains(index) else { return nil }
        return annotations[index]
    }
    var currentAnnotations: [Annotation] { annotations }
    var currentCropRect: NSRect? { cropRect }
    var effectivePixelDimensions: (width: Int, height: Int) {
        renderer.pixelDimensions(for: cropRect)
    }
    var zoomPercentage: Int { Int((previewScale * 100).rounded()) }
    private(set) var lastDrawnAnnotationCount = 0

    let image: NSImage
    var tool: MarkupTool = .pen {
        didSet {
            guard isEditingEnabled else { tool = oldValue; return }
            guard tool != oldValue else { return }
            if selectionDragOriginalState != nil { cancelSelectionGesture() }
            settleStyleDrag()
            cancelInProgressAnnotation()
            if tool != .text {
                commitActiveText()
            }
            if tool != .select {
                setSelectedAnnotation(nil)
            }
            if oldValue != .crop && tool == .crop {
                previousNonCropTool = oldValue
                draftCropRect = cropRect ?? fullImageSourceRect
                applyCanvasSize()
            } else if oldValue == .crop && tool != .crop {
                clearCropDragState()
                draftCropRect = nil
                applyCanvasSize()
            }
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
    }
    var currentColor: NSColor = .systemRed
    var currentWidth: CGFloat = 4
    var currentFontSize: CGFloat = 28
    var currentTextBackground: Bool = true

    private var annotations: [Annotation] = []
    private(set) var cropRect: NSRect?
    private var draftCropRect: NSRect?
    private var previousNonCropTool: MarkupTool = .pen
    private var cropDragStart: NSPoint?
    private var cropDragOriginalRect: NSRect?
    private var cropResizeHandle: Int?
    private var cropIsMoving = false

    private var undoStack: [CanvasSnapshot] = []
    private var redoStack: [CanvasSnapshot] = []
    private var currentStrokePoints: [NSPoint] = []
    private var currentShapeStart: NSPoint?
    private var currentShapeEnd: NSPoint?
    private var activeTextField: NSTextField?
    private var activeTextOrigin: NSPoint?
    private var activeTextAnnotationIndex: Int?
    private var activeTextOriginal: Annotation?
    private var activeTextColor: NSColor = .systemRed
    private var activeTextFontSize: CGFloat = 28
    private var activeTextBackground: Bool = true
    private var selectedAnnotationIndex: Int?
    private var selectionDragStart: NSPoint?
    private var selectionDragOriginalAnnotation: Annotation?
    private var selectionDragOriginalState: CanvasSnapshot?
    private var styleDragOriginalState: CanvasSnapshot?
    private var selectionDidMove = false
    private var selectionResizeHandle: Int?
    private var previewScale: CGFloat = 1
    private var zoomMode: ZoomMode = .fit
    private var lastContainerSize = NSSize(width: 980, height: 654)
    private let renderer: AnnotationRenderer
    private var annotationBoundsCache: [Int: NSRect] = [:]
    private var cachedPNG: (revision: UInt64, data: Data)?
    private var contentRevision: UInt64 = 0

    override var isFlipped: Bool { true }

    init(
        image: NSImage,
        initialAnnotations: [Annotation] = [],
        initialCropRect: NSRect? = nil
    ) {
        self.image = image
        self.annotations = initialAnnotations
        renderer = AnnotationRenderer(image: image)
        super.init(frame: NSRect(origin: .zero, size: image.size))
        self.cropRect = normalizedCropRect(initialCropRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor
        registerForDraggedTypes([.fileURL, .png, .tiff])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Screenshot markup canvas")
        setAccessibilityHelp("Use tool shortcuts to annotate. Select an annotation to move or delete it.")
        applyCanvasSize()
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        let cursor: NSCursor = switch tool {
        case .select: .openHand
        case .crop: .crosshair
        case .text: .iBeam
        default: .crosshair
        }
        addCursorRect(imageRect, cursor: cursor)
    }

    func updateCanvasSize(_ containerSize: NSSize) {
        guard containerSize != lastContainerSize else { return }
        settleEditing()
        lastContainerSize = containerSize
        applyCanvasSize()
    }

    func zoomIn(in containerSize: NSSize) {
        lastContainerSize = containerSize
        setZoomScale(previewScale * 1.25)
    }

    func zoomOut(in containerSize: NSSize) {
        lastContainerSize = containerSize
        setZoomScale(previewScale / 1.25)
    }

    func zoomActualSize(in containerSize: NSSize) {
        lastContainerSize = containerSize
        setZoomScale(1)
    }

    func zoomToFit(in containerSize: NSSize) {
        settleEditing()
        lastContainerSize = containerSize
        zoomMode = .fit
        applyCanvasSize()
    }

    override func magnify(with event: NSEvent) {
        let factor = max(0.5, min(2.0, 1 + event.magnification))
        setZoomScale(previewScale * factor)
    }

    private func setZoomScale(_ scale: CGFloat) {
        settleEditing()
        zoomMode = .fixed(min(6, max(0.1, scale)))
        applyCanvasSize()
    }

    private func applyCanvasSize() {
        let visibleSize = visibleSourceRect.size
        switch zoomMode {
        case .fit:
            previewScale = MarkupGeometry.previewScale(for: visibleSize, viewportSize: lastContainerSize)
        case let .fixed(scale):
            previewScale = scale
        }
        let size = NSSize(
            width: max(visibleSize.width * previewScale + 80, lastContainerSize.width),
            height: max(visibleSize.height * previewScale + 80, lastContainerSize.height)
        )
        setFrameSize(size)
        annotationBoundsCache.removeAll(keepingCapacity: true)
        onZoomChanged?(zoomPercentage)
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor
        }
        contentDidChange()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        dirtyRect.fill()

        let rect = imageRect
        let fullImageRect = NSRect(
            origin: annotationDisplayOffset,
            size: NSSize(
                width: image.size.width * displayScale,
                height: image.size.height * displayScale
            )
        )

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        image.draw(in: fullImageRect)

        let transform = imageTransform
        lastDrawnAnnotationCount = 0
        for index in annotations.indices where !annotations[index].isRedaction {
            drawAnnotation(at: index, dirtyRect: dirtyRect, transform: transform)
        }
        drawInProgress(transform: transform)
        // Redaction stays above source-based effects, including an in-progress blur.
        for index in annotations.indices where annotations[index].isRedaction {
            drawAnnotation(at: index, dirtyRect: dirtyRect, transform: transform)
        }
        NSGraphicsContext.restoreGraphicsState()

        if tool == .crop {
            drawCropOverlay(transform: transform)
        } else {
            drawSelectionOverlay(transform: transform)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEditingEnabled else { return }
        commitActiveText()
        window?.makeFirstResponder(self)
        let viewPoint = convert(event.locationInWindow, from: nil)

        if tool == .crop {
            beginCropInteraction(at: viewPoint)
            return
        }

        if tool == .select, let selected = selectedAnnotation,
           let handle = selected.resizeHandles.firstIndex(where: {
               let center = imageTransform($0)
               return hypot(center.x - viewPoint.x, center.y - viewPoint.y) <= 8
           }) {
            beginSelectionResize(handle: handle, at: viewPoint)
            return
        }
        guard let point = imagePoint(from: viewPoint) else { return }

        if event.clickCount >= 2, let index = annotationIndex(at: point), annotations[index].tool == .text {
            tool = .select
            setSelectedAnnotation(index)
            onToolShortcut?(.select)
            editSelectedText()
            return
        }

        if tool == .select {
            beginSelection(at: point)
            if event.clickCount >= 2 { editSelectedText() }
            return
        }

        if event.clickCount >= 2 || tool == .text {
            beginTextEditing(at: point)
            return
        }

        switch tool {
        case .pen, .highlighter:
            currentStrokePoints = [point]
        case .arrow, .rectangle, .ellipse, .redaction:
            currentShapeStart = point
            currentShapeEnd = point
        case .mosaic:
            currentShapeStart = point
            currentShapeEnd = point
        case .marker:
            append(.marker(number: nextMarkerNumber(), center: point, color: currentColor))
        case .check:
            append(.checkmark(center: point, color: currentColor))
        case .select, .crop, .text:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEditingEnabled else { return }
        let viewPoint = convert(event.locationInWindow, from: nil)
        let constrain = event.modifierFlags.contains(.shift)

        if tool == .crop {
            dragCrop(to: clampedImagePoint(from: viewPoint))
            return
        }

        if tool == .select, selectionResizeHandle != nil {
            resizeSelection(to: viewPoint, constrain: constrain)
            return
        }

        let point = clampedImagePoint(from: viewPoint)
        switch tool {
        case .pen, .highlighter:
            guard !currentStrokePoints.isEmpty else { return }
            let minimumDistance = max(0.75, currentWidth * 0.15)
            if let last = currentStrokePoints.last,
               hypot(point.x - last.x, point.y - last.y) < minimumDistance {
                return
            }
            let previous = currentStrokePoints.last ?? point
            currentStrokePoints.append(point)
            let width = currentWidth * (tool == .highlighter ? 2.8 : 1) * displayScale
            let changed = MarkupGeometry.normalizedRect(from: imageTransform(previous), to: imageTransform(point))
                .insetBy(dx: -width - 3, dy: -width - 3)
            setNeedsDisplay(changed)
        case .arrow, .rectangle, .ellipse, .mosaic, .redaction:
            guard let start = currentShapeStart else { return }
            let previous = inProgressAnnotation
            let targetPoint: NSPoint
            if constrain {
                switch tool {
                case .arrow:
                    targetPoint = MarkupGeometry.clampedPoint(
                        MarkupGeometry.snappedArrowEnd(from: start, to: point),
                        in: visibleSourceRect
                    )
                case .rectangle, .ellipse:
                    targetPoint = MarkupGeometry.clampedPoint(
                        MarkupGeometry.constrainedShapeEnd(from: start, to: point),
                        in: visibleSourceRect
                    )
                default:
                    targetPoint = point
                }
            } else {
                targetPoint = point
            }
            currentShapeEnd = targetPoint
            invalidate(previous)
            invalidate(inProgressAnnotation)
        case .select:
            moveSelection(to: point)
        case .crop, .marker, .check, .text:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isEditingEnabled else { return }
        if tool == .crop {
            finishCropDrag()
            return
        }
        if tool == .select {
            finishSelectionMove()
            return
        }
        finishDrawing()
    }

    private func finishDrawing() {
        guard !currentStrokePoints.isEmpty || currentShapeStart != nil else { return }
        defer {
            currentStrokePoints = []
            currentShapeStart = nil
            currentShapeEnd = nil
            needsDisplay = true
        }

        switch tool {
        case .pen:
            guard currentStrokePoints.count > 1 else { return }
            append(.stroke(points: currentStrokePoints, color: currentColor, width: currentWidth, alpha: 1))
        case .highlighter:
            guard currentStrokePoints.count > 1 else { return }
            append(.stroke(points: currentStrokePoints, color: currentColor, width: currentWidth * 2.8, alpha: 0.32))
        case .arrow:
            appendCurrentShape(.arrow)
        case .rectangle:
            appendCurrentShape(.rectangle)
        case .ellipse:
            appendCurrentShape(.ellipse)
        case .mosaic:
            appendCurrentMosaic()
        case .redaction:
            guard let start = currentShapeStart, let end = currentShapeEnd,
                  abs(end.x - start.x) >= 4, abs(end.y - start.y) >= 4 else { return }
            append(.redaction(start: start, end: end))
        case .select, .crop, .marker, .check, .text:
            break
        }
    }

    override func keyDown(with event: NSEvent) {
        guard isEditingEnabled else { return }
        let keyCode = Int(event.keyCode)
        switch keyCode {
        case 36, 76:
            if tool == .crop {
                applyCrop()
                return
            }
        case 51, 117:
            deleteSelectedAnnotation()
            return
        case 53:
            if activeTextField != nil {
                cancelActiveText()
            } else if tool == .crop {
                cancelCrop()
            } else if selectionDragOriginalState != nil {
                cancelSelectionGesture()
            } else if selectedAnnotationIndex != nil {
                setSelectedAnnotation(nil)
            } else {
                cancelInProgressAnnotation()
            }
            return
        case 123, 124, 125, 126:
            guard selectedAnnotationIndex != nil else { break }
            let distance: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let delta: NSSize = switch keyCode {
            case 123: NSSize(width: -distance, height: 0)
            case 124: NSSize(width: distance, height: 0)
            case 125: NSSize(width: 0, height: distance)
            default: NSSize(width: 0, height: -distance)
            }
            nudgeSelectedAnnotation(by: delta)
            return
        default:
            break
        }

        if let shortcutTool = MarkupTool.fromKeyEvent(event) {
            onToolShortcut?(shortcutTool)
            return
        }

        super.keyDown(with: event)
    }

    func undo() {
        guard isEditingEnabled else { return }
        settleEditing()
        guard let previous = undoStack.popLast() else { return }
        let oldCropRect = cropRect
        redoStack.append(currentSnapshot)
        annotations = previous.annotations
        cropRect = previous.cropRect
        contentDidChange()
        annotationBoundsCache.removeAll(keepingCapacity: true)
        setSelectedAnnotation(nil)
        if cropRect != oldCropRect {
            if tool == .crop {
                draftCropRect = cropRect ?? fullImageSourceRect
            }
            onCropChanged?(cropRect)
            applyCanvasSize()
        }
        notifyHistoryChanged()
        onDocumentChanged?()
        needsDisplay = true
    }

    func redo() {
        guard isEditingEnabled else { return }
        settleEditing()
        guard let next = redoStack.popLast() else { return }
        let oldCropRect = cropRect
        undoStack.append(currentSnapshot)
        annotations = next.annotations
        cropRect = next.cropRect
        contentDidChange()
        annotationBoundsCache.removeAll(keepingCapacity: true)
        setSelectedAnnotation(nil)
        if cropRect != oldCropRect {
            if tool == .crop {
                draftCropRect = cropRect ?? fullImageSourceRect
            }
            onCropChanged?(cropRect)
            applyCanvasSize()
        }
        notifyHistoryChanged()
        onDocumentChanged?()
        needsDisplay = true
    }

    func deleteSelectedAnnotation() {
        guard isEditingEnabled else { return }
        settleEditing()
        guard let selectedAnnotationIndex, annotations.indices.contains(selectedAnnotationIndex) else { return }
        recordStateForUndo()
        annotations.remove(at: selectedAnnotationIndex)
        contentDidChange()
        annotationBoundsCache.removeAll(keepingCapacity: true)
        setSelectedAnnotation(nil)
        onDocumentChanged?()
        needsDisplay = true
    }

    func duplicateSelectedAnnotation() {
        guard isEditingEnabled else { return }
        settleEditing()
        guard let selectedAnnotationIndex,
              annotations.indices.contains(selectedAnnotationIndex)
        else {
            return
        }
        let source = annotations[selectedAnnotationIndex]
        let delta = clampedTranslation(for: source, proposed: NSSize(width: 16, height: 16))
        let copy: Annotation
        if case let .marker(_, center, color) = source {
            let moved = NSPoint(x: center.x + delta.width, y: center.y + delta.height)
            copy = .marker(number: nextMarkerNumber(), center: moved, color: color)
        } else {
            copy = source.translated(by: delta)
        }
        recordStateForUndo()
        annotations.append(copy)
        contentDidChange()
        setSelectedAnnotation(annotations.count - 1)
        invalidate(copy)
        onDocumentChanged?()
    }

    func applyCrop() {
        guard isEditingEnabled, tool == .crop else { return }
        finishCropDrag()
        let nextCrop = normalizedCropRect(draftCropRect)
        if nextCrop != cropRect {
            recordStateForUndo()
            cropRect = nextCrop
            contentDidChange()
            annotationBoundsCache.removeAll(keepingCapacity: true)
            onCropChanged?(cropRect)
            onDocumentChanged?()
        }
        let target = previousNonCropTool == .crop ? .pen : previousNonCropTool
        tool = target
        onToolShortcut?(target)
    }

    func cancelCrop() {
        guard tool == .crop else { return }
        clearCropDragState()
        draftCropRect = nil
        let target = previousNonCropTool == .crop ? .pen : previousNonCropTool
        tool = target
        onToolShortcut?(target)
    }

    func resetCrop() {
        guard isEditingEnabled, cropRect != nil else { return }
        settleEditing()
        recordStateForUndo()
        cropRect = nil
        if tool == .crop {
            draftCropRect = fullImageSourceRect
        }
        contentDidChange()
        annotationBoundsCache.removeAll(keepingCapacity: true)
        onCropChanged?(nil)
        onDocumentChanged?()
        applyCanvasSize()
    }

    func renderedPNGData() -> Data? {
        settleEditing()
        if let cachedPNG, cachedPNG.revision == contentRevision { return cachedPNG.data }
        let revision = contentRevision
        var result: Data?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            result = renderer.renderedPNGData(annotations: annotations, cropRect: cropRect)
        }
        if let result, revision == contentRevision {
            cachedPNG = (revision, result)
        }
        return result
    }

    func renderedPNGDataAsync() async -> Data? {
        settleEditing()
        if let cachedPNG, cachedPNG.revision == contentRevision { return cachedPNG.data }
        let revision = contentRevision
        var snapshot: CGImage?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            snapshot = renderer.renderedCGImage(annotations: annotations, cropRect: cropRect)
        }
        guard let image = snapshot else { return nil }
        guard let data = await PNGEncoder.encode(image), !Task.isCancelled else { return nil }
        if revision == contentRevision { cachedPNG = (revision, data) }
        return data
    }

    func renderedCGImageForOCR() -> CGImage? {
        settleEditing()
        var snapshot: CGImage?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            snapshot = renderer.renderedCGImageForOCR(annotations: annotations, cropRect: cropRect)
        }
        return snapshot
    }

    private var fullImageSourceRect: NSRect {
        NSRect(origin: .zero, size: image.size)
    }

    private var visibleSourceRect: NSRect {
        if tool == .crop {
            return fullImageSourceRect
        }
        return cropRect ?? fullImageSourceRect
    }

    private var imageRect: NSRect {
        let visibleSize = visibleSourceRect.size
        let scale = max(0.1, previewScale)
        let size = NSSize(width: visibleSize.width * scale, height: visibleSize.height * scale)
        return NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private var annotationDisplayOffset: NSPoint {
        let rect = imageRect
        let visible = visibleSourceRect
        let scale = displayScale
        return NSPoint(
            x: rect.minX - visible.minX * scale,
            y: rect.minY - visible.minY * scale
        )
    }

    private var imageTransform: (NSPoint) -> NSPoint {
        let offset = annotationDisplayOffset
        let scale = displayScale
        return { point in
            NSPoint(x: offset.x + point.x * scale, y: offset.y + point.y * scale)
        }
    }

    private func imagePoint(from viewPoint: NSPoint) -> NSPoint? {
        let rect = imageRect
        guard rect.contains(viewPoint) else { return nil }
        return unclampedImagePoint(from: viewPoint)
    }

    private func unclampedImagePoint(from viewPoint: NSPoint) -> NSPoint {
        let rect = imageRect
        let visible = visibleSourceRect
        let scaleX = visible.width / max(rect.width, 1)
        let scaleY = visible.height / max(rect.height, 1)
        return NSPoint(
            x: visible.minX + (viewPoint.x - rect.minX) * scaleX,
            y: visible.minY + (viewPoint.y - rect.minY) * scaleY
        )
    }

    private func clampedImagePoint(from viewPoint: NSPoint) -> NSPoint {
        MarkupGeometry.clampedPoint(unclampedImagePoint(from: viewPoint), in: visibleSourceRect)
    }

    private func viewPoint(from imagePoint: NSPoint) -> NSPoint {
        imageTransform(imagePoint)
    }

    private func append(_ annotation: Annotation) {
        recordStateForUndo()
        annotations.append(annotation)
        contentDidChange()
        invalidate(annotation)
        onDocumentChanged?()
    }

    private var currentSnapshot: CanvasSnapshot {
        CanvasSnapshot(annotations: annotations, cropRect: cropRect)
    }

    private func contentDidChange() {
        contentRevision &+= 1
        cachedPNG = nil
    }

    private func settleEditing() {
        commitActiveText()
        if selectionDragOriginalState != nil { finishSelectionMove() }
        settleStyleDrag()
        finishCropDrag()
        finishDrawing()
    }

    private func settleStyleDrag() {
        guard let baseline = styleDragOriginalState else { return }
        styleDragOriginalState = nil
        if currentSnapshot != baseline {
            pushUndoState(baseline)
            onDocumentChanged?()
        }
    }

    private func screenBounds(of index: Int) -> NSRect {
        if let cached = annotationBoundsCache[index] { return cached }
        let rect = annotations[index].displayBounds(scale: displayScale, offset: annotationDisplayOffset)
        annotationBoundsCache[index] = rect
        return rect
    }

    private func drawAnnotation(at index: Int, dirtyRect: NSRect, transform: (NSPoint) -> NSPoint) {
        guard index != activeTextAnnotationIndex, screenBounds(of: index).intersects(dirtyRect) else { return }
        draw(annotations[index], transform: transform)
        lastDrawnAnnotationCount += 1
    }

    private func invalidate(_ annotation: Annotation?) {
        guard let annotation else { return }
        setNeedsDisplay(annotation.displayBounds(scale: displayScale, offset: annotationDisplayOffset).insetBy(dx: -10, dy: -10))
    }

    func previewSelectedStyle(
        color: NSColor,
        width: CGFloat,
        fontSize: CGFloat,
        textBackground: Bool? = nil
    ) {
        guard isEditingEnabled else { return }
        commitActiveText()
        if selectionDragOriginalState != nil { finishSelectionMove() }
        finishDrawing()
        guard let index = selectedAnnotationIndex, annotations.indices.contains(index) else { return }
        if styleDragOriginalState == nil {
            styleDragOriginalState = currentSnapshot
        }
        applyStyledUpdate(
            at: index,
            color: color,
            width: width,
            fontSize: fontSize,
            textBackground: textBackground,
            recordUndo: false
        )
    }

    func commitSelectedStyle(
        color: NSColor,
        width: CGFloat,
        fontSize: CGFloat,
        textBackground: Bool? = nil
    ) {
        guard isEditingEnabled else { return }
        commitActiveText()
        if selectionDragOriginalState != nil { finishSelectionMove() }
        finishDrawing()
        guard let index = selectedAnnotationIndex, annotations.indices.contains(index) else {
            styleDragOriginalState = nil
            return
        }
        let baseline = styleDragOriginalState ?? currentSnapshot
        applyStyledUpdate(
            at: index,
            color: color,
            width: width,
            fontSize: fontSize,
            textBackground: textBackground,
            recordUndo: false
        )
        styleDragOriginalState = nil
        if currentSnapshot != baseline {
            pushUndoState(baseline)
            onDocumentChanged?()
        }
        onSelectionChanged?(true)
    }

    func updateSelectedStyle(
        color: NSColor,
        width: CGFloat,
        fontSize: CGFloat,
        textBackground: Bool? = nil
    ) {
        guard isEditingEnabled else { return }
        settleEditing()
        guard let selected = selectedAnnotation else { return }
        replaceSelection(with: selected.styled(
            color: color,
            width: min(24, max(1, width)),
            fontSize: min(96, max(12, fontSize)),
            textBackground: textBackground
        ))
    }

    private func applyStyledUpdate(
        at index: Int,
        color: NSColor,
        width: CGFloat,
        fontSize: CGFloat,
        textBackground: Bool?,
        recordUndo: Bool
    ) {
        let old = annotations[index]
        let updated = old.styled(
            color: color,
            width: min(24, max(1, width)),
            fontSize: min(96, max(12, fontSize)),
            textBackground: textBackground
        )
        guard old != updated else { return }
        if recordUndo { recordStateForUndo() }
        annotations[index] = updated
        annotationBoundsCache[index] = nil
        contentDidChange()
        invalidate(old)
        invalidate(updated)
    }

    private func replaceSelection(with annotation: Annotation) {
        guard let index = selectedAnnotationIndex, let old = selectedAnnotation, old != annotation else { return }
        recordStateForUndo()
        annotations[index] = annotation
        annotationBoundsCache[index] = nil
        contentDidChange()
        invalidate(old)
        invalidate(annotation)
        onSelectionChanged?(true)
        onDocumentChanged?()
    }

    private func beginSelection(at point: NSPoint) {
        let hitIndex = annotationIndex(at: point)
        setSelectedAnnotation(hitIndex)
        guard let hitIndex else { return }
        selectionDragStart = point
        selectionDragOriginalAnnotation = annotations[hitIndex]
        selectionDragOriginalState = currentSnapshot
        selectionDidMove = false
        selectionResizeHandle = nil
    }

    private func annotationIndex(at point: NSPoint) -> Int? {
        let tolerance = 8 / max(previewScale, 0.1)
        let ordered = annotations.indices.filter { !annotations[$0].isRedaction }
            + annotations.indices.filter { annotations[$0].isRedaction }
        return ordered.reversed().first {
            annotations[$0].hitTest(point, tolerance: tolerance)
        }
    }

    private func beginSelectionResize(handle: Int, at point: NSPoint) {
        selectionResizeHandle = handle
        selectionDragStart = point
        selectionDragOriginalAnnotation = selectedAnnotation
        selectionDragOriginalState = currentSnapshot
        selectionDidMove = false
    }

    private func resizeSelection(to viewPoint: NSPoint, constrain: Bool) {
        guard let handle = selectionResizeHandle, let original = selectionDragOriginalAnnotation,
              let index = selectedAnnotationIndex else { return }
        let point = clampedImagePoint(from: viewPoint)
        let resized = original.resized(handle: handle, to: point, constrain: constrain)
        invalidate(annotations[index])
        annotations[index] = resized
        annotationBoundsCache[index] = nil
        contentDidChange()
        invalidate(resized)
        selectionDidMove = resized != original
    }

    private func moveSelection(to point: NSPoint) {
        guard let selectedAnnotationIndex,
              annotations.indices.contains(selectedAnnotationIndex),
              let dragStart = selectionDragStart,
              let original = selectionDragOriginalAnnotation
        else {
            return
        }

        let proposed = NSSize(width: point.x - dragStart.x, height: point.y - dragStart.y)
        let delta = clampedTranslation(for: original, proposed: proposed)
        invalidate(annotations[selectedAnnotationIndex])
        annotations[selectedAnnotationIndex] = original.translated(by: delta)
        annotationBoundsCache[selectedAnnotationIndex] = nil
        contentDidChange()
        invalidate(annotations[selectedAnnotationIndex])
        selectionDidMove = abs(delta.width) > 0.01 || abs(delta.height) > 0.01
        NSCursor.closedHand.set()
    }

    private func finishSelectionMove() {
        let didMove = selectionDidMove
        if didMove, let originalState = selectionDragOriginalState {
            pushUndoState(originalState)
        }
        selectionDragStart = nil
        selectionDragOriginalAnnotation = nil
        selectionDragOriginalState = nil
        selectionDidMove = false
        selectionResizeHandle = nil
        window?.invalidateCursorRects(for: self)
        invalidate(selectedAnnotation)
        if didMove {
            onDocumentChanged?()
        }
    }

    private func cancelSelectionGesture() {
        if let originalState = selectionDragOriginalState {
            annotations = originalState.annotations
            cropRect = originalState.cropRect
            annotationBoundsCache.removeAll(keepingCapacity: true)
            contentDidChange()
        }
        selectionDidMove = false
        finishSelectionMove()
        needsDisplay = true
    }

    private func nudgeSelectedAnnotation(by proposed: NSSize) {
        settleEditing()
        guard let selectedAnnotationIndex,
              annotations.indices.contains(selectedAnnotationIndex)
        else {
            return
        }
        let original = annotations[selectedAnnotationIndex]
        let delta = clampedTranslation(for: original, proposed: proposed)
        guard abs(delta.width) > 0.01 || abs(delta.height) > 0.01 else { return }
        recordStateForUndo()
        annotations[selectedAnnotationIndex] = original.translated(by: delta)
        annotationBoundsCache[selectedAnnotationIndex] = nil
        contentDidChange()
        invalidate(original)
        invalidate(annotations[selectedAnnotationIndex])
        onDocumentChanged?()
    }

    private func clampedTranslation(for annotation: Annotation, proposed: NSSize) -> NSSize {
        let bounds = annotation.bounds
        let limitRect = visibleSourceRect
        return NSSize(
            width: MarkupGeometry.clampedTranslationDelta(
                minimum: bounds.minX - limitRect.minX,
                maximum: bounds.maxX - limitRect.minX,
                limit: limitRect.width,
                proposed: proposed.width
            ),
            height: MarkupGeometry.clampedTranslationDelta(
                minimum: bounds.minY - limitRect.minY,
                maximum: bounds.maxY - limitRect.minY,
                limit: limitRect.height,
                proposed: proposed.height
            )
        )
    }

    private func setSelectedAnnotation(_ index: Int?) {
        guard selectedAnnotationIndex != index else { return }
        invalidate(selectedAnnotation)
        selectedAnnotationIndex = index
        invalidate(selectedAnnotation)
        onSelectionChanged?(index != nil)
    }

    private func recordStateForUndo() {
        pushUndoState(currentSnapshot)
    }

    private func pushUndoState(_ state: CanvasSnapshot) {
        undoStack.append(state)
        if undoStack.count > 100 {
            undoStack.removeFirst(undoStack.count - 100)
        }
        redoStack.removeAll()
        notifyHistoryChanged()
    }

    private func notifyHistoryChanged() {
        onHistoryChanged?(!undoStack.isEmpty, !redoStack.isEmpty)
    }

    private func cancelInProgressAnnotation() {
        currentStrokePoints.removeAll()
        currentShapeStart = nil
        currentShapeEnd = nil
        needsDisplay = true
    }

    private func nextMarkerNumber() -> Int {
        let maxNumber = annotations.compactMap { annotation -> Int? in
            if case let .marker(number, _, _) = annotation {
                return number
            }
            return nil
        }.max() ?? 0
        return maxNumber + 1
    }

    private func appendCurrentShape(_ kind: ShapeKind) {
        guard let start = currentShapeStart,
              let end = currentShapeEnd,
              hypot(end.x - start.x, end.y - start.y) >= 4
        else {
            return
        }
        append(.shape(kind: kind, start: start, end: end, color: currentColor, width: currentWidth))
    }

    private func appendCurrentMosaic() {
        guard let start = currentShapeStart,
              let end = currentShapeEnd,
              abs(end.x - start.x) >= 8,
              abs(end.y - start.y) >= 8
        else {
            return
        }
        append(.mosaic(start: start, end: end, strength: currentWidth))
    }

    // MARK: - Crop interactions

    private func normalizedCropRect(_ candidate: NSRect?) -> NSRect? {
        guard let candidate,
              let clamped = MarkupGeometry.clampedCropRect(candidate, within: fullImageSourceRect)
        else {
            return nil
        }
        if abs(clamped.minX) < 1,
           abs(clamped.minY) < 1,
           abs(clamped.width - image.size.width) < 1,
           abs(clamped.height - image.size.height) < 1 {
            return nil
        }
        return clamped
    }

    private func cropHandles(for rect: NSRect) -> [NSPoint] {
        [
            NSPoint(x: rect.minX, y: rect.minY),
            NSPoint(x: rect.midX, y: rect.minY),
            NSPoint(x: rect.maxX, y: rect.minY),
            NSPoint(x: rect.maxX, y: rect.midY),
            NSPoint(x: rect.maxX, y: rect.maxY),
            NSPoint(x: rect.midX, y: rect.maxY),
            NSPoint(x: rect.minX, y: rect.maxY),
            NSPoint(x: rect.minX, y: rect.midY)
        ]
    }

    private func beginCropInteraction(at viewPoint: NSPoint) {
        let current = draftCropRect ?? cropRect ?? fullImageSourceRect
        if let handle = cropHandles(for: current).firstIndex(where: {
            let center = imageTransform($0)
            return hypot(center.x - viewPoint.x, center.y - viewPoint.y) <= 9
        }) {
            cropResizeHandle = handle
            cropDragOriginalRect = current
            cropDragStart = nil
            cropIsMoving = false
            return
        }

        guard let point = imagePoint(from: viewPoint) else { return }
        if current.contains(point), current != fullImageSourceRect {
            cropIsMoving = true
            cropDragStart = point
            cropDragOriginalRect = current
            cropResizeHandle = nil
        } else {
            cropIsMoving = false
            cropDragStart = point
            cropDragOriginalRect = nil
            cropResizeHandle = nil
            draftCropRect = NSRect(origin: point, size: .zero)
            needsDisplay = true
        }
    }

    private func dragCrop(to point: NSPoint) {
        if let handle = cropResizeHandle, let original = cropDragOriginalRect {
            var left = original.minX
            var right = original.maxX
            var top = original.minY
            var bottom = original.maxY
            let minSize: CGFloat = 8
            switch handle {
            case 0:
                left = min(point.x, right - minSize)
                top = min(point.y, bottom - minSize)
            case 1:
                top = min(point.y, bottom - minSize)
            case 2:
                right = max(point.x, left + minSize)
                top = min(point.y, bottom - minSize)
            case 3:
                right = max(point.x, left + minSize)
            case 4:
                right = max(point.x, left + minSize)
                bottom = max(point.y, top + minSize)
            case 5:
                bottom = max(point.y, top + minSize)
            case 6:
                left = min(point.x, right - minSize)
                bottom = max(point.y, top + minSize)
            case 7:
                left = min(point.x, right - minSize)
            default:
                break
            }
            if let clamped = MarkupGeometry.clampedCropRect(
                NSRect(x: left, y: top, width: right - left, height: bottom - top),
                within: fullImageSourceRect
            ) {
                draftCropRect = clamped
                needsDisplay = true
            }
            return
        }

        if cropIsMoving, let start = cropDragStart, let original = cropDragOriginalRect {
            let proposedX = point.x - start.x
            let proposedY = point.y - start.y
            let dx = MarkupGeometry.clampedTranslationDelta(
                minimum: original.minX,
                maximum: original.maxX,
                limit: image.size.width,
                proposed: proposedX
            )
            let dy = MarkupGeometry.clampedTranslationDelta(
                minimum: original.minY,
                maximum: original.maxY,
                limit: image.size.height,
                proposed: proposedY
            )
            draftCropRect = original.offsetBy(dx: dx, dy: dy)
            needsDisplay = true
            return
        }

        if let start = cropDragStart {
            draftCropRect = MarkupGeometry.normalizedRect(from: start, to: point)
                .intersection(fullImageSourceRect)
            needsDisplay = true
        }
    }

    private func finishCropDrag() {
        defer { clearCropDragState() }
        guard tool == .crop else { return }
        if let draft = draftCropRect,
           MarkupGeometry.clampedCropRect(draft, within: fullImageSourceRect) == nil {
            draftCropRect = cropDragOriginalRect ?? cropRect ?? fullImageSourceRect
            needsDisplay = true
        }
    }

    private func clearCropDragState() {
        cropDragStart = nil
        cropDragOriginalRect = nil
        cropResizeHandle = nil
        cropIsMoving = false
    }

    private func drawCropOverlay(transform: (NSPoint) -> NSPoint) {
        let activeCrop = draftCropRect ?? cropRect ?? fullImageSourceRect
        guard activeCrop.width >= 1, activeCrop.height >= 1 else { return }

        let fullScreen = NSRect(
            origin: transform(.zero),
            size: NSSize(width: image.size.width * displayScale, height: image.size.height * displayScale)
        )
        let cropScreen = MarkupGeometry.normalizedRect(
            from: transform(activeCrop.origin),
            to: transform(NSPoint(x: activeCrop.maxX, y: activeCrop.maxY))
        )

        let dim = NSBezierPath(rect: fullScreen)
        dim.append(NSBezierPath(rect: cropScreen))
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.46).setFill()
        dim.fill()

        NSColor.white.withAlphaComponent(0.32).setStroke()
        let grid = NSBezierPath()
        grid.lineWidth = 1
        for step in [1.0 / 3.0, 2.0 / 3.0] {
            let x = cropScreen.minX + cropScreen.width * step
            grid.move(to: NSPoint(x: x, y: cropScreen.minY))
            grid.line(to: NSPoint(x: x, y: cropScreen.maxY))
            let y = cropScreen.minY + cropScreen.height * step
            grid.move(to: NSPoint(x: cropScreen.minX, y: y))
            grid.line(to: NSPoint(x: cropScreen.maxX, y: y))
        }
        grid.stroke()

        let border = NSBezierPath(rect: cropScreen)
        border.lineWidth = 2
        NSColor.white.setStroke()
        border.stroke()

        for point in cropHandles(for: activeCrop) {
            let center = transform(point)
            let handle = NSBezierPath(
                roundedRect: NSRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9),
                xRadius: 2,
                yRadius: 2
            )
            NSColor.white.setFill()
            handle.fill()
            NSColor.controlAccentColor.setStroke()
            handle.lineWidth = 1.5
            handle.stroke()
        }

        let dims = renderer.pixelDimensions(for: activeCrop)
        let badgeText = "\(dims.width) × \(dims.height) px"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let textSize = badgeText.size(withAttributes: attributes)
        let badgeOriginY = cropScreen.maxY + 8 + textSize.height + 8 <= bounds.maxY
            ? cropScreen.maxY + 8
            : max(cropScreen.minY + 8, cropScreen.maxY - textSize.height - 14)
        let badgeRect = NSRect(
            x: max(8, min(bounds.maxX - textSize.width - 24, cropScreen.minX)),
            y: badgeOriginY,
            width: textSize.width + 16,
            height: textSize.height + 8
        )
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 6, yRadius: 6).fill()
        badgeText.draw(in: badgeRect.insetBy(dx: 8, dy: 4), withAttributes: attributes)
    }

    // MARK: - Text editing

    func editSelectedText() {
        guard isEditingEnabled, let index = selectedAnnotationIndex,
              case let .text(text, origin, color, size, background) = annotations[index] else { return }
        beginTextEditing(
            at: origin,
            text: text,
            color: color,
            fontSize: size,
            background: background,
            annotationIndex: index
        )
    }

    private func beginTextEditing(
        at point: NSPoint,
        text: String = "",
        color: NSColor? = nil,
        fontSize: CGFloat? = nil,
        background: Bool? = nil,
        annotationIndex: Int? = nil
    ) {
        commitActiveText()
        selectionDidMove = false
        finishSelectionMove()
        activeTextColor = color ?? currentColor
        activeTextFontSize = fontSize ?? currentFontSize
        activeTextBackground = background ?? currentTextBackground
        activeTextAnnotationIndex = annotationIndex
        activeTextOriginal = annotationIndex.map { annotations[$0] }
        invalidate(activeTextOriginal)

        let viewPoint = viewPoint(from: point)
        let font = NSFont.systemFont(ofSize: activeTextFontSize * displayScale, weight: .semibold)
        let fieldHeight = max(activeTextFontSize * displayScale + 14, 38)
        let availableWidth = max(140, bounds.maxX - 12 - viewPoint.x)
        let measuredWidth = text.isEmpty ? 0 : text.size(withAttributes: [.font: font]).width + 36
        let initialWidth = min(availableWidth, max(160, measuredWidth))
        let clampedX = min(max(8, viewPoint.x), max(8, bounds.maxX - initialWidth - 8))
        let clampedY = min(max(8, viewPoint.y), max(8, bounds.maxY - fieldHeight - 8))

        let field = NSTextField(frame: NSRect(x: clampedX, y: clampedY, width: initialWidth, height: fieldHeight))
        field.stringValue = text
        field.placeholderString = "Text"
        field.font = font
        field.textColor = activeTextColor
        field.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.92)
        field.isBordered = true
        field.delegate = self
        field.target = self
        field.action = #selector(commitActiveText)
        addSubview(field)
        activeTextField = field
        activeTextOrigin = point
        window?.makeFirstResponder(field)
        if let editor = field.currentEditor() as? NSTextView {
            editor.allowsUndo = true
            editor.breakUndoCoalescing()
        }
    }

    private func cancelActiveText() {
        let field = activeTextField
        invalidate(activeTextOriginal)
        activeTextField = nil
        activeTextOrigin = nil
        activeTextAnnotationIndex = nil
        activeTextOriginal = nil
        field?.delegate = nil
        field?.removeFromSuperview()
        window?.makeFirstResponder(self)
    }

    @objc private func commitActiveText() {
        guard let field = activeTextField,
              let origin = activeTextOrigin
        else {
            return
        }

        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let index = activeTextAnnotationIndex
        let original = activeTextOriginal
        let background = activeTextBackground
        let updated = Annotation.text(
            text,
            origin: origin,
            color: activeTextColor,
            fontSize: activeTextFontSize,
            background: background
        )
        cancelActiveText()
        if let index, annotations.indices.contains(index), let original {
            guard updated != original else { return }
            recordStateForUndo()
            if text.isEmpty {
                annotations.remove(at: index)
                annotationBoundsCache.removeAll(keepingCapacity: true)
                setSelectedAnnotation(nil)
            } else {
                annotations[index] = updated
                annotationBoundsCache[index] = nil
                invalidate(updated)
                onSelectionChanged?(selectedAnnotationIndex != nil)
            }
            contentDidChange()
            onDocumentChanged?()
        } else if !text.isEmpty {
            append(updated)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = activeTextField else { return }
        let font = field.font ?? NSFont.systemFont(ofSize: activeTextFontSize * displayScale, weight: .semibold)
        let measured = field.stringValue.size(withAttributes: [.font: font]).width + 36
        let maxAllowed = max(160, bounds.maxX - field.frame.minX - 12)
        let newWidth = min(maxAllowed, max(160, measured))
        if abs(field.frame.width - newWidth) > 2 {
            var frame = field.frame
            frame.size.width = newWidth
            field.frame = frame
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitActiveText()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelActiveText()
            return true
        }
        return false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isEditingEnabled,
              sender.draggingPasteboard.availableType(from: [.fileURL, .png, .tiff]) != nil else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isEditingEnabled, let onImageDropped,
              let image = ImageImport.image(from: sender.draggingPasteboard) else { return false }
        onImageDropped(image)
        return true
    }

    private var inProgressAnnotation: Annotation? {
        switch tool {
        case .pen:
            return .stroke(points: currentStrokePoints, color: currentColor, width: currentWidth, alpha: 1)
        case .highlighter:
            return .stroke(points: currentStrokePoints, color: currentColor, width: currentWidth * 2.8, alpha: 0.32)
        case .arrow, .rectangle, .ellipse, .mosaic, .redaction:
            guard let start = currentShapeStart, let end = currentShapeEnd else { return nil }
            switch tool {
            case .mosaic: return .mosaic(start: start, end: end, strength: currentWidth)
            case .redaction: return .redaction(start: start, end: end)
            default:
                let kind: ShapeKind = tool == .arrow ? .arrow : (tool == .rectangle ? .rectangle : .ellipse)
                return .shape(kind: kind, start: start, end: end, color: currentColor, width: currentWidth)
            }
        default: return nil
        }
    }

    private func drawInProgress(transform: (NSPoint) -> NSPoint) {
        if let annotation = inProgressAnnotation { draw(annotation, transform: transform) }
    }

    private func drawSelectionOverlay(transform: (NSPoint) -> NSPoint) {
        guard let selectedAnnotationIndex,
              annotations.indices.contains(selectedAnnotationIndex)
        else {
            return
        }

        let annotation = annotations[selectedAnnotationIndex]
        let rect = screenBounds(of: selectedAnnotationIndex).insetBy(dx: -4, dy: -4)

        let outline = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        outline.lineWidth = 3
        NSColor.white.withAlphaComponent(0.92).setStroke()
        outline.stroke()

        outline.lineWidth = 1.5
        outline.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        outline.stroke()
        for point in annotation.resizeHandles {
            let center = transform(point)
            let handle = NSBezierPath(roundedRect: NSRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8),
                                      xRadius: 2, yRadius: 2)
            NSColor.white.setFill()
            handle.fill()
            NSColor.controlAccentColor.setStroke()
            handle.lineWidth = 1.5
            handle.stroke()
        }
    }

    private func draw(_ annotation: Annotation, transform: (NSPoint) -> NSPoint) {
        renderer.draw(annotation, scale: displayScale, transform: transform)
    }

    private var displayScale: CGFloat {
        let rect = imageRect
        return rect.width / max(visibleSourceRect.width, 1)
    }
}
