@preconcurrency import AppKit
import ScreenshotQuickMarkupCore

enum CaptureMode {
    case area
    case window
}

@MainActor
final class CaptureOverlayWindowController: NSWindowController {
    var onCapture: ((NSImage) -> Void)?
    var onCancel: (() -> Void)?

    private let screenshot: CapturedScreenshot
    private let overlayView: CaptureOverlayView
    private var isFinishing = false

    init(screenshot: CapturedScreenshot, initialMode: CaptureMode = .area) {
        self.screenshot = screenshot
        overlayView = CaptureOverlayView(
            frame: NSRect(origin: .zero, size: screenshot.screenFrame.size),
            windows: screenshot.windows,
            initialMode: initialMode
        )

        let window = CaptureOverlayWindow(
            contentRect: screenshot.screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = overlayView
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true

        super.init(window: window)

        overlayView.onCancel = { [weak self] in
            self?.cancel()
        }
        overlayView.onComplete = { [weak self] selection in
            self?.complete(selection: selection)
        }
        overlayView.onCompleteWindow = { [weak self] windowInfo in
            self?.completeWindow(windowInfo)
        }
    }

    required init?(coder: NSCoder) {
        nil
    }

    func show() {
        log("Capture overlay shown.")
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        window?.makeFirstResponder(overlayView)
    }

    private func cancel() {
        guard !isFinishing else { return }
        log("Capture cancelled.")
        finishOverlay()
        onCancel?()
    }

    private func complete(selection: NSRect?) {
        guard !isFinishing else { return }
        if let selection {
            log("Capture selection: \(Int(selection.width))x\(Int(selection.height)).")
        } else {
            log("Capture full screen selected.")
        }
        guard let image = ScreenCapture.image(from: screenshot, selection: selection) else {
            log("Failed to crop selected screenshot.")
            cancel()
            return
        }
        finishOverlay()
        onCapture?(image)
    }

    private func completeWindow(_ info: CaptureWindowInfo) {
        guard !isFinishing else { return }
        log("Capture window selected: \(info.displayLabel) (\(Int(info.overlayFrame.width))x\(Int(info.overlayFrame.height))).")
        finishOverlay()
        let screenshot = self.screenshot
        Task { @MainActor [weak self] in
            if let image = await ScreenCapture.captureWindow(info, from: screenshot) {
                self?.onCapture?(image)
            } else {
                log("Failed to capture selected window.")
                self?.onCancel?()
            }
        }
    }

    private func finishOverlay() {
        isFinishing = true
        overlayView.onCancel = nil
        overlayView.onComplete = nil
        overlayView.onCompleteWindow = nil
        window?.ignoresMouseEvents = true
        window?.orderOut(nil)
        window?.contentView = nil
        close()
    }
}

private final class CaptureOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class CaptureOverlayView: NSView {
    var onComplete: ((NSRect?) -> Void)?
    var onCompleteWindow: ((CaptureWindowInfo) -> Void)?
    var onCancel: (() -> Void)?

    private let windows: [CaptureWindowInfo]
    private var mode: CaptureMode
    private var dragStart: NSPoint?
    private var selectionRect: NSRect?
    private var hoveredWindow: CaptureWindowInfo?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { false }

    init(frame frameRect: NSRect, windows: [CaptureWindowInfo], initialMode: CaptureMode) {
        self.windows = windows
        self.mode = initialMode
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Screen capture area selector")
        setAccessibilityHelp("Drag to capture an area, press Space to switch to window capture, Return for the display under the pointer, or Escape to cancel.")
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: mode == .area ? .crosshair : .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        if mode == .window {
            updateHoveredWindowFromCurrentPointer()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        switch mode {
        case .area:
            if let selectionRect {
                drawCutoutDimming(around: selectionRect, radius: 5)
                drawSelection(selectionRect)
            } else {
                NSColor.black.withAlphaComponent(0.34).setFill()
                bounds.fill()
            }
        case .window:
            if let hoveredWindow {
                drawCutoutDimming(around: hoveredWindow.overlayFrame, radius: 7)
                drawWindowHighlight(hoveredWindow)
            } else {
                NSColor.black.withAlphaComponent(0.34).setFill()
                bounds.fill()
            }
        }

        drawHint()
    }

    override func mouseMoved(with event: NSEvent) {
        guard mode == .window else { return }
        let point = convert(event.locationInWindow, from: nil)
        let match = topWindow(at: point)
        if match?.windowID != hoveredWindow?.windowID {
            hoveredWindow = match
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if mode == .window {
            if let match = topWindow(at: point) ?? hoveredWindow {
                onCompleteWindow?(match)
            }
            return
        }
        dragStart = point
        selectionRect = NSRect(origin: point, size: .zero)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode == .area, let dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)
        selectionRect = MarkupGeometry.normalizedRect(from: dragStart, to: current).intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard mode == .area else { return }
        guard let selectionRect, selectionRect.width >= 4, selectionRect.height >= 4 else {
            dragStart = nil
            self.selectionRect = nil
            needsDisplay = true
            return
        }
        onComplete?(selectionRect)
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53:
            onCancel?()
        case 36, 76:
            onComplete?(nil)
        case 49:
            toggleCaptureMode()
        default:
            super.keyDown(with: event)
        }
    }

