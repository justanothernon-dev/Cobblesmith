// Copyright (c) 2021 Andreas Bentele
// EXIF and resource projection follows the PhotosExporter metadata inventory (MIT).
struct PhotosResourceInventory {
    let store: PhotosSQLiteStore

    func exif(assetKey: Int) throws -> PhotoEXIFInfo? {
        let columns = try store.columns(in: "ZEXTENDEDATTRIBUTES")
        guard columns.contains("ZASSET") else { return nil }
        return try store.rows("""
            SELECT * FROM ZEXTENDEDATTRIBUTES WHERE ZASSET = ? ORDER BY Z_PK LIMIT 1
            """, [String(assetKey)]) { row in
                PhotoEXIFInfo(
                    cameraMake: row.string("ZCAMERAMAKE"), cameraModel: row.string("ZCAMERAMODEL"),
                    lensModel: row.string("ZLENSMODEL"), iso: row.integer("ZISO"),
                    aperture: row.number("ZAPERTURE"), shutterSpeed: row.number("ZSHUTTERSPEED"),
                    focalLength: row.number("ZFOCALLENGTH"), focalLength35mm: row.integer("ZFOCALLENGTHIN35MM"),
                    flashFired: row.integer("ZFLASHFIRED").map { $0 != 0 }, codec: row.string("ZCODEC"),
                    fps: row.number("ZFPS"), bitrate: row.integer("ZBITRATE").map(Int64.init)
                        ?? row.number("ZBITRATE").flatMap { Int64(exactly: $0.rounded()) },
                    exposureBias: row.number("ZEXPOSUREBIAS"), meteringMode: row.integer("ZMETERINGMODE"),
                    whiteBalance: row.integer("ZWHITEBALANCE"), digitalZoomRatio: row.number("ZDIGITALZOOMRATIO"),
                    orientation: row.integer("ZORIENTATION"), creationDate: row.date("ZDATECREATED"),
                    timezoneOffsetSeconds: row.integer("ZTIMEZONEOFFSET"), timezoneName: row.string("ZTIMEZONENAME"),
                    location: PhotosModelConstants.coordinate(row), duration: row.number("ZDURATION"),
                    sampleRate: row.integer("ZSAMPLERATE"), trackFormat: row.integer("ZTRACKFORMAT")
                )
            }.first
    }

    func resources(assetKey: Int) throws -> [PhotoResourceItem] {
        let columns = try store.columns(in: "ZINTERNALRESOURCE")
        guard columns.contains("ZASSET") else { return [] }
        return try store.rows("""
            SELECT * FROM ZINTERNALRESOURCE WHERE ZASSET = ? ORDER BY ZDATASTORESUBTYPE, Z_PK
            """, [String(assetKey)]) { row in
                let availability: PhotoResourceAvailability = switch (
                    row.integer("ZLOCALAVAILABILITY"), row.integer("ZREMOTEAVAILABILITY")
                ) {
                case (1, _): .local
                case (_, 1): .remote
                default: .unavailable
                }
                return PhotoResourceItem(
                    role: Self.role(row.integer("ZDATASTORESUBTYPE")),
                    uti: CompactUTITable.identifier(row.string("ZCOMPACTUTI")),
                    byteSize: row.integer("ZDATALENGTH").map(Int64.init), availability: availability
                )
            }
    }

    private static func role(_ subtype: Int?) -> String {
        switch subtype {
        case 1: "original"
        case 2: "edited"
        case 8: "sharedVideo"
        case 17: "alternateOriginal"
        case 18: "pairedVideo"
        default: "unknown"
        }
    }
}
