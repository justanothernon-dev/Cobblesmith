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

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKSelectorProbe)
@interface CRKSelectorProbeDTO : NSObject
@property (nonatomic, copy, readonly) NSString *capabilityName;
@property (nonatomic, copy, readonly) NSString *className;
@property (nonatomic, copy, readonly) NSString *selectorName;
@property (nonatomic, assign, readonly) BOOL isClassMethod;
@property (nonatomic, assign, readonly) BOOL available;
@property (nonatomic, assign, readonly) BOOL optionalProbe;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKRuntimeHealth)
@interface CRKRuntimeHealthDTO : NSObject
@property (nonatomic, assign, readonly) BOOL frameworkLoaded;
@property (nonatomic, copy, readonly, nullable) NSString *frameworkPath;
@property (nonatomic, copy, readonly) NSArray<CRKSelectorProbeDTO *> *probes;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKSection)
@interface CRKSectionDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, copy, readonly) NSString *listUUID;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKGroup)
@interface CRKGroupDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *accountUUID;
@property (nonatomic, copy, readonly) NSString *accountName;
@property (nonatomic, copy, readonly) NSArray<NSString *> *childListUUIDs;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKList)
@interface CRKListDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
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
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKReminderCandidate)
@interface CRKReminderCandidateDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *listUUID;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, assign, readonly) BOOL isCompleted;
@property (nonatomic, copy, readonly, nullable) NSString *parentReminderUUID;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKReminder)
@interface CRKReminderDTO : NSObject
@property (nonatomic, copy, readonly, nullable) NSDateComponents *dueDateComponents;
@property (nonatomic, copy, readonly, nullable) NSDateComponents *startDateComponents;
@property (nonatomic, readonly) BOOL allDay;
@property (nonatomic, copy, readonly) NSArray<NSDictionary<NSString *, id> *> *alarms;
@property (nonatomic, copy, readonly) NSArray<NSDictionary<NSString *, id> *> *recurrenceRules;
@property (nonatomic, copy, readonly, nullable) NSArray<NSDictionary<NSString *, id> *> *subtaskRecords;
@property (nonatomic, copy, readonly, nullable) NSArray<NSDictionary<NSString *, id> *> *imageRecords;
@property (nonatomic, copy, readonly, nullable) NSArray<NSDictionary<NSString *, NSNumber *> *> *earlyReminderDeltas;
@property (nonatomic, copy, readonly, nullable) NSString *sectionTitle;
@property (nonatomic, copy, readonly) NSString *uuid;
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
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKSmartList)
@interface CRKSmartListDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *accountUUID;
@property (nonatomic, copy, readonly, nullable) NSData *filterData;
@property (nonatomic, assign, readonly) BOOL isPinned;
@end

NS_SWIFT_SENDABLE
NS_SWIFT_NAME(CRKTemplate)
@interface CRKTemplateDTO : NSObject
@property (nonatomic, copy, readonly) NSString *uuid;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *accountUUID;
@property (nonatomic, assign, readonly) NSInteger sectionCount;
@property (nonatomic, assign, readonly) NSInteger itemCount;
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
/// A nil reminderUUID creates a Reminder in listUUID. For an existing Reminder, listUUID is its current list.
@property (nonatomic, copy, nullable) NSString *reminderUUID;
@property (nonatomic, copy) NSString *listUUID;
@property (nonatomic, copy, nullable) NSString *reparentToListUUID;
@property (nonatomic, copy, nullable) NSString *beforeUUID;
@property (nonatomic, copy, nullable) NSString *afterUUID;
@property (nonatomic) BOOL moveFirst;
@property (nonatomic) BOOL moveLast;
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, id> *> *images;
@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic, copy, nullable) NSString *notes;
@property (nonatomic, assign) BOOL clearNotes;
@property (nonatomic, copy, nullable) NSDateComponents *dueDateComponents;
@property (nonatomic, assign) BOOL clearDueDate;
@property (nonatomic, copy, nullable) NSDateComponents *startDateComponents;
@property (nonatomic, assign) BOOL clearStartDate;
@property (nonatomic, strong, nullable) NSNumber *priority;
@property (nonatomic, strong, nullable) NSNumber *completedState;
/// Public alarm records use kind "absolute" (dateComponents), "relative" (relativeOffsetSeconds),
/// or "location" (locationTitle, latitude, longitude, radius, and proximity "arriving" or "leaving").
/// A nil replacement preserves that kind unless its clear flag is set.
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, id> *> *replaceDateAlarms;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *replaceLocationAlarm;
@property (nonatomic, assign) BOOL clearAlarms;
@property (nonatomic, assign) BOOL clearLocation;
/// Rule records carry frequency, interval, daysOfTheWeek (dayOfWeek and weekNumber),
/// daysOfTheMonth, monthsOfTheYear, setPositions, and optional endDate or occurrenceCount.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *recurrenceRuleToSet;
@property (nonatomic, assign) BOOL clearRecurrence;

@property (nonatomic, strong, nullable) NSNumber *flaggedState;
@property (nonatomic, strong, nullable) NSNumber *urgentState;
@property (nonatomic, copy, nullable) NSString *earlyReminderToken;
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
@property (nonatomic, copy, nullable) NSString *assignShareeUUID;
@property (nonatomic, copy, nullable) NSString *assignOriginatorShareeUUID;
@property (nonatomic, assign) BOOL clearAssignment;
@property (nonatomic, copy, nullable) NSArray<NSString *> *messagingPhones;
@property (nonatomic, copy, nullable) NSArray<NSString *> *messagingEmails;
@property (nonatomic, assign) BOOL clearMessagingContact;
@end