    private func toggleCaptureMode() {
        mode = (mode == .area) ? .window : .area
        dragStart = nil
        selectionRect = nil
        if mode == .window {
            updateHoveredWindowFromCurrentPointer()
        } else {
            hoveredWindow = nil
        }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func updateHoveredWindowFromCurrentPointer() {
        guard let window else { return }
        let screenPoint = NSEvent.mouseLocation
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let viewPoint = convert(windowPoint, from: nil)
        hoveredWindow = topWindow(at: viewPoint)
    }

    private func topWindow(at point: NSPoint) -> CaptureWindowInfo? {
        windows.first { $0.overlayFrame.contains(point) }
    }

    private func drawCutoutDimming(around rect: NSRect, radius: CGFloat) {
        let dimPath = NSBezierPath(rect: bounds)
        dimPath.append(NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius))
        dimPath.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.44).setFill()
        dimPath.fill()
    }

    private func drawHint() {
        let text = mode == .area
            ? "Drag to capture   Space for Window   Return for Display   Esc cancels"
            : "Click a window   Space for Area   Return for Display   Esc cancels"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = text.size(withAttributes: attributes)
        let pill = NSRect(
            x: bounds.midX - (size.width + 34) / 2,
            y: bounds.maxY - 74,
            width: size.width + 34,
            height: 34
        )
        NSColor.black.withAlphaComponent(0.54).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 17, yRadius: 17).fill()
        NSColor.white.withAlphaComponent(0.16).setStroke()
        NSBezierPath(roundedRect: pill.insetBy(dx: 0.5, dy: 0.5), xRadius: 17, yRadius: 17).stroke()

        let rect = NSRect(
            x: bounds.midX - size.width / 2,
            y: pill.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        text.draw(in: rect, withAttributes: attributes)
    }

    private func drawSelection(_ rect: NSRect) {
        NSColor.white.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()

        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        NSColor.white.withAlphaComponent(0.95).setStroke()
        border.lineWidth = 1.5
        border.stroke()

        let accent = NSBezierPath(roundedRect: rect.insetBy(dx: 2.5, dy: 2.5), xRadius: 4, yRadius: 4)
        NSColor.systemBlue.setStroke()
        accent.lineWidth = 2
        accent.stroke()

        drawBadge(
            text: "\(Int(rect.width)) × \(Int(rect.height))",
            anchoredTo: rect
        )
    }

    private func drawWindowHighlight(_ info: CaptureWindowInfo) {
        let rect = info.overlayFrame
        NSColor.systemBlue.withAlphaComponent(0.10).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()

        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        NSColor.white.withAlphaComponent(0.95).setStroke()
        border.lineWidth = 1.5
        border.stroke()

        let accent = NSBezierPath(roundedRect: rect.insetBy(dx: 2.5, dy: 2.5), xRadius: 6, yRadius: 6)
        NSColor.systemBlue.setStroke()
        accent.lineWidth = 2.5
        accent.stroke()

        drawBadge(
            text: "\(info.displayLabel)  ·  \(Int(rect.width)) × \(Int(rect.height))",
            anchoredTo: rect
        )
    }

    private func drawBadge(text: String, anchoredTo rect: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = text.size(withAttributes: attributes)
        var badge = NSRect(
            x: rect.minX,
            y: rect.minY - size.height - 18,
            width: size.width + 18,
            height: size.height + 10
        )
        if badge.minY < bounds.minY + 12 {
            badge.origin.y = min(bounds.maxY - badge.height - 12, rect.maxY + 8)
        }
        if badge.minY < bounds.minY + 12 {
            badge.origin.y = bounds.minY + 12
        }
        if badge.maxX > bounds.maxX - 12 {
            badge.origin.x = max(bounds.minX + 12, bounds.maxX - badge.width - 12)
        }

        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 7, yRadius: 7).fill()
        text.draw(
            in: badge.insetBy(dx: 9, dy: 5),
            withAttributes: attributes
        )
    }
}
