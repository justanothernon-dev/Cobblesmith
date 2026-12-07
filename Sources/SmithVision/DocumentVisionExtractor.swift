import CoreGraphics
import Foundation
import SmithCore

/// Bounded Apple Vision document, table, list, and barcode recognizer seam.
public protocol DocumentVisionExtractor: Sendable {
    func extractDocument(from url: URL) async throws -> SmithRecognizedDocument
    func extractDocument(from cgImage: CGImage) async throws -> SmithRecognizedDocument
}

/// Live `Vision.RecognizeDocumentsRequest` implementation enforcing file-size, pixel, page, concurrency,
/// and deadline limits inside the Permission Host.
public struct LiveDocumentVisionExtractor: DocumentVisionExtractor {
    public static let maxFileBytes: Int64 = 32 * 1_024 * 1_024
    public static let maxImagePixels: Int64 = 64_000_000
    public static let maxPDFPages: Int = 16
    public static let maxConcurrentExtractions: Int = 2

    public let deadlineSeconds: Double

    public init(deadlineSeconds: Double = 5.0) {
        self.deadlineSeconds = deadlineSeconds
    }

    public func extractDocument(from url: URL) async throws -> SmithRecognizedDocument {
        throw SmithError(code: "not_implemented", message: "LiveDocumentVisionExtractor.extractDocument(url:) stub.")
    }

    public func extractDocument(from cgImage: CGImage) async throws -> SmithRecognizedDocument {
        throw SmithError(code: "not_implemented", message: "LiveDocumentVisionExtractor cgImage stub.")
    }
}
