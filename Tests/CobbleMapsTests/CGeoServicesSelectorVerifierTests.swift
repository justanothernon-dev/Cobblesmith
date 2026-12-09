import CGeoServices
@testable import CobbleMaps
import Foundation
import MapKit
import ObjectiveC
import SmithCore
import Testing

struct CGeoServicesSelectorVerifierTests {
    private let encoding = "v|@|:|{GEOTimepoint=ddi{?=b1b1b1}}"

    @Test func verifiesWholeStructEncoding() throws {
        let name = "TestTimepoint_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let allocated: AnyClass? = objc_allocateClassPair(NSObject.self, name, 0)
        let type: AnyClass = try #require(allocated)
        // These setters are inspected but never dispatched.
        let stub: @convention(c) (AnyObject, Selector) -> Void = { _, _ in }
        let setters = [
            ("matching:", "{GEOTimepoint=ddi{?=b1b1b1}}"),
            ("reordered:", "{GEOTimepoint=idd{?=b1b1b1}}"),
            ("widerBitfield:", "{GEOTimepoint=ddi{?=b2b1b1}}")
        ]
        for (selector, layout) in setters {
            let added = class_addMethod(type, NSSelectorFromString(selector), unsafeBitCast(stub, to: IMP.self),
                                        "v40@0:8" + layout + "16")
            try #require(added)
        }
        objc_registerClassPair(type)
        try CGSBridge.verifySelectorNamed("matching:", onClassNamed: name, isClassMethod: false,
                                          expectedTypeEncoding: encoding)
        for (selector, expectedCode) in [("absent:", 1), ("reordered:", 2), ("widerBitfield:", 2)] {
            #expect {
                try CGSBridge.verifySelectorNamed(selector, onClassNamed: name, isClassMethod: false,
                                                  expectedTypeEncoding: encoding)
            } throws: { error in
                let native = error as NSError
                let translated = MapKitErrorTranslator.translateBridge(error)
                return native.domain == CGSErrorDomain && native.code == expectedCode &&
                    translated.code == "capability_unavailable" && translated.exitCode == .runtimeOrUncertainFailure &&
                    translated.retrySafe == false
            }
        }
    }
}

// Describe the bridge's private extraction methods to Objective-C dispatch in this test process.
// This keeps the shipped header limited to the client API.
@objc private protocol TransitExtractionMethods {
    @objc(modeStringForLine:)
    static func mode(line: NSObject) -> String
    @objc(routesFromPayload:error:)
    static func routes(_ payload: AnyObject) throws -> NSArray
}

