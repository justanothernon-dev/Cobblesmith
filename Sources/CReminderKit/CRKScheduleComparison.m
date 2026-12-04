// Compares the schedule of a cloned Reminder with its source before the source may be removed.
// Every value is read through a checked selector from an exactly named private class, so a class or
// property this file has not been taught about fails the comparison instead of being skipped.
#import "REMPrivateDeclarations.h"

static void CRKUnreadable(NSString *what) __attribute__((noreturn));
static void CRKUnreadable(NSString *what) {
    @throw [NSException exceptionWithName:@"ReminderKitUnreadableSchedule" reason:what userInfo:nil];
}

// Subclasses are refused as well, because they may carry fields that are not compared here.
static void CRKRequireClass(id object, NSString *name) {
    if (!object || ![NSStringFromClass([object class]) isEqualToString:name])
        CRKUnreadable(name);
}

static NSInvocation *CRKRead(id object, NSString *key, const char *returnTypes) {
    SEL selector = NSSelectorFromString(key);
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != 2 || !signature.methodReturnType[0] ||
        !strchr(returnTypes, signature.methodReturnType[0]))
        CRKUnreadable(key);
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.selector = selector;
    [invocation invokeWithTarget:object];
    return invocation;
}

static id CRKObject(id owner, NSString *key, Class type) {
    __unsafe_unretained id value = nil;
    [CRKRead(owner, key, "@") getReturnValue:&value];
    if (value && ![value isKindOfClass:type])
        CRKUnreadable(key);
    return value;
}

static id CRKRequired(id owner, NSString *key, Class type) {
    id value = CRKObject(owner, key, type);
    if (!value)
        CRKUnreadable(key);
    return value;
}

static NSNumber *CRKInteger(id owner, NSString *key) {
    NSInvocation *invocation = CRKRead(owner, key, "qQ");
    NSInteger value = 0;
    [invocation getReturnValue:&value];
    return invocation.methodSignature.methodReturnType[0] == 'Q' ? @((NSUInteger)value) : @(value);
}

static NSNumber *CRKDouble(id owner, NSString *key) {
    double value = 0;
    [CRKRead(owner, key, "d") getReturnValue:&value];
    return @(value);
}

// A missing collection and an empty one describe the same schedule. The order within one is not meaningful.
static NSArray *CRKSorted(id owner, NSString *key, Class element) {
    NSArray *values = CRKObject(owner, key, NSArray.class) ?: @[];
    for (id value in values) {
        if (![value isKindOfClass:element])
            CRKUnreadable(key);
    }
    return [values sortedArrayUsingSelector:@selector(compare:)];
}

static id CRKOptional(id value) { return value ?: NSNull.null; }

static NSArray *CRKRuleDescriptor(id rule) {
    CRKRequireClass(rule, @"REMRecurrenceRule");
    NSMutableArray *weekdays = [NSMutableArray array];
    for (id day in CRKObject(rule, @"daysOfTheWeek", NSArray.class)) {
        CRKRequireClass(day, @"REMRecurrenceDayOfWeek");
        [weekdays addObject:[NSString stringWithFormat:@"%@/%@", CRKInteger(day, @"dayOfTheWeek"),
                                                       CRKInteger(day, @"weekNumber")]];
    }
    id end = CRKObject(rule, @"recurrenceEnd", NSObject.class), endDescriptor = NSNull.null;
    if (end) {
        CRKRequireClass(end, @"REMRecurrenceEnd");
        endDescriptor = @[ CRKOptional(CRKObject(end, @"endDate", NSDate.class)), CRKInteger(end, @"occurrenceCount") ];
    }
    return @[
        CRKInteger(rule, @"frequency"), CRKInteger(rule, @"interval"), CRKInteger(rule, @"firstDayOfTheWeek"),
        [weekdays sortedArrayUsingSelector:@selector(compare:)],
        CRKSorted(rule, @"daysOfTheMonth", NSNumber.class), CRKSorted(rule, @"monthsOfTheYear", NSNumber.class),
        CRKSorted(rule, @"weeksOfTheYear", NSNumber.class), CRKSorted(rule, @"daysOfTheYear", NSNumber.class),
        CRKSorted(rule, @"setPositions", NSNumber.class), endDescriptor
    ];
}

