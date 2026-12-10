#import <Foundation/Foundation.h>
#import <MapKit/MapKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const CGSErrorDomain;

typedef NS_ERROR_ENUM(CGSErrorDomain, CGSErrorCode) {
    CGSErrorSelectorUnavailable = 1,
    CGSErrorSignatureMismatch = 2,
    CGSErrorRouteNotFound = 3,
    CGSErrorThrottled = 4,
    CGSErrorRequestFailed = 5,
    CGSErrorExceptionCaught = 6,
};

typedef NS_ENUM(NSInteger, CGSTimepointKind) {
    CGSTimepointKindNone = 0,
    CGSTimepointKindDepartAt = 1, // maps to GEO _type = 0 (DEPART)
    CGSTimepointKindArriveBy = 2, // maps to GEO _type = 1 (ARRIVE)
};

typedef NS_ENUM(NSInteger, CGSTransitPrioritization) {
    CGSTransitPrioritizationDefault = 0,
    CGSTransitPrioritizationFewerTransfers = 2,
    CGSTransitPrioritizationLessWalking = 3,
};

NS_SWIFT_SENDABLE
@interface CGSDepartureDTO : NSObject
@property (nonatomic, copy, readonly) NSString *line;
@property (nonatomic, copy, readonly, nullable) NSString *system;
@property (nonatomic, copy, readonly, nullable) NSString *direction;
@property (nonatomic, copy, readonly, nullable) NSString *headsign;
@property (nonatomic, strong, readonly) NSDate *departureDate;
@property (nonatomic, strong, readonly, nullable) NSDate *scheduledDepartureDate;
@property (nonatomic, copy, readonly) NSString *liveStatus; // "on_time" | "delayed" | "scheduled" | "canceled"
@end

NS_SWIFT_SENDABLE
@interface CGSIncidentDTO : NSObject
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly, nullable) NSString *summary;
@property (nonatomic, copy, readonly, nullable) NSString *fullDescription;
@property (nonatomic, strong, readonly, nullable) NSDate *startDate;
@property (nonatomic, strong, readonly, nullable) NSDate *endDate;
@property (nonatomic, assign, readonly) BOOL isBlocking;
@property (nonatomic, copy, readonly) NSArray<NSString *> *affectedLines;
@end

NS_SWIFT_SENDABLE
@interface CGSStationBoardDTO : NSObject
@property (nonatomic, assign, readonly) BOOL hasTransitInfo;
@property (nonatomic, copy, readonly) NSArray<NSString *> *lines;
@property (nonatomic, copy, readonly) NSArray<NSString *> *systems;
@property (nonatomic, copy, readonly) NSArray<CGSDepartureDTO *> *departures;
@property (nonatomic, copy, readonly) NSArray<CGSIncidentDTO *> *incidents;
@end

NS_SWIFT_SENDABLE
@interface CGSTransitLegDTO : NSObject
@property (nonatomic, copy, readonly) NSString *mode; // "walk"|"subway"|"bus"|"rail"|"light_rail"|"ferry"|"transit"
@property (nonatomic, strong, readonly, nullable) NSNumber *distanceMeters;
@property (nonatomic, strong, readonly, nullable) NSNumber *durationSeconds;
@property (nonatomic, copy, readonly, nullable) NSString *instruction;
@property (nonatomic, copy, readonly, nullable) NSString *line;
@property (nonatomic, copy, readonly, nullable) NSString *headsign;
@property (nonatomic, copy, readonly, nullable) NSString *agency;
@property (nonatomic, copy, readonly, nullable) NSString *departureStop;
@property (nonatomic, copy, readonly, nullable) NSString *arrivalStop;
@property (nonatomic, strong, readonly, nullable) NSDate *departureTime;
@property (nonatomic, strong, readonly, nullable) NSDate *arrivalTime;
@property (nonatomic, strong, readonly, nullable) NSNumber *stopCount;
@end

