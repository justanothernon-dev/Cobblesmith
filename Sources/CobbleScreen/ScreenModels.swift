import Foundation
import SmithCore
import SmithVision

public struct ScreenRect: Codable, Sendable, Equatable {
    // Public frame coordinates use the documented x and y keys.
    // swiftlint:disable:next identifier_name
    public let x: Double
    // swiftlint:disable:next identifier_name
    public let y: Double
    public let width: Double
    public let height: Double
}

public enum ScreenTargetQuery: Sendable, Equatable {
    case windowId(UInt32)
    case app(String, title: String?)
}

public struct ScreenWindowInfo: Codable, Sendable, Equatable {
    public let windowId: UInt32
    public let appName: String
    public let bundleId: String?
    public let pid: Int32
    public let title: String?
    public let frame: ScreenRect
    public let onScreen: Bool
    /// WindowServer layer used to filter non-normal helper windows; omitted from JSON output.
    public let windowLayer: Int

    public init(
        windowId: UInt32, appName: String, bundleId: String?, pid: Int32, title: String?,
        frame: ScreenRect, onScreen: Bool, windowLayer: Int = 0
    ) {
        self.windowId = windowId
        self.appName = appName
        self.bundleId = bundleId
        self.pid = pid
        self.title = title
        self.frame = frame
        self.onScreen = onScreen
        self.windowLayer = windowLayer
    }

    private enum CodingKeys: String, CodingKey {
        case windowId, appName, bundleId, pid, title, frame, onScreen
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        windowId = try container.decode(UInt32.self, forKey: .windowId)
        appName = try container.decode(String.self, forKey: .appName)
        bundleId = try container.decodeIfPresent(String.self, forKey: .bundleId)
        pid = try container.decode(Int32.self, forKey: .pid)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        frame = try container.decode(ScreenRect.self, forKey: .frame)
        onScreen = try container.decodeIfPresent(Bool.self, forKey: .onScreen) ?? true
        windowLayer = 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(windowId, forKey: .windowId)
        try container.encode(appName, forKey: .appName)
        try container.encodeIfPresent(bundleId, forKey: .bundleId)
        try container.encode(pid, forKey: .pid)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(frame, forKey: .frame)
        if !onScreen {
            try container.encode(false, forKey: .onScreen)
        }
    }
}

public enum ScreenImageFormat: String, Codable, Sendable, Equatable, CaseIterable {
    case jpeg, png

    var fileExtension: String { self == .jpeg ? "jpg" : "png" }
}

public struct ScreenCaptureRenderOptions: Sendable, Equatable {
    public let maxDimension: Int                    // 256...4096, default 2048
    public let crop: ScreenRect?
    public let showCursor: Bool
    public let includeShadows: Bool
    public let includeChildWindows: Bool

    package init(
        maxDimension: Int, crop: ScreenRect?, showCursor: Bool, includeShadows: Bool, includeChildWindows: Bool
    ) {
        self.maxDimension = maxDimension
        self.crop = crop
        self.showCursor = showCursor
        self.includeShadows = includeShadows
        self.includeChildWindows = includeChildWindows
    }
}

public struct ScreenCaptureReceipt: Codable, Sendable, Equatable {
    public let path: String?
    public let format: ScreenImageFormat?
    public let dimensions: String?
    public let bytes: Int?
    public let windowId: UInt32
    public let appName: String
    public let bundleId: String?
    public var document: SmithRecognizedDocument? { extractedDocument?.document }
    let extractedDocument: ScreenDocumentFields?
    public let error: SmithErrorPayload?

    init(
        path: String, format: ScreenImageFormat, dimensions: String, bytes: Int,
        windowId: UInt32, appName: String, bundleId: String?, extractedDocument: ScreenDocumentFields?
    ) {
        self.path = path
        self.format = format
        self.dimensions = dimensions
        self.bytes = bytes
        self.windowId = windowId
        self.appName = appName
        self.bundleId = bundleId
        self.extractedDocument = extractedDocument
        self.error = nil
    }

    init(failedWindow: ScreenWindowInfo, error: SmithErrorPayload) {
        self.path = nil
        self.format = nil
        self.dimensions = nil
        self.bytes = nil
        self.windowId = failedWindow.windowId
        self.appName = failedWindow.appName
        self.bundleId = failedWindow.bundleId
        self.extractedDocument = nil
        self.error = error.withoutBuildInfo
    }

    private enum CodingKeys: String, CodingKey {
        case path, format, dimensions, bytes, windowId, appName, bundleId
        case extractedDocument = "document"
        case error
    }
}

/// The Screen Snapshot wire format omits empty optional collections.
struct ScreenDocumentFields: Codable, Sendable, Equatable {
    let text: String
    let paragraphs: [String]?
    let tables: [SmithRecognizedTable]?
    let lists: [SmithRecognizedList]?
    let barcodes: [SmithRecognizedBarcode]?

    init(_ document: SmithRecognizedDocument) {
        text = document.text
        paragraphs = document.paragraphs.isEmpty ? nil : document.paragraphs
        tables = document.tables.isEmpty ? nil : document.tables
        lists = document.lists.isEmpty ? nil : document.lists
        barcodes = document.barcodes.isEmpty ? nil : document.barcodes
    }

    var document: SmithRecognizedDocument {
        SmithRecognizedDocument(text: text, paragraphs: paragraphs ?? [], tables: tables ?? [],
                                lists: lists ?? [], barcodes: barcodes ?? [])
    }
}
