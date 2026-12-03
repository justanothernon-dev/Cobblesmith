import Foundation

/// Camera, lens, and video stream EXIF metadata from `ZEXTENDEDATTRIBUTES`.
public struct PhotoEXIFInfo: Codable, Sendable, Equatable {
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
    public let orientation: Int?
    public let creationDate: Date?
    public let timezoneOffsetSeconds: Int?
    public let timezoneName: String?
    public let location: PhotoCoordinate?
    public let duration: Double?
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
        orientation: Int? = nil,
        creationDate: Date? = nil,
        timezoneOffsetSeconds: Int? = nil,
        timezoneName: String? = nil,
        location: PhotoCoordinate? = nil,
        duration: Double? = nil,
        sampleRate: Int? = nil,
        trackFormat: Int? = nil
    ) {
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.iso = iso
        self.aperture = aperture
        self.shutterSpeed = shutterSpeed
        self.focalLength = focalLength
        self.focalLength35mm = focalLength35mm
        self.flashFired = flashFired
        self.codec = codec
        self.fps = fps
        self.bitrate = bitrate
        self.exposureBias = exposureBias
        self.meteringMode = meteringMode
        self.whiteBalance = whiteBalance
        self.digitalZoomRatio = digitalZoomRatio
        self.orientation = orientation
        self.creationDate = creationDate
        self.timezoneOffsetSeconds = timezoneOffsetSeconds
        self.timezoneName = timezoneName
        self.location = location
        self.duration = duration
        self.sampleRate = sampleRate
        self.trackFormat = trackFormat
    }
}
