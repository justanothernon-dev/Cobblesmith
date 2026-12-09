import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import SmithCore
import SmithVision
import Testing
import UniformTypeIdentifiers
import Vision

@Suite("SmithVision Bounded Document Extraction Acceptance")
struct DocumentVisionExtractorTests {
    @Test("Extracts structured text and both QR and Code128 barcodes from one document scan")
    func extractsStructuredContentAndBarcodeFromSyntheticScan() async throws {
        let dir = try makeTempDir(prefix: "smith-vision-fixture")
        defer { try? FileManager.default.removeItem(at: dir) }

        let imageURL = dir.appendingPathComponent("synthetic-receipt.png")
        try Self.writeSyntheticReceiptPNG(to: imageURL, qrPayload: "https://example.test/receipt-42")

        #expect(LiveDocumentVisionExtractor().deadlineSeconds == 5.0)
        let extractor = LiveDocumentVisionExtractor(deadlineSeconds: 60.0)
        let document: SmithRecognizedDocument
        do {
            document = try await extractor.extractDocument(from: imageURL)
        } catch let failure as SmithError
            where failure.code == "vision_extraction_failed" &&
                failure.message == "Vision could not read the document." {
            guard await Self.recordKnownHostedVisionIssue(at: imageURL) else { throw failure }
            return
        }

        #expect(!document.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(document.text.localizedCaseInsensitiveContains("Apples")
            || document.paragraphs.contains { $0.localizedCaseInsensitiveContains("Apples") })
        #expect(!document.tables.isEmpty || !document.paragraphs.isEmpty || !document.lists.isEmpty)
        #expect(document.barcodes.contains { $0.payload == "https://example.test/receipt-42" })
        #expect(document.barcodes.contains {
            $0.payload == "RECEIPT-42" && $0.symbology.lowercased().contains("code128")
        })
    }

    /// Check the underlying Vision error before accepting the exception on the affected runner image.
    private static func recordKnownHostedVisionIssue(at imageURL: URL) async -> Bool {
        let process = ProcessInfo.processInfo
        let version = process.operatingSystemVersion
        guard process.environment["RUNNER_ENVIRONMENT"] == "github-hosted",
              version.majorVersion == 27, version.minorVersion == 0, version.patchVersion == 1 else {
            return false
        }
        do {
            _ = try await RecognizeDocumentsRequest().perform(on: imageURL)
            return false
        } catch {
            let native = error as NSError
            guard native.domain == "TextRecognition.CRImageReaderError", native.code == 9 else { return false }
            withKnownIssue("Apple document recognition returns CRImageReaderError 9 on hosted macOS 27.0.1.") {
                Issue.record(error)
            }
            return true
        }
    }

    @Test("Rejects >32 MiB files, >16-page PDFs, and >64 MP images with vision_input_too_large")
    func rejectsOversizedInputsWithVisionInputTooLarge() async throws {
        let dir = try makeTempDir(prefix: "smith-vision-bounds")
        defer { try? FileManager.default.removeItem(at: dir) }
        let extractor = LiveDocumentVisionExtractor()

        let oversizedFile = dir.appendingPathComponent("oversized.png")
        FileManager.default.createFile(atPath: oversizedFile.path, contents: nil)
        let handle = try FileHandle(forWritingTo: oversizedFile)
        try handle.truncate(atOffset: UInt64(LiveDocumentVisionExtractor.maxFileBytes + 1_024))
        try handle.close()
        await assertVisionTooLarge {
            _ = try await extractor.extractDocument(from: oversizedFile)
        }

        let pdfURL = dir.appendingPathComponent("seventeen-pages.pdf")
        try Self.writeMultiPagePDF(to: pdfURL, pageCount: 17)
        await assertVisionTooLarge {
            _ = try await extractor.extractDocument(from: pdfURL)
        }

        let hugeImage = try Self.makeBlankCGImage(width: 9_000, height: 8_000)
        await assertVisionTooLarge {
            _ = try await extractor.extractDocument(from: hugeImage)
        }
    }

    private func assertVisionTooLarge(_ operation: () async throws -> Void) async {
        do {
            try await operation()
            Issue.record("Expected vision_input_too_large SmithError")
        } catch let error as SmithError {
            #expect(error.code == "vision_input_too_large")
            #expect(error.exitCode == .usageError)
        } catch {
            Issue.record("Expected SmithError(vision_input_too_large), got \(error)")
        }
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makeBlankCGImage(width: Int, height: Int) throws -> CGImage {
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        return try #require(ctx.makeImage())
    }

    private static func writeMultiPagePDF(to url: URL, pageCount: Int) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 200, height: 200)
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for _ in 0..<pageCount {
            pdf.beginPDFPage(nil)
            pdf.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
            pdf.fill(mediaBox)
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }

    private static func writeSyntheticReceiptPNG(to url: URL, qrPayload: String) throws {
        let size = NSSize(width: 1_200, height: 900)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSBezierPath.fill(NSRect(origin: .zero, size: size))

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 36),
            .foregroundColor: NSColor.black
        ]
        let cellAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 28, weight: .medium),
            .foregroundColor: NSColor.black
        ]
        ("Store Receipt Summary" as NSString).draw(at: NSPoint(x: 60, y: 810), withAttributes: titleAttrs)
        Self.drawTableGrid(rows: [
            ["Item", "Qty", "Price"],
            ["Apples", "12", "18.00"],
            ["Pears", "24", "36.00"]
        ], attributes: cellAttrs)
        ("- Packed in crate A\n- Checked at dock B" as NSString).draw(
            in: NSRect(x: 60, y: 260, width: 650, height: 140),
            withAttributes: cellAttrs
        )
        if let qrCG = Self.makeQRCodeImage(payload: qrPayload) {
            NSImage(cgImage: qrCG, size: NSSize(width: 240, height: 240))
                .draw(in: NSRect(x: 860, y: 80, width: 240, height: 240))
        }
        let code128 = try #require(CIFilter(name: "CICode128BarcodeGenerator"))
        code128.setValue(Data("RECEIPT-42".utf8), forKey: "inputMessage")
        let barcode = try #require(code128.outputImage)
        let scaled = barcode.transformed(by: CGAffineTransform(scaleX: 3, y: 5))
        let codeImage = try #require(CIContext().createCGImage(scaled, from: scaled.extent))
        NSImage(cgImage: codeImage, size: scaled.extent.size)
            .draw(in: NSRect(origin: NSPoint(x: 80, y: 80), size: scaled.extent.size))
        image.unlockFocus()

        var rect = NSRect(origin: .zero, size: size)
        let cgImage = try #require(image.cgImage(forProposedRect: &rect, context: nil, hints: nil))
        let pngType = UTType.png.identifier as CFString
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, pngType, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    private static func drawTableGrid(rows: [[String]], attributes: [NSAttributedString.Key: Any]) {
        NSColor.black.setStroke()
        let startX: CGFloat = 60
        let topY: CGFloat = 760
        let colWidth: CGFloat = 220
        let rowHeight: CGFloat = 70
        for (rowIdx, row) in rows.enumerated() {
            let cellY = topY - CGFloat(rowIdx + 1) * rowHeight
            for (colIdx, text) in row.enumerated() {
                let rect = NSRect(x: startX + CGFloat(colIdx) * colWidth, y: cellY, width: colWidth, height: rowHeight)
                let border = NSBezierPath(rect: rect)
                border.lineWidth = 2.0
                border.stroke()
                (text as NSString).draw(at: NSPoint(x: rect.minX + 16, y: rect.minY + 18), withAttributes: attributes)
            }
        }
    }

    private static func makeQRCodeImage(payload: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else {
            return nil
        }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
