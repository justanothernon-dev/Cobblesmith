import Foundation
import SmithCore

func nonEmpty(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    return value
}

extension PhotoPersonInfo: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, displayName, fullName, detectionKind, isFavorite, favoriteOrder
        case assetCount, isNamed, verifiedType, sampleAssetIds, exportedCrops, skippedDuplicates
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try box.decode(String.self, forKey: .id),
            displayName: try box.decode(String.self, forKey: .displayName),
            fullName: try box.decodeIfPresent(String.self, forKey: .fullName),
            detectionKind: try box.decode(PhotoPersonDetectionKind.self, forKey: .detectionKind),
            isFavorite: try box.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false,
            favoriteOrder: try box.decodeIfPresent(Int.self, forKey: .favoriteOrder),
            assetCount: try box.decode(Int.self, forKey: .assetCount),
            isNamed: try box.decode(Bool.self, forKey: .isNamed),
            verifiedType: try box.decodeIfPresent(String.self, forKey: .verifiedType),
            sampleAssetIds: try box.decodeIfPresent([String].self, forKey: .sampleAssetIds),
            exportedCrops: try box.decodeIfPresent([PhotoExportedFaceCrop].self, forKey: .exportedCrops),
            skippedDuplicates: try box.decodeIfPresent(Int.self, forKey: .skippedDuplicates)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(displayName, forKey: .displayName)
        try box.encodeIfPresent(nonEmpty(fullName), forKey: .fullName)
        try box.encode(detectionKind, forKey: .detectionKind)
        if isFavorite { try box.encode(true, forKey: .isFavorite) }
        try box.encodeIfPresent(favoriteOrder, forKey: .favoriteOrder)
        try box.encode(assetCount, forKey: .assetCount)
        try box.encode(isNamed, forKey: .isNamed)
        try box.encodeIfPresent(nonEmpty(verifiedType), forKey: .verifiedType)
        if let sampleAssetIds, !sampleAssetIds.isEmpty { try box.encode(sampleAssetIds, forKey: .sampleAssetIds) }
        if let exportedCrops, !exportedCrops.isEmpty { try box.encode(exportedCrops, forKey: .exportedCrops) }
        try box.encodeIfPresent(skippedDuplicates, forKey: .skippedDuplicates)
    }
}

extension PhotoPlaceInfo: Codable {
    private enum CodingKeys: String, CodingKey {
        case name, addressString, subLocality, locality, subAdministrativeArea
        case administrativeArea, postalCode, country, isoCountryCode, isHome
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try box.decodeIfPresent(String.self, forKey: .name),
            addressString: try box.decodeIfPresent(String.self, forKey: .addressString),
            subLocality: try box.decodeIfPresent(String.self, forKey: .subLocality),
            locality: try box.decodeIfPresent(String.self, forKey: .locality),
            subAdministrativeArea: try box.decodeIfPresent(String.self, forKey: .subAdministrativeArea),
            administrativeArea: try box.decodeIfPresent(String.self, forKey: .administrativeArea),
            postalCode: try box.decodeIfPresent(String.self, forKey: .postalCode),
            country: try box.decodeIfPresent(String.self, forKey: .country),
            isoCountryCode: try box.decodeIfPresent(String.self, forKey: .isoCountryCode),
            isHome: try box.decodeIfPresent(Bool.self, forKey: .isHome) ?? false
        )
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encodeIfPresent(nonEmpty(name), forKey: .name)
        try box.encodeIfPresent(nonEmpty(addressString), forKey: .addressString)
        try box.encodeIfPresent(nonEmpty(subLocality), forKey: .subLocality)
        try box.encodeIfPresent(nonEmpty(locality), forKey: .locality)
        try box.encodeIfPresent(nonEmpty(subAdministrativeArea), forKey: .subAdministrativeArea)
        try box.encodeIfPresent(nonEmpty(administrativeArea), forKey: .administrativeArea)
        try box.encodeIfPresent(nonEmpty(postalCode), forKey: .postalCode)
        try box.encodeIfPresent(nonEmpty(country), forKey: .country)
        try box.encodeIfPresent(nonEmpty(isoCountryCode), forKey: .isoCountryCode)
        if isHome { try box.encode(true, forKey: .isHome) }
    }
}

extension PhotoSearchLabels: Codable {
    private enum CodingKeys: String, CodingKey {
        case labels, richLabels, landmarks, detectedText, documentTypes
    }

