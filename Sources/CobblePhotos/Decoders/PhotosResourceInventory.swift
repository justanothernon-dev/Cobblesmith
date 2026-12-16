// Copyright (c) 2021 Andreas Bentele
// EXIF and resource projection follows the PhotosExporter metadata inventory (MIT).

struct PhotoResourceAvailabilities: Sendable, Equatable {
    let original: PhotoResourceAvailability?
    let edited: PhotoResourceAvailability?
    let pairedVideo: PhotoResourceAvailability?
}

struct PhotosResourceInventory {
    let store: PhotosSQLiteStore

    func exif(assetKey: Int) throws -> PhotoEXIFInfo? {
        let columns = try store.columns(in: "ZEXTENDEDATTRIBUTES")
        guard columns.contains("ZASSET") else { return nil }
        guard let info = try store.rows("""
            SELECT * FROM ZEXTENDEDATTRIBUTES WHERE ZASSET = ? ORDER BY Z_PK LIMIT 1
            """, [String(assetKey)]) { row in
                PhotoEXIFInfo(
                    cameraMake: row.string("ZCAMERAMAKE"),
                    cameraModel: row.string("ZCAMERAMODEL"),
                    lensModel: row.string("ZLENSMODEL"),
                    iso: row.integer("ZISO"),
                    aperture: row.number("ZAPERTURE"),
                    shutterSpeed: row.number("ZSHUTTERSPEED"),
                    focalLength: row.number("ZFOCALLENGTH"),
                    focalLength35mm: row.integer("ZFOCALLENGTHIN35MM"),
                    flashFired: row.integer("ZFLASHFIRED").map { $0 != 0 },
                    codec: row.string("ZCODEC"),
                    fps: row.number("ZFPS"),
                    bitrate: row.integer("ZBITRATE").map(Int64.init)
                        ?? row.number("ZBITRATE").flatMap { Int64(exactly: $0.rounded()) },
                    exposureBias: row.number("ZEXPOSUREBIAS"),
                    meteringMode: row.integer("ZMETERINGMODE"),
                    whiteBalance: row.integer("ZWHITEBALANCE"),
                    digitalZoomRatio: row.number("ZDIGITALZOOMRATIO"),
                    location: PhotosModelConstants.coordinate(row),
                    sampleRate: row.integer("ZSAMPLERATE"),
                    trackFormat: row.integer("ZTRACKFORMAT")
                )
            }.first, !info.isEmpty else { return nil }
        return info
    }

    func availabilities(assetKey: Int) throws -> PhotoResourceAvailabilities {
        let columns = try store.columns(in: "ZINTERNALRESOURCE")
        guard columns.contains("ZASSET") else {
            return PhotoResourceAvailabilities(original: nil, edited: nil, pairedVideo: nil)
        }
        var primaryOriginal: PhotoResourceAvailability?
        var fallbackOriginal: PhotoResourceAvailability?
        var edited: PhotoResourceAvailability?
        var pairedVideo: PhotoResourceAvailability?
        try store.forEachRow("""
            SELECT ZDATASTORESUBTYPE, ZLOCALAVAILABILITY, ZREMOTEAVAILABILITY
            FROM ZINTERNALRESOURCE WHERE ZASSET = ? ORDER BY ZDATASTORESUBTYPE, Z_PK
            """, [String(assetKey)]) { row in
                let availability: PhotoResourceAvailability = switch (
                    row.integer("ZLOCALAVAILABILITY"), row.integer("ZREMOTEAVAILABILITY")
                ) {
                case (1, _): .local
                case (_, 1): .remote
                default: .unavailable
                }
                switch row.integer("ZDATASTORESUBTYPE") {
                case 1:
                    primaryOriginal = Self.merge(primaryOriginal, availability)
                case 8, 17:
                    fallbackOriginal = Self.merge(fallbackOriginal, availability)
                case 2:
                    edited = Self.merge(edited, availability)
                case 18:
                    pairedVideo = Self.merge(pairedVideo, availability)
                default:
                    break
                }
            }
        return PhotoResourceAvailabilities(
            original: primaryOriginal ?? fallbackOriginal,
            edited: edited,
            pairedVideo: pairedVideo
        )
    }

    private static func merge(
        _ current: PhotoResourceAvailability?, _ candidate: PhotoResourceAvailability
    ) -> PhotoResourceAvailability {
        switch (current, candidate) {
        case (.local, _), (_, .local): .local
        case (.remote, _), (_, .remote): .remote
        default: .unavailable
        }
    }
}
