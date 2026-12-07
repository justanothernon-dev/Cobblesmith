import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SmithCore
import Synchronization
import Vision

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

    private static let activeExtractions = Mutex(0)
    /// PDF pages render at 200 dpi, scaled down for oversized pages so one page stays within this budget.
    private static let pdfScale: CGFloat = 200 / 72
    private static let maxRenderedPagePixels: CGFloat = 16_000_000

    public let deadlineSeconds: Double

    public init(deadlineSeconds: Double = 5.0) {
        self.deadlineSeconds = deadlineSeconds
    }

    public func extractDocument(from url: URL) async throws -> SmithRecognizedDocument {
        try await bounded {
            let data = try Self.readRegularFileNoFollow(at: url.path)
            return data.starts(with: Data("%PDF".utf8))
                ? try await Self.recognizePDF(data)
                : try await Self.recognizeImage(data)
        }
    }

    public func extractDocument(from data: Data) async throws -> SmithRecognizedDocument {
        guard Int64(data.count) <= Self.maxFileBytes else {
            throw Self.tooLarge("The file exceeds the 32 MiB limit.")
        }
        return try await bounded {
            data.starts(with: Data("%PDF".utf8))
                ? try await Self.recognizePDF(data)
                : try await Self.recognizeImage(data)
        }
    }

    private static func readRegularFileNoFollow(at path: String) throws -> Data {
        let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw Self.failed("The input is not a readable file.")
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw Self.failed("The input is not a readable file.")
        }
        guard Int64(info.st_size) <= Self.maxFileBytes else {
            throw Self.tooLarge("The file exceeds the 32 MiB limit.")
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw Self.failed("The input could not be read.") }
            if count == 0 { break }
            guard Int64(data.count + count) <= Self.maxFileBytes else {
                throw Self.tooLarge("The file exceeds the 32 MiB limit.")
            }
            data.append(buffer, count: count)
        }
        return data
    }

    public func extractDocument(from cgImage: CGImage) async throws -> SmithRecognizedDocument {
        try Self.checkPixels(width: cgImage.width, height: cgImage.height)
        return try await bounded { try await Self.recognize(cgImage) }
    }

    // MARK: - Limits

    /// Applies the concurrency limit and deadline. The caller gets the deadline error on time, while a Vision
    /// request already in flight runs on and keeps its slot until it returns.
    private func bounded(
        _ operation: @escaping @Sendable () async throws -> SmithRecognizedDocument
    ) async throws -> SmithRecognizedDocument {
        let (stream, continuation) = AsyncThrowingStream<SmithRecognizedDocument, any Error>.makeStream()
        let work = Task {
            do {
                try await Self.acquireSlot()
                defer { Self.activeExtractions.withLock { $0 -= 1 } }
                continuation.yield(try await operation())
                continuation.finish()
            } catch let error as SmithError {
                continuation.finish(throwing: error)
            } catch {
                continuation.finish(throwing: Self.failed("Vision could not read the document."))
            }
        }
        let timer = Task {
            try await Task.sleep(for: .seconds(deadlineSeconds))
            continuation.finish(throwing: Self.failed("Document extraction passed its deadline."))
        }
        defer {
            work.cancel()
            timer.cancel()
        }
        for try await document in stream {
            return document
        }
        throw CancellationError()
    }

    private static func acquireSlot() async throws {
        while true {
            try Task.checkCancellation()
            let acquired = activeExtractions.withLock { active in
                guard active < maxConcurrentExtractions else { return false }
                active += 1
                return true
            }
            if acquired { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func checkPixels(width: Int, height: Int) throws {
        let (pixels, overflow) = Int64(width).multipliedReportingOverflow(by: Int64(height))
        guard !overflow, pixels <= maxImagePixels else {
            throw tooLarge("The image exceeds the 64 megapixel limit.")
        }
    }

    private static func tooLarge(_ message: String) -> SmithError {
        SmithError(code: "vision_input_too_large", message: message, exitCode: .usageError)
    }

    private static func failed(_ message: String) -> SmithError {
        SmithError(
            code: "vision_extraction_failed", message: message,
            exitCode: .runtimeOrUncertainFailure, retrySafe: true
        )
    }

    // MARK: - Recognition

    private static func recognizeImage(_ data: Data) async throws -> SmithRecognizedDocument {
        // Dimensions come from the header, before any pixels are decoded.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw failed("The file is not a supported image or PDF.")
        }
        try checkPixels(width: width, height: height)
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw failed("The image could not be decoded.")
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:))
        return try await recognize(image, orientation: orientation)
    }

    private static func recognizePDF(_ data: Data) async throws -> SmithRecognizedDocument {
        guard let provider = CGDataProvider(data: data as CFData),
              let pdf = CGPDFDocument(provider), pdf.isUnlocked, pdf.numberOfPages > 0 else {
            throw failed("The PDF is damaged, empty, or password protected.")
        }
        guard pdf.numberOfPages <= maxPDFPages else {
            throw tooLarge("The PDF exceeds the 16 page limit.")
        }
        var pages: [SmithRecognizedDocument] = []
        for number in 1...pdf.numberOfPages {
            try Task.checkCancellation()
            guard let page = pdf.page(at: number) else { throw failed("A PDF page could not be read.") }
            pages.append(try await recognize(render(page)))
        }
        return SmithRecognizedDocument(
            text: pages.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n"),
            paragraphs: pages.flatMap(\.paragraphs),
            tables: pages.flatMap(\.tables),
            lists: pages.flatMap(\.lists),
            barcodes: pages.flatMap(\.barcodes)
        )
    }

    private static func render(_ page: CGPDFPage) throws -> CGImage {
        let box = page.getBoxRect(.cropBox)
        let isSideways = abs(page.rotationAngle) % 180 == 90
        let size = isSideways ? CGSize(width: box.height, height: box.width) : box.size
        guard size.width > 0, size.height > 0 else { throw failed("A PDF page has no area.") }
        let scale = min(pdfScale, (maxRenderedPagePixels / (size.width * size.height)).squareRoot())
        let width = max(1, Int(size.width * scale))
        let height = max(1, Int(size.height * scale))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw failed("A PDF page could not be rendered.")
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // `getDrawingTransform` never scales up, so scale first and fit into the unscaled page rectangle.
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(
            .cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true
        ))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw failed("A PDF page could not be rendered.") }
        return image
    }

    private static func recognize(
        _ image: CGImage, orientation: CGImagePropertyOrientation? = nil
    ) async throws -> SmithRecognizedDocument {
        // The first request in a process can spend far longer than the deadline loading Apple's model, and
        // cancelling it abandons that load. An unstructured task lets it finish so a retry can succeed.
        let observations = try await Task {
            try await RecognizeDocumentsRequest().perform(on: image, orientation: orientation)
        }.value
        let containers = observations.map(\.document)
        var barcodes = containers.flatMap(\.barcodes)
        if barcodes.isEmpty {
            barcodes = try await DetectBarcodesRequest().perform(on: image, orientation: orientation)
        }
        return SmithRecognizedDocument(
            text: containers.map(\.text.transcript).joined(separator: "\n"),
            paragraphs: containers.flatMap(\.paragraphs).map(\.transcript),
            tables: containers.flatMap(\.tables).map { table in
                SmithRecognizedTable(
                    rows: table.rows.map { row in
                        row.map { cell in
                            SmithRecognizedTableCell(
                                rowRange: cell.rowRange, columnRange: cell.columnRange,
                                text: cell.content.text.transcript
                            )
                        }
                    },
                    rowCount: table.rows.count,
                    columnCount: table.columns.count
                )
            },
            lists: containers.flatMap(\.lists).map { SmithRecognizedList(items: $0.items.map(\.itemString)) },
            barcodes: barcodes.compactMap { barcode in
                barcode.payloadString.map {
                    SmithRecognizedBarcode(symbology: String(describing: barcode.symbology), payload: $0)
                }
            }
        )
    }
}
