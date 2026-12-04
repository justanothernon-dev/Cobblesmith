// Sources/CReminderKit/include/CReminderKitBridge.h
// Adapted from apple-pim, reminderkit-cli, and remctl (MIT License).
// Copyright (c) 2025 Omar Shahine; Copyright (c) 2026 John Matthew Tennant; Copyright (c) 2026 RemCTL contributors.
// Pure Foundation DTO boundary for Swift 6 strict concurrency.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const CRKErrorDomain;

typedef NS_ERROR_ENUM(CRKErrorDomain, CRKErrorCode) {
    CRKErrorFrameworkLoadFailed  = 1001,
    CRKErrorClassUnavailable     = 1002,
    CRKErrorSelectorUnavailable  = 1003,
    CRKErrorSignatureMismatch    = 1004,
    CRKErrorObjectNotFound       = 1005,
    CRKErrorPreconditionFailed   = 1006,
    CRKErrorSaveFailed           = 1007,
    CRKErrorObjCException        = 1008,
    CRKErrorVerificationMismatch = 1009,
};

typedef NS_OPTIONS(NSUInteger, CRKCapabilityMask) {
    CRKCapabilityNone              = 0,
    CRKCapabilityCoreStoreReads    = 1 << 0,
    CRKCapabilityListsAndGroups    = 1 << 1,
    CRKCapabilitySections          = 1 << 2,
    CRKCapabilitySectionMembership = 1 << 3,
    CRKCapabilitySubtasks          = 1 << 4,
    CRKCapabilityHashtags          = 1 << 5,
    CRKCapabilityFlagged           = 1 << 6,
    CRKCapabilityRichURLs          = 1 << 7,
    CRKCapabilityListReparent      = 1 << 8,
    CRKCapabilityEarlyReminders    = 1 << 9,
    CRKCapabilityAssignments       = 1 << 10,
    CRKCapabilityUrgentAlarms      = 1 << 11,
    CRKCapabilitySmartLists        = 1 << 12,
    CRKCapabilityTemplates         = 1 << 13,
    CRKCapabilityRecentlyDeleted   = 1 << 14,
    CRKCapabilityMessagingTriggers = 1 << 15,
    CRKCapabilityImageAttachments  = 1 << 16,
    CRKCapabilityManualOrdering    = 1 << 17,
} NS_SWIFT_NAME(ReminderKitCapabilities);

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKSelectorProbe)
@interface CRKSelectorProbeDTO : NSObject
@property (nonatomic, copy, readonly) NSString *capabilityName;
@property (nonatomic, copy, readonly) NSString *className;
@property (nonatomic, copy, readonly) NSString *selectorName;
@property (nonatomic, assign, readonly) BOOL isClassMethod;
@property (nonatomic, assign, readonly) BOOL available;
@property (nonatomic, assign, readonly) BOOL optionalProbe;
- (instancetype)initWithCapabilityName:(NSString *)capabilityName
                             className:(NSString *)className
                          selectorName:(NSString *)selectorName
                         isClassMethod:(BOOL)isClassMethod
                             available:(BOOL)available
                         optionalProbe:(BOOL)optionalProbe;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKRuntimeHealth)
@interface CRKRuntimeHealthDTO : NSObject
@property (nonatomic, assign, readonly) BOOL frameworkLoaded;
@property (nonatomic, copy, readonly, nullable) NSString *frameworkPath;
@property (nonatomic, assign, readonly) CRKCapabilityMask supportedCapabilities;
@property (nonatomic, assign, readonly) BOOL remStoreInstantiated;
@property (nonatomic, assign, readonly) BOOL saveCalled;
@property (nonatomic, copy, readonly) NSArray<CRKSelectorProbeDTO *> *probes;
- (instancetype)initWithFrameworkLoaded:(BOOL)frameworkLoaded
                          frameworkPath:(nullable NSString *)frameworkPath
                  supportedCapabilities:(CRKCapabilityMask)supportedCapabilities
                   remStoreInstantiated:(BOOL)remStoreInstantiated
                             saveCalled:(BOOL)saveCalled
                                 probes:(NSArray<CRKSelectorProbeDTO *> *)probes;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKSection)
