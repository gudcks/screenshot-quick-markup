@preconcurrency import AppKit
import ScreenshotQuickMarkupCore

final class ImageEditorWindowController: NSWindowController, NSWindowDelegate {
    let sessionID: UUID
    var onClose: (() -> Void)?
    var onOpenImage: ((NSImage) -> Void)?
    var onDocumentChanged: ((UUID, NSImage, [Annotation], NSRect?) -> Void)?

    var image: NSImage { editorViewController.image }
    var currentAnnotations: [Annotation] { editorViewController.currentAnnotations }
    var currentCropRect: NSRect? { editorViewController.currentCropRect }

    private let editorViewController: ImageEditorViewController
    private let captureTime: String
    private var exportTask: Task<Void, Never>?
    private(set) var isRecognizingText = false
    private var isClosed = false

    private enum ExportAction {
        case copy(close: Bool)
        case save(URL)
    }
    private static let titleTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    init(
        image: NSImage,
        sessionID: UUID = UUID(),
        initialAnnotations: [Annotation] = [],
        initialCropRect: NSRect? = nil
    ) {
        self.sessionID = sessionID
        self.captureTime = Self.titleTimeFormatter.string(from: Date())
        editorViewController = ImageEditorViewController(
            image: image,
            initialAnnotations: initialAnnotations,
            initialCropRect: initialCropRect
        )
        let windowSize = editorWindowSize(for: initialCropRect?.size ?? image.size)
        let window = EditorWindow(
            contentRect: NSRect(origin: .zero, size: windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 900, height: 620)
        window.level = .normal
        window.tabbingIdentifier = "ScreenshotQuickMarkup.Editor"
        window.tabbingMode = .preferred
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.center()
        window.contentViewController = editorViewController
        super.init(window: window)
        updateWindowTitle(cropRect: initialCropRect)

        window.delegate = self
        window.onCommandSave = { [weak self] in self?.saveImage() }
        window.onCommandCopy = { [weak self] in self?.startExport(.copy(close: false)) }
        window.onDone = { [weak self] in self?.startExport(.copy(close: true)) }
        window.onCopyText = { [weak self] in self?.copyText() }
        window.onCommandOpen = { [weak self] in
            guard let image = ImageImport.chooseImage() else { return }
            self?.onOpenImage?(image)
        }
        window.onUndo = { [weak self] in self?.editorViewController.undo() }
        window.onRedo = { [weak self] in self?.editorViewController.redo() }
        window.onDuplicate = { [weak self] in self?.editorViewController.duplicateSelection() }
        window.onZoomIn = { [weak self] in self?.editorViewController.zoomIn() }
        window.onZoomOut = { [weak self] in self?.editorViewController.zoomOut() }
        window.onZoomActual = { [weak self] in self?.editorViewController.zoomActualSize() }
        window.onZoomFit = { [weak self] in self?.editorViewController.zoomToFit() }
        window.onToolShortcut = { [weak self] tool in
            self?.editorViewController.activateTool(tool)
        }

        editorViewController.onCopy = { [weak self] in
            self?.startExport(.copy(close: false))
        }
        editorViewController.onOpenImage = { [weak self] image in self?.onOpenImage?(image) }
        editorViewController.onSave = { [weak self] in self?.saveImage() }
        editorViewController.onDone = { [weak self] in
            self?.startExport(.copy(close: true))
        }
        editorViewController.onCopyText = { [weak self] in
            self?.copyText()
        }
        editorViewController.onCropChanged = { [weak self] cropRect in
            self?.updateWindowTitle(cropRect: cropRect)
        }
        editorViewController.onDocumentChanged = { [weak self] in
            guard let self else { return }
            self.onDocumentChanged?(
                self.sessionID,
                self.image,
                self.currentAnnotations,
                self.currentCropRect
            )
        }
    }

    required init?(coder: NSCoder) {
        nil
    }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        focusCanvas()
    }

    func focusCanvas() {
        editorViewController.focusCanvas()
    }

    func windowWillClose(_ notification: Notification) {
        isClosed = true
        exportTask?.cancel()
        onClose?()
    }

    private func updateWindowTitle(cropRect: NSRect?) {
        let size = cropRect?.size ?? image.size
        let suffix = cropRect != nil ? " (Cropped)" : ""
        window?.title = "Screenshot · \(captureTime) · \(Int(size.width.rounded())) × \(Int(size.height.rounded()))\(suffix)"
    }

    @discardableResult
    private func copyImageToClipboard(_ data: Data) -> Bool {
        let item = NSPasteboardItem()
        guard item.setData(data, forType: .png) else {
            editorViewController.showStatus("Couldn’t prepare image for copying", isError: true)
            return false
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            editorViewController.showStatus("Couldn’t copy image", isError: true)
            return false
        }
        NSSound(named: "Pop")?.play()
        editorViewController.showStatus("Copied to clipboard")
        log("Copied edited screenshot to clipboard.")
        return true
    }