/// Thread-confined private ReminderKit bridge. Confine strictly inside RemindersSerialActor.
NS_SWIFT_NAME(CRKReminderBridge)
@interface CRKReminderBridge : NSObject

+ (CRKRuntimeHealthDTO *)probeRuntimeHealth;
+ (nullable NSString *)normalizeBareUUID:(NSString *)rawIdentifier;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (nullable instancetype)initAndReturnError:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(init());

@end

@interface CRKReminderBridge (REMPrivateOperations)
- (BOOL)deleteListUUID:(NSString *)listUUID
                 error:(NSError * _Nullable * _Nullable)error;
- (BOOL)deleteReminderUUID:(NSString *)reminderUUID
                inListUUID:(NSString *)listUUID
                     error:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKReminderCandidateDTO *> *)fetchReminderCandidatesInListUUID:(NSString *)listUUID
                                                                  includeCompleted:(BOOL)includeCompleted
                                                                             error:(NSError * _Nullable * _Nullable)error;
- (nullable NSNumber *)fetchReminderCountInListUUID:(NSString *)listUUID
                                              error:(NSError * _Nullable * _Nullable)error;
/// Counts open and completed Reminders and Subtasks in one Section of a list.
- (nullable NSNumber *)fetchReminderCountInSectionUUID:(NSString *)sectionUUID
                                              listUUID:(NSString *)listUUID
                                                 error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKListDTO *)fetchListByUUID:(NSString *)listUUID
                                   error:(NSError * _Nullable * _Nullable)error;
- (nullable CRKListDTO *)fetchDefaultListWithError:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<NSDictionary<NSString *, id> *> *)shareesInListUUID:(NSString *)listUUID error:(NSError **)error;
- (nullable CRKListDTO *)updateListMetadata:(NSString *)uuid title:(nullable NSString *)title
                                      group:(nullable NSString *)group
                                 clearGroup:(BOOL)clear appearance:(nullable CRKListAppearanceSpec *)appearance
                                      error:(NSError **)error;
- (nullable CRKGroupDTO *)updateGroupMetadata:(NSString *)uuid title:(nullable NSString *)title
                                      ordered:(nullable NSArray<NSString *> *)ordered error:(NSError **)error;
- (nullable NSArray<CRKSmartListDTO *> *)fetchSmartListsWithError:(NSError **)error;
- (nullable NSArray<CRKTemplateDTO *> *)fetchTemplatesWithError:(NSError **)error;

/// Fetch one native Reminder, optionally requiring membership in a specific list.
- (nullable CRKReminderDTO *)fetchReminderByUUID:(NSString *)reminderUUID
                                      inListUUID:(nullable NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKDeletedReminderDTO *> *)fetchDeletedRemindersWithError:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKSectionDTO *> *)fetchSectionsInListUUID:(NSString *)listUUID
                                                         error:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKGroupDTO *> *)fetchGroupsWithError:(NSError * _Nullable * _Nullable)error;
- (nullable NSArray<CRKListDTO *> *)fetchListsWithError:(NSError * _Nullable * _Nullable)error;

- (nullable CRKReminderDTO *)applyReminderMutation:(CRKReminderMutationSpec *)spec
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


- (nullable CRKListDTO *)createListNamed:(NSString *)title
                           inAccountUUID:(nullable NSString *)accountUUID
                         parentGroupUUID:(nullable NSString *)parentGroupUUID
                              appearance:(nullable CRKListAppearanceSpec *)appearance
                                   error:(NSError * _Nullable * _Nullable)error;
- (BOOL)setListPinned:(BOOL)pinned
             listUUID:(NSString *)listUUID
                error:(NSError * _Nullable * _Nullable)error;

- (nullable CRKGroupDTO *)createGroupNamed:(NSString *)title
                             inAccountUUID:(nullable NSString *)accountUUID
                                 listUUIDs:(nullable NSArray<NSString *> *)initialListUUIDs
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

@interface CRKReminderBridge (CRKTestHooks)
#if DEBUG
+ (BOOL)testMutationReadbackWithMissingCapability:(NSString *)capability error:(NSError * _Nullable * _Nullable)error;
#endif
+ (BOOL)verifySelectorNamed:(NSString *)selectorName
               onClassNamed:(NSString *)className
              isClassMethod:(BOOL)isClassMethod
       expectedReturnPrefix:(nullable NSString *)expectedReturnPrefix
      expectedArgumentCount:(NSInteger)expectedArgumentCount
                      error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)simulateExceptionNamed:(NSString *)exceptionName
                        reason:(NSString *)reason
                         error:(NSError * _Nullable * _Nullable)error;
@end

#if DEBUG
@interface CRKReminderBridge (CRKMutationTestHooks)
+ (nullable NSArray<NSDictionary<NSString *, id> *> *)testMutatedAlarms:(NSArray<NSDictionary<NSString *, id> *> *)alarms
                                                               mutation:(CRKReminderMutationSpec *)mutation
                                                                  error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)testSaveRequest:(id)save error:(NSError * _Nullable * _Nullable)error;
@end
#endif

NS_ASSUME_NONNULL_END