    public var isEmpty: Bool {
        labels.isEmpty && richLabels.isEmpty && landmarks.isEmpty
            && detectedText.isEmpty && documentTypes.isEmpty
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            labels: try box.decodeIfPresent([String].self, forKey: .labels) ?? [],
            richLabels: try box.decodeIfPresent([String].self, forKey: .richLabels) ?? [],
            landmarks: try box.decodeIfPresent([String].self, forKey: .landmarks) ?? [],
            detectedText: try box.decodeIfPresent([String].self, forKey: .detectedText) ?? [],
            documentTypes: try box.decodeIfPresent([String].self, forKey: .documentTypes) ?? []
        )
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        if !labels.isEmpty { try box.encode(labels, forKey: .labels) }
        if !richLabels.isEmpty { try box.encode(richLabels, forKey: .richLabels) }
        if !landmarks.isEmpty { try box.encode(landmarks, forKey: .landmarks) }
        if !detectedText.isEmpty { try box.encode(detectedText, forKey: .detectedText) }
        if !documentTypes.isEmpty { try box.encode(documentTypes, forKey: .documentTypes) }
    }
}

extension PhotoShareParticipant: Codable {
    private enum CodingKeys: String, CodingKey { case name, email, phone, role, isCurrentUser }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try box.decodeIfPresent(String.self, forKey: .name),
            email: try box.decodeIfPresent(String.self, forKey: .email),
            phone: try box.decodeIfPresent(String.self, forKey: .phone),
            role: try box.decode(String.self, forKey: .role),
            isCurrentUser: try box.decodeIfPresent(Bool.self, forKey: .isCurrentUser) ?? false
        )
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encodeIfPresent(nonEmpty(name), forKey: .name)
        try box.encodeIfPresent(nonEmpty(email), forKey: .email)
        try box.encodeIfPresent(nonEmpty(phone), forKey: .phone)
        try box.encode(role, forKey: .role)
        if isCurrentUser { try box.encode(true, forKey: .isCurrentUser) }
    }
}

extension PhotoSharedComment: Codable {
    private enum CodingKeys: String, CodingKey { case id, isLike, text, author, isMine, createdAt }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try box.decode(String.self, forKey: .id),
            isLike: try box.decode(Bool.self, forKey: .isLike),
            text: try box.decodeIfPresent(String.self, forKey: .text),
            author: try box.decodeIfPresent(String.self, forKey: .author),
            isMine: try box.decodeIfPresent(Bool.self, forKey: .isMine) ?? false,
            createdAt: try box.decodeIfPresent(Date.self, forKey: .createdAt)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(isLike, forKey: .isLike)
        try box.encodeIfPresent(nonEmpty(text), forKey: .text)
        try box.encodeIfPresent(nonEmpty(author), forKey: .author)
        if isMine { try box.encode(true, forKey: .isMine) }
        try box.encodeIfPresent(createdAt, forKey: .createdAt)
    }
}

