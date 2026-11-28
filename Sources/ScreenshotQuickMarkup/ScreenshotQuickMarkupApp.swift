@preconcurrency import AppKit
import Carbon
import Carbon.HIToolbox

private let hotKeySignature = OSType(
    UInt32(UInt8(ascii: "S")) << 24
        | UInt32(UInt8(ascii: "Q")) << 16
        | UInt32(UInt8(ascii: "M")) << 8
        | UInt32(UInt8(ascii: "K"))
)

@MainActor
final class ScreenshotQuickMarkupApp: NSObject, NSApplicationDelegate, @unchecked Sendable {
    private let statusMenu = StatusMenu()
    private let countdownHUD = CaptureCountdownHUD()
    private var hotKeyRef: EventHotKeyRef?
    private var captureOverlay: CaptureOverlayWindowController?
    private var delayedCaptureTask: Task<Void, Never>?
    private var isCapturing = false
    private var isTerminating = false
    private var editorWindows: [ImageEditorWindowController] = []
    private var pendingSaveTasks: [UUID: Task<Void, Never>] = [:]

    func run() {
        NSApplication.shared.delegate = self
        NSApplication.shared.setActivationPolicy(.accessory)
        NSWindow.allowsAutomaticWindowTabbing = true

        statusMenu.configure(
            captureArea: { [weak self] in self?.beginCapture(mode: .area) },
            captureWindow: { [weak self] in self?.beginCapture(mode: .window) },
            delayedCapture: { [weak self] seconds, mode in
                self?.beginDelayedCapture(seconds: seconds, mode: mode)
            },
            cancelDelayedCapture: { [weak self] in self?.cancelDelayedCapture() },
            editClipboard: { [weak self] in self?.openClipboardEditor() },
            openImage: { [weak self] in self?.openImage() },
            toggleRestoreSessions: { [weak self] in
                self?.toggleRestoreSessions() ?? false
            },
            quit: { [weak self] in
                self?.prepareForTermination()
                NSApplication.shared.terminate(nil)
            }
        )
        registerHotKey()
        restoreSavedSessionsIfEnabled()

        log("ScreenshotQuickMarkup is running. Press Option+Shift+S.")
        NSApplication.shared.run()
    }

    func applicationWillTerminate(_ notification: Notification) {
        prepareForTermination()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !editorWindows.isEmpty, let editorWindow = newestVisibleEditorWindow() else { return true }
        updateActivationPolicyForEditors()
        NSApplication.shared.activate(ignoringOtherApps: true)
        if editorWindow.isMiniaturized {
            editorWindow.deminiaturize(nil)
        }
        editorWindow.makeKeyAndOrderFront(nil)
        return false
    }

