@preconcurrency import AppKit

@MainActor
final class StatusMenu {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var cancelDelayItem: NSMenuItem?
    private var restoreSessionsItem: NSMenuItem?
    private var hotKeyWarningItem: NSMenuItem?

    func configure(
        captureArea: @escaping () -> Void,
        captureWindow: @escaping () -> Void,
        delayedCapture: @escaping (Int, CaptureMode) -> Void,
        cancelDelayedCapture: @escaping () -> Void,
        editClipboard: @escaping () -> Void,
        openImage: @escaping () -> Void,
        toggleRestoreSessions: @escaping () -> Bool,
        quit: @escaping () -> Void
    ) {
        statusItem.button?.image = NSImage(
            systemSymbolName: "camera.viewfinder",
            accessibilityDescription: "Screenshot Quick Markup"
        )
        statusItem.button?.imagePosition = .imageLeading

        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Capture Area  ⌥⇧S", action: captureArea))
        menu.addItem(ClosureMenuItem(title: "Capture Window", action: captureWindow))

        let delayedItem = NSMenuItem(title: "Delayed Capture", action: nil, keyEquivalent: "")
        let delayedSubmenu = NSMenu()
        delayedSubmenu.addItem(ClosureMenuItem(title: "Area in 3 Seconds") { delayedCapture(3, .area) })
        delayedSubmenu.addItem(ClosureMenuItem(title: "Area in 5 Seconds") { delayedCapture(5, .area) })
        delayedSubmenu.addItem(.separator())
        delayedSubmenu.addItem(ClosureMenuItem(title: "Window in 3 Seconds") { delayedCapture(3, .window) })
        delayedSubmenu.addItem(ClosureMenuItem(title: "Window in 5 Seconds") { delayedCapture(5, .window) })
        delayedItem.submenu = delayedSubmenu
        menu.addItem(delayedItem)

        let cancelItem = ClosureMenuItem(title: "Cancel Delayed Capture", action: cancelDelayedCapture)
        cancelItem.isHidden = true
        menu.addItem(cancelItem)
        cancelDelayItem = cancelItem

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Mark Up Clipboard Image", action: editClipboard))
        menu.addItem(ClosureMenuItem(title: "Open Image…", keyEquivalent: "o", action: openImage))
        menu.addItem(.separator())

        let restoreItem = ClosureMenuItem(title: "Restore Open Sessions on Launch") { [weak self] in
            let enabled = toggleRestoreSessions()
            self?.setRestoreSessions(enabled)
        }
        restoreItem.state = EditorPreferences.restoreSessions ? .on : .off
        menu.addItem(restoreItem)
        restoreSessionsItem = restoreItem

        let warningItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        warningItem.isEnabled = false
        warningItem.isHidden = true
        menu.addItem(warningItem)
        hotKeyWarningItem = warningItem

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Quit", action: quit))
        statusItem.menu = menu
    }

    func setCountdown(_ remaining: Int?) {
        if let remaining {
            statusItem.button?.title = " \(remaining)"
            cancelDelayItem?.isHidden = false
        } else {
            statusItem.button?.title = ""
            cancelDelayItem?.isHidden = true
        }
    }

    func setRestoreSessions(_ enabled: Bool) {
        restoreSessionsItem?.state = enabled ? .on : .off
    }

    func setHotKeyWarning(_ message: String?) {
        if let message, !message.isEmpty {
            hotKeyWarningItem?.title = message
            hotKeyWarningItem?.isHidden = false
        } else {
            hotKeyWarningItem?.title = ""
            hotKeyWarningItem?.isHidden = true
        }
    }
}

@MainActor
final class CaptureCountdownHUD {
    private var panel: NSPanel?
    private let messageLabel = NSTextField(labelWithString: "")
    private var onCancel: (() -> Void)?

    func show(mode: CaptureMode, seconds: Int, on screen: NSScreen?, onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        let panel = ensurePanel()
        update(remaining: seconds, mode: mode)

        let screenFrame = screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 286, height: 48)
        let origin = NSPoint(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.maxY - size.height - 28
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    func update(remaining: Int, mode: CaptureMode) {
        let target = mode == .window ? "window" : "area"
        messageLabel.stringValue = "Capturing \(target) in \(remaining)…"
    }

    func hide() {
        onCancel = nil
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 286, height: 48),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.level = .floating
        created.hasShadow = true
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let surface = NSVisualEffectView()
        surface.material = .hudWindow
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 14
        surface.layer?.borderWidth = 0.5
        surface.layer?.borderColor = NSColor.separatorColor.cgColor

        messageLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        messageLabel.textColor = .labelColor

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelTapped))
        cancelButton.bezelStyle = .rounded
        cancelButton.controlSize = .small

        let row = NSStackView(views: [messageLabel, cancelButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: surface.centerYAnchor)
        ])

        created.contentView = surface
        panel = created
        return created
    }

    @objc private func cancelTapped() {
        let callback = onCancel
        hide()
        callback?()
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String = "", action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(runHandler), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func runHandler() {
        handler()
    }
}
