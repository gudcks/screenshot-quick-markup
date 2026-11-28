@preconcurrency import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class SessionStore {
    struct RestoredSession {
        let id: UUID
        let image: NSImage
        let annotations: [Annotation]
        let cropRect: NSRect?
    }

    static let shared = SessionStore()

    private let directory: URL
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directory = appSupport
                .appendingPathComponent("ScreenshotQuickMarkup", isDirectory: true)
                .appendingPathComponent("sessions", isDirectory: true)
        }
    }

    func saveSession(
        id: UUID,
        image: NSImage,
        annotations: [Annotation],
        cropRect: NSRect?
    ) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        guard ensureDirectoryExists() else { return }

        let imageURL = pngURL(for: id)
        if !fileManager.fileExists(atPath: imageURL.path) {
            guard let cgImage = nativeCGImage(from: image),
                  let pngData = encodePNG(cgImage)
            else {
                return
            }
            try? pngData.write(to: imageURL, options: .atomic)
        }

        let createdAt = existingCreatedAt(for: id) ?? Date()
        let stored = StoredSession(
            id: id,
            createdAt: createdAt,
            imageWidth: Double(image.size.width),
            imageHeight: Double(image.size.height),
            cropRect: cropRect.map(StoredRect.init),
            annotations: annotations.map(StoredAnnotation.init)
        )
        guard let data = try? encoder.encode(stored) else { return }
        try? data.write(to: metadataURL(for: id), options: .atomic)
    }

    func removeSession(id: UUID) {
        try? fileManager.removeItem(at: metadataURL(for: id))
        try? fileManager.removeItem(at: pngURL(for: id))
    }

    func removeAllSessions() {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        for url in urls {
            try? fileManager.removeItem(at: url)
        }
    }

    func loadSessions() -> [RestoredSession] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }

        var loaded: [(createdAt: Date, session: RestoredSession)] = []
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let stored = try? decoder.decode(StoredSession.self, from: data),
                  stored.imageWidth > 0,
                  stored.imageHeight > 0
            else {
                continue
            }
            let imageFileURL = pngURL(for: stored.id)
            guard let source = CGImageSourceCreateWithURL(imageFileURL as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else {
                continue
            }

            let image = NSImage(
                cgImage: cgImage,
                size: NSSize(width: stored.imageWidth, height: stored.imageHeight)
            )
            let session = RestoredSession(
                id: stored.id,
                image: image,
                annotations: stored.annotations.map { $0.annotation },
                cropRect: stored.cropRect?.nsRect
            )
            loaded.append((stored.createdAt, session))
        }

        return loaded
            .sorted { $0.createdAt < $1.createdAt }
            .map(\.session)
    }

    private func metadataURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    private func pngURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).png")
    }

    private func existingCreatedAt(for id: UUID) -> Date? {
        guard let data = try? Data(contentsOf: metadataURL(for: id)),
              let existing = try? decoder.decode(StoredSession.self, from: data)
        else {
            return nil
        }
        return existing.createdAt
    }

    private func ensureDirectoryExists() -> Bool {
        if !fileManager.fileExists(atPath: directory.path) {
            do {
                try fileManager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                return false
            }
        } else {
            try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        return true
    }

    private func nativeCGImage(from image: NSImage) -> CGImage? {
        if let bitmap = image.representations
            .compactMap({ $0 as? NSBitmapImageRep })
            .max(by: { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }),
           let cgImage = bitmap.cgImage {
            return cgImage
        }
        var proposedRect = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil)
    }

    private func encodePNG(_ cgImage: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

private struct StoredSession: Codable {
    let id: UUID
    let createdAt: Date
    let imageWidth: Double
    let imageHeight: Double
    let cropRect: StoredRect?
    let annotations: [StoredAnnotation]
}

private struct StoredPoint: Codable {
    let x: Double
    let y: Double

    init(_ point: NSPoint) {
        x = Double(point.x)
        y = Double(point.y)
    }

    var nsPoint: NSPoint {
        NSPoint(x: x, y: y)
    }
}

private struct StoredRect: Codable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: NSRect) {
        x = Double(rect.origin.x)
        y = Double(rect.origin.y)
        width = Double(rect.size.width)
        height = Double(rect.size.height)
    }

    var nsRect: NSRect {
        NSRect(x: x, y: y, width: width, height: height)
    }
}