static NSArray *CRKTriggerDescriptor(id trigger) {
    NSString *kind = trigger ? NSStringFromClass([trigger class]) : @"";
    if ([kind isEqual:@"REMAlarmDateTrigger"])
        return @[ kind, CRKRequired(trigger, @"dateComponents", NSDateComponents.class) ];
    if ([kind isEqual:@"REMAlarmTimeIntervalTrigger"])
        return @[ kind, CRKDouble(trigger, @"timeInterval") ];
    if ([kind isEqual:@"REMAlarmVehicleTrigger"])
        return @[ kind, CRKInteger(trigger, @"event") ];
    if ([kind isEqual:@"REMAlarmLocationTrigger"]) {
        id place = CRKRequired(trigger, @"structuredLocation", NSObject.class);
        CRKRequireClass(place, @"REMStructuredLocation");
        return @[
            kind, CRKOptional(CRKObject(place, @"title", NSString.class)), CRKDouble(place, @"latitude"),
            CRKDouble(place, @"longitude"), CRKDouble(place, @"radius"), CRKInteger(trigger, @"proximity")
        ];
    }
    if ([kind isEqual:@"REMAlarmContactTrigger"]) {
        id contact = CRKRequired(trigger, @"contactRepresentation", NSObject.class);
        CRKRequireClass(contact, @"REMContactRepresentation");
        return @[ kind, CRKSorted(contact, @"phones", NSString.class), CRKSorted(contact, @"emails", NSString.class) ];
    }
    if ([kind isEqual:@"REMAlarmDueDateDeltaAlertTrigger"]) {
        id delta = CRKRequired(trigger, @"dueDateDelta", NSObject.class);
        CRKRequireClass(delta, @"REMDueDateDeltaInterval");
        return @[
            kind, CRKInteger(delta, @"unit"), CRKInteger(delta, @"count"),
            CRKOptional(CRKObject(trigger, @"acknowledgedDate", NSDate.class))
        ];
    }
    CRKUnreadable(@"alarm trigger");
}

static NSArray *CRKCollection(id storage, NSString *key) {
    return CRKObject(storage, key, NSArray.class) ?: @[];
}

static NSCountedSet *CRKRuleDescriptors(id storage) {
    NSCountedSet *descriptors = [NSCountedSet set];
    for (id rule in CRKCollection(storage, @"recurrenceRules"))
        [descriptors addObject:CRKRuleDescriptor(rule)];
    return descriptors;
}

// Alarm identifiers are fresh on every copy, so each one is replaced by the trigger it identifies.
static NSDictionary *CRKTriggersByAlarmUID(id storage) {
    NSMutableDictionary *triggers = [NSMutableDictionary dictionary];
    for (id alarm in CRKCollection(storage, @"alarms")) {
        CRKRequireClass(alarm, @"REMAlarm");
        NSString *uid = CRKObject(alarm, @"alarmUID", NSString.class);
        if (uid)
            triggers[uid] = CRKTriggerDescriptor(CRKObject(alarm, @"trigger", NSObject.class));
    }
    return triggers;
}

// A snoozed alarm names its original by identifier. A copy may renumber that link or keep the source's.
static NSCountedSet *CRKAlarmDescriptors(id storage, NSArray<NSDictionary *> *triggersByUID) {
    NSCountedSet *descriptors = [NSCountedSet set];
    for (id alarm in CRKCollection(storage, @"alarms")) {
        CRKRequireClass(alarm, @"REMAlarm");
        NSString *original = CRKObject(alarm, @"originalAlarmUID", NSString.class);
        id snoozeOf = NSNull.null;
        if (original) {
            snoozeOf = original;
            for (NSDictionary *triggers in triggersByUID) {
                if (triggers[original]) {
                    snoozeOf = triggers[original];
                    break;
                }
            }
        }
        [descriptors addObject:@[
            CRKTriggerDescriptor(CRKObject(alarm, @"trigger", NSObject.class)),
            CRKOptional(CRKObject(alarm, @"acknowledgedDate", NSDate.class)), snoozeOf
        ]];
    }
    return descriptors;
}

BOOL CRKScheduleMatches(id source, id copy) {
    @try {
        if (!source || !copy)
            return NO;
        NSDictionary *sourceTriggers = CRKTriggersByAlarmUID(source), *copyTriggers = CRKTriggersByAlarmUID(copy);
        return [CRKRuleDescriptors(source) isEqual:CRKRuleDescriptors(copy)] &&
               [CRKAlarmDescriptors(source, @[ sourceTriggers ])
                   isEqual:CRKAlarmDescriptors(copy, @[ copyTriggers, sourceTriggers ])];
    } @catch (NSException *exception) {
        return NO;
    }
}

@implementation CRKReminderBridge (CRKScheduleComparison)
+ (BOOL)verifyClonedScheduleOfStorage:(id)copy matchesSourceStorage:(id)source error:(NSError **)outError {
    return CRKExecuteWithExceptionFirewall(outError, ^id(CRKErrorOut error) {
        if (!CRKScheduleMatches(source, copy))
            return CRKFail(error, CRKErrorVerificationMismatch, @"Could not verify cloned schedule");
        return @YES;
    }) != nil;
}
@end
