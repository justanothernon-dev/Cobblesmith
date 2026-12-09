import Foundation

/// Camera, lens, and video stream EXIF metadata from `ZEXTENDEDATTRIBUTES`.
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
    public let orientation: Int?
    public let creationDate: Date?
    public let timezoneOffsetSeconds: Int?
    public let timezoneName: String?
    public let location: PhotoCoordinate?
    public let duration: Double?
    public let sampleRate: Int?
    public let trackFormat: Int?
}