@interface CRKSectionDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, copy, readonly) NSString *listUUID;
@property (nonatomic, copy, readonly, nullable) NSDate *creationDate;
- (instancetype)initWithUUID:(NSString *)uuid
                 displayName:(NSString *)displayName
                    listUUID:(NSString *)listUUID
                creationDate:(nullable NSDate *)creationDate;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKGroup)
@interface CRKGroupDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *accountUUID;
@property (nonatomic, copy, readonly) NSString *accountName;
@property (nonatomic, copy, readonly) NSArray<NSString *> *childListUUIDs;
- (instancetype)initWithUUID:(NSString *)uuid
                       title:(NSString *)title
                 accountUUID:(NSString *)accountUUID
                 accountName:(NSString *)accountName
              childListUUIDs:(NSArray<NSString *> *)childListUUIDs;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKList)
@interface CRKListDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly, nullable) NSString *externalIdentifier;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *accountUUID;
@property (nonatomic, copy, readonly) NSString *accountName;
@property (nonatomic, copy, readonly, nullable) NSString *parentGroupUUID;
@property (nonatomic, copy, readonly, nullable) NSString *colorSymbolicName;
@property (nonatomic, copy, readonly, nullable) NSString *badgeEmblem;
@property (nonatomic, assign, readonly) BOOL isPinned;
@property (nonatomic, assign, readonly) BOOL isShared;
@property (nonatomic, assign, readonly) BOOL isSharedToMe;
@property (nonatomic, assign, readonly) BOOL supportsMoveAcrossSharedLists;
@property (nonatomic, copy, readonly) NSArray<CRKSectionDTO *> *sections;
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
                    sections:(NSArray<CRKSectionDTO *> *)sections;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKDeletedReminder)
@interface CRKDeletedReminderDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly, nullable) NSString *listUUID;
@property (nonatomic, copy, readonly, nullable) NSString *listTitle;
@property (nonatomic, copy, readonly, nullable) NSString *accountUUID;
@property (nonatomic, copy, readonly, nullable) NSString *accountName;
@property (nonatomic, copy, readonly, nullable) NSString *parentReminderUUID;
@property (nonatomic, assign, readonly) NSInteger subtaskCount;
@property (nonatomic, copy, readonly, nullable) NSDate *deletionDate;
- (instancetype)initWithUUID:(NSString *)uuid
                       title:(NSString *)title
                    listUUID:(nullable NSString *)listUUID
                   listTitle:(nullable NSString *)listTitle
                 accountUUID:(nullable NSString *)accountUUID
                 accountName:(nullable NSString *)accountName
          parentReminderUUID:(nullable NSString *)parentReminderUUID
                subtaskCount:(NSInteger)subtaskCount
                deletionDate:(nullable NSDate *)deletionDate;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKReminder)