private struct StoredColor: Codable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    init(_ color: NSColor) {
        let resolved = color.usingColorSpace(.sRGB) ?? color
        red = Double(resolved.redComponent)
        green = Double(resolved.greenComponent)
        blue = Double(resolved.blueComponent)
        alpha = Double(resolved.alphaComponent)
    }

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

private enum StoredShapeKind: String, Codable {
    case arrow
    case rectangle
    case ellipse

    init(_ kind: ShapeKind) {
        switch kind {
        case .arrow: self = .arrow
        case .rectangle: self = .rectangle
        case .ellipse: self = .ellipse
        }
    }

    var shapeKind: ShapeKind {
        switch self {
        case .arrow: return .arrow
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        }
    }
}

private enum StoredAnnotation: Codable {
    case stroke(points: [StoredPoint], color: StoredColor, width: Double, alpha: Double)
    case shape(kind: StoredShapeKind, start: StoredPoint, end: StoredPoint, color: StoredColor, width: Double)
    case mosaic(start: StoredPoint, end: StoredPoint, strength: Double)
    case redaction(start: StoredPoint, end: StoredPoint)
    case marker(number: Int, center: StoredPoint, color: StoredColor)
    case checkmark(center: StoredPoint, color: StoredColor)
    case text(String, origin: StoredPoint, color: StoredColor, fontSize: Double, background: Bool)

    init(_ annotation: Annotation) {
        switch annotation {
        case let .stroke(points, color, width, alpha):
            self = .stroke(
                points: points.map(StoredPoint.init),
                color: StoredColor(color),
                width: Double(width),
                alpha: Double(alpha)
            )
        case let .shape(kind, start, end, color, width):
            self = .shape(
                kind: StoredShapeKind(kind),
                start: StoredPoint(start),
                end: StoredPoint(end),
                color: StoredColor(color),
                width: Double(width)
            )
        case let .mosaic(start, end, strength):
            self = .mosaic(
                start: StoredPoint(start),
                end: StoredPoint(end),
                strength: Double(strength)
            )
        case let .redaction(start, end):
            self = .redaction(start: StoredPoint(start), end: StoredPoint(end))
        case let .marker(number, center, color):
            self = .marker(number: number, center: StoredPoint(center), color: StoredColor(color))
        case let .checkmark(center, color):
            self = .checkmark(center: StoredPoint(center), color: StoredColor(color))
        case let .text(text, origin, color, fontSize, background):
            self = .text(
                text,
                origin: StoredPoint(origin),
                color: StoredColor(color),
                fontSize: Double(fontSize),
                background: background
            )
        }
    }

    var annotation: Annotation {
        switch self {
        case let .stroke(points, color, width, alpha):
            return .stroke(
                points: points.map(\.nsPoint),
                color: color.nsColor,
                width: CGFloat(width),
                alpha: CGFloat(alpha)
            )
        case let .shape(kind, start, end, color, width):
            return .shape(
                kind: kind.shapeKind,
                start: start.nsPoint,
                end: end.nsPoint,
                color: color.nsColor,
                width: CGFloat(width)
            )
        case let .mosaic(start, end, strength):
            return .mosaic(start: start.nsPoint, end: end.nsPoint, strength: CGFloat(strength))
        case let .redaction(start, end):
            return .redaction(start: start.nsPoint, end: end.nsPoint)
        case let .marker(number, center, color):
            return .marker(number: number, center: center.nsPoint, color: color.nsColor)
        case let .checkmark(center, color):
            return .checkmark(center: center.nsPoint, color: color.nsColor)
        case let .text(text, origin, color, fontSize, background):
            return .text(
                text,
                origin: origin.nsPoint,
                color: color.nsColor,
                fontSize: CGFloat(fontSize),
                background: background
            )
        }
    }
}