    private func registerHotKey() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let userData = Unmanaged.passUnretained(self).toOpaque()
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData in
                guard let eventRef, let userData else {
                    return OSStatus(eventNotHandledErr)
                }

                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )

                guard status == noErr,
                      hotKeyID.signature == hotKeySignature,
                      hotKeyID.id == 1
                else {
                    return OSStatus(eventNotHandledErr)
                }

                let app = Unmanaged<ScreenshotQuickMarkupApp>
                    .fromOpaque(userData)
                    .takeUnretainedValue()
                Task { @MainActor in
                    app.beginCapture(mode: .area)
                }
                return noErr
            },
            1,
            &eventType,
            userData,
            nil
        )

        guard handlerStatus == noErr else {
            let message = "Failed to install hotkey handler: \(handlerStatus)"
            fputs("\(message)\n", stderr)
            statusMenu.setHotKeyWarning("Hotkey ⌥⇧S unavailable")
            return
        }

        let hotKeyID = EventHotKeyID(signature: hotKeySignature, id: 1)
        let hotKeyStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_S),
            UInt32(optionKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        guard hotKeyStatus == noErr else {
            let message = "Failed to register Option+Shift+S: \(hotKeyStatus)"
            fputs("\(message)\n", stderr)
            statusMenu.setHotKeyWarning("Hotkey ⌥⇧S in use by another app")
            return
        }
        statusMenu.setHotKeyWarning(nil)
    }

    private func beginDelayedCapture(seconds: Int, mode: CaptureMode) {
        guard !isCapturing, captureOverlay == nil else { return }
        guard ensureCaptureAccess() else { return }

        cancelDelayedCapture()
        let clampedSeconds = max(1, seconds)
        statusMenu.setCountdown(clampedSeconds)
        countdownHUD.show(
            mode: mode,
            seconds: clampedSeconds,
            on: ScreenCapture.screenUnderMouse(),
            onCancel: { [weak self] in
                self?.cancelDelayedCapture()
            }
        )

        delayedCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.delayedCaptureTask = nil
                self.statusMenu.setCountdown(nil)
                self.countdownHUD.hide()
            }

            for remaining in stride(from: clampedSeconds, through: 1, by: -1) {
                if Task.isCancelled { return }
                self.statusMenu.setCountdown(remaining)
                self.countdownHUD.update(remaining: remaining, mode: mode)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }

            self.statusMenu.setCountdown(nil)
            self.countdownHUD.hide()
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            self.beginCapture(mode: mode)
        }
    }

    private func cancelDelayedCapture() {
        delayedCaptureTask?.cancel()
        delayedCaptureTask = nil
        statusMenu.setCountdown(nil)
        countdownHUD.hide()
    }

    private func beginCapture(mode: CaptureMode = .area) {
        log("Capture requested (\(mode == .window ? "window" : "area")).")
        guard !isCapturing, captureOverlay == nil else { return }
        cancelDelayedCapture()
        guard ensureCaptureAccess() else { return }

        isCapturing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isCapturing = false }

            guard let screenshot = await ScreenCapture.captureDisplayUnderMouse() else {
                log("Capture failed before overlay.")
                self.showCapturePermissionAlert()
                return
            }

            let overlay = CaptureOverlayWindowController(screenshot: screenshot, initialMode: mode)
            overlay.onCancel = { [weak self] in
                self?.captureOverlay = nil
            }
            overlay.onCapture = { [weak self] image in
                log("Capture completed. Opening editor for \(Int(image.size.width))x\(Int(image.size.height)).")
                self?.captureOverlay = nil
                self?.openEditor(image: image)
            }
            self.captureOverlay = overlay
            overlay.show()
        }
    }

    private func ensureCaptureAccess() -> Bool {
        guard ScreenCapture.hasScreenCaptureAccess() else {
            log("Screen Recording permission is missing.")
            ScreenCapture.requestScreenCaptureAccess()
            showCapturePermissionAlert()
            return false
        }
        return true
    }

    private func openClipboardEditor() {
        guard let image = ImageImport.image(from: .general) else {
            NSApplication.shared.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "No image on the clipboard"
            alert.informativeText = "Copy an image, then choose Mark Up Clipboard Image again."
            alert.alertStyle = .informational
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }

        log("Opening clipboard image for markup.")
        openEditor(image: image)
    }

    private func openImage() {
        guard let image = ImageImport.chooseImage() else { return }
        log("Opening image file for markup.")
        openEditor(image: image)
    }

    private func openEditor(
        image: NSImage,
        sessionID: UUID = UUID(),
        initialAnnotations: [Annotation] = [],
        initialCropRect: NSRect? = nil,
        persistImmediately: Bool = true
    ) {
        let editor = ImageEditorWindowController(
            image: image,
            sessionID: sessionID,
            initialAnnotations: initialAnnotations,
            initialCropRect: initialCropRect
        )
        editor.onOpenImage = { [weak self] image in
            self?.openEditor(image: image)
        }
        editor.onDocumentChanged = { [weak self] id, image, annotations, cropRect in
            self?.scheduleSessionSave(id: id, image: image, annotations: annotations, cropRect: cropRect)
        }
        editor.onClose = { [weak self, weak editor] in
            guard let self, let editor else { return }
            self.editorWindows.removeAll { $0 === editor }
            self.pendingSaveTasks.removeValue(forKey: editor.sessionID)?.cancel()
            if !self.isTerminating {
                SessionStore.shared.removeSession(id: editor.sessionID)
            }
            self.updateActivationPolicyForEditors()
        }
        let lastTabbedWindow = newestVisibleEditorWindow()
        editorWindows.append(editor)
        updateActivationPolicyForEditors()
        NSApplication.shared.activate(ignoringOtherApps: true)

        if let lastTabbedWindow, let newWindow = editor.window {
            lastTabbedWindow.addTabbedWindow(newWindow, ordered: .above)
            newWindow.makeKeyAndOrderFront(nil)
        } else {
            editor.show()
        }
        editor.focusCanvas()

        if persistImmediately, EditorPreferences.restoreSessions {
            SessionStore.shared.saveSession(
                id: editor.sessionID,
                image: editor.image,
                annotations: editor.currentAnnotations,
                cropRect: editor.currentCropRect
            )
        }

        log("Editor window shown. Open editors: \(editorWindows.count).")
    }

    private func toggleRestoreSessions() -> Bool {
        let updated = !EditorPreferences.restoreSessions
        EditorPreferences.restoreSessions = updated
        if updated {
            saveAllOpenSessions()
        } else {
            cancelAllPendingSaves()
            SessionStore.shared.removeAllSessions()
        }
        return updated
    }

    private func restoreSavedSessionsIfEnabled() {
        guard EditorPreferences.restoreSessions else { return }
        let restored = SessionStore.shared.loadSessions()
        guard !restored.isEmpty else { return }
        log("Restoring \(restored.count) saved editor session(s).")
        for session in restored {
            openEditor(
                image: session.image,
                sessionID: session.id,
                initialAnnotations: session.annotations,
                initialCropRect: session.cropRect,
                persistImmediately: false
            )
        }
    }

    private func scheduleSessionSave(
        id: UUID,
        image: NSImage,
        annotations: [Annotation],
        cropRect: NSRect?
    ) {
        guard EditorPreferences.restoreSessions, !isTerminating else { return }
        pendingSaveTasks.removeValue(forKey: id)?.cancel()
        pendingSaveTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled,
                  let self,
                  !self.isTerminating,
                  EditorPreferences.restoreSessions
            else {
                return
            }
            self.pendingSaveTasks.removeValue(forKey: id)
            SessionStore.shared.saveSession(
                id: id,
                image: image,
                annotations: annotations,
                cropRect: cropRect
            )
        }
    }

    private func saveAllOpenSessions() {
        guard EditorPreferences.restoreSessions else { return }
        for editor in editorWindows {
            SessionStore.shared.saveSession(
                id: editor.sessionID,
                image: editor.image,
                annotations: editor.currentAnnotations,
                cropRect: editor.currentCropRect
            )
        }
    }

    private func cancelAllPendingSaves() {
        for task in pendingSaveTasks.values {
            task.cancel()
        }
        pendingSaveTasks.removeAll()
    }

    private func prepareForTermination() {
        guard !isTerminating else { return }
        isTerminating = true
        cancelDelayedCapture()
        cancelAllPendingSaves()
        if EditorPreferences.restoreSessions {
            saveAllOpenSessions()
        }
    }

    private func updateActivationPolicyForEditors() {
        NSApplication.shared.setActivationPolicy(editorWindows.isEmpty ? .accessory : .regular)
    }

    private func newestVisibleEditorWindow() -> NSWindow? {
        let windows = editorWindows.compactMap { $0.window }
        let preferredWindow = windows.first { $0.isVisible && !$0.isMiniaturized } ?? windows.last
        return preferredWindow?.tabbedWindows?.last ?? preferredWindow
    }

    private func showCapturePermissionAlert() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Screen Recording permission needed"
        alert.informativeText = "macOS is returning only the wallpaper because this app does not have Screen Recording permission. Enable it in System Settings > Privacy & Security > Screen Recording, then restart Screenshot Quick Markup."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

func log(_ message: String) {
    print("[screenshot-quick-markup] \(message)")
}