@interface CRKReminderDTO : NSObject
@property (nonatomic, copy, readonly, nullable) NSArray<NSDictionary<NSString *, id> *> *subtaskRecords;
@property (nonatomic, copy, readonly, nullable) NSArray<NSDictionary<NSString *, id> *> *imageRecords;
@property (nonatomic, copy, readonly, nullable) NSArray<NSDictionary<NSString *, NSNumber *> *> *earlyReminderDeltas;
@property (nonatomic, copy, readonly, nullable) NSString *sectionTitle;
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly, nullable) NSString *daCalendarItemUniqueIdentifier;
@property (nonatomic, copy, readonly) NSString *listUUID;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly, nullable) NSString *notes;
@property (nonatomic, assign, readonly) BOOL isCompleted;
@property (nonatomic, copy, readonly, nullable) NSDate *completionDate;
@property (nonatomic, assign, readonly) NSInteger priority;
@property (nonatomic, assign, readonly) BOOL isFlagged;
@property (nonatomic, assign, readonly) BOOL isUrgent;
@property (nonatomic, copy, readonly, nullable) NSString *earlyReminderSummary;
@property (nonatomic, copy, readonly, nullable) NSString *parentReminderUUID;
@property (nonatomic, copy, readonly) NSArray<NSString *> *subtaskUUIDs;
@property (nonatomic, copy, readonly, nullable) NSString *sectionUUID;
@property (nonatomic, copy, readonly) NSArray<NSString *> *hashtags;
@property (nonatomic, copy, readonly) NSArray<NSString *> *richURLStrings;
@property (nonatomic, copy, readonly) NSArray<NSString *> *messagingHandles;
@property (nonatomic, copy, readonly, nullable) NSString *assigneeShareeUUID;
@property (nonatomic, assign, readonly) NSInteger attachmentCount;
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
             attachmentCount:(NSInteger)attachmentCount;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKCloneResult)
@interface CRKCloneResultDTO : NSObject
@property (nonatomic, copy, readonly) NSString *sourceUUID;
@property (nonatomic, copy, readonly) NSString *destinationUUID;
@property (nonatomic, copy, readonly) NSDictionary<NSString *, NSString *> *subtaskIDMap;
- (instancetype)initWithSourceUUID:(NSString *)sourceUUID
                   destinationUUID:(NSString *)destinationUUID
                      subtaskIDMap:(NSDictionary<NSString *, NSString *> *)subtaskIDMap;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKSmartList)
@interface CRKSmartListDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *accountUUID;
@property (nonatomic, copy, readonly, nullable) NSData *filterData;
@property (nonatomic, assign, readonly) BOOL isPinned;
- (instancetype)initWithUUID:(NSString *)uuid
                       title:(NSString *)title
                 accountUUID:(NSString *)accountUUID
                  filterData:(nullable NSData *)filterData
                    isPinned:(BOOL)isPinned;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKTemplate)
@interface CRKTemplateDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *accountUUID;
@property (nonatomic, assign, readonly) NSInteger sectionCount;
@property (nonatomic, assign, readonly) NSInteger itemCount;
- (instancetype)initWithUUID:(NSString *)uuid
                       title:(NSString *)title
                 accountUUID:(NSString *)accountUUID
                sectionCount:(NSInteger)sectionCount
                   itemCount:(NSInteger)itemCount;
@end

NS_SWIFT_NAME(CRKListAppearance)
@interface CRKListAppearanceSpec : NSObject
@property (nonatomic, copy, nullable) NSString *colorSymbolicName;
@property (nonatomic, copy, nullable) NSString *colorHex;
@property (nonatomic, copy, nullable) NSString *emblemName;
@property (nonatomic, copy, nullable) NSString *emojiBadge;
@end