extension PhotoAssetDetail: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, filename, originalFilename, mediaKind, uti, subtypes, creationDate, modificationDate
        case addedDate, timezoneName, timezoneOffsetSeconds, width, height, orientation, duration
        case title, caption, keywords, rating, isFavorite, isHidden, isEdited, location, place
        case albums, persons, searchLabels, sharedComments, resources, exif
        case burstId, isBurstPick, burstMemberIds
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let uti = try box.decodeIfPresent(String.self, forKey: .uti)
        let keywords = try box.decodeIfPresent([String].self, forKey: .keywords) ?? []
        let rating = try box.decodeIfPresent(Int.self, forKey: .rating)
        let isHidden = try box.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        let location = try box.decodeIfPresent(PhotoCoordinate.self, forKey: .location)
        let place = try box.decodeIfPresent(PhotoPlaceInfo.self, forKey: .place)
        let persons = try box.decodeIfPresent([PhotoDetectedPerson].self, forKey: .persons) ?? []
        let labels = try box.decodeIfPresent(PhotoSearchLabels.self, forKey: .searchLabels)
        let comments = try box.decodeIfPresent([PhotoSharedComment].self, forKey: .sharedComments) ?? []
        let resources = try box.decodeIfPresent([PhotoResourceItem].self, forKey: .resources) ?? []
        let exif = try box.decodeIfPresent(PhotoEXIFInfo.self, forKey: .exif)
        let members = try box.decodeIfPresent([String].self, forKey: .burstMemberIds) ?? []
        let hasFull = uti != nil || !keywords.isEmpty || rating != nil || isHidden || location != nil
            || place != nil || !persons.isEmpty || labels != nil || !comments.isEmpty
            || !resources.isEmpty || exif != nil || !members.isEmpty
        self.init(
            id: try box.decode(String.self, forKey: .id),
            filename: try box.decode(String.self, forKey: .filename),
            originalFilename: try box.decodeIfPresent(String.self, forKey: .originalFilename),
            mediaKind: try box.decode(String.self, forKey: .mediaKind),
            uti: uti,
            subtypes: try box.decodeIfPresent([String].self, forKey: .subtypes) ?? [],
            creationDate: try box.decodeIfPresent(Date.self, forKey: .creationDate),
            modificationDate: try box.decodeIfPresent(Date.self, forKey: .modificationDate),
            addedDate: try box.decodeIfPresent(Date.self, forKey: .addedDate),
            timezoneName: try box.decodeIfPresent(String.self, forKey: .timezoneName),
            timezoneOffsetSeconds: try box.decodeIfPresent(Int.self, forKey: .timezoneOffsetSeconds),
            width: try box.decodeIfPresent(Int.self, forKey: .width),
            height: try box.decodeIfPresent(Int.self, forKey: .height),
            orientation: try box.decodeIfPresent(Int.self, forKey: .orientation),
            duration: try box.decodeIfPresent(Double.self, forKey: .duration),
            title: try box.decodeIfPresent(String.self, forKey: .title),
            caption: try box.decodeIfPresent(String.self, forKey: .caption),
            keywords: keywords, rating: rating,
            isFavorite: try box.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false,
            isHidden: isHidden,
            isEdited: try box.decodeIfPresent(Bool.self, forKey: .isEdited) ?? false,
            location: location, place: place,
            albums: try box.decodeIfPresent([String].self, forKey: .albums) ?? [],
            persons: persons, searchLabels: labels, sharedComments: comments, resources: resources, exif: exif,
            burstId: try box.decodeIfPresent(String.self, forKey: .burstId),
            isBurstPick: try box.decodeIfPresent(Bool.self, forKey: .isBurstPick) ?? false,
            burstMemberIds: members,
            view: hasFull ? .full : .summary
        )
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        try box.encode(filename, forKey: .filename)
        if let originalFilename = nonEmpty(originalFilename), originalFilename != filename {
            try box.encode(originalFilename, forKey: .originalFilename)
        }
        try box.encode(mediaKind, forKey: .mediaKind)
        if !subtypes.isEmpty { try box.encode(subtypes, forKey: .subtypes) }
        try box.encodeIfPresent(creationDate, forKey: .creationDate)
        try box.encodeIfPresent(modificationDate, forKey: .modificationDate)
        try box.encodeIfPresent(addedDate, forKey: .addedDate)
        try box.encodeIfPresent(nonEmpty(timezoneName), forKey: .timezoneName)
        try box.encodeIfPresent(timezoneOffsetSeconds, forKey: .timezoneOffsetSeconds)
        try box.encodeIfPresent(width, forKey: .width)
        try box.encodeIfPresent(height, forKey: .height)
        try box.encodeIfPresent(orientation, forKey: .orientation)
        try box.encodeIfPresent(duration, forKey: .duration)
        try box.encodeIfPresent(nonEmpty(title), forKey: .title)
        try box.encodeIfPresent(nonEmpty(caption), forKey: .caption)
        if isFavorite { try box.encode(true, forKey: .isFavorite) }
        if isEdited { try box.encode(true, forKey: .isEdited) }
        if !albums.isEmpty { try box.encode(albums, forKey: .albums) }
        if let burstId = nonEmpty(burstId) {
            try box.encode(burstId, forKey: .burstId)
            try box.encode(isBurstPick, forKey: .isBurstPick)
        }
        guard view == .full else { return }
        try encodeFullFields(into: &box)
    }

    private func encodeFullFields(into box: inout KeyedEncodingContainer<CodingKeys>) throws {
        try box.encodeIfPresent(nonEmpty(uti), forKey: .uti)
        if !keywords.isEmpty { try box.encode(keywords, forKey: .keywords) }
        try box.encodeIfPresent(rating, forKey: .rating)
        if isHidden { try box.encode(true, forKey: .isHidden) }
        try box.encodeIfPresent(location, forKey: .location)
        try box.encodeIfPresent(place, forKey: .place)
        if !persons.isEmpty { try box.encode(persons, forKey: .persons) }
        if let searchLabels, !searchLabels.isEmpty { try box.encode(searchLabels, forKey: .searchLabels) }
        if !sharedComments.isEmpty { try box.encode(sharedComments, forKey: .sharedComments) }
        if !resources.isEmpty { try box.encode(resources, forKey: .resources) }
        try box.encodeIfPresent(exif, forKey: .exif)
        if !burstMemberIds.isEmpty { try box.encode(burstMemberIds, forKey: .burstMemberIds) }
    }
}
