import AppKit
import Testing
@testable import ScreenshotQuickMarkup

@Suite("Editor layout", .serialized)
@MainActor
struct EditorLayoutTests {
    init() {
        _ = NSApplication.shared
    }

    @Test("Editor layouts at minimum and large sizes have no ambiguity in light or dark mode")
    func layoutHasNoAmbiguityAndToolsFit() throws {
        let sizes = [NSSize(width: 900, height: 620), NSSize(width: 1200, height: 780)]
        let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]

        for size in sizes {
            for appearanceName in appearances {
                let image = NSImage(size: NSSize(width: 640, height: 420), flipped: true) { rect in
                    NSColor.systemGray.setFill()
                    rect.fill()
                    return true
                }
                let controller = ImageEditorViewController(image: image)
                let window = NSWindow(
                    contentRect: NSRect(origin: .zero, size: size),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: appearanceName)
                window.contentViewController = controller
                window.setContentSize(size)
                defer { window.close() }

                for tool in [MarkupTool.pen, .text, .crop, .select] {
                    controller.activateTool(tool)
                    window.layoutIfNeeded()
                    controller.view.layoutSubtreeIfNeeded()

                    let ambiguous = ambiguousViews(in: controller.view)
                    #expect(ambiguous.isEmpty)

                    let toolButtons = findToolButtons(in: controller.view)
                    #expect(toolButtons.count == MarkupTool.allCases.count)
                    for button in toolButtons {
                        if let rail = button.superview?.superview?.superview {
                            let converted = button.convert(button.bounds, to: rail)
                            #expect(rail.bounds.contains(converted))
                        }
                    }
                }
            }
        }
    }

    private func ambiguousViews(in root: NSView) -> [NSView] {
        var result: [NSView] = []
        if root.hasAmbiguousLayout {
            result.append(root)
        }
        for child in root.subviews {
            result.append(contentsOf: ambiguousViews(in: child))
        }
        return result
    }

    private func findToolButtons(in root: NSView) -> [NSButton] {
        var result: [NSButton] = []
        if let button = root as? NSButton,
           button.accessibilityLabel()?.hasSuffix(" tool") == true {
            result.append(button)
        }
        for child in root.subviews {
            result.append(contentsOf: findToolButtons(in: child))
        }
        return result
    }
}