NS_SWIFT_NAME(CRKReminderMutation)
@interface CRKReminderMutationSpec : NSObject
@property (nonatomic, copy, nullable) NSString *beforeUUID;
@property (nonatomic, copy, nullable) NSString *afterUUID;
@property (nonatomic) BOOL moveFirst;
@property (nonatomic) BOOL moveLast;
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, id> *> *images;
@property (nonatomic, copy) NSString *reminderUUID;
@property (nonatomic, copy) NSString *listUUID;
@property (nonatomic, strong, nullable) NSNumber *flaggedState;
@property (nonatomic, strong, nullable) NSNumber *urgentState;
@property (nonatomic, copy, nullable) NSString *earlyReminderToken;
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, NSNumber *> *> *restoreEarlyReminderDeltas;
@property (nonatomic, assign) BOOL clearEarlyReminder;
@property (nonatomic, copy, nullable) NSString *targetSectionUUID;
@property (nonatomic, assign) BOOL clearSection;
@property (nonatomic, copy, nullable) NSString *targetParentReminderUUID;
@property (nonatomic, assign) BOOL promoteToTopLevel;
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, id> *> *subtasksToCreate;
@property (nonatomic, copy, nullable) NSArray<NSString *> *replaceAllTags;
@property (nonatomic, copy, nullable) NSArray<NSString *> *tagsToAdd;
@property (nonatomic, copy, nullable) NSArray<NSString *> *tagsToRemove;
@property (nonatomic, assign) BOOL clearAllTags;
@property (nonatomic, copy, nullable) NSArray<NSString *> *richURLsToAdd;
@property (nonatomic, copy, nullable) NSArray<NSString *> *richURLsToReplaceAll;
@property (nonatomic, assign) BOOL clearAllRichURLs;
@property (nonatomic, copy, nullable) NSArray<NSString *> *imagePathsToAdd;
@property (nonatomic, copy, nullable) NSString *assignShareeUUID;
@property (nonatomic, copy, nullable) NSString *assignOriginatorShareeUUID;
@property (nonatomic, assign) BOOL clearAssignment;
@property (nonatomic, copy, nullable) NSArray<NSString *> *messagingPhones;
@property (nonatomic, copy, nullable) NSArray<NSString *> *messagingEmails;
@property (nonatomic, assign) BOOL clearMessagingContact;
@property (nonatomic, copy, nullable) NSString *reparentToListUUID;
@end

/// Thread-confined private ReminderKit bridge. Confine strictly inside RemindersSerialActor.
NS_SWIFT_NAME(CRKReminderBridge)
@interface CRKReminderBridge : NSObject

+ (CRKRuntimeHealthDTO *)probeRuntimeHealth;
+ (nullable NSString *)normalizeBareUUID:(NSString *)rawIdentifier;
+ (BOOL)verifySelectorNamed:(NSString *)selectorName
               onClassNamed:(NSString *)className
              isClassMethod:(BOOL)isClassMethod
       expectedReturnPrefix:(nullable NSString *)expectedReturnPrefix
      expectedArgumentCount:(NSInteger)expectedArgumentCount
                      error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)simulateExceptionNamed:(NSString *)exceptionName
                        reason:(NSString *)reason
                         error:(NSError * _Nullable * _Nullable)error;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (nullable instancetype)initAndReturnError:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(init());

- (BOOL)preflightCapabilities:(CRKCapabilityMask)requiredMask
                        error:(NSError * _Nullable * _Nullable)error;

@end

@interface CRKReminderBridge (REMPrivateOperations)
/// Identity on the exact EventKit object returned by post-save readback.
+ (nullable NSString *)nativeUUIDOfSavedEventKitReminder:(id)reminder error:(NSError **)error
    NS_SWIFT_NAME(nativeUUID(ofSavedEventKitReminder:));
/// Returns all persisted Early Reminder intervals from the supplied Reminder and its store.
+ (nullable NSArray<NSDictionary<NSString *, NSNumber *> *> *)earlyReminderDeltasForReminder:(id)item
                                                                                     inStore:(id)store
                                                                                       error:(NSError **)error
    NS_SWIFT_NAME(earlyReminderDeltas(for:in:));
/// Pure order calculation shared by previews and writes.
+ (nullable NSArray<NSString *> *)orderedIDs:(NSArray<NSString *> *)ids moving:(NSString *)target
                                     before:(nullable NSString *)before after:(nullable NSString *)after
                                      first:(BOOL)first last:(BOOL)last error:(NSError **)error;
- (nullable NSArray<NSDictionary<NSString *, id> *> *)shareesInListUUID:(NSString *)listUUID error:(NSError **)error;
- (nullable CRKListDTO *)updateListMetadata:(NSString *)uuid group:(nullable NSString *)group
                                 clearGroup:(BOOL)clear appearance:(nullable CRKListAppearanceSpec *)appearance
                                      error:(NSError **)error;
