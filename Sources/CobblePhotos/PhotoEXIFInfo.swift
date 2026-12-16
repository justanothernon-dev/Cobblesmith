import Foundation

/// Camera, lens, and video stream EXIF metadata from `ZEXTENDEDATTRIBUTES`.
/// Fields already present at top-level on `PhotoAssetDetail` (`creationDate`, `durationSeconds`,
/// `orientation`, `timezoneName`) are omitted here, `fps` is rounded to 1 decimal, and `flashFired`
/// is omitted when false.
public struct PhotoEXIFInfo: Encodable, Sendable, Equatable {
    public let cameraMake: String?
    public let cameraModel: String?
    public let lensModel: String?
    public let iso: Int?
    public let aperture: Double?
    public let shutterSpeed: Double?
    public let focalLength: Double?
    public let focalLength35mm: Int?
    public let flashFired: Bool?
    public let codec: String?
    public let fps: Double?
    public let bitrate: Int64?
    public let exposureBias: Double?
    public let meteringMode: Int?
    public let whiteBalance: Int?
    public let digitalZoomRatio: Double?
    public let location: PhotoCoordinate?
    public let sampleRate: Int?
    public let trackFormat: Int?

    public init(
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        lensModel: String? = nil,
        iso: Int? = nil,
        aperture: Double? = nil,
        shutterSpeed: Double? = nil,
        focalLength: Double? = nil,
        focalLength35mm: Int? = nil,
        flashFired: Bool? = nil,
        codec: String? = nil,
        fps: Double? = nil,
        bitrate: Int64? = nil,
        exposureBias: Double? = nil,
        meteringMode: Int? = nil,
        whiteBalance: Int? = nil,
        digitalZoomRatio: Double? = nil,
        location: PhotoCoordinate? = nil,
        sampleRate: Int? = nil,
        trackFormat: Int? = nil
    ) {
        self.cameraMake = nonEmpty(cameraMake)
        self.cameraModel = nonEmpty(cameraModel)
        self.lensModel = nonEmpty(lensModel)
        self.iso = iso
        self.aperture = aperture
        self.shutterSpeed = shutterSpeed
        self.focalLength = focalLength
        self.focalLength35mm = focalLength35mm
        self.flashFired = flashFired == true ? true : nil
        self.codec = nonEmpty(codec)
        self.fps = roundedOneDecimalPositive(fps)
        self.bitrate = bitrate
        self.exposureBias = exposureBias
        self.meteringMode = meteringMode
        self.whiteBalance = whiteBalance
        self.digitalZoomRatio = digitalZoomRatio
        self.location = location
        self.sampleRate = sampleRate
        self.trackFormat = trackFormat
    }

    public var isEmpty: Bool {
        cameraMake == nil && cameraModel == nil && lensModel == nil && iso == nil
            && aperture == nil && shutterSpeed == nil && focalLength == nil && focalLength35mm == nil
            && flashFired == nil && codec == nil && fps == nil && bitrate == nil
            && exposureBias == nil && meteringMode == nil && whiteBalance == nil && digitalZoomRatio == nil
            && location == nil && sampleRate == nil && trackFormat == nil
    }
}

func roundedOneDecimalPositive(_ value: Double?) -> Double? {
    guard let value, value.isFinite, value > 0 else { return nil }
    let rounded = (value * 10).rounded() / 10
    return rounded > 0 ? rounded : nil
}
