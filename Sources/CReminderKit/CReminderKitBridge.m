// Sources/CReminderKit/CReminderKitBridge.m
// Scaffold DTO implementations and unimplemented bridge stubs for Wave 4 locked tests.

#import "CReminderKitBridge.h"
#import "REMPrivateDeclarations.h"

NSErrorDomain const CRKErrorDomain = @"dev.grannyswift.CReminderKit";

NSError *CRKMakeError(CRKErrorCode code, NSString *message) {
    return [NSError errorWithDomain:CRKErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"CReminderKit error"}];
}

static BOOL CRKSetUnimplemented(NSError * _Nullable * _Nullable error, NSString *name) {
    if (error != NULL) {
        *error = CRKMakeError(CRKErrorSelectorUnavailable,
                              [NSString stringWithFormat:@"%@ is not yet implemented.", name]);
    }
    return NO;
}

@implementation CRKSelectorProbeDTO
- (instancetype)initWithCapabilityName:(NSString *)capabilityName
                             className:(NSString *)className
                          selectorName:(NSString *)selectorName
                         isClassMethod:(BOOL)isClassMethod
                             available:(BOOL)available
                         optionalProbe:(BOOL)optionalProbe {
    self = [super init];
    if (self) {
        _capabilityName = [capabilityName copy];
        _className = [className copy];
        _selectorName = [selectorName copy];
        _isClassMethod = isClassMethod;
        _available = available;
        _optionalProbe = optionalProbe;
    }
    return self;
}
@end

@implementation CRKRuntimeHealthDTO
- (instancetype)initWithFrameworkLoaded:(BOOL)frameworkLoaded
                          frameworkPath:(nullable NSString *)frameworkPath
                  supportedCapabilities:(CRKCapabilityMask)supportedCapabilities
                   remStoreInstantiated:(BOOL)remStoreInstantiated
                             saveCalled:(BOOL)saveCalled
                                 probes:(NSArray<CRKSelectorProbeDTO *> *)probes {
    self = [super init];
    if (self) {
        _frameworkLoaded = frameworkLoaded;
        _frameworkPath = [frameworkPath copy];
        _supportedCapabilities = supportedCapabilities;
        _remStoreInstantiated = remStoreInstantiated;
        _saveCalled = saveCalled;
        _probes = [probes copy];
    }
    return self;
}
@end

@implementation CRKSectionDTO
- (instancetype)initWithUUID:(NSString *)uuid
                 displayName:(NSString *)displayName
                    listUUID:(NSString *)listUUID
                creationDate:(nullable NSDate *)creationDate {
    self = [super init];
    if (self) {
        _uuid = [uuid copy];
        _displayName = [displayName copy];
        _listUUID = [listUUID copy];
        _creationDate = [creationDate copy];
    }
    return self;
}
@end

@implementation CRKGroupDTO
- (instancetype)initWithUUID:(NSString *)uuid
                       title:(NSString *)title
                 accountUUID:(NSString *)accountUUID
                 accountName:(NSString *)accountName
              childListUUIDs:(NSArray<NSString *> *)childListUUIDs {
    self = [super init];
    if (self) {
        _uuid = [uuid copy];
        _title = [title copy];
        _accountUUID = [accountUUID copy];
        _accountName = [accountName copy];
        _childListUUIDs = [childListUUIDs copy];
    }
    return self;
}
@end

@implementation CRKListDTO
- (instancetype)initWithUUID:(NSString *)uuid
          externalIdentifier:(nullable NSString *)externalIdentifier
                       title:(NSString *)title
                 accountUUID:(NSString *)accountUUID
                 accountName:(NSString *)accountName
             parentGroupUUID:(nullable NSString *)parentGroupUUID
           colorSymbolicName:(nullable NSString *)colorSymbolicName
                 badgeEmblem:(nullable NSString *)badgeEmblem
                    isPinned:(BOOL)isPinned
                    isShared:(BOOL)isShared
                isSharedToMe:(BOOL)isSharedToMe
supportsMoveAcrossSharedLists:(BOOL)supportsMoveAcrossSharedLists
                    sections:(NSArray<CRKSectionDTO *> *)sections {
    self = [super init];
    if (self) {
        _uuid = [uuid copy];
        _externalIdentifier = [externalIdentifier copy];
        _title = [title copy];
        _accountUUID = [accountUUID copy];
        _accountName = [accountName copy];
        _parentGroupUUID = [parentGroupUUID copy];
        _colorSymbolicName = [colorSymbolicName copy];
        _badgeEmblem = [badgeEmblem copy];
        _isPinned = isPinned;
        _isShared = isShared;
        _isSharedToMe = isSharedToMe;
        _supportsMoveAcrossSharedLists = supportsMoveAcrossSharedLists;
        _sections = [sections copy];
    }
    return self;
}
@end

@implementation CRKDeletedReminderDTO
- (instancetype)initWithUUID:(NSString *)uuid
                       title:(NSString *)title
                    listUUID:(nullable NSString *)listUUID
                   listTitle:(nullable NSString *)listTitle
                 accountUUID:(nullable NSString *)accountUUID
                 accountName:(nullable NSString *)accountName
          parentReminderUUID:(nullable NSString *)parentReminderUUID
                subtaskCount:(NSInteger)subtaskCount
                deletionDate:(nullable NSDate *)deletionDate {
    self = [super init];
    if (self) {
        _uuid = [uuid copy];
        _title = [title copy];
        _listUUID = [listUUID copy];
        _listTitle = [listTitle copy];
        _accountUUID = [accountUUID copy];
        _accountName = [accountName copy];
        _parentReminderUUID = [parentReminderUUID copy];
        _subtaskCount = subtaskCount;
        _deletionDate = [deletionDate copy];
    }
    return self;
}
@end