- (nullable CRKGroupDTO *)updateGroupMetadata:(NSString *)uuid title:(nullable NSString *)title
                                      ordered:(nullable NSArray<NSString *> *)ordered error:(NSError **)error;
- (nullable NSArray<CRKSmartListDTO *> *)fetchSmartListsWithError:(NSError **)error;
- (nullable NSArray<CRKTemplateDTO *> *)fetchTemplatesWithError:(NSError **)error;

/// Resolve a newly saved public Reminder before constructing a native mutation plan.
- (nullable NSDictionary<NSString *, NSString *> *)identityForPublicReminderUUID:(NSString *)uuid
                                                                      inListUUID:(nullable NSString *)listUUID
                                                                           error:(NSError **)error;
/// Fetch a known native UUID without reinterpreting it as another Reminder's alias.
- (nullable CRKReminderDTO *)fetchReminderByUUID:(NSString *)reminderUUID
                                      inListUUID:(nullable NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error;
/// Maps calendar-item aliases to native Reminder UUIDs within each requested list.
- (nullable NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *)nativeUUIDsInListUUIDs:(NSArray<NSString *> *)listUUIDs
                                                                                             exactUUID:(nullable NSString *)exact
                                                                                  publicMatchListUUIDs:(NSArray<NSString *> *)publicLists
                                                                                                 error:(NSError **)error;
- (nullable NSArray<CRKDeletedReminderDTO *> *)fetchDeletedRemindersWithError:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKSectionDTO *> *)fetchSectionsInListUUID:(NSString *)listUUID
                                                         error:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKGroupDTO *> *)fetchGroupsWithError:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKListDTO *> *)fetchListsWithError:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<NSString *> *)fetchReminderOrderInListUUID:(NSString *)listUUID
                                                         error:(NSError * _Nullable * _Nullable)error;

- (nullable CRKReminderDTO *)applyPrivateMutation:(CRKReminderMutationSpec *)spec
                                            error:(NSError * _Nullable * _Nullable)error;

- (nullable CRKSectionDTO *)createSectionNamed:(NSString *)displayName
                                    inListUUID:(NSString *)listUUID
                                         error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKSectionDTO *)renameSectionUUID:(NSString *)sectionUUID
                                   inListUUID:(NSString *)listUUID
                                  displayName:(NSString *)newDisplayName
                                        error:(NSError * _Nullable * _Nullable)error;
- (BOOL)deleteSectionUUID:(NSString *)sectionUUID
               inListUUID:(NSString *)listUUID
                    error:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKSectionDTO *> *)reorderSectionUUID:(NSString *)sectionUUID
                                               inListUUID:(NSString *)listUUID
                                        beforeSectionUUID:(nullable NSString *)beforeUUID
                                         afterSectionUUID:(nullable NSString *)afterUUID
                                                moveFirst:(BOOL)moveFirst
                                                 moveLast:(BOOL)moveLast
                                                    error:(NSError * _Nullable * _Nullable)error;

- (nullable NSArray<NSString *> *)reorderReminderUUID:(NSString *)reminderUUID
                                           inListUUID:(NSString *)listUUID
                                   beforeReminderUUID:(nullable NSString *)beforeUUID
                                    afterReminderUUID:(nullable NSString *)afterUUID
                                            moveFirst:(BOOL)moveFirst
                                             moveLast:(BOOL)moveLast
                                                error:(NSError * _Nullable * _Nullable)error;

- (nullable CRKCloneResultDTO *)cloneReminderTreeUUID:(NSString *)reminderUUID
                                         fromListUUID:(NSString *)sourceListUUID
                                           toListUUID:(NSString *)destinationListUUID
                                                error:(NSError * _Nullable * _Nullable)error;

- (nullable CRKListDTO *)createListNamed:(NSString *)title
                           inAccountUUID:(nullable NSString *)accountUUID
                         parentGroupUUID:(nullable NSString *)parentGroupUUID
                              appearance:(nullable CRKListAppearanceSpec *)appearance
                                   error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKListDTO *)updateListUUID:(NSString *)listUUID
                                  title:(nullable NSString *)title
                             appearance:(nullable CRKListAppearanceSpec *)appearance
                                  error:(NSError * _Nullable * _Nullable)error;
