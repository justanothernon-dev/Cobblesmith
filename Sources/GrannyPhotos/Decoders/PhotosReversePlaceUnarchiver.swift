// Copyright (c) 2019-2026 Rhet Turnbull
// Saved place field names and display-name priority adapted from osxphotos (MIT).
import Foundation

enum PhotosReversePlaceUnarchiver {
    static func decode(_ data: Data?) -> PhotoPlaceInfo? {
        guard let data,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["$archiver"] as? String == "NSKeyedArchiver",
              let objects = plist["$objects"] as? [Any],
              objects.allSatisfy(isAllowedClassRecord),
              let decoder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        decoder.requiresSecureCoding = true
        decoder.decodingFailurePolicy = .setErrorAndReturn
        for (name, type): (String, AnyClass) in archiveClasses { decoder.setClass(type, forClassName: name) }
        let location = decoder.decodeObject(of: ReverseLocation.self, forKey: NSKeyedArchiveRootObjectKey)
        decoder.finishDecoding()
        guard decoder.error == nil else { return nil }
        return location?.place
    }

    private static let archiveClasses: [(String, AnyClass)] = [
        ("PLRevGeoLocationInfo", ReverseLocation.self), ("PLRevGeoMapItem", ReverseMapItem.self),
        ("PLRevGeoMapItemAdditionalPlaceInfo", ReversePlace.self), ("CNPostalAddress", ReversePostalAddress.self)
    ]

    private static func isAllowedClassRecord(_ object: Any) -> Bool {
        guard let name = (object as? [String: Any])?["$classname"] as? String else { return true }
        return archiveClasses.contains { $0.0 == name }
            || ["NSArray", "NSMutableArray", "NSString", "NSMutableString", "NSNumber"].contains(name)
    }

    static func matches(_ text: String, place: PhotoPlaceInfo?) -> Bool {
        guard let place else { return false }
        return [
            place.name, place.addressString, place.subLocality, place.locality, place.subAdministrativeArea,
            place.administrativeArea, place.postalCode, place.country, place.isoCountryCode
        ].compactMap { $0 }.contains { $0.range(of: text, options: .caseInsensitive) != nil }
    }
}

@objc(GrannyRevGeoLocation)
private final class ReverseLocation: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let place: PhotoPlaceInfo

    init?(coder: NSCoder) {
        let map = coder.optionalObject(ReverseMapItem.self, key: "mapItem")
        let postal = coder.optionalObject(ReversePostalAddress.self, key: "postalAddress")
        let address = coder.placeString("addressString")
        let code = coder.placeString("countryCode") ?? postal?.countryCode
        let name = [8, 11, 4, 2, 1, 9, 7].lazy.compactMap { map?.name(for: $0) }.first
        let locality = postal?.city ?? map?.name(for: 4)
        let region = postal?.state ?? map?.name(for: 2)
        let country = postal?.country ?? map?.name(for: 1)
        guard [name, address, locality, region, country, code].contains(where: { $0 != nil }) else { return nil }
        place = PhotoPlaceInfo(
            name: name, addressString: address, subLocality: postal?.subLocality, locality: locality,
            subAdministrativeArea: postal?.subAdministrativeArea, administrativeArea: region,
            postalCode: postal?.postalCode, country: country, isoCountryCode: code,
            isHome: coder.containsValue(forKey: "isHome") && coder.decodeBool(forKey: "isHome")
        )
    }

    func encode(with coder: NSCoder) {}
}

@objc(GrannyRevGeoMapItem)
private final class ReverseMapItem: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let places: [ReversePlace]

    init?(coder: NSCoder) {
        let key = coder.containsValue(forKey: "sortedPlaceInfos") ? "sortedPlaceInfos" : "finalPlaceInfos"
        places = coder.containsValue(forKey: key)
            ? coder.decodeObject(of: [NSArray.self, ReversePlace.self], forKey: key) as? [ReversePlace] ?? []
            : []
    }

    func name(for type: Int) -> String? {
        places.filter { $0.type == type && $0.name != nil }.min { $0.area < $1.area }?.name
    }

    func encode(with coder: NSCoder) {}
}

@objc(GrannyRevGeoPlace)
private final class ReversePlace: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let name: String?
    let type: Int
    let area: Double

    init?(coder: NSCoder) {
        name = coder.placeString("name")
        type = coder.decodeInteger(forKey: "placeType")
        area = coder.decodeDouble(forKey: "area")
    }

    func encode(with coder: NSCoder) {}
}

@objc(GrannyRevGeoPostalAddress)
private final class ReversePostalAddress: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let city: String?
    let state: String?
    let country: String?
    let countryCode: String?
    let postalCode: String?
    let subAdministrativeArea: String?
    let subLocality: String?

    init?(coder: NSCoder) {
        city = coder.placeString("_city")
        state = coder.placeString("_state")
        country = coder.placeString("_country")
        countryCode = coder.placeString("_ISOCountryCode")
        postalCode = coder.placeString("_postalCode")
        subAdministrativeArea = coder.placeString("_subAdministrativeArea")
        subLocality = coder.placeString("_subLocality")
    }

    func encode(with coder: NSCoder) {}
}

private extension NSCoder {
    func optionalObject<T: NSObject & NSCoding>(_ type: T.Type, key: String) -> T? {
        containsValue(forKey: key) ? decodeObject(of: type, forKey: key) : nil
    }

    func placeString(_ key: String) -> String? {
        guard let value = optionalObject(NSString.self, key: key) as String?, !value.isEmpty else { return nil }
        return value
    }
}