@implementation CRKReminderDTO
- (instancetype)initWithUUID:(NSString *)uuid
daCalendarItemUniqueIdentifier:(nullable NSString *)daCalendarItemUniqueIdentifier
                    listUUID:(NSString *)listUUID
                       title:(NSString *)title
                       notes:(nullable NSString *)notes
                 isCompleted:(BOOL)isCompleted
              completionDate:(nullable NSDate *)completionDate
                    priority:(NSInteger)priority
                   isFlagged:(BOOL)isFlagged
                    isUrgent:(BOOL)isUrgent
        earlyReminderSummary:(nullable NSString *)earlyReminderSummary
          parentReminderUUID:(nullable NSString *)parentReminderUUID
                subtaskUUIDs:(NSArray<NSString *> *)subtaskUUIDs
                 sectionUUID:(nullable NSString *)sectionUUID
                    hashtags:(NSArray<NSString *> *)hashtags
              richURLStrings:(NSArray<NSString *> *)richURLStrings
            messagingHandles:(NSArray<NSString *> *)messagingHandles
          assigneeShareeUUID:(nullable NSString *)assigneeShareeUUID
             attachmentCount:(NSInteger)attachmentCount {
    self = [super init];
    if (self) {
        _uuid = [uuid copy];
        _daCalendarItemUniqueIdentifier = [daCalendarItemUniqueIdentifier copy];
        _listUUID = [listUUID copy];
        _title = [title copy];
        _notes = [notes copy];
        _isCompleted = isCompleted;
        _completionDate = [completionDate copy];
        _priority = priority;
        _isFlagged = isFlagged;
        _isUrgent = isUrgent;
        _earlyReminderSummary = [earlyReminderSummary copy];
        _parentReminderUUID = [parentReminderUUID copy];
        _subtaskUUIDs = [subtaskUUIDs copy];
        _sectionUUID = [sectionUUID copy];
        _hashtags = [hashtags copy];
        _richURLStrings = [richURLStrings copy];
        _messagingHandles = [messagingHandles copy];
        _assigneeShareeUUID = [assigneeShareeUUID copy];
        _attachmentCount = attachmentCount;
    }
    return self;
}
@end

@implementation CRKCloneResultDTO
- (instancetype)initWithSourceUUID:(NSString *)sourceUUID
                   destinationUUID:(NSString *)destinationUUID
                      subtaskIDMap:(NSDictionary<NSString *, NSString *> *)subtaskIDMap {
    self = [super init];
    if (self) {
        _sourceUUID = [sourceUUID copy];
        _destinationUUID = [destinationUUID copy];
        _subtaskIDMap = [subtaskIDMap copy];
    }
    return self;
}
@end

@implementation CRKSmartListDTO
- (instancetype)initWithUUID:(NSString *)uuid
                       title:(NSString *)title
                 accountUUID:(NSString *)accountUUID
                  filterData:(nullable NSData *)filterData
                    isPinned:(BOOL)isPinned {
    self = [super init];
    if (self) {
        _uuid = [uuid copy];
        _title = [title copy];
        _accountUUID = [accountUUID copy];
        _filterData = [filterData copy];
        _isPinned = isPinned;
    }
    return self;
}
@end

@implementation CRKTemplateDTO
- (instancetype)initWithUUID:(NSString *)uuid
                       title:(NSString *)title
                 accountUUID:(NSString *)accountUUID
                sectionCount:(NSInteger)sectionCount
                   itemCount:(NSInteger)itemCount {
    self = [super init];
    if (self) {
        _uuid = [uuid copy];
        _title = [title copy];
        _accountUUID = [accountUUID copy];
        _sectionCount = sectionCount;
        _itemCount = itemCount;
    }
    return self;
}
@end

@implementation CRKListAppearanceSpec
@end

@implementation CRKReminderMutationSpec
@end

@implementation CRKReminderBridge

+ (CRKRuntimeHealthDTO *)probeRuntimeHealth {
    return [[CRKRuntimeHealthDTO alloc] initWithFrameworkLoaded:NO
                                                  frameworkPath:nil
                                          supportedCapabilities:CRKCapabilityNone
                                           remStoreInstantiated:NO
                                                     saveCalled:NO
                                                         probes:@[]];
}

+ (nullable NSString *)normalizeBareUUID:(NSString *)rawIdentifier {
    (void)rawIdentifier;
    return nil;
}

+ (BOOL)verifySelectorNamed:(NSString *)selectorName
               onClassNamed:(NSString *)className
              isClassMethod:(BOOL)isClassMethod
       expectedReturnPrefix:(nullable NSString *)expectedReturnPrefix
      expectedArgumentCount:(NSInteger)expectedArgumentCount
                      error:(NSError * _Nullable * _Nullable)error {
    (void)selectorName;
    (void)className;
    (void)isClassMethod;
    (void)expectedReturnPrefix;
    (void)expectedArgumentCount;
    return CRKSetUnimplemented(error, @"verifySelectorNamed");
}

+ (BOOL)simulateExceptionNamed:(NSString *)exceptionName
                        reason:(NSString *)reason
                         error:(NSError * _Nullable * _Nullable)error {
    (void)exceptionName;
    (void)reason;
    return CRKSetUnimplemented(error, @"simulateExceptionNamed");
}

- (nullable instancetype)initAndReturnError:(NSError * _Nullable * _Nullable)error {
    CRKSetUnimplemented(error, @"initAndReturnError");
    return nil;
}

- (BOOL)preflightCapabilities:(CRKCapabilityMask)requiredMask
                        error:(NSError * _Nullable * _Nullable)error {
    (void)requiredMask;
    return CRKSetUnimplemented(error, @"preflightCapabilities");
}

@end