- (BOOL)setListPinned:(BOOL)pinned
             listUUID:(NSString *)listUUID
                error:(NSError * _Nullable * _Nullable)error;

- (nullable CRKGroupDTO *)createGroupNamed:(NSString *)title
                             inAccountUUID:(nullable NSString *)accountUUID
                                 listUUIDs:(nullable NSArray<NSString *> *)initialListUUIDs
                                     error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKGroupDTO *)renameGroupUUID:(NSString *)groupUUID
                                    title:(NSString *)title
                                    error:(NSError * _Nullable * _Nullable)error;
- (BOOL)setParentGroupUUID:(nullable NSString *)groupUUID
               forListUUID:(NSString *)listUUID
                     error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKGroupDTO *)reorderChildListUUIDs:(NSArray<NSString *> *)orderedListUUIDs
                                    inGroupUUID:(NSString *)groupUUID
                                          error:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKGroupDTO *> *)reorderGroupUUID:(NSString *)groupUUID
                                        inAccountUUID:(nullable NSString *)accountUUID
                                      beforeGroupUUID:(nullable NSString *)beforeUUID
                                       afterGroupUUID:(nullable NSString *)afterUUID
                                            moveFirst:(BOOL)moveFirst
                                             moveLast:(BOOL)moveLast
                                                error:(NSError * _Nullable * _Nullable)error;
- (BOOL)deleteGroupUUID:(NSString *)groupUUID
   deleteContainedLists:(BOOL)deleteContainedLists
                  error:(NSError * _Nullable * _Nullable)error;

- (nullable CRKSmartListDTO *)createSmartListNamed:(NSString *)title
                                     inAccountUUID:(nullable NSString *)accountUUID
                                        filterData:(NSData *)filterData
                                        appearance:(nullable CRKListAppearanceSpec *)appearance
                                             error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKSmartListDTO *)updateSmartListUUID:(NSString *)smartListUUID
                                            title:(nullable NSString *)title
                                       filterData:(nullable NSData *)filterData
                                       appearance:(nullable CRKListAppearanceSpec *)appearance
                                            error:(NSError * _Nullable * _Nullable)error;
- (BOOL)deleteSmartListUUID:(NSString *)smartListUUID
                      error:(NSError * _Nullable * _Nullable)error;
- (BOOL)setSmartListPinned:(BOOL)pinned
             smartListUUID:(NSString *)smartListUUID
                     error:(NSError * _Nullable * _Nullable)error;

- (nullable CRKTemplateDTO *)createTemplateNamed:(NSString *)title
                                    fromListUUID:(NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKListDTO *)applyTemplateUUID:(NSString *)templateUUID
                            toNewListNamed:(NSString *)listTitle
                             inAccountUUID:(nullable NSString *)accountUUID
                                     error:(NSError * _Nullable * _Nullable)error;
- (BOOL)deleteTemplateUUID:(NSString *)templateUUID
                     error:(NSError * _Nullable * _Nullable)error;

- (nullable CRKReminderDTO *)restoreDeletedReminderUUID:(NSString *)reminderUUID
                                             toListUUID:(NSString *)destinationListUUID
                                                  error:(NSError * _Nullable * _Nullable)error;

@end

@interface CRKReminderBridge (CRKScheduleComparison)
/// Verifies by value that a cloned Reminder kept every recurrence rule and alarm of its source.
/// Per-copy identifiers and ordering are ignored. Anything unreadable or unrecognized fails verification.
+ (BOOL)verifyClonedScheduleOfStorage:(id)copy matchesSourceStorage:(id)source error:(NSError **)error
    NS_SWIFT_NAME(verifyClonedSchedule(_:matchesSource:));
@end

NS_ASSUME_NONNULL_END
