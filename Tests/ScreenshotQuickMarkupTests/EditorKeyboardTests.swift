import AppKit
import Testing
@testable import ScreenshotQuickMarkup

@Suite("Editor keyboard routing", .serialized)
@MainActor
struct EditorKeyboardTests {
    @Test("Text editing shortcuts stay in the native text responder; Cmd-W still closes")
    func textShortcuts() throws {
        _ = NSApplication.shared
        let controller = ImageEditorWindowController(image: NSImage(size: NSSize(width: 100, height: 100)))
        let window = try #require(controller.window)
        let textView = TextCommandSpy(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        textView.string = "Editable text"
        window.contentView?.addSubview(textView)
        #expect(window.makeFirstResponder(textView))
        for code: UInt16 in [7, 8, 9] {
            #expect(window.performKeyEquivalent(with: try command(code)))
        }
        #expect(textView.commands == ["cut", "copy", "paste"])
        #expect(window.performKeyEquivalent(with: try command(0)))
        #expect(textView.selectedRange() == NSRange(location: 0, length: 13))
        var closed = false
        controller.onClose = { closed = true }
        #expect(window.performKeyEquivalent(with: try command(13)))
        #expect(closed)
    }

    @Test("Window routes zoom, duplicate, OCR, Copy & Close, and Korean IME tool shortcuts")
    func extendedEditorShortcuts() async throws {
        _ = NSApplication.shared
        let image = NSImage(size: NSSize(width: 200, height: 120), flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            return true
        }
        let controller = ImageEditorWindowController(image: image)
        let window = try #require(controller.window)
        let editorVC = try #require(controller.contentViewController as? ImageEditorViewController)
        editorVC.loadViewIfNeeded()
        window.layoutIfNeeded()
        editorVC.view.layoutSubtreeIfNeeded()
        defer { window.close() }

        // Korean IME keyDown ('ㅊ' at keyCode 8 -> Crop, 'ㅔ' at keyCode 35 -> Pen)
        window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "ㅊ",
            charactersIgnoringModifiers: "ㅊ",
            isARepeat: false,
            keyCode: 8
        )))
        #expect(editorVC.currentTool == .crop)

        window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "ㅔ",
            charactersIgnoringModifiers: "ㅔ",
            isARepeat: false,
            keyCode: 35
        )))
        #expect(editorVC.currentTool == .pen)

        // Zoom shortcuts Cmd+0, Cmd+=, Cmd+-, Cmd+9
        let canvas = try #require(findCanvas(in: editorVC.view))
        #expect(window.performKeyEquivalent(with: try command(29)))
        #expect(canvas.zoomPercentage == 100)
        #expect(window.performKeyEquivalent(with: try command(24)))
        #expect(canvas.zoomPercentage == 125)
        #expect(window.performKeyEquivalent(with: try command(27)))
        #expect(canvas.zoomPercentage == 100)
        #expect(window.performKeyEquivalent(with: try command(25)))

        // Cmd+D duplicates selected annotation
        editorVC.activateTool(.marker)
        let clickPoint = NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        let windowPoint = canvas.convert(clickPoint, to: nil)
        canvas.mouseDown(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )))
        canvas.mouseUp(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: windowPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )))
        editorVC.activateTool(.select)
        canvas.mouseDown(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )))
        canvas.mouseUp(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: windowPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )))
        #expect(canvas.currentAnnotations.count == 1)
        #expect(window.performKeyEquivalent(with: try command(2)))
        #expect(canvas.currentAnnotations.count == 2)

        // Cmd+Shift+T starts on-device OCR
        #expect(window.performKeyEquivalent(with: try command(17, modifiers: [.command, .shift])))
        #expect(controller.isRecognizingText)
        for _ in 0..<100 where controller.isRecognizingText {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!controller.isRecognizingText)

        // Cmd+Return copies PNG and closes window
        var closed = false
        controller.onClose = { closed = true }
        #expect(window.performKeyEquivalent(with: try command(36)))
        for _ in 0..<100 where !closed {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(closed)
    }

    private func findCanvas(in root: NSView) -> MarkupCanvasView? {
        if let canvas = root as? MarkupCanvasView { return canvas }
        for child in root.subviews {
            if let found = findCanvas(in: child) { return found }
        }
        return nil
    }

    private func command(
        _ code: UInt16,
        modifiers: NSEvent.ModifierFlags = [.command]
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: code
        ))
    }
}

@MainActor
private final class TextCommandSpy: NSTextView {
    var commands: [String] = []
    override func cut(_ sender: Any?) { commands.append("cut") }
    override func copy(_ sender: Any?) { commands.append("copy") }
    override func paste(_ sender: Any?) { commands.append("paste") }
}