extension MapsSlice2TransitTests {
    @MainActor @Test func nativeDepartureDatePrecedenceAndStatus() throws {
        let live = NSDate(timeIntervalSinceReferenceDate: 10)
        let scheduled = NSDate(timeIntervalSinceReferenceDate: 20)
        let fallback = NSDate(timeIntervalSinceReferenceDate: 30)
        func row(_ current: NSDate?, _ planned: NSDate?, _ base: NSDate?, status: Int, canceled: Bool = false)
            throws -> NSObject {
            try TransitPayloadFixture([
                "liveDepartureDate": current as Any, "scheduledDepartureDate": planned as Any,
                "departureDate": base as Any, "liveStatus": status, "isCanceled": canceled
            ]).object(subclassOf: "GEOPDDeparture")
        }
        let line = try TransitPayloadFixture(["name": "A", "system": NSNull()]).object(subclassOf: "NSObject")
        func read(_ rows: [NSObject]) throws -> [CGSDepartureDTO] {
            let sequence = try TransitPayloadFixture(["line": line, "direction": NSNull(),
                                                      "headsign": NSNull(), "departures": rows])
                .object(subclassOf: "_GEOTransitDepartureSequence")
            return try syntheticBoard(sequences: [sequence]).departures
        }
        let departures = try read([
            row(nil, nil, nil, status: 0), row(nil, nil, fallback, status: 1),
            row(nil, scheduled, fallback, status: 3), row(live, scheduled, fallback, status: 0),
            row(live, nil, nil, status: 4, canceled: true)
        ])
        #expect(departures.map(\.departureDate) == [fallback, scheduled, live, live] as [Date])
        #expect(departures.map(\.liveStatus) == ["scheduled", "delayed", "on_time", "canceled"])
        #expect(departures.last?.line == "A")
        #expect(departures.first { $0.liveStatus == "on_time" }?.scheduledDepartureDate == scheduled as Date)
        let extreme = NSDate(timeIntervalSinceReferenceDate: 1e20)
        #expect { try read([row(extreme, nil, nil, status: 0)]) } throws: {
            ($0 as NSError).domain == CGSErrorDomain && ($0 as NSError).code == 6
        }
    }

    @Test func nativeTypesFailClosed() throws {
        _ = class_addProtocol(CGSBridge.self, TransitExtractionMethods.self)
        let bridge = try #require(CGSBridge.self as? TransitExtractionMethods.Type)
        let name = "TestScalarLine_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let allocated: AnyClass? = objc_allocateClassPair(NSObject.self, name, 0)
        let type: AnyClass = try #require(allocated)
        let added = class_addIvar(type, "_line", MemoryLayout<Int64>.size, 3, "q")
        try #require(added)
        objc_registerClassPair(type)
        let line = try #require(class_createInstance(type, 0) as? NSObject)
        let member = class_getInstanceVariable(type, "_line")
        let ivar = try #require(member)
        let storage = Unmanaged.passUnretained(line).toOpaque().advanced(by: ivar_getOffset(ivar))
        storage.storeBytes(of: Int64(37), as: Int64.self)
        #expect(bridge.mode(line: line) == "transit")
        #expect { try bridge.routes("wrong container" as NSString) } throws: {
            ($0 as NSError).domain == CGSErrorDomain && ($0 as NSError).code == 6
        }
    }

    @Test func mapsVehicleModesAndPresence() {
        let modes: [(Int32, String)] = [
            (0, "light_rail"), (999, "light_rail"), (1, "subway"), (400, "subway"), (2, "rail"), (199, "rail"),
            (3, "bus"), (700, "bus"), (4, "ferry"), (1099, "ferry"), (500, "transit")
        ]
        for (value, mode) in modes {
            #expect(CGSBridge.modeString(forTransitType: value, hasTransitType: true) == mode)
            #expect(CGSBridge.modeString(forTransitType: value, hasTransitType: false) == "transit")
        }
    }

    @Test func errorPrecedesEmptyRoutes() throws {
        let cases: [(NSError?, String)] = [
            (NSError(domain: "GEOErrorDomain", code: -3), "maps_throttled"),
            (NSError(domain: "GEOErrorDomain", code: -8), "route_not_found"),
            (NSError(domain: "GEOErrorDomain", code: -7), "maps_unavailable"),
            (NSError(domain: "GEOErrorDomain", code: -19), "maps_unavailable"),
            (MKError(.loadingThrottled) as NSError, "maps_throttled"),
            (MKError(.directionsNotFound) as NSError, "route_not_found"),
            (nil, "route_not_found")
        ]
        for (error, code) in cases {
            let result = try #require(CGSBridge.classifyRouteError(error, hasDirectionsError: false, routeCount: 0))
            let mapped = MapKitErrorTranslator.translateBridge(result)
            let retry = code != "route_not_found"
            #expect(mapped.code == code && mapped.retrySafe == retry)
            #expect(mapped.exitCode == (retry ? .runtimeOrUncertainFailure : .notFound))
        }
        let directions = NSError(domain: "GEOErrorDomain", code: -7)
        let classified = try #require(CGSBridge.classifyRouteError(directions, hasDirectionsError: true, routeCount: 0))
        #expect(MapKitErrorTranslator.translateBridge(classified).code == "route_not_found")
        #expect(CGSBridge.classifyRouteError(nil, hasDirectionsError: false, routeCount: 1) == nil)
    }

    @Test func selectorGroupsAffectOnlyDependentVerbs() {
        for (missing, departures, transit) in [
            ("_geoMapItem", false, false), ("_transitInfo", false, true),
            ("setTimepoint:", true, false), ("cancel", true, true), ("absent", true, true)
        ] {
            var count = 0
            let result = CGSBridge.health { _, name, _, _ in
                count += 1
                return missing != name
            }
            #expect(count == 68)
            #expect(result.departuresAvailable == departures && result.transitAvailable == transit)
            if missing == "absent" {
                #expect(result.missingSelectors.isEmpty)
            } else {
                #expect(result.missingSelectors.contains { $0.contains(missing) })
            }
        }
    }
}

extension MapsSlice2TransitTests {
    private func formattedCommands(_ text: String) throws -> NSObject {
        let type = try #require(NSClassFromString("GEOFormattedString") as? NSObject.Type)
        try CGSBridge.verifySelectorNamed("addFormatString:", onClassNamed: "GEOFormattedString",
                                          isClassMethod: false, expectedTypeEncoding: "v|@|:|@")
        let formatted = type.init()
        let selector = NSSelectorFromString("addFormatString:")
        typealias Append = @convention(c) (NSObject, Selector, NSString) -> Void
        let append = unsafeBitCast(formatted.method(for: selector), to: Append.self)
        append(formatted, selector, text as NSString)
        return formatted
    }

