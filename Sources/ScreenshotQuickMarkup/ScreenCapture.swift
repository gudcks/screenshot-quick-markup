@preconcurrency import AppKit
@preconcurrency import ScreenCaptureKit
import ScreenshotQuickMarkupCore

struct CaptureWindowInfo: Equatable {
    let windowID: CGWindowID
    let title: String
    let applicationName: String
    let quartzFrame: CGRect
    let overlayFrame: NSRect

    var displayLabel: String {
        let app = applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = app.isEmpty ? "Window" : app
        guard !cleanTitle.isEmpty, cleanTitle != base else { return base }
        let truncated = cleanTitle.count > 40
            ? String(cleanTitle.prefix(39)) + "…"
            : cleanTitle
        return "\(base) — \(truncated)"
    }
}

struct CapturedScreenshot {
    let image: CGImage
    let screenFrame: NSRect
    let windows: [CaptureWindowInfo]
    let scWindows: [CGWindowID: SCWindow]

    init(
        image: CGImage,
        screenFrame: NSRect,
        windows: [CaptureWindowInfo] = [],
        scWindows: [CGWindowID: SCWindow] = [:]
    ) {
        self.image = image
        self.screenFrame = screenFrame
        self.windows = windows
        self.scWindows = scWindows
    }
}

@MainActor
enum ScreenCapture {
    static func hasScreenCaptureAccess() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    static func requestScreenCaptureAccess() {
        _ = CGRequestScreenCaptureAccess()
    }

    static func captureDisplayUnderMouse() async -> CapturedScreenshot? {
        guard let screen = screenUnderMouse(),
              let displayID = displayID(for: screen)
        else {
            return nil
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                return nil
            }

            let filter = SCContentFilter(
                display: scDisplay,
                excludingApplications: [],
                exceptingWindows: []
            )
            let scale = max(1, screen.backingScaleFactor)
            let config = SCStreamConfiguration()
            config.width = max(1, Int((screen.frame.width * scale).rounded()))
            config.height = max(1, Int((screen.frame.height * scale).rounded()))
            config.showsCursor = false
            config.scalesToFit = true

            let cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )

            let primaryScreenHeight = NSScreen.screens
                .first(where: { $0.frame.origin == .zero })?.frame.height
                ?? NSScreen.screens.first?.frame.height
                ?? screen.frame.height
            let myPID = ProcessInfo.processInfo.processIdentifier

            var windows: [CaptureWindowInfo] = []
            var scWindowMap: [CGWindowID: SCWindow] = [:]
            for scWindow in content.windows {
                guard scWindow.isOnScreen,
                      scWindow.windowLayer == 0,
                      scWindow.owningApplication?.processID != myPID,
                      scWindow.frame.width >= 30,
                      scWindow.frame.height >= 30,
                      let overlayFrame = MarkupGeometry.localOverlayRect(
                          fromQuartzRect: scWindow.frame,
                          primaryScreenHeight: primaryScreenHeight,
                          screenFrame: screen.frame
                      ),
                      overlayFrame.width >= 20,
                      overlayFrame.height >= 20
                else {
                    continue
                }
                let appName = scWindow.owningApplication?.applicationName ?? ""
                let title = scWindow.title ?? ""
                guard !(appName.isEmpty && title.isEmpty) else { continue }
                let info = CaptureWindowInfo(
                    windowID: scWindow.windowID,
                    title: title,
                    applicationName: appName,
                    quartzFrame: scWindow.frame,
                    overlayFrame: overlayFrame
                )
                windows.append(info)
                scWindowMap[scWindow.windowID] = scWindow
            }

            return CapturedScreenshot(
                image: cgImage,
                screenFrame: screen.frame,
                windows: windows,
                scWindows: scWindowMap
            )
        } catch {
            log("ScreenCaptureKit display capture failed: \(error.localizedDescription)")
            return nil
        }
    }

    static func captureWindow(_ info: CaptureWindowInfo, from screenshot: CapturedScreenshot) async -> NSImage? {
        if let scWindow = screenshot.scWindows[info.windowID] {
            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let rect = filter.contentRect
            let logicalSize = (rect.width >= 4 && rect.height >= 4) ? rect.size : info.overlayFrame.size
            let scale = filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : 2
            let config = SCStreamConfiguration()
            config.width = max(1, Int((logicalSize.width * scale).rounded()))
            config.height = max(1, Int((logicalSize.height * scale).rounded()))
            config.showsCursor = false
            config.scalesToFit = true

            if let cgImage = try? await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            ) {
                return NSImage(cgImage: cgImage, size: logicalSize)
            }
        }
        return image(from: screenshot, selection: info.overlayFrame)
    }

    static func screenUnderMouse() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(location) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    static func image(from screenshot: CapturedScreenshot, selection: NSRect?) -> NSImage? {
        let fullImage = screenshot.image
        guard let selection, selection.width >= 4, selection.height >= 4 else {
            return NSImage(cgImage: fullImage, size: screenshot.screenFrame.size)
        }

        guard let cropRect = MarkupGeometry.captureCropRect(
            selection: selection,
            screenSize: screenshot.screenFrame.size,
            imagePixelSize: CGSize(width: fullImage.width, height: fullImage.height)
        ) else {
            return nil
        }

        guard let cropped = fullImage.cropping(to: cropRect) else { return nil }
        return NSImage(cgImage: cropped, size: selection.size)
    }
}
