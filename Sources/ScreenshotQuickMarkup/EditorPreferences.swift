@preconcurrency import AppKit

enum EditorPreferences {
    private static let toolKey = "editor.lastTool"
    private static let colorKey = "editor.lastColor"
    private static let widthKey = "editor.lastWidth"
    private static let fontSizeKey = "editor.lastFontSize"
    private static let textBackgroundKey = "editor.textBackground"
    private static let restoreSessionsKey = "editor.restoreSessions"

    static var tool: MarkupTool {
        get {
            guard let rawValue = UserDefaults.standard.string(forKey: toolKey),
                  let tool = MarkupTool(rawValue: rawValue),
                  tool != .crop
            else {
                return .pen
            }
            return tool
        }
        set {
            guard newValue != .crop else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: toolKey)
        }
    }

    static var color: NSColor {
        get {
            guard let components = UserDefaults.standard.array(forKey: colorKey) as? [Double],
                  components.count == 4
            else {
                return .systemRed
            }
            return NSColor(
                srgbRed: CGFloat(components[0]),
                green: CGFloat(components[1]),
                blue: CGFloat(components[2]),
                alpha: CGFloat(components[3])
            )
        }
        set {
            guard let color = newValue.usingColorSpace(.sRGB) else { return }
            UserDefaults.standard.set(
                [
                    Double(color.redComponent),
                    Double(color.greenComponent),
                    Double(color.blueComponent),
                    Double(color.alphaComponent)
                ],
                forKey: colorKey
            )
        }
    }

    static var width: CGFloat {
        get {
            let storedWidth = UserDefaults.standard.double(forKey: widthKey)
            guard storedWidth > 0 else { return 4 }
            return min(24, max(1, CGFloat(storedWidth)))
        }
        set {
            UserDefaults.standard.set(Double(min(24, max(1, newValue))), forKey: widthKey)
        }
    }

    static var fontSize: CGFloat {
        get {
            let storedSize = UserDefaults.standard.double(forKey: fontSizeKey)
            guard storedSize > 0 else { return 28 }
            return min(96, max(12, CGFloat(storedSize)))
        }
        set {
            UserDefaults.standard.set(Double(min(96, max(12, newValue))), forKey: fontSizeKey)
        }
    }

    static var textBackground: Bool {
        get {
            UserDefaults.standard.object(forKey: textBackgroundKey) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: textBackgroundKey)
        }
    }

    static var restoreSessions: Bool {
        get {
            UserDefaults.standard.bool(forKey: restoreSessionsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: restoreSessionsKey)
        }
    }
}

extension NSColor {
    func isApproximatelyEqual(to other: NSColor, tolerance: CGFloat = 0.02) -> Bool {
        guard let lhs = usingColorSpace(.sRGB),
              let rhs = other.usingColorSpace(.sRGB)
        else {
            return isEqual(other)
        }
        return abs(lhs.redComponent - rhs.redComponent) <= tolerance
            && abs(lhs.greenComponent - rhs.greenComponent) <= tolerance
            && abs(lhs.blueComponent - rhs.blueComponent) <= tolerance
            && abs(lhs.alphaComponent - rhs.alphaComponent) <= tolerance
    }
}
