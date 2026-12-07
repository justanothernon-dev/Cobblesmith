import Foundation
import SmithCore
import UniformTypeIdentifiers

package enum ScreenOptionValidation {
    static func usage(_ message: String) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError)
    }

    package static func crop(_ value: String) throws -> ScreenRect {
        let fields = value.split(separator: ",", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard fields.count == 4, numbers.count == 4 else { throw usage("--crop expects x,y,width,height.") }
        let rect = ScreenRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        try validateCrop(rect)
        return rect
    }

    static func validateCrop(_ rect: ScreenRect) throws {
        guard [rect.x, rect.y, rect.width, rect.height].allSatisfy(\.isFinite),
              rect.x >= 0, rect.y >= 0, rect.width > 0, rect.height > 0 else {
            throw usage("--crop requires a nonnegative origin and positive, finite dimensions.")
        }
    }

    // swiftlint:disable:next function_parameter_count
    package static func validateCapture(
        windowId: UInt32, out: String, format: ScreenImageFormat, options: ScreenCaptureRenderOptions,
        extract: Bool, wrap: Bool
    ) throws {
        guard windowId > 0 else { throw usage("Provide a positive window ID.") }
        guard (256...4096).contains(options.maxDimension) else { throw usage("--max-dimension must be 256...4096.") }
        guard !wrap || extract else { throw usage("--wrap-untrusted requires --extract-document.") }
        guard !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !out.hasSuffix("/") else {
            throw usage("--out requires a file path.")
        }
        let suffix = (out as NSString).pathExtension.lowercased()
        if !suffix.isEmpty, let type = UTType(filenameExtension: suffix), type.isDeclared, type != format.uniformType {
            throw usage("--format must match the output file extension.")
        }
        if let crop = options.crop { try validateCrop(crop) }
    }

    package static func validateLimit(_ limit: Int) throws {
        guard (1...200).contains(limit) else { throw usage("--limit must be 1...200.") }
    }
}
