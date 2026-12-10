#import "CGeoServicesBridge.h"
#import "CGSSend.h"

#import <dispatch/dispatch.h>
#import <math.h>
#import <os/lock.h>

NSErrorDomain const CGSErrorDomain = @"dev.cobblesmith.CGeoServices";

@interface CGSBridgeException : NSException
@property (nonatomic) CGSErrorCode code;
@end

@implementation CGSBridgeException
@end

static NSError *CGSMakeError(CGSErrorCode code, NSString *message) {
    return [NSError errorWithDomain:CGSErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static void CGSRaiseError(CGSErrorCode code, NSString *message) {
    CGSBridgeException *exception = [[CGSBridgeException alloc] initWithName:@"CGSBridgeException"
                                                                     reason:message
                                                                   userInfo:nil];
    exception.code = code;
    @throw exception;
}

static NSError *CGSExceptionError(id exception) {
    if (object_getClass(exception) == [CGSBridgeException class]) {
        CGSBridgeException *validation = exception;
        return CGSMakeError(validation.code, validation.reason);
    }
    return CGSMakeError(CGSErrorExceptionCaught, @"Apple Maps raised an exception while reading transit data.");
}

static id CGSRequireValue(id value, NSString *field) {
    if (!value) {
        CGSRaiseError(CGSErrorSelectorUnavailable,
                      [NSString stringWithFormat:@"Apple Maps did not provide %@.", field]);
    }
    return value;
}

// Foundation containers and scalar objects must be checked before their methods are used.
static id CGSCheckedValue(id value, Class expectedClass, NSString *field) {
    if (value && ![value isKindOfClass:expectedClass]) {
        CGSRaiseError(CGSErrorExceptionCaught,
                      [NSString stringWithFormat:@"Apple Maps returned an unexpected %@ value.", field]);
    }
    return value;
}

static NSArray *CGSArray(id receiver, const char *name) {
    return CGSCheckedValue(CGSObject(receiver, name), [NSArray class], @(name));
}

static NSString *CGSString(id receiver, const char *name) {
    return CGSCheckedValue(CGSObject(receiver, name), [NSString class], @(name));
}

static NSDate *CGSDate(id receiver, const char *name) {
    NSDate *date = CGSCheckedValue(CGSObject(receiver, name), [NSDate class], @(name));
    if (date) {
        NSTimeInterval interval = date.timeIntervalSinceReferenceDate;
        if (!isfinite(interval) || fabs(interval) >= (double)NSIntegerMax) {
            CGSRaiseError(CGSErrorExceptionCaught,
                          [NSString stringWithFormat:@"Apple Maps returned an invalid %s date.", name]);
        }
    }
    return date;
}

static Class CGSRequireClass(NSString *name) {
    return CGSRequireValue(NSClassFromString(name), name);
}

typedef void (^ NS_SWIFT_SENDABLE CGSCompletion)(NSArray<CGSTransitRouteDTO *> * _Nullable routes,
                                                 NSError * _Nullable error);

static void CGSCancelRequest(id request) {
    if (!request) {
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            CGSVoid(request, "cancel");
        } @catch (id exception) {
            // Native cancellation is best-effort. The token has already cleared the callback.
        }
    });
}

@interface CGSCancelToken ()
- (instancetype)initWithCompletion:(CGSCompletion)completion;
- (void)installRequest:(id)request;
- (CGSCompletion)claimCompletion;
@end

@implementation CGSCancelToken {
    os_unfair_lock _lock;
    BOOL _finished;
    BOOL _cancelled;
    id _geoRequest;
    CGSCompletion _completion;
}

- (instancetype)initWithCompletion:(CGSCompletion)completion {
    self = [super init];
    if (self) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _completion = [completion copy];
    }
    return self;
}

- (void)installRequest:(id)request {
    os_unfair_lock_lock(&_lock);
    BOOL cancelled = _cancelled;
    if (!_finished && !cancelled) {
        _geoRequest = request;
    }
    os_unfair_lock_unlock(&_lock);
    if (cancelled) {
        CGSCancelRequest(request);
    }
}

- (CGSCompletion)claimCompletion {
    // Keep the request alive until after unlocking in case deallocation releases its handler.
    __attribute__((objc_precise_lifetime)) id request = nil;
    CGSCompletion completion = nil;
    os_unfair_lock_lock(&_lock);
    if (!_finished && !_cancelled) {
        _finished = YES;
        completion = _completion;
        request = _geoRequest;
        _completion = nil;
        _geoRequest = nil;
    }
    os_unfair_lock_unlock(&_lock);
    return completion;
}

