import Foundation
import SmithCore

extension SchemaCatalog {
    // MARK: - Photos Targets

    static var photosTargets: [SchemaTargetDescriptor] {
        let verbs = [
            "libraries", "query", "get", "albums", "people", "duplicates",
            "export", "import", "edit", "album.create", "album.add", "album.remove"
        ]
        return verbs.map { verb in
            SchemaTargetDescriptor(
                id: "photos.\(verb)",
                kind: "command",
                title: "cobble photos \(verb) Output",
                defaultView: verb == "get" ? .full : .summary,
                build: { photosSchema(verb: verb, view: $0) }
            )
        }
    }

    private static func photosSchema(verb: String, view: OutputView) -> JSONValue {
        var extras: [String: JSONValue] = [
            "libraryPath": SchemaBuilder.string("Emitted only for an explicit non-system --library.")
        ]
        if verb == "duplicates" {
            extras["totalReclaimableBytes"] = SchemaBuilder.integer("Estimated bytes reclaimable across all groups.")
        }
        return SchemaBuilder.listResponse(
            id: "photos.\(verb)",
            title: "cobble photos \(verb) Output",
            description: "Photos list response for cobble photos \(verb) (\(view.rawValue) view).",
            outcomeExtras: extras,
            item: photosItemSchema(verb: verb, view: view)
        )
    }

    private static func photosItemSchema(verb: String, view: OutputView) -> JSONValue {
        switch verb {
        case "libraries":
            return SchemaBuilder.object(
                properties: [
                    "path": SchemaBuilder.string(), "name": SchemaBuilder.string(),
                    "isSystemLibrary": SchemaBuilder.boolean(), "exists": SchemaBuilder.boolean(),
                    "modelVersion": SchemaBuilder.integer(),
                    "sources": SchemaBuilder.array(items: SchemaBuilder.string())
                ],
                required: ["path", "name", "isSystemLibrary", "exists", "sources"],
                additionalProperties: .bool(false)
            )
        case "query":
            return photoAssetSchema(view: view)
        case "get":
            return photoAssetDetailSchema(view: view)
        case "albums":
            return photoAlbumSchema(view: view)
        case "people":
            return photoPersonSchema()
        case "duplicates":
            return SchemaBuilder.object(
                properties: [
                    "keeper": photoAssetSchema(view: view),
                    "extras": SchemaBuilder.array(items: photoAssetSchema(view: view)),
                    "matchKind": SchemaBuilder.string(enumValues: ["exact", "sha256", "perceptual"]),
                    "bytesPerCopy": SchemaBuilder.integer(), "reclaimableBytes": SchemaBuilder.integer()
                ],
                required: ["keeper", "extras", "matchKind", "bytesPerCopy", "reclaimableBytes"],
                additionalProperties: .bool(false)
            )
        case "export":
            return photoExportReceiptSchema()
        case "import":
            return photoImportReceiptSchema()
        case "edit":
            return photoEditReceiptSchema()
        default: // album.create, album.add, album.remove
            return photoAlbumWriteReceiptSchema()
        }
    }