    private func copyText() {
        guard exportTask == nil, !isRecognizingText, !isClosed else { return }
        guard let cgImage = editorViewController.renderedCGImageForOCR() else {
            editorViewController.showStatus("Couldn’t prepare image for OCR", isError: true)
            return
        }

        isRecognizingText = true
        editorViewController.setRecognizingText(true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isRecognizingText = false
                self.editorViewController.setRecognizingText(false)
            }
            do {
                let text = try await TextRecognizer.recognizeText(in: cgImage)
                guard !self.isClosed else { return }
                if text.isEmpty {
                    self.editorViewController.showStatus("No text found")
                    return
                }
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                guard pasteboard.setString(text, forType: .string) else {
                    self.editorViewController.showStatus("Couldn’t copy recognized text", isError: true)
                    return
                }
                let lineCount = text.split(separator: "\n", omittingEmptySubsequences: true).count
                let suffix = lineCount == 1 ? "line" : "lines"
                NSSound(named: "Pop")?.play()
                self.editorViewController.showStatus("Copied \(lineCount) \(suffix) of text")
                log("Copied \(lineCount) \(suffix) via on-device OCR.")
            } catch {
                guard !self.isClosed else { return }
                self.editorViewController.showStatus("OCR failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    private func saveImage() {
        guard exportTask == nil, let window, !isClosed else { return }
        NSApplication.shared.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "screenshot-\(Int(Date().timeIntervalSince1970)).png"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.png]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.startExport(.save(url))
        }
    }

    private func startExport(_ action: ExportAction) {
        guard exportTask == nil, !isClosed else { return }
        editorViewController.setExporting(true)
        exportTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.exportTask = nil
                self.editorViewController.setExporting(false)
            }
            guard let data = await self.editorViewController.renderedPNGDataAsync() else {
                if !Task.isCancelled && !self.isClosed {
                    self.editorViewController.showStatus("Couldn’t render image", isError: true)
                }
                return
            }
            guard !Task.isCancelled, !self.isClosed else { return }
            switch action {
            case let .copy(close):
                if self.copyImageToClipboard(data), close { self.window?.close() }
            case let .save(url):
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try data.write(to: url, options: .atomic)
                    }.value
                    guard !self.isClosed else { return }
                    self.editorViewController.showStatus("Saved \(url.lastPathComponent)")
                    NSSound(named: "Pop")?.play()
                } catch {
                    self.editorViewController.showStatus("Save failed: \(error.localizedDescription)", isError: true)
                }
            }
        }
    }
}

private func editorWindowSize(for imageSize: NSSize) -> NSSize {
    let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let maxSize = NSSize(
        width: max(900, screenFrame.width * 0.82),
        height: max(640, screenFrame.height * 0.82)
    )
    let minSize = NSSize(width: 920, height: 680)
    let preferredScale = MarkupGeometry.previewScale(for: imageSize, viewportSize: maxSize)

    return NSSize(
        width: min(maxSize.width, max(minSize.width, imageSize.width * preferredScale + 160)),
        height: min(maxSize.height, max(minSize.height, imageSize.height * preferredScale + 180))
    )
}

private final class EditorWindow: NSWindow {
    var onCommandSave: (() -> Void)?
    var onCommandCopy: (() -> Void)?
    var onDone: (() -> Void)?
    var onCopyText: (() -> Void)?
    var onCommandOpen: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onDuplicate: (() -> Void)?
    var onZoomIn: (() -> Void)?
    var onZoomOut: (() -> Void)?
    var onZoomActual: (() -> Void)?
    var onZoomFit: (() -> Void)?
    var onToolShortcut: ((MarkupTool) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           !(firstResponder is NSTextView),
           let tool = MarkupTool.fromKeyEvent(event) {
            onToolShortcut?(tool)
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }

        if let editor = firstResponder as? NSTextView {
            switch Int(event.keyCode) {
            case 0:
                editor.selectAll(nil)
                return true
            case 6:
                if event.modifierFlags.contains(.shift) { editor.undoManager?.redo() }
                else { editor.undoManager?.undo() }
                return true
            case 7:
                editor.cut(nil)
                return true
            case 8:
                editor.copy(nil)
                return true
            case 9:
                editor.paste(nil)
                return true
            case 13:
                break
            default:
                return super.performKeyEquivalent(with: event)
            }
        }

        let keyCode = Int(event.keyCode)
        switch keyCode {
        case 31:
            onCommandOpen?()
            return true
        case 13:
            performClose(nil)
            return true
        case 1:
            onCommandSave?()
            return true
        case 8:
            onCommandCopy?()
            return true
        case 6:
            if event.modifierFlags.contains(.shift) {
                onRedo?()
            } else {
                onUndo?()
            }
            return true
        case 36, 76:
            onDone?()
            return true
        case 17:
            if event.modifierFlags.contains(.shift) {
                onCopyText?()
                return true
            }
            return super.performKeyEquivalent(with: event)
        case 2:
            if !event.modifierFlags.contains(.shift) {
                onDuplicate?()
                return true
            }
            return super.performKeyEquivalent(with: event)
        case 24, 69:
            onZoomIn?()
            return true
        case 27, 78:
            onZoomOut?()
            return true
        case 29, 82:
            onZoomActual?()
            return true
        case 25, 92:
            onZoomFit?()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}
