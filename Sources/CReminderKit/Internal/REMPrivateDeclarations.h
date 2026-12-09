// Adapted from apple-pim and remctl (MIT License).
// Copyright (c) 2025 Omar Shahine; Copyright (c) 2026 RemCTL contributors.
// Private receivers are resolved by name at runtime.
#import "CReminderKitBridge.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSError *CRKMakeError(CRKErrorCode code, NSString *message);
typedef NSError * _Nullable __autoreleasing * _Nonnull CRKErrorOut;

@interface CRKOperationFailure : NSException
@end

id _Nullable CRKFail(CRKErrorOut error, CRKErrorCode code, NSString *message);
id _Nullable CRKExecuteWithExceptionFirewall(NSError ** _Nullable error,
                                             id _Nullable (^NS_NOESCAPE body)(CRKErrorOut innerError));

// Only the operations implementation sees the store. Swift receives immutable DTOs.
@interface CRKReminderBridge ()
@property (nonatomic, strong, readonly) id remStore;
@property (nonatomic) BOOL verifiedMutationReadback;
- (BOOL)verifyMutationReadback:(NSError **)error;
@end

id _Nullable CRKOpenStore(void);

BOOL CRKVerifySignature(NSString *className, NSString *name, BOOL classMethod,
                        NSString * _Nullable returnPrefix, NSInteger count,
                        const char * _Nullable arguments, CRKErrorOut error);

// ABI contracts for dynamically resolved receivers on macOS 27.2.1.
@protocol CRKStoreSelectors
- (nullable id)fetchDefaultListWithError:(NSError **)error;
@end

@protocol CRKListSelectors
- (nullable NSArray *)fetchRemindersAndSubtasksWithError:(NSError **)error;
- (nullable NSNumber *)fetchRemindersCountWithError:(NSError **)error;
@end

@protocol CRKSaveSelectors
- (id)addReminderWithTitle:(NSString *)title toListChangeItem:(id)list;
- (void)setCloneCompletedRecurrentRemindersAtSave:(BOOL)clone;
- (BOOL)saveSynchronouslyWithError:(NSError **)error;
@end

@protocol CRKReminderChangeSelectors
- (void)setTitleAsString:(NSString *)title;
- (void)setNotesAsString:(nullable NSString *)notes;
- (void)setDueDateComponents:(nullable NSDateComponents *)date;
- (void)setCompleted:(BOOL)completed;
- (id)addAlarmWithTrigger:(id)trigger;
- (void)removeAlarm:(id)alarm;
- (void)removeAllAlarms;
- (id)addRecurrenceRuleWithFrequency:(NSInteger)frequency interval:(NSInteger)interval
                       daysOfTheWeek:(nullable NSArray *)weekdays daysOfTheMonth:(nullable NSArray *)monthDays
                     monthsOfTheYear:(nullable NSArray *)months weeksOfTheYear:(nullable NSArray *)weeks
                       daysOfTheYear:(nullable NSArray *)yearDays setPositions:(nullable NSArray *)positions
                                 end:(nullable id)end;
- (void)removeAllRecurrenceRules;
- (void)removeFromList;
- (void)removeFromParentReminder;
@end

@protocol CRKReminderStorageSelectors
- (void)setStartDateComponents:(nullable NSDateComponents *)date;
- (void)setPriority:(NSUInteger)priority;
- (nullable NSDateComponents *)dueDateComponents;
- (nullable NSDateComponents *)startDateComponents;
- (NSUInteger)priority;
- (BOOL)isCompleted;
- (nullable NSDate *)completionDate;
- (nullable NSArray *)alarms;
- (nullable NSArray *)recurrenceRules;
- (BOOL)allDay;
@end

// REMListChangeItem and REMReminderSubtaskContextChangeItem both accept this operation.
@protocol CRKReminderContainerSelectors
- (void)addReminderChangeItem:(id)change;
@end

@protocol CRKListChangeSelectors
- (void)removeFromParent;
@end

@protocol CRKListStorageSelectors
- (void)setName:(NSString *)name;
@end

@protocol CRKAlarmSelectors
- (id)trigger;
@end

@protocol CRKAlarmTriggerSelectors
- (instancetype)initWithDateComponents:(NSDateComponents *)components;
- (NSDateComponents *)dateComponents;
- (instancetype)initWithTimeInterval:(double)seconds;
- (double)timeInterval;
- (instancetype)initWithStructuredLocation:(id)location proximity:(NSInteger)proximity;
- (id)structuredLocation;
- (NSInteger)proximity;
@end

@protocol CRKStructuredLocationSelectors
- (instancetype)initWithTitle:(NSString *)title;
- (NSString *)title;
- (void)setLatitude:(double)latitude;
- (double)latitude;
- (void)setLongitude:(double)longitude;
- (double)longitude;
- (void)setRadius:(double)radius;
- (double)radius;
@end

@protocol CRKRecurrenceRuleSelectors
- (NSInteger)frequency;
- (NSInteger)interval;
- (nullable NSArray *)daysOfTheWeek;
- (nullable NSArray *)daysOfTheMonth;
- (nullable NSArray *)monthsOfTheYear;
- (nullable NSArray *)setPositions;
- (nullable id)recurrenceEnd;
@end

@protocol CRKRecurrenceDaySelectors
+ (id)dayOfWeek:(NSInteger)day weekNumber:(NSInteger)ordinal;
- (NSInteger)dayOfTheWeek;
- (NSInteger)weekNumber;
@end

@protocol CRKRecurrenceEndSelectors
+ (id)recurrenceEndWithEndDate:(NSDate *)date;
+ (id)recurrenceEndWithOccurrenceCount:(NSUInteger)count;
- (nullable NSDate *)endDate;
- (NSUInteger)occurrenceCount;
@end

NS_ASSUME_NONNULL_END