    private static func photoAlbumSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string(), "title": SchemaBuilder.string(),
            "kind": SchemaBuilder.string(enumValues: ["user", "shared"]),
            "path": SchemaBuilder.string(), "assetCount": SchemaBuilder.integer(),
            "startDate": SchemaBuilder.string(), "endDate": SchemaBuilder.string(),
            "owner": SchemaBuilder.string(), "commentCount": SchemaBuilder.integer(),
            "likeCount": SchemaBuilder.integer()
        ]
        if view == .full {
            properties["folderPath"] = SchemaBuilder.string()
            properties["participants"] = SchemaBuilder.array(items: SchemaBuilder.anyObject())
        }
        return SchemaBuilder.object(
            properties: properties,
            required: ["id", "title", "kind", "path", "assetCount"],
            additionalProperties: .bool(false)
        )
    }

    private static var photoCoordinateSchema: JSONValue {
        SchemaBuilder.object(
            properties: ["latitude": SchemaBuilder.number(), "longitude": SchemaBuilder.number()],
            required: ["latitude", "longitude"],
            additionalProperties: .bool(false)
        )
    }

    private static func photoAssetSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string(), "filename": SchemaBuilder.string(),
            "originalFilename": SchemaBuilder.string("Omitted when equal to filename."),
            "mediaKind": SchemaBuilder.string(),
            "subtypes": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
            "creationDate": SchemaBuilder.string(), "width": SchemaBuilder.integer(),
            "height": SchemaBuilder.integer(), "duration": SchemaBuilder.number(),
            "title": SchemaBuilder.string(), "caption": SchemaBuilder.string(),
            "isFavorite": SchemaBuilder.boolean(defaultFalse: true),
            "isEdited": SchemaBuilder.boolean(defaultFalse: true),
            "isBurst": SchemaBuilder.boolean(defaultFalse: true),
            "scope": .object([
                "type": .string("string"),
                "enum": .array(["personal", "shared_album", "syndicated"].map(JSONValue.string)),
                "default": .string("personal")
            ]),
            "originalFileSize": SchemaBuilder.integer(),
            "albums": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
            "persons": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
            "place": SchemaBuilder.anyObject(),
            "searchLabels": SchemaBuilder.object(
                properties: [
                    "labels": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                    "richLabels": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                    "landmarks": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                    "detectedText": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                    "documentTypes": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true)
                ],
                additionalProperties: .bool(false)
            )
        ]
        if view == .full {
            properties["uti"] = SchemaBuilder.string()
            properties["keywords"] = SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true)
            properties["rating"] = SchemaBuilder.integer()
            properties["isHidden"] = SchemaBuilder.boolean(defaultFalse: true)
            properties["burstCount"] = SchemaBuilder.integer()
            properties["location"] = photoCoordinateSchema
        }
        return SchemaBuilder.object(
            properties: properties,
            required: ["id", "filename", "mediaKind"],
            additionalProperties: .bool(false)
        )
    }

    private static func photoAssetDetailSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string(), "filename": SchemaBuilder.string(),
            "originalFilename": SchemaBuilder.string("Omitted when equal to filename."),
            "mediaKind": SchemaBuilder.string(),
            "subtypes": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
            "creationDate": SchemaBuilder.string(), "modificationDate": SchemaBuilder.string(),
            "addedDate": SchemaBuilder.string(), "timezoneName": SchemaBuilder.string(),
            "timezoneOffsetSeconds": SchemaBuilder.integer(),
            "width": SchemaBuilder.integer(), "height": SchemaBuilder.integer(),
            "orientation": SchemaBuilder.integer(), "duration": SchemaBuilder.number(),
            "title": SchemaBuilder.string(), "caption": SchemaBuilder.string(),
            "isFavorite": SchemaBuilder.boolean(defaultFalse: true),
            "isEdited": SchemaBuilder.boolean(defaultFalse: true),
            "albums": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
            "burstId": SchemaBuilder.string(), "isBurstPick": SchemaBuilder.boolean()
        ]
        if view == .full {
            properties["uti"] = SchemaBuilder.string()
            properties["keywords"] = SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true)
            properties["rating"] = SchemaBuilder.integer()
            properties["isHidden"] = SchemaBuilder.boolean(defaultFalse: true)
            properties["location"] = photoCoordinateSchema
            properties["place"] = SchemaBuilder.anyObject()
            properties["persons"] = SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true)
            properties["searchLabels"] = SchemaBuilder.anyObject()
            properties["sharedComments"] = SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true)
            properties["resources"] = SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true)
            properties["exif"] = SchemaBuilder.anyObject()
            properties["burstMemberIds"] = SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true)
        }
        return SchemaBuilder.object(
            properties: properties,
            required: ["id", "filename", "mediaKind"],
            additionalProperties: .bool(false)
        )
    }

    private static func photoPersonSchema() -> JSONValue {
        SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(), "displayName": SchemaBuilder.string(),
                "fullName": SchemaBuilder.string(),
                "detectionKind": SchemaBuilder.string(enumValues: ["human", "dog", "cat", "pet", "unknown"]),
                "isFavorite": SchemaBuilder.boolean(defaultFalse: true),
                "favoriteOrder": SchemaBuilder.integer(),
                "assetCount": SchemaBuilder.integer(), "isNamed": SchemaBuilder.boolean(),
                "verifiedType": SchemaBuilder.string(),
                "sampleAssetIds": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "exportedCrops": SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true),
                "skippedDuplicates": SchemaBuilder.integer()
            ],
            required: ["id", "displayName", "detectionKind", "assetCount", "isNamed"],
            additionalProperties: .bool(false)
        )
    }

    private static func photoExportReceiptSchema() -> JSONValue {
        let exportedFile = SchemaBuilder.object(
            properties: [
                "role": SchemaBuilder.string(), "path": SchemaBuilder.string(),
                "byteCount": SchemaBuilder.integer(), "sha256": SchemaBuilder.string()
            ],
            required: ["role", "path", "byteCount", "sha256"],
            additionalProperties: .bool(false)
        )
        return SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "variant": SchemaBuilder.string(enumValues: ["current", "original", "preview"]),
                "degraded": SchemaBuilder.boolean(), "downloadedFromCloud": SchemaBuilder.boolean(),
                "files": SchemaBuilder.array(items: exportedFile)
            ],
            required: ["id", "variant", "downloadedFromCloud", "files"],
            additionalProperties: .bool(false)
        )
    }

    private static func photoImportReceiptSchema() -> JSONValue {
        SchemaBuilder.object(
            properties: [
                "status": SchemaBuilder.string(enumValues: ["imported", "skipped", "previewed"]),
                "unitKind": SchemaBuilder.string(),
                "sourcePaths": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "id": SchemaBuilder.string(), "albumId": SchemaBuilder.string(),
                "duplicateOf": SchemaBuilder.string(),
                "matchKind": SchemaBuilder.string(enumValues: ["sha256", "metadata"]),
                "dryRun": SchemaBuilder.boolean(defaultFalse: true)
            ],
            required: ["status", "unitKind"],
            additionalProperties: .bool(false)
        )
    }

    private static func photoEditReceiptSchema() -> JSONValue {
        let snapshot = SchemaBuilder.object(
            properties: [
                "isFavorite": SchemaBuilder.boolean(defaultFalse: true),
                "isHidden": SchemaBuilder.boolean(defaultFalse: true),
                "creationDate": SchemaBuilder.string(), "location": photoCoordinateSchema,
                "caption": SchemaBuilder.string(), "rating": SchemaBuilder.integer(),
                "keywords": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true)
            ],
            additionalProperties: .bool(false)
        )
        return SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(), "dryRun": SchemaBuilder.boolean(defaultFalse: true),
                "changedFields": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "before": snapshot, "after": snapshot
            ],
            required: ["id", "before", "after"],
            additionalProperties: .bool(false)
        )
    }

    private static func photoAlbumWriteReceiptSchema() -> JSONValue {
        SchemaBuilder.object(
            properties: [
                "action": SchemaBuilder.string(), "id": SchemaBuilder.string(), "title": SchemaBuilder.string(),
                "addedIds": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "alreadyPresentIds": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "removedIds": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "notPresentIds": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "dryRun": SchemaBuilder.boolean(defaultFalse: true)
            ],
            required: ["action", "id", "title"],
            additionalProperties: .bool(false)
        )
    }
}
