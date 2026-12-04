// Adapted from apple-pim and remctl (MIT License).
// Copyright (c) 2025 Omar Shahine; Copyright (c) 2026 RemCTL contributors.
// Private receivers are resolved by name at runtime.
#import "CReminderKitBridge.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSError *CRKMakeError(CRKErrorCode code, NSString *message);
typedef NSError * _Nullable __autoreleasing * _Nonnull CRKErrorOut;

id _Nullable CRKFail(CRKErrorOut error, CRKErrorCode code, NSString *message);
id _Nullable CRKExecuteWithExceptionFirewall(NSError ** _Nullable error,
                                             id _Nullable (^NS_NOESCAPE body)(CRKErrorOut innerError));

// Value comparison of recurrence rules and alarms. Never throws, and returns NO for anything unreadable.
BOOL CRKScheduleMatches(id _Nullable source, id _Nullable copy);

// Only the operations implementation sees the store. Swift receives immutable DTOs.
@interface CRKReminderBridge ()
@property (nonatomic, strong, readonly) id remStore;
@end

@interface REMObjectID : NSObject
+ (instancetype)objectIDWithURL:(NSURL *)url;
@property (nonatomic, readonly) NSUUID *uuid;
@end

@interface NSObject (CRKPrivateSelectors)
- (id)initWithStore:(id)store;
- (REMObjectID *)remObjectID;
- (id)storage;
- (id)capabilities;
- (BOOL)supportsMoveAcrossSharedLists;
- (id)fetchListWithObjectID:(id)objectID error:(NSError **)error;
- (NSArray *)fetchAccountsWithError:(NSError **)error;
- (NSArray *)fetchListsAndSublistsWithError:(NSError **)error;
- (NSArray *)fetchListSectionsWithListObjectID:(id)objectID error:(NSError **)error;
- (id)updateList:(id)list;
- (id)sectionsContextChangeItem;
- (id)addListSectionWithDisplayName:(NSString *)name toListSectionContextChangeItem:(id)context;
- (id)updateListSection:(id)section;
- (void)removeFromList;
- (BOOL)saveSynchronouslyWithError:(NSError **)error;
- (void)setDisplayName:(NSString *)name;
- (NSString *)displayName;
- (NSDate *)creationDate;
- (NSString *)name;
- (BOOL)isGroup;
- (BOOL)isShared;
- (BOOL)isSharedToMe;
- (BOOL)isPinned;
- (REMObjectID *)parentListID;
- (id)color;
- (NSString *)ckSymbolicColorName;
- (NSString *)externalIdentifier;
- (NSString *)badgeEmblem;
@end

// Forwarded change-item setters must also be checked against the actual receiver.
BOOL CRKVerifySignature(NSString *className, NSString *name, BOOL classMethod,
                        NSString * _Nullable returnPrefix, NSInteger count,
                        const char * _Nullable arguments, CRKErrorOut error);
BOOL CRKVerifyForwardedSetter(id receiver, SEL selector, CRKErrorOut error);

@interface NSObject (CRKPrivateInitializers)
- (id)_copyReminder:(id)item toListChangeItem:(id)change;
- (id)_copyReminder:(id)item toReminderSubtaskContextChangeItem:(id)change;
- (id)fetchReminderWithObjectID:(id)objectID error:(NSError **)error;
- (id)fetchReminderWithDACalendarItemUniqueIdentifier:(NSString *)daID inList:(id)list error:(NSError **)error;
- (id)fetchListSectionWithReminderID:(id)reminderID error:(NSError **)error;
- (id)initWithEmoji:(NSString *)emoji;
- (id)initWithEmblem:(NSString *)emblem;
- (id)initWithDASymbolicColorName:(NSString *)name daHexString:(NSString *)hex ckSymbolicColorName:(NSString *)cloudName;
- (id)initWithMemberIdentifier:(NSUUID *)member groupIdentifier:(nullable NSUUID *)group
                    isObsolete:(BOOL)obsolete modifiedOn:(NSDate *)date;
- (id)initWithMemberships:(NSArray *)memberships;
- (id)initWithUnit:(NSInteger)unit count:(NSInteger)count;
- (id)initWithPhones:(NSArray *)phones emails:(NSArray *)emails;
- (id)initWithSourceListID:(id)list shouldSaveCompleted:(BOOL)completed;
@end

NS_ASSUME_NONNULL_END