NS_SWIFT_SENDABLE
@interface CGSTransitRouteDTO : NSObject
@property (nonatomic, assign, readonly) NSInteger durationSeconds;
@property (nonatomic, assign, readonly) NSInteger distanceMeters;
@property (nonatomic, strong, readonly, nullable) NSDate *departureTime;
@property (nonatomic, strong, readonly, nullable) NSDate *arrivalTime;
@property (nonatomic, copy, readonly, nullable) NSString *fareText;
@property (nonatomic, copy, readonly) NSArray<CGSTransitLegDTO *> *legs;
@end

NS_SWIFT_SENDABLE
@interface CGSBridgeHealthDTO : NSObject
@property (nonatomic, assign, readonly) BOOL departuresAvailable;
@property (nonatomic, assign, readonly) BOOL transitAvailable;
@property (nonatomic, copy, readonly) NSArray<NSString *> *missingSelectors;
@end

NS_SWIFT_SENDABLE
@interface CGSCancelToken : NSObject
/// Thread-safe, idempotent, non-blocking cancel: suppresses any handler that has not yet claimed completion,
/// clears retained callback/request state, and dispatches best-effort native cancel asynchronously on a utility queue.
/// A callback that already claimed completion before `-cancel` may still finish delivering once outside the lock.
- (void)cancel;
@end

@interface CGSBridge : NSObject
/// Production Objective-C runtime selector/ABI verifier (`method_copyReturnType` + `method_copyArgumentType`).
/// `expectedTypeEncoding` uses canonical pipe-delimited per-position format: `"<ret>|<arg0>|<arg1>|..."`.
+ (BOOL)verifySelectorNamed:(NSString *)selectorName
               onClassNamed:(NSString *)className
              isClassMethod:(BOOL)isClassMethod
       expectedTypeEncoding:(nullable NSString *)expectedTypeEncoding
                      error:(NSError * _Nullable * _Nullable)error;

/// Production GTFS extended `transitType` mapper (used during leg extraction and tested directly).
+ (NSString *)modeStringForTransitType:(int32_t)transitType hasTransitType:(BOOL)hasTransitType;

/// Production route error classifier (`error != nil` takes precedence over `routeCount == 0`).
+ (nullable NSError *)classifyRouteError:(nullable NSError *)error
                      hasDirectionsError:(BOOL)hasDirectionsError
                              routeCount:(NSUInteger)routeCount;

/// Production health aggregator shared by `probeSelectorHealth` and deterministic unit tests.
+ (CGSBridgeHealthDTO *)healthFromVerifier:(BOOL (^)(NSString *className,
                                                     NSString *selectorName,
                                                     BOOL isClassMethod,
                                                     NSString *expectedEncoding))verifier;

/// Passive per-verb selector health probe for `cobble doctor` (zero network calls).
+ (CGSBridgeHealthDTO *)probeSelectorHealth;

/// Returns a board with `hasTransitInfo == NO` when the item is not a transit stop.
/// Returns nil with a `CGSErrorDomain` error when the native bridge cannot read the payload.
+ (nullable CGSStationBoardDTO *)stationBoardFromMapItem:(MKMapItem *)mapItem
                                                   error:(NSError * _Nullable * _Nullable)error;

/// Delivers `completion` at most once (synchronously on validation failure, or once asynchronously unless
/// suppressed by `-cancel` before claiming completion), clearing retained state on every terminal transition
/// and returning a non-nil thread-safe `CGSCancelToken`.
+ (CGSCancelToken *)requestTransitFromMapItem:(nullable MKMapItem *)originMapItem
                               originLocation:(nullable CLLocation *)originLocation
                                    toMapItem:(nullable MKMapItem *)destinationMapItem
                          destinationLocation:(nullable CLLocation *)destinationLocation
                                timepointKind:(CGSTimepointKind)timepointKind
                                timepointDate:(nullable NSDate *)timepointDate
                               prioritization:(CGSTransitPrioritization)prioritization
                                 avoidedModes:(NSArray<NSNumber *> *)avoidedModes
                                maxRouteCount:(NSUInteger)maxRouteCount
                                   completion:(void (^ NS_SWIFT_SENDABLE)(NSArray<CGSTransitRouteDTO *> * _Nullable routes,
                                                                          NSError * _Nullable error))completion;
@end

NS_ASSUME_NONNULL_END
