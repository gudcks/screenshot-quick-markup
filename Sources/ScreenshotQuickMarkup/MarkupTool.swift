@preconcurrency import AppKit

enum MarkupTool: String, CaseIterable {
    case select
    case crop
    case pen
    case highlighter
    case arrow
    case rectangle
    case ellipse
    case mosaic
    case redaction
    case marker
    case check
    case text

    var symbolName: String {
        switch self {
        case .select: return "cursorarrow"
        case .crop: return "crop"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .mosaic: return "checkerboard.rectangle"
        case .redaction: return "rectangle.fill"
        case .marker: return "mappin.circle"
        case .check: return "checkmark.circle"
        case .text: return "textformat"
        }
    }

    var title: String {
        switch self {
        case .select: return "Select"
        case .crop: return "Crop"
        case .pen: return "Pen"
        case .highlighter: return "Highlight"
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .mosaic: return "Blur"
        case .redaction: return "Redact"
        case .marker: return "Marker"
        case .check: return "Check"
        case .text: return "Text"
        }
    }

    var shortcut: String {
        switch self {
        case .select: return "V"
        case .crop: return "C"
        case .pen: return "P"
        case .highlighter: return "H"
        case .arrow: return "A"
        case .rectangle: return "R"
        case .ellipse: return "O"
        case .mosaic: return "B"
        case .redaction: return "X"
        case .marker: return "N"
        case .check: return "K"
        case .text: return "T"
        }
    }

    /// Physical ANSI key code fallback so single-letter shortcuts work under Korean and other non-Latin IMEs.
    var ansiKeyCode: UInt16 {
        switch self {
        case .select: return 9
        case .crop: return 8
        case .pen: return 35
        case .highlighter: return 4
        case .arrow: return 0
        case .rectangle: return 15
        case .ellipse: return 31
        case .mosaic: return 11
        case .redaction: return 7
        case .marker: return 45
        case .check: return 40
        case .text: return 17
        }
    }

    static func fromKeyEvent(_ event: NSEvent) -> MarkupTool? {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            return nil
        }
        if let character = event.charactersIgnoringModifiers?.uppercased(),
           let match = allCases.first(where: { $0.shortcut == character }) {
            return match
        }
        return allCases.first(where: { $0.ansiKeyCode == event.keyCode })
    }
}