- (void)cancel {
    CGSCompletion completion = nil;
    id request = nil;
    os_unfair_lock_lock(&_lock);
    if (!_finished && !_cancelled) {
        _cancelled = YES;
        completion = _completion;
        request = _geoRequest;
        _completion = nil;
        _geoRequest = nil;
    }
    os_unfair_lock_unlock(&_lock);
    if (request || completion) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            (void)completion;
            if (request) {
                @try {
                    CGSVoid(request, "cancel");
                } @catch (id exception) {
                    (void)exception;
                }
            }
        });
    }
}
@end

typedef NS_OPTIONS(NSUInteger, CGSAvailability) {
    CGSOptional = 0,
    CGSDepartures = 1 << 0,
    CGSTransit = 1 << 1,
    CGSShared = CGSDepartures | CGSTransit,
};

typedef struct {
    CGSAvailability availability;
    NSString * __unsafe_unretained className;
    NSString * __unsafe_unretained selectorName;
    BOOL classMethod;
    NSString * __unsafe_unretained encoding;
} CGSProbeEntry;

static const CGSProbeEntry CGSProbes[] = {
    {CGSShared, @"MKMapItem", @"_geoMapItem", NO, CGSObjectEncoding},
    {CGSShared, @"_GEOTransitLine", @"name", NO, CGSObjectEncoding},
    {CGSShared, @"_GEOTransitLine", @"system", NO, CGSObjectEncoding},
    {CGSShared, @"_GEOTransitSystem", @"name", NO, CGSObjectEncoding},

    {CGSDepartures, @"GEOMapItemStorage", @"_transitInfo", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOMapItemTransitInfo", @"lines", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOMapItemTransitInfo", @"systems", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOMapItemTransitInfo", @"departureSequences", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOMapItemTransitInfo", @"incidents", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOTransitLine", @"muid", NO, CGSUInt64Encoding},
    {CGSDepartures, @"_GEOTransitDepartureSequence", @"line", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOTransitDepartureSequence", @"direction", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOTransitDepartureSequence", @"headsign", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOTransitDepartureSequence", @"departures", NO, CGSObjectEncoding},
    {CGSDepartures, @"GEOPDDeparture", @"departureDate", NO, CGSObjectEncoding},
    {CGSDepartures, @"GEOPDDeparture", @"scheduledDepartureDate", NO, CGSObjectEncoding},
    {CGSDepartures, @"GEOPDDeparture", @"liveDepartureDate", NO, CGSObjectEncoding},
    {CGSDepartures, @"GEOPDDeparture", @"liveStatus", NO, CGSInt64Encoding},
    {CGSDepartures, @"GEOPDDeparture", @"isCanceled", NO, CGSBoolEncoding},
    {CGSDepartures, @"_GEOTransitIncident", @"title", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOTransitIncident", @"summary", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOTransitIncident", @"fullDescription", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOTransitIncident", @"startDate", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOTransitIncident", @"endDate", NO, CGSObjectEncoding},
    {CGSDepartures, @"_GEOTransitIncident", @"isBlockingIncident", NO, CGSBoolEncoding},
    {CGSDepartures, @"_GEOTransitIncident", @"affectedEntities", NO, CGSObjectEncoding},
    {CGSDepartures, @"GEOPBTransitIncidentEntity", @"muid", NO, CGSUInt64Encoding},

    {CGSTransit, @"GEOLocation", @"initWithCLLocation:", NO, CGSInitObjectEncoding},
    {CGSTransit, @"GEOComposedWaypoint", @"initWithMapItem:", NO, CGSInitObjectEncoding},
    {CGSTransit, @"GEOComposedWaypoint", @"initWithLocation:isCurrentLocation:", NO, CGSInitObjectBoolEncoding},
    {CGSTransit, @"GEORouteAttributes", @"defaultRouteAttributesForTransportType:", YES, CGSObjectWithInt32Encoding},
    {CGSTransit, @"GEORouteAttributes", @"setTimepoint:", NO, CGSVoidWithTimepointEncoding},
    {CGSTransit, @"GEORouteAttributes", @"transitOptions", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOTransitOptions", @"setPrioritization:", NO, CGSVoidWithInt32Encoding},
    {CGSTransit, @"GEOTransitOptions", @"addAvoidedMode:", NO, CGSVoidWithInt32Encoding},
    {CGSTransit, @"GEODirectionsServiceRequestParameters", @"setRequestType:", NO, CGSVoidWithUInt64Encoding},
    {CGSTransit, @"GEODirectionsServiceRequestParameters", @"setTransportType:", NO, CGSVoidWithInt32Encoding},
    {CGSTransit, @"GEODirectionsServiceRequestParameters", @"setWaypoints:", NO, CGSVoidWithObjectEncoding},
    {CGSTransit, @"GEODirectionsServiceRequestParameters", @"setRouteAttributes:", NO, CGSVoidWithObjectEncoding},
    {CGSTransit, @"GEODirectionsServiceRequestParameters", @"setMaxRouteCount:", NO, CGSVoidWithUInt64Encoding},
    {CGSTransit, @"GEODirectionsService", @"sharedService", YES, CGSObjectEncoding},
    {CGSTransit, @"GEODirectionsService", @"requestRoutes:handler:", NO, CGSRequestEncoding},
    {CGSTransit, @"GEOComposedRoute", @"startDate", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedRoute", @"expectedTime", NO, CGSUInt32Encoding},
    {CGSTransit, @"GEOComposedRoute", @"distance", NO, CGSDoubleEncoding},
    {CGSTransit, @"GEOComposedRoute", @"segments", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedRoute", @"transitFareTextString", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedTransitTripRouteSegment", @"transitLine", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedTransitTripRouteSegment", @"departureTime", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedTransitTripRouteSegment", @"numberOfTransitStops", NO, CGSUInt64Encoding},
    {CGSTransit, @"GEOComposedTransitTripRouteSegment", @"boardStep", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedTransitTripRouteSegment", @"alightStep", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedTransitTripRouteSegment", @"steps", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedWalkingRouteSegment", @"steps", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedRouteStep", @"duration", NO, CGSUInt32Encoding},
    {CGSTransit, @"GEOComposedRouteStep", @"distance", NO, CGSDoubleEncoding},
    {CGSTransit, @"GEOComposedRouteStep", @"instructions", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedTransitRouteStep", @"startingStop", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedTransitRouteStep", @"endingStop", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOPBTransitStop", @"nameDisplayString", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOInstructionSet", @"transitListInstruction", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOTransitListInstruction", @"commandFormatteds", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOTransitListInstruction", @"detailFormatteds", NO, CGSObjectEncoding},
    {CGSTransit, @"GEOComposedString", @"initWithGeoFormattedString:", NO, CGSInitObjectEncoding},
    {CGSTransit, @"GEOComposedString", @"stringWithDefaultOptions", NO, CGSObjectEncoding},

    {CGSOptional, @"GEODirectionsServiceRequest", @"cancel", NO, CGSVoidEncoding},
    {CGSOptional, @"GEOPBTransitLine", @"hasTransitType", NO, CGSBoolEncoding},
    {CGSOptional, @"GEOPBTransitLine", @"transitType", NO, CGSInt32Encoding},
};

@interface CGSBridge ()
+ (NSString *)modeStringForLine:(id)line;
+ (NSArray<CGSTransitRouteDTO *> *)routesFromPayload:(id)payload error:(NSError **)error;
@end

static NSString *CGSSystemNameForLine(id line) {
    id system = CGSObject(line, "system");
    return system ? CGSString(system, "name") : nil;
}

static NSString *CGSLiveStatus(id departure, NSDate *liveDate) {
    if (CGSBool(departure, "isCanceled")) {
        return @"canceled";
    }
    switch (CGSInt64(departure, "liveStatus")) {
        case 1: return @"scheduled";
        case 2: return @"on_time";
        case 3:
        case 4: return @"delayed";
        default: return liveDate ? @"on_time" : @"scheduled";
    }
}

@implementation CGSDepartureDTO
+ (NSArray<CGSDepartureDTO *> *)departuresFromInfo:(id)info {
    NSArray *sequences = CGSArray(info, "departureSequences");
    Class sequenceClass = CGSRequireClass(@"_GEOTransitDepartureSequence");
    Class departureClass = CGSRequireClass(@"GEOPDDeparture");
    NSMutableArray<CGSDepartureDTO *> *result = [NSMutableArray array];

    for (id sequence in sequences) {
        if (![sequence isKindOfClass:sequenceClass]) {
            continue;
        }
        id line = CGSObject(sequence, "line");
        NSString *name = CGSRequireValue(CGSString(line, "name"), @"a departure line name");
        NSString *system = CGSSystemNameForLine(line);
        NSString *direction = CGSString(sequence, "direction");
        NSString *headsign = CGSString(sequence, "headsign");

        for (id departure in CGSArray(sequence, "departures")) {
            if (![departure isKindOfClass:departureClass]) {
                continue;
            }
            NSDate *live = CGSDate(departure, "liveDepartureDate");
            NSDate *scheduled = CGSDate(departure, "scheduledDepartureDate");
            NSDate *effective = live ?: scheduled ?: CGSDate(departure, "departureDate");
            if (!effective) {
                continue;
            }
            CGSDepartureDTO *row = [CGSDepartureDTO new];
            row->_departureDate = effective;
            row->_scheduledDepartureDate = scheduled;
            row->_liveStatus = CGSLiveStatus(departure, live);
            row->_line = [name copy];
            row->_system = [system copy];
            row->_direction = [direction copy];
            row->_headsign = [headsign copy];
            [result addObject:row];
        }
    }

    return [result copy];
}
@end

@implementation CGSIncidentDTO
+ (NSArray<CGSIncidentDTO *> *)incidentsFromInfo:(id)info lineNames:(NSDictionary<NSNumber *, NSString *> *)lineNames {
    NSArray *incidents = CGSArray(info, "incidents");
    Class incidentClass = CGSRequireClass(@"_GEOTransitIncident");
    Class entityClass = CGSRequireClass(@"GEOPBTransitIncidentEntity");
    NSMutableArray<CGSIncidentDTO *> *result = [NSMutableArray array];

    for (id incident in incidents) {
        if (![incident isKindOfClass:incidentClass]) {
            continue;
        }
        NSMutableOrderedSet<NSString *> *affected = [NSMutableOrderedSet orderedSet];
        for (id entity in CGSArray(incident, "affectedEntities")) {
            if ([entity isKindOfClass:entityClass]) {
                NSString *name = lineNames[@(CGSUInt64(entity, "muid"))];
                if (name) {
                    [affected addObject:name];
                }
            }
        }

        CGSIncidentDTO *row = [CGSIncidentDTO new];
        row->_title = [CGSRequireValue(CGSString(incident, "title"), @"an incident title") copy];
        row->_summary = [CGSString(incident, "summary") copy];
        row->_fullDescription = [CGSString(incident, "fullDescription") copy];
        row->_startDate = CGSDate(incident, "startDate");
        row->_endDate = CGSDate(incident, "endDate");
        row->_isBlocking = CGSBool(incident, "isBlockingIncident");
        row->_affectedLines = affected.array;
        [result addObject:row];
    }

    return [result copy];
}
@end

@implementation CGSStationBoardDTO
+ (instancetype)boardFromMapItem:(MKMapItem *)mapItem {
    id item = CGSObject(mapItem, "_geoMapItem");
    id info = CGSObject(item, "_transitInfo");

    CGSStationBoardDTO *board = [CGSStationBoardDTO new];
    board->_hasTransitInfo = info != nil;
    if (!info) {
        board->_lines = @[];
        board->_systems = @[];
        board->_departures = @[];
        board->_incidents = @[];
        return board;
    }

    NSArray *lines = CGSArray(info, "lines");
    Class lineClass = CGSRequireClass(@"_GEOTransitLine");
    NSMutableArray<NSString *> *lineNames = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSString *> *lineNamesByMUID = [NSMutableDictionary dictionary];
    for (id line in lines) {
        if ([line isKindOfClass:lineClass]) {
            NSString *name = CGSString(line, "name");
            if (name) {
                [lineNames addObject:name];
                lineNamesByMUID[@(CGSUInt64(line, "muid"))] = name;
            }
        }
    }

    NSArray *systems = CGSArray(info, "systems");
    Class systemClass = CGSRequireClass(@"_GEOTransitSystem");
    NSMutableArray<NSString *> *systemNames = [NSMutableArray array];
    for (id system in systems) {
        if ([system isKindOfClass:systemClass]) {
            NSString *name = CGSString(system, "name");
            if (name) {
                [systemNames addObject:name];
            }
        }
    }

    board->_lines = [lineNames copy];
    board->_systems = [systemNames copy];
    board->_departures = [CGSDepartureDTO departuresFromInfo:info];
    board->_incidents = [CGSIncidentDTO incidentsFromInfo:info lineNames:lineNamesByMUID];
    return board;
}
@end

static id CGSWaypoint(MKMapItem *mapItem, CLLocation *location) {
    Class waypointClass = CGSRequireClass(@"GEOComposedWaypoint");
    if (mapItem) {
        id item = CGSRequireValue(CGSObject(mapItem, "_geoMapItem"), @"a GeoServices map item");
        return CGSRequireValue(CGSInitObject(waypointClass, "initWithMapItem:", item), @"a map waypoint");
    }

    CGSRequireValue(location, @"a waypoint coordinate");
    id geoLocation = CGSInitObject(CGSRequireClass(@"GEOLocation"), "initWithCLLocation:", location);
    CGSRequireValue(geoLocation, @"a GeoServices location");
    return CGSRequireValue(CGSInitObjectBool(waypointClass, "initWithLocation:isCurrentLocation:", geoLocation, NO),
                           @"a coordinate waypoint");
}

static id CGSRouteParameters(MKMapItem *originMapItem, CLLocation *originLocation,
                             MKMapItem *destinationMapItem, CLLocation *destinationLocation,
                             CGSTimepointKind timepointKind, NSDate *timepointDate,
                             CGSTransitPrioritization prioritization, NSArray<NSNumber *> *avoidedModes,
                             NSUInteger maxRouteCount) {
    const int32_t transit = 1;
    id origin = CGSWaypoint(originMapItem, originLocation);
    id destination = CGSWaypoint(destinationMapItem, destinationLocation);
    id attributes = CGSObjectWithInt32(CGSRequireClass(@"GEORouteAttributes"),
                                      "defaultRouteAttributesForTransportType:", transit);

    if (timepointKind != CGSTimepointKindNone) {
        CGSRequireValue(timepointDate, @"a transit timepoint date");
        CGSTimepoint timepoint = {
            ._currentUserTime = [NSDate date].timeIntervalSinceReferenceDate,
            ._time = timepointDate.timeIntervalSinceReferenceDate,
            ._type = (int32_t)timepointKind - 1,
            ._has = {1, 1, 1},
        };
        CGSSetTimepoint(attributes, "setTimepoint:", timepoint);
    }

    if (prioritization != CGSTransitPrioritizationDefault || avoidedModes.count) {
        id options = CGSObject(attributes, "transitOptions");
        if (prioritization != CGSTransitPrioritizationDefault) {
            CGSSetInt32(options, "setPrioritization:", (int32_t)prioritization);
        }
        for (NSNumber *mode in avoidedModes) {
            CGSSetInt32(options, "addAvoidedMode:", mode.intValue);
        }
    }

    id parameters = [CGSRequireClass(@"GEODirectionsServiceRequestParameters") new];
    CGSSetUInt64(parameters, "setRequestType:", 1);
    CGSSetInt32(parameters, "setTransportType:", transit);
    CGSSetObject(parameters, "setWaypoints:", @[origin, destination]);
    CGSSetObject(parameters, "setRouteAttributes:", CGSRequireValue(attributes, @"route attributes"));
    CGSSetUInt64(parameters, "setMaxRouteCount:", maxRouteCount);
    return parameters;
}

static NSString *CGSFirstFormattedText(id instructions, const char *name) {
    if (!instructions) {
        return nil;
    }
    NSArray *formattedStrings = CGSArray(instructions, name);
    Class formattedClass = CGSRequireClass(@"GEOFormattedString");
    Class composedClass = CGSRequireClass(@"GEOComposedString");
    for (id formatted in formattedStrings) {
        if (![formatted isKindOfClass:formattedClass]) {
            continue;
        }
        id composed = CGSInitObject(composedClass, "initWithGeoFormattedString:", formatted);
        NSString *text = CGSString(composed, "stringWithDefaultOptions");
        if (text.length) {
            return text;
        }
    }
    return nil;
}

static id CGSTransitInstructionList(id step) {
    id instructions = step ? CGSObject(step, "instructions") : nil;
    return instructions ? CGSObject(instructions, "transitListInstruction") : nil;
}

static double CGSCheckedDistance(double distance) {
    if (!isfinite(distance) || distance < 0 || distance >= (double)NSIntegerMax) {
        CGSRaiseError(CGSErrorExceptionCaught, @"Apple Maps returned an invalid transit distance.");
    }
    return distance;
}

static NSString *CGSStopName(id step, const char *selector) {
    id stop = step ? CGSObject(step, selector) : nil;
    return stop ? CGSString(stop, "nameDisplayString") : nil;
}

@implementation CGSTransitLegDTO
- (void)readStepsFromSegment:(id)segment walking:(BOOL)walking {
    NSArray *steps = CGSArray(segment, "steps");
    Class stepClass = CGSRequireClass(@"GEOComposedRouteStep");
    uint64_t duration = 0;
    double distance = 0;
    BOOL hasSteps = NO;

    for (id step in steps) {
        if (![step isKindOfClass:stepClass]) {
            continue;
        }
        hasSteps = YES;
        uint32_t stepDuration = CGSUInt32(step, "duration");
        if (stepDuration > (uint64_t)NSIntegerMax - duration) {
            CGSRaiseError(CGSErrorExceptionCaught, @"Apple Maps returned an invalid leg duration.");
        }
        duration += stepDuration;
        distance += CGSCheckedDistance(CGSDouble(step, "distance"));
        if (walking && !_instruction) {
            _instruction = [CGSFirstFormattedText(CGSTransitInstructionList(step), "commandFormatteds") copy];
        }
    }

    if (hasSteps) {
        _durationSeconds = @(duration);
        _distanceMeters = @(CGSCheckedDistance(distance));
        _arrivalTime = [_departureTime dateByAddingTimeInterval:(NSTimeInterval)duration];
    }
}

+ (instancetype)transitLegFromSegment:(id)segment {
    CGSTransitLegDTO *leg = [CGSTransitLegDTO new];
    id line = CGSObject(segment, "transitLine");
    leg->_mode = [CGSBridge modeStringForLine:line];
    leg->_line = [CGSString(line, "name") copy];
    leg->_agency = [CGSSystemNameForLine(line) copy];
    leg->_departureTime = CGSDate(segment, "departureTime");
    uint64_t stopCount = CGSUInt64(segment, "numberOfTransitStops");
    if (stopCount > (uint64_t)NSIntegerMax) {
        CGSRaiseError(CGSErrorExceptionCaught, @"Apple Maps returned an invalid stop count.");
    }
    leg->_stopCount = @(stopCount);

    id boardStep = CGSObject(segment, "boardStep");
    id alightStep = CGSObject(segment, "alightStep");
    id list = CGSTransitInstructionList(boardStep);
    leg->_departureStop = [CGSStopName(boardStep, "startingStop") copy];
    leg->_arrivalStop = [CGSStopName(alightStep, "endingStop") copy];
    leg->_instruction = [CGSFirstFormattedText(list, "commandFormatteds") copy];
    leg->_headsign = [CGSFirstFormattedText(list, "detailFormatteds") copy];
    [leg readStepsFromSegment:segment walking:NO];
    return leg;
}

+ (instancetype)walkingLegFromSegment:(id)segment {
    CGSTransitLegDTO *leg = [CGSTransitLegDTO new];
    leg->_mode = @"walk";
    [leg readStepsFromSegment:segment walking:YES];
    return leg;
}
@end

static NSString *CGSFareText(id route) {
    id fare = CGSCheckedValue(CGSObject(route, "transitFareTextString"),
                              CGSRequireClass(@"GEOComposedString"), @"fare text");
    return fare ? CGSString(fare, "stringWithDefaultOptions") : nil;
}

@implementation CGSTransitRouteDTO
+ (instancetype)routeFromPayload:(id)route {
    CGSTransitRouteDTO *result = [CGSTransitRouteDTO new];
    result->_durationSeconds = CGSUInt32(route, "expectedTime");
    result->_distanceMeters = (NSInteger)llround(CGSCheckedDistance(CGSDouble(route, "distance")));
    result->_departureTime = CGSDate(route, "startDate");
    result->_arrivalTime = [result->_departureTime dateByAddingTimeInterval:result->_durationSeconds];
    result->_fareText = [CGSFareText(route) copy];

    NSArray *segments = CGSArray(route, "segments");
    Class walkingClass = CGSRequireClass(@"GEOComposedWalkingRouteSegment");
    Class transitClass = CGSRequireClass(@"GEOComposedTransitTripRouteSegment");
    NSMutableArray<CGSTransitLegDTO *> *legs = [NSMutableArray array];
    for (id segment in segments) {
        if ([segment isKindOfClass:transitClass]) {
            [legs addObject:[CGSTransitLegDTO transitLegFromSegment:segment]];
        } else if ([segment isKindOfClass:walkingClass]) {
            [legs addObject:[CGSTransitLegDTO walkingLegFromSegment:segment]];
        }
    }
    if (segments.count > 0 && legs.count == 0) {
        CGSRaiseError(CGSErrorExceptionCaught, @"Apple Maps returned unrecognized transit route segments.");
    }
    result->_legs = [legs copy];
    return result;
}
@end

@implementation CGSBridgeHealthDTO
+ (instancetype)healthFromVerifier:(BOOL (^)(NSString *, NSString *, BOOL, NSString *))verifier {
    CGSAvailability available = CGSShared;
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    for (NSUInteger index = 0; index < sizeof(CGSProbes) / sizeof(CGSProbes[0]); index++) {
        const CGSProbeEntry *probe = &CGSProbes[index];
        if (!verifier(probe->className, probe->selectorName, probe->classMethod, probe->encoding)) {
            available &= ~probe->availability;
            [missing addObject:[NSString stringWithFormat:@"%c[%@ %@]",
                                probe->classMethod ? '+' : '-', probe->className, probe->selectorName]];
        }
    }

    CGSBridgeHealthDTO *health = [CGSBridgeHealthDTO new];
    health->_departuresAvailable = (available & CGSDepartures) != 0;
    health->_transitAvailable = (available & CGSTransit) != 0;
    health->_missingSelectors = [missing copy];
    return health;
}
@end

@implementation CGSBridge

+ (BOOL)verifySelectorNamed:(NSString *)selectorName
               onClassNamed:(NSString *)className
              isClassMethod:(BOOL)isClassMethod
       expectedTypeEncoding:(NSString *)expectedTypeEncoding
                      error:(NSError **)error {
    (void)[MKMapItem class];
    Class cls = NSClassFromString(className);
    SEL selector = NSSelectorFromString(selectorName);
    Method method = isClassMethod ? class_getClassMethod(cls, selector) : class_getInstanceMethod(cls, selector);
    NSError *failure = CGSVerifyMethod(method, cls, selector, expectedTypeEncoding);
    if (failure && error) {
        *error = failure;
    }
    return failure == nil;
}

+ (CGSBridgeHealthDTO *)healthFromVerifier:(BOOL (^)(NSString *, NSString *, BOOL, NSString *))verifier {
    return [CGSBridgeHealthDTO healthFromVerifier:verifier];
}

+ (CGSBridgeHealthDTO *)probeSelectorHealth {
    return [self healthFromVerifier:^BOOL(NSString *className, NSString *selectorName, BOOL classMethod,
                                         NSString *expectedEncoding) {
        return [self verifySelectorNamed:selectorName
                            onClassNamed:className
                           isClassMethod:classMethod
                    expectedTypeEncoding:expectedEncoding
                                   error:nil];
    }];
}

+ (NSString *)modeStringForTransitType:(int32_t)transitType hasTransitType:(BOOL)hasTransitType {
    if (!hasTransitType) return @"transit";
    if (transitType == 0 || (transitType >= 900 && transitType <= 999)) return @"light_rail";
    if (transitType == 1 || (transitType >= 400 && transitType <= 499)) return @"subway";
    if (transitType == 2 || (transitType >= 100 && transitType <= 199)) return @"rail";
    if (transitType == 3 || (transitType >= 700 && transitType <= 799)) return @"bus";
    if (transitType == 4 || (transitType >= 1000 && transitType <= 1099)) return @"ferry";
    return @"transit";
}

+ (NSString *)modeStringForLine:(id)line {
    @try {
        Ivar ivar = class_getInstanceVariable(object_getClass(line), "_line");
        const char *encoding = ivar ? ivar_getTypeEncoding(ivar) : NULL;
        if (encoding && encoding[0] == '@') {
            id pbLine = object_getIvar(line, ivar);
            if ([pbLine isKindOfClass:NSClassFromString(@"GEOPBTransitLine")] &&
                CGSBool(pbLine, "hasTransitType")) {
                return [self modeStringForTransitType:CGSInt32(pbLine, "transitType") hasTransitType:YES];
            }
        }
    } @catch (id exception) {
        // Vehicle type is optional even when the private protobuf shape changes.
    }
    return @"transit";
}

+ (NSError *)classifyRouteError:(NSError *)error
             hasDirectionsError:(BOOL)hasDirectionsError
                     routeCount:(NSUInteger)routeCount {
    if (error) {
        BOOL geoError = [error.domain isEqualToString:@"GEOErrorDomain"];
        BOOL mapError = [error.domain isEqualToString:MKErrorDomain];
        NSInteger code = error.code;
        if ((geoError && code == -3) || (mapError && code == MKErrorLoadingThrottled)) {
            return CGSMakeError(CGSErrorThrottled, @"Apple Maps temporarily throttled the transit request.");
        }
        if ((geoError && (code == -8 || (code == -7 && hasDirectionsError))) ||
            (mapError && code == MKErrorDirectionsNotFound)) {
            return CGSMakeError(CGSErrorRouteNotFound, @"Apple Maps found no transit route.");
        }
        return CGSMakeError(CGSErrorRequestFailed, @"The Apple Maps transit request failed.");
    }
    return routeCount == 0 ? CGSMakeError(CGSErrorRouteNotFound, @"Apple Maps found no transit route.") : nil;
}

+ (CGSStationBoardDTO *)stationBoardFromMapItem:(MKMapItem *)mapItem error:(NSError **)error {
    @try {
        (void)[MKMapItem class];
        return [CGSStationBoardDTO boardFromMapItem:mapItem];
    } @catch (id exception) {
        if (error) {
            *error = CGSExceptionError(exception);
        }
        return nil;
    }
}

+ (NSArray<CGSTransitRouteDTO *> *)routesFromPayload:(id)payload error:(NSError **)error {
    @try {
        NSArray *routes = CGSCheckedValue(payload, [NSArray class], @"routes");
        Class routeClass = CGSRequireClass(@"GEOComposedRoute");
        NSMutableArray<CGSTransitRouteDTO *> *result = [NSMutableArray array];
        for (id route in routes) {
            if ([route isKindOfClass:routeClass]) {
                [result addObject:[CGSTransitRouteDTO routeFromPayload:route]];
            }
        }
        if (routes.count > 0 && result.count == 0) {
            CGSRaiseError(CGSErrorExceptionCaught, @"Apple Maps returned unrecognized transit route objects.");
        }
        return [result copy];
    } @catch (id exception) {
        if (error) {
            *error = CGSExceptionError(exception);
        }
        return nil;
    }
}

+ (CGSCancelToken *)requestTransitFromMapItem:(MKMapItem *)originMapItem
                              originLocation:(CLLocation *)originLocation
                                   toMapItem:(MKMapItem *)destinationMapItem
                         destinationLocation:(CLLocation *)destinationLocation
                               timepointKind:(CGSTimepointKind)timepointKind
                               timepointDate:(NSDate *)timepointDate
                              prioritization:(CGSTransitPrioritization)prioritization
                                avoidedModes:(NSArray<NSNumber *> *)avoidedModes
                               maxRouteCount:(NSUInteger)maxRouteCount
                                  completion:(CGSCompletion)completion {
    CGSCancelToken *token = [[CGSCancelToken alloc] initWithCompletion:completion];
    NSError *submissionError = nil;
    @try {
        (void)[MKMapItem class];
        id parameters = CGSRouteParameters(originMapItem, originLocation, destinationMapItem, destinationLocation,
                                           timepointKind, timepointDate, prioritization, avoidedModes, maxRouteCount);
        id service = CGSObject(CGSRequireClass(@"GEODirectionsService"), "sharedService");
        id request = CGSRequestRoutes(service, parameters, ^(NSArray *routes, NSError *error, id directionsError) {
            CGSCompletion deliver = [token claimCompletion];
            if (!deliver) {
                return;
            }

            NSArray<CGSTransitRouteDTO *> *result = nil;
            NSError *failure = nil;
            @try {
                CGSCheckedValue(routes, [NSArray class], @"routes");
                CGSCheckedValue(error, [NSError class], @"route error");
                failure = [self classifyRouteError:error
                                hasDirectionsError:directionsError != nil
                                        routeCount:routes.count];
                if (!failure) {
                    result = [self routesFromPayload:routes error:&failure];
                    if (!failure && result.count == 0) {
                        failure = [self classifyRouteError:nil hasDirectionsError:NO routeCount:0];
                        result = nil;
                    }
                }
            } @catch (id exception) {
                failure = CGSExceptionError(exception);
            }
            deliver(result, failure);
        });
        if (request) {
            [token installRequest:request];
        } else {
            submissionError = CGSMakeError(CGSErrorRequestFailed, @"Apple Maps returned no transit request.");
        }
    } @catch (id exception) {
        submissionError = CGSExceptionError(exception);
    }
    if (submissionError) {
        CGSCompletion deliver = [token claimCompletion];
        if (deliver) {
            deliver(nil, submissionError);
        }
    }
    return token;
}
@end