    @Test func extractsNativeWalkingAndTransitInstructions() throws {
        _ = class_addProtocol(CGSBridge.self, TransitExtractionMethods.self)
        let bridge = try #require(CGSBridge.self as? TransitExtractionMethods.Type)
        func step(_ text: String) throws -> NSObject {
            let list = try TransitPayloadFixture(["commandFormatteds": [formattedCommands(text)],
                                                "detailFormatteds": [formattedCommands("Downtown")]])
                .object(subclassOf: "NSObject")
            let instructions = try TransitPayloadFixture(["transitListInstruction": list])
                .object(subclassOf: "NSObject")
            return try TransitPayloadFixture(["instructions": instructions, "distance": 8.0, "duration": 7,
                                            "startingStop": NSNull(), "endingStop": NSNull()])
                .object(subclassOf: "GEOComposedRouteStep")
        }
        let walk = try TransitPayloadFixture(["steps": [step("Walk east")]])
            .object(subclassOf: "GEOComposedWalkingRouteSegment")
        let boardStep = try step("Board the ferry")
        let line = try TransitPayloadFixture(["name": "F", "system": NSNull()]).object(subclassOf: "NSObject")
        let transit = try TransitPayloadFixture([
            "transitLine": line, "boardStep": boardStep, "alightStep": NSNull(), "steps": [boardStep],
            "numberOfTransitStops": 2, "departureTime": NSDate(timeIntervalSinceReferenceDate: 10)
        ]).object(subclassOf: "GEOComposedTransitTripRouteSegment")
        let fare = try TransitPayloadFixture(["stringWithDefaultOptions": "2.50"])
            .object(subclassOf: "GEOComposedString")
        let native = try TransitPayloadFixture([
            "expectedTime": 14, "distance": 16.0, "startDate": NSDate(timeIntervalSinceReferenceDate: 3),
            "transitFareTextString": fare, "segments": [walk, NSNull(), transit]
        ]).object(subclassOf: "GEOComposedRoute")
        let routes = try bridge.routes([NSNull(), native] as NSArray) as? [CGSTransitRouteDTO]
        let parsed = try #require(routes?.first)
        let endpoint = FakeMapKitBackend.target(id: nil, name: nil).place.endpoint
        let itinerary = TransitItinerary(dto: parsed, origin: endpoint, destination: endpoint)
        #expect(itinerary.fareText == "2.50" && itinerary.durationSeconds == 14)
        #expect(itinerary.legs.map(\.mode) == ["walk", "transit"])
        #expect(itinerary.legs.map(\.instruction) == ["Walk east", "Board the ferry"])
        #expect(itinerary.legs.map(\.distanceMeters) == [8, 8])
        #expect(itinerary.legs.last?.headsign == "Downtown" && itinerary.legs.last?.stopCount == 2)
    }
}

private final class StationMapItemFixture: MKMapItem {
    var storage: NSObject?
    @objc(_geoMapItem) func fixtureStorage() -> NSObject? { storage }
}

extension MapsSlice2TransitTests {
    @MainActor @Test func stationBoardJoinsAffectedEntitiesToLineNamesInOrder() throws {
        func line(_ id: Int, _ name: String) throws -> NSObject {
            try TransitPayloadFixture(["muid": id, "name": name]).object(subclassOf: "_GEOTransitLine")
        }
        let entities = try [12, 999, 11, 12, 13].map {
            try TransitPayloadFixture(["muid": $0]).object(subclassOf: "GEOPBTransitIncidentEntity")
        }
        let alert = try TransitPayloadFixture([
            "title": "Changed platforms", "summary": NSNull(), "fullDescription": NSNull(),
            "startDate": NSNull(), "endDate": NSNull(), "isBlockingIncident": false, "affectedEntities": entities
        ]).object(subclassOf: "_GEOTransitIncident")
        let board = try syntheticBoard(lines: [line(11, "B"), line(12, "A"), line(13, "B")], incidents: [alert])
        #expect(board.hasTransitInfo)
        #expect(board.incidents.first?.affectedLines == ["A", "B"])
    }

    @MainActor private func syntheticBoard(lines: [NSObject] = [], incidents: [NSObject] = [],
                                           sequences: [NSObject] = []) throws -> CGSStationBoardDTO {
        let info = try TransitPayloadFixture([
            "lines": lines, "systems": [], "incidents": incidents, "departureSequences": sequences
        ]).object(subclassOf: "NSObject")
        let item = StationMapItemFixture(location: CLLocation(latitude: 1, longitude: 2), address: nil)
        item.storage = try TransitPayloadFixture(["_transitInfo": info]).object(subclassOf: "NSObject")
        return try CGSBridge.stationBoard(from: item)
    }
}
