// Sources/CReminderKit/REMPrivateOperations.m
// Adapted from apple-pim, reminderkit-cli, and remctl (MIT License).
// Copyright (c) 2025 Omar Shahine; Copyright (c) 2026 John Matthew Tennant; Copyright (c) 2026 RemCTL contributors.

#import "CReminderKitBridge.h"
#import "REMPrivateDeclarations.h"
#include <dlfcn.h>

NS_ASSUME_NONNULL_BEGIN

@interface CRKSectionDTO ()
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *listUUID;
@end
@implementation CRKSectionDTO
@end

@interface CRKGroupDTO ()
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *accountUUID;
@property (nonatomic, copy) NSString *accountName;
@property (nonatomic, copy) NSArray<NSString *> *childListUUIDs;
@end
@implementation CRKGroupDTO
@end

@interface CRKListDTO ()
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *accountUUID;
@property (nonatomic, copy) NSString *accountName;
@property (nonatomic, copy, nullable) NSString *parentGroupUUID;
@property (nonatomic, copy, nullable) NSString *colorSymbolicName;
@property (nonatomic, copy, nullable) NSString *badgeEmblem;
@property (nonatomic, assign) BOOL isPinned;
@property (nonatomic, assign) BOOL isShared;
@property (nonatomic, assign) BOOL isSharedToMe;
@property (nonatomic, assign) BOOL supportsMoveAcrossSharedLists;
@property (nonatomic, copy) NSArray<CRKSectionDTO *> *sections;
@end
@implementation CRKListDTO
@end

@interface CRKDeletedReminderDTO ()
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy, nullable) NSString *listUUID;
@property (nonatomic, copy, nullable) NSString *listTitle;
@property (nonatomic, copy, nullable) NSString *accountUUID;
@property (nonatomic, copy, nullable) NSString *accountName;
@property (nonatomic, copy, nullable) NSString *parentReminderUUID;
@property (nonatomic, assign) NSInteger subtaskCount;
@property (nonatomic, copy, nullable) NSDate *deletionDate;
@end
@implementation CRKDeletedReminderDTO
@end

@interface CRKReminderCandidateDTO ()
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic, copy) NSString *listUUID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) BOOL isCompleted;
@property (nonatomic, copy, nullable) NSString *parentReminderUUID;
@end
@implementation CRKReminderCandidateDTO
@end

@interface CRKReminderDTO ()
@property (nonatomic, copy, nullable) NSDateComponents *dueDateComponents;
@property (nonatomic, copy, nullable) NSDateComponents *startDateComponents;
@property (nonatomic) BOOL allDay;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *alarms;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *recurrenceRules;
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, id> *> *subtaskRecords;
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, id> *> *imageRecords;
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, NSNumber *> *> *earlyReminderDeltas;
@property (nonatomic, copy, nullable) NSString *sectionTitle;
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic, copy) NSString *listUUID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy, nullable) NSString *notes;
@property (nonatomic, assign) BOOL isCompleted;
@property (nonatomic, copy, nullable) NSDate *completionDate;
@property (nonatomic, assign) NSInteger priority;
@property (nonatomic, assign) BOOL isFlagged;
@property (nonatomic, assign) BOOL isUrgent;
@property (nonatomic, copy, nullable) NSString *earlyReminderSummary;
@property (nonatomic, copy, nullable) NSString *parentReminderUUID;
@property (nonatomic, copy) NSArray<NSString *> *subtaskUUIDs;
@property (nonatomic, copy, nullable) NSString *sectionUUID;
@property (nonatomic, copy) NSArray<NSString *> *hashtags;
@property (nonatomic, copy) NSArray<NSString *> *richURLStrings;
@property (nonatomic, copy) NSArray<NSString *> *messagingHandles;
@property (nonatomic, copy, nullable) NSString *assigneeShareeUUID;
@property (nonatomic, assign) NSInteger attachmentCount;
@end
@implementation CRKReminderDTO
@end

@interface CRKSmartListDTO ()
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *accountUUID;
@property (nonatomic, copy, nullable) NSData *filterData;
@property (nonatomic, assign) BOOL isPinned;
@end
@implementation CRKSmartListDTO
@end

@interface CRKTemplateDTO ()
@property (nonatomic, copy) NSString *uuid;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *accountUUID;
@property (nonatomic, assign) NSInteger sectionCount;
@property (nonatomic, assign) NSInteger itemCount;
@end
@implementation CRKTemplateDTO
@end

NS_ASSUME_NONNULL_END

// Each private invocation checks the actual receiver, including forwarded change-item methods.
// The local exception unwinds an unsaved request. The public firewall translates framework exceptions.
@implementation CRKOperationFailure
@end

static void CRKAbort(CRKErrorCode code, NSString *message) __attribute__((noreturn));
static void CRKThrow(NSError *error) __attribute__((noreturn));
static void CRKThrow(NSError *error) {
    @throw [CRKOperationFailure exceptionWithName:@"ReminderKitOperationFailure" reason:error.localizedDescription
                                         userInfo:@{NSUnderlyingErrorKey: error}];
}
static void CRKAbort(CRKErrorCode code, NSString *message) {
    CRKThrow(CRKMakeError(code, message));
}

static void CRKExpect(BOOL condition, NSString *what) {
    if (!condition)
        CRKAbort(CRKErrorVerificationMismatch, [@"Could not verify " stringByAppendingString:what]);
}

static NSMethodSignature *CRKSignature(id receiver, NSString *name, const char *types, BOOL instance) {
    SEL selector = NSSelectorFromString(name);
    NSMethodSignature *sig = instance ? [receiver instanceMethodSignatureForSelector:selector]
                                      : [receiver methodSignatureForSelector:selector];
    if (!sig && !instance && [receiver respondsToSelector:@selector(forwardingTargetForSelector:)]) {
        id forwarded = [receiver forwardingTargetForSelector:selector];
        if (forwarded && forwarded != receiver)
            sig = [forwarded methodSignatureForSelector:selector];
    }
    if (!sig)
        CRKAbort(CRKErrorSelectorUnavailable, [@"Missing ReminderKit method " stringByAppendingString:name]);
    BOOL valid = sig.methodReturnType[0] == types[0] && sig.numberOfArguments == strlen(types) + 1;
    for (NSUInteger i = 1; valid && types[i]; i++) {
        const char *type = [sig getArgumentTypeAtIndex:i + 1];
        valid = types[i] == '^' ? strcmp(type, "^@") == 0 : type[0] == types[i];
    }
    if (!valid)
        CRKAbort(CRKErrorSignatureMismatch, [@"Unexpected ReminderKit signature for " stringByAppendingString:name]);
    return sig;
}

static void CRKCheckNativeError(NSError *error) {
    if (error) CRKThrow([NSError errorWithDomain:CRKErrorDomain code:CRKErrorSaveFailed
        userInfo:@{NSLocalizedDescriptionKey: error.localizedDescription, NSUnderlyingErrorKey: error}]);
}

static id CRKSend(id receiver, NSString *name, const char *types, NSArray * __attribute__((objc_precise_lifetime)) args) {
    NSMethodSignature *sig = CRKSignature(receiver, name, types, NO);
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.selector = NSSelectorFromString(name);
    NSError *__autoreleasing error = nil;
    NSError *__autoreleasing *outError = &error;
    for (NSUInteger i = 1; types[i]; i++) {
        NSUInteger pos = i + 1;
        if (types[i] == '^') {
            [inv setArgument:&outError atIndex:pos];
            continue;
        }
        id value = args[i - 1];
        switch (types[i]) {
        case '@': {
            __unsafe_unretained id object = value == NSNull.null ? nil : value;
            [inv setArgument:&object atIndex:pos];
            break;
        }
        case 'B': {
            BOOL flag = [value boolValue];
            [inv setArgument:&flag atIndex:pos];
            break;
        }
        case 'q': {
            NSInteger number = [value integerValue];
            [inv setArgument:&number atIndex:pos];
            break;
        }
        case 'd': {
            double number = [value doubleValue];
            [inv setArgument:&number atIndex:pos];
            break;
        }
        case 'Q': {
            NSUInteger number = [value unsignedIntegerValue];
            [inv setArgument:&number atIndex:pos];
            break;
        }
        default:
            CRKAbort(CRKErrorSignatureMismatch, name);
        }
    }
    [inv invokeWithTarget:receiver];
    switch (types[0]) {
    case 'v':
        return @YES;
    case '@': {
        __unsafe_unretained id value = nil;
        [inv getReturnValue:&value];
        if (!value) CRKCheckNativeError(error);
        return value;
    }
    case 'B': {
        BOOL value;
        [inv getReturnValue:&value];
        if (!value) CRKCheckNativeError(error);
        return @(value);
    }
    case 'q': {
        NSInteger value;
        [inv getReturnValue:&value];
        return @(value);
    }
    case 'd': {
        double value;
        [inv getReturnValue:&value];
        return @(value);
    }
    case 'Q': {
        NSUInteger value;
        [inv getReturnValue:&value];
        return @(value);
    }
    default:
        CRKAbort(CRKErrorSignatureMismatch, name);
    }
}

// NSInvocation does not express init-family ownership to ARC. Transfer the allocation
// to init and consume its retained result, including initializers that substitute an object.
static id CRKInit(NSString *className, NSString *name, const char *types, NSArray *args) {
    Class cls = NSClassFromString(className);
    if (!cls) CRKAbort(CRKErrorClassUnavailable, className);
    CRKSignature(cls, name, types, YES);
    void *allocation = (__bridge_retained void *)[cls alloc];
    id result = CRKSend((__bridge id)allocation, name, types, args);
    return CFBridgingRelease((__bridge CFTypeRef)result);
}

id CRKOpenStore(void) { return CRKInit(@"REMStore", @"init", "@", @[]); }

static id CRKGet(id object, NSString *key) { return CRKSend(object, key, "@", @[]); }
static id CRKUpdate(id save, NSString *method, id object) { return CRKSend(save, method, "@@", @[ object ]); }
static id CRKQuery(id object, NSString *method) {
    id result = CRKSend(object, method, "@^", @[]);
    if (!result) CRKAbort(CRKErrorVerificationMismatch, [@"No result from " stringByAppendingString:method]);
    return result;
}
static NSString *CRKUUIDString(id raw) {
    if (!raw || raw == NSNull.null) { return nil; }
    if ([raw isKindOfClass:NSString.class]) {
        return [CRKReminderBridge normalizeBareUUID:raw] ?: [(NSString *)raw uppercaseString];
    }
    if ([raw isKindOfClass:NSUUID.class]) { return [(NSUUID *)raw UUIDString]; }
    if ([raw respondsToSelector:@selector(uuid)]) {
        id inner = CRKGet(raw, @"uuid");
        if ([inner isKindOfClass:NSUUID.class]) { return [(NSUUID *)inner UUIDString]; }
        if ([inner isKindOfClass:NSString.class]) {
            return [CRKReminderBridge normalizeBareUUID:inner] ?: [(NSString *)inner uppercaseString];
        }
    }
    if ([raw respondsToSelector:@selector(remObjectID)]) {
        return CRKUUIDString(CRKGet(raw, @"remObjectID"));
    }
    return nil;
}

static NSString *CRKUUID(id object) { return CRKUUIDString(object); }
static id CRKID(NSString *entity, NSString *raw) {
    NSString *uuid = [CRKReminderBridge normalizeBareUUID:raw];
    if (!uuid)
        CRKAbort(CRKErrorPreconditionFailed, @"Expected a valid UUID.");
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"x-apple-reminderkit://REMCD%@/%@", entity, uuid]];
    return CRKSend(NSClassFromString(@"REMObjectID"), @"objectIDWithURL:", "@@", @[url]);
}
// ReminderKit represents an absent object or section as nil or a not-found error.
static id CRKOptionalFetch(id receiver, NSString *method, id objectID) {
    @try {
        return CRKSend(receiver, method, "@@^", @[objectID]);
    } @catch (CRKOperationFailure *exception) {
        NSError *wrapper = exception.userInfo[NSUnderlyingErrorKey];
        NSError *native = wrapper.userInfo[NSUnderlyingErrorKey];
        // ReminderKit signals missing objects with -3000 (REMErrorObjectNotFound) and missing section with -3009.
        if ([native.domain isEqual:@"com.apple.reminderkit"] && (native.code == -3000 || native.code == -3009)) {
            return nil;
        }
        @throw;
    }
}

static id CRKFetch(id store, NSString *entity, NSString *uuid) {
    NSString *type = [entity isEqual:@"SmartList"] ? @"CustomSmartList" : entity;
    NSString *method = [NSString stringWithFormat:@"fetch%@WithObjectID:error:", type];
    id row = CRKOptionalFetch(store, method, CRKID(entity, uuid));
    if (!row)
        CRKAbort(CRKErrorObjectNotFound, [entity stringByAppendingString:@" not found."]);
    return row;
}

static id CRKAccount(id store, NSString *target) {
    if (!target) {
        id account = CRKQuery(store, @"fetchDefaultAccountWithError:");
        if (account)
            return account;
    } else {
        id found = nil;
        for (id account in CRKQuery(store, @"fetchAccountsWithError:")) {
            NSString *name = CRKGet(CRKGet(account, @"storage"), @"name");
            if ([CRKUUID(account) isEqual:target] ||
                (name.length > 0 && [name caseInsensitiveCompare:target] == NSOrderedSame)) {
                if (found)
                    CRKAbort(CRKErrorPreconditionFailed, @"Ambiguous Reminders account.");
                found = account;
            }
        }
        if (found)
            return found;
    }
    CRKAbort(CRKErrorObjectNotFound, @"Reminders account not found.");
}

static id CRKSaveRequest(id store) {
    id save = CRKInit(@"REMSaveRequest", @"initWithStore:", "@@", @[store]);
    if (!save)
        CRKAbort(CRKErrorSaveFailed, @"Could not initialize the save request.");
    return save;
}
static void CRKSaveSynchronously(id save) {
    if (![CRKSend(save, @"saveSynchronouslyWithError:", "B^", @[]) boolValue])
        CRKAbort(CRKErrorSaveFailed, @"ReminderKit rejected the save.");
}

static id CRKCommitVerified(CRKReminderBridge *bridge, id save, NSString *uuid, id (^readback)(id store)) {
    CRKExpect(uuid.length > 0, @"pending object identifier");
    NSError *probeError = nil;
    if (![bridge verifyMutationReadback:&probeError]) CRKThrow(probeError);
    CRKSaveSynchronously(save);
    @try {
        id fresh = CRKOpenStore();
        CRKExpect(fresh != nil, @"fresh ReminderKit store");
        id saved = readback(fresh);
        CRKExpect(saved != nil, @"saved object");
        return saved;
    } @catch (NSException *exception) {
        NSError *cause = exception.userInfo[NSUnderlyingErrorKey];
        NSString *message = cause.localizedDescription ?: exception.reason ?: @"Readback failed.";
        NSMutableDictionary *info = [@{NSLocalizedDescriptionKey: message, @"CRKMutationID": uuid,
                                       @"CRKSaveAcknowledged": @YES} mutableCopy];
        if (cause) info[NSUnderlyingErrorKey] = cause;
        CRKThrow([NSError errorWithDomain:CRKErrorDomain code:CRKErrorVerificationMismatch userInfo:info]);
    }
}

static id CRKOperation(CRKReminderBridge *bridge, NSError **outError, id (^work)(id store)) {
    return CRKExecuteWithExceptionFirewall(outError, ^id(CRKErrorOut error) {
        return work(CRKOpenStore() ?: bridge.remStore);
    });
}

// These helpers run inside their public entry point's exception firewall.
static CRKSectionDTO *CRKSectionRecord(id section, NSString *listUUID, CRKErrorOut error) {
    NSString *uuid = CRKUUID(section);
    id storage = CRKGet(section, @"storage");
    NSString *displayName = CRKGet(storage, @"displayName");
    if (!uuid || !displayName) {
        return CRKFail(error, CRKErrorVerificationMismatch, @"ReminderKit returned an incomplete section.");
    }
    CRKSectionDTO *record = [CRKSectionDTO new];
    record.uuid = uuid;
    record.displayName = displayName;
    record.listUUID = listUUID;
    return record;
}

static NSArray *CRKSectionRecords(id store, id listID, CRKErrorOut error) {
    NSArray *sections = CRKSend(store, @"fetchListSectionsWithListObjectID:error:", "@@^", @[listID]);
    if (!sections || *error) { return nil; }
    NSMutableArray *records = [NSMutableArray arrayWithCapacity:sections.count];
    NSString *listUUID = [CRKGet(listID, @"uuid") UUIDString];
    for (id section in sections) {
        CRKSectionDTO *record = CRKSectionRecord(section, listUUID, error);
        if (!record) { return nil; }
        [records addObject:record];
    }
    return [records copy];
}

static CRKListDTO *CRKListRecord(id store, id list, id account, CRKErrorOut error) {
    id listID = CRKGet(list, @"remObjectID");
    NSString *uuid = [CRKGet(listID, @"uuid") UUIDString];
    NSString *accountUUID = CRKUUID(account);
    NSString *accountName = CRKGet(CRKGet(account, @"storage"), @"name");
    id storage = CRKGet(list, @"storage");
    NSString *title = CRKGet(storage, @"name");
    if (!uuid || !accountUUID || !accountName || !title) {
        return CRKFail(error, CRKErrorVerificationMismatch, @"ReminderKit returned an incomplete list.");
    }
    NSArray *sections = CRKSectionRecords(store, listID, error);
    if (!sections) { return nil; }
    CRKListDTO *record = [CRKListDTO new];
    record.uuid = uuid;
    record.title = title;
    record.accountUUID = accountUUID;
    record.accountName = accountName;
    record.parentGroupUUID = CRKUUIDString(CRKGet(storage, @"parentListID"));
    id color = CRKGet(storage, @"color");
    record.colorSymbolicName = color ? CRKGet(color, @"ckSymbolicColorName") : nil;
    record.badgeEmblem = CRKGet(storage, @"badgeEmblem");
    record.isPinned = [CRKSend(list, @"isPinned", "B", @[]) boolValue];
    record.isShared = [CRKSend(list, @"isShared", "B", @[]) boolValue];
    record.isSharedToMe = [CRKSend(list, @"isSharedToMe", "B", @[]) boolValue];
    record.supportsMoveAcrossSharedLists = [CRKSend(CRKGet(account, @"capabilities"), @"supportsMoveAcrossSharedLists", "B", @[]) boolValue];
    record.sections = sections;
    return record;
}

typedef NS_ENUM(NSUInteger, CRKSectionOperation) {
    CRKSectionCreate, CRKSectionRename, CRKSectionDelete
};

static id CRKFindSection(NSArray *sections, NSString *uuid) {
    for (id section in sections) {
        if ([CRKUUID(section) isEqual:uuid]) { return section; }
    }
    return nil;
}

static id CRKChangeSection(CRKReminderBridge *bridge, CRKSectionOperation operation, NSString *rawList,
                           NSString *rawSection, NSString *name, NSError **outError) {
    return CRKExecuteWithExceptionFirewall(outError, ^id(CRKErrorOut error) {
        if (operation != CRKSectionDelete &&
            ![name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
            return CRKFail(error, CRKErrorPreconditionFailed, @"A section name is required.");
        }
        NSString *uuid = rawSection ? [CRKReminderBridge normalizeBareUUID:rawSection] : nil;
        if (operation != CRKSectionCreate && !uuid) {
            return CRKFail(error, CRKErrorPreconditionFailed, @"Expected a valid section UUID.");
        }
        id store = CRKOpenStore() ?: bridge.remStore;
        id listID = CRKID(@"List", rawList);
        if (!listID) { return nil; }
        id list = CRKFetch(store, @"List", rawList);
        if (!list) { return nil; }
        id save = CRKSaveRequest(store);
        if (!save) { return nil; }
        if (operation == CRKSectionCreate) {
            id context = CRKGet(CRKUpdate(save, @"updateList:", list), @"sectionsContextChangeItem");
            if (!context) { return nil; }
            id change = CRKSend(save, @"addListSectionWithDisplayName:toListSectionContextChangeItem:", "@@@", @[name, context]);
            uuid = [CRKGet(CRKGet(CRKGet(change, @"storage"), @"remObjectID"), @"uuid") UUIDString];
            if (!uuid) { return CRKFail(error, CRKErrorSaveFailed, @"No identifier for new section."); }
        } else {
            // Resolve within this list so a UUID from another list can never be mutated.
            NSArray *sections = CRKSend(store, @"fetchListSectionsWithListObjectID:error:", "@@^", @[listID]);
            if (!sections || *error) { return nil; }
            id section = CRKFindSection(sections, uuid);
            if (!section) { return CRKFail(error, CRKErrorObjectNotFound, @"Section not found in this list."); }
            id change = CRKUpdate(save, @"updateListSection:", section);
            if (!change) { return nil; }
            if (operation == CRKSectionRename) {
                CRKSend(change, @"setDisplayName:", "v@", @[name]);
            } else {
                CRKSend(change, @"removeFromList", "v", @[]);
            }
        }
        return CRKCommitVerified(bridge, save, uuid, ^id(id store) {
            NSError *readError = nil;
            NSArray *sections = CRKSend(store, @"fetchListSectionsWithListObjectID:error:", "@@^", @[listID]);
            if (!sections) return nil;
            id saved = CRKFindSection(sections, uuid);
            if (operation == CRKSectionDelete) return saved ? nil : @YES;
            if (!saved || ![CRKGet(CRKGet(saved, @"storage"), @"displayName") isEqual:name]) return nil;
            return CRKSectionRecord(saved, [CRKGet(listID, @"uuid") UUIDString], &readError);
        });
    });
}

// Recently Deleted binary property-list protocol adapted from remctl (MIT).
static id CRKDeletedValue(id object, NSString *key, Class type) {
    id value = [object isKindOfClass:NSDictionary.class] ? object[key] : nil;
    return [value isKindOfClass:type] ? value : nil;
}

static NSString *CRKDeletedUUID(id objectID) {
    NSString *uuid = CRKDeletedValue(objectID, @"uuid", NSString.class);
    return uuid ? [CRKReminderBridge normalizeBareUUID:uuid] : nil;
}

static NSArray *CRKDeletedRows(id store, id account, CRKErrorOut error) {
    id accountID = CRKGet(account, @"remObjectID");
    NSString *uuid = [CRKGet(accountID, @"uuid") UUIDString];
    NSString *entity = CRKGet(accountID, @"entityName");
    if (!uuid || !entity) {
        return CRKFail(error, CRKErrorVerificationMismatch, @"Recently Deleted account identifier is unavailable.");
    }
    NSDictionary *parameters = @{
        @"accountID": @{@"uuid": uuid, @"entityName": entity},
        @"deletedAfterDate": [NSDate dateWithTimeIntervalSinceNow:-30 * 24 * 60 * 60],
        @"remindersPrefetch": @{@"base": @"none"}, @"countCompleted": @YES,
    };
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:parameters format:NSPropertyListBinaryFormat_v1_0
                                                            options:0 error:error];
    if (!data || *error) { return nil; }
    id invocation = CRKInit(@"REMRemindersListDataView_RecentlyDeletedInvocation", @"initWithFetchResultTokenToDiffAgainst:", "@@", @[NSNull.null]);
    if (!invocation) {
        return CRKFail(error, CRKErrorSelectorUnavailable, @"Could not initialize the Recently Deleted query.");
    }
    id result = CRKSend(store, @"resultFromPerformingSwiftInvocation:parametersData:storages:error:", "@@@@^", @[invocation, data, NSNull.null]);
    if (*error) { return nil; }
    if (!result) {
        return CRKFail(error, CRKErrorVerificationMismatch, @"Recently Deleted returned no result.");
    }
    NSData *payload = CRKGet(result, @"resultData");
    if (![payload isKindOfClass:NSData.class]) {
        return CRKFail(error, CRKErrorVerificationMismatch, @"Recently Deleted returned no result.");
    }
    id decoded = [NSPropertyListSerialization propertyListWithData:payload options:NSPropertyListImmutable
                                                            format:NULL error:error];
    if (*error) { return nil; }
    NSArray *rows = CRKDeletedValue(CRKDeletedValue(decoded, @"model", NSDictionary.class), @"reminders", NSArray.class);
    return rows ?: CRKFail(error, CRKErrorVerificationMismatch, @"Unexpected Recently Deleted response.");
}

static CRKDeletedReminderDTO *CRKDeletedRecord(id row, id store, id account, NSMutableDictionary *listNames,
                                             CRKErrorOut error) {
    NSString *uuid = CRKDeletedUUID(CRKDeletedValue(row, @"objectID", NSDictionary.class));
    if (!uuid) { return CRKFail(error, CRKErrorVerificationMismatch, @"Recently Deleted returned an invalid UUID."); }
    NSURL *url = [NSURL URLWithString:[@"x-apple-reminderkit://REMCDReminder/" stringByAppendingString:uuid]];
    id objectID = CRKSend(NSClassFromString(@"REMObjectID"), @"objectIDWithURL:", "@@", @[url]);
    id reminder = CRKSend(store, @"fetchReminderIncludingMarkedForDeleteWithObjectID:error:", "@@^", @[objectID]);
    if (*error) { return nil; }
    if (!reminder) {
        return CRKFail(error, CRKErrorObjectNotFound, @"Recently Deleted changed while reading. Retry the command.");
    }
    NSString *title = CRKGet(reminder, @"titleAsString");
    id listID = CRKGet(CRKGet(reminder, @"storage"), @"listID");
    NSString *listUUID = CRKUUIDString(listID);
    NSString *listName = listUUID ? listNames[listUUID] : nil;
    if (listUUID && !listName) {
        id listObjID = [listID respondsToSelector:@selector(uuid)]
            ? listID
            : CRKID(@"List", listUUID);
        // A failed source-list read leaves the name unknown, never an empty title that list exclusions would allow.
        id list = CRKSend(store, @"fetchListIncludingMarkedForDeleteWithObjectID:error:", "@@^", @[listObjID]);
        if (*error) { return nil; }
        listName = list ? CRKGet(CRKGet(list, @"storage"), @"name") : nil;
        if (listName) { listNames[listUUID] = listName; }
    }
    NSString *parentUUID = CRKDeletedUUID(CRKDeletedValue(row, @"parentReminderID", NSDictionary.class));
    NSArray *children = CRKDeletedValue(row, @"subtasks", NSArray.class);
    CRKDeletedReminderDTO *record = [CRKDeletedReminderDTO new];
    record.uuid = uuid;
    record.title = title ?: @"";
    record.listUUID = listUUID;
    record.listTitle = listName.length ? listName : nil;
    record.accountUUID = CRKUUID(account);
    record.accountName = CRKGet(CRKGet(account, @"storage"), @"name");
    record.parentReminderUUID = parentUUID;
    record.subtaskCount = children.count;
    record.deletionDate = CRKDeletedValue(row, @"deletionDate", NSDate.class);
    return record;
}

static NSArray *CRKOrder(NSArray *ids, NSString *uuid, NSString *before, NSString *after, BOOL first, BOOL last) {
    NSMutableArray *order = [ids mutableCopy];
    if (![order containsObject:uuid] || (first + last + (before != nil) + (after != nil)) != 1)
        CRKAbort(CRKErrorPreconditionFailed, @"Invalid ordering target or placement.");
    [order removeObject:uuid];
    NSUInteger index = first ? 0 : order.count;
    if (before || after) {
        index = [order indexOfObject:before ?: after];
        if (index == NSNotFound)
            CRKAbort(CRKErrorPreconditionFailed, @"The anchor must be a different sibling.");
        if (after)
            index++;
    }
    [order insertObject:uuid atIndex:index];
    return order;
}
static NSArray *CRKIDs(NSArray *records) {
    NSMutableArray *ids = [NSMutableArray array];
    for (id row in records)
        [ids addObject:CRKUUID(row)];
    return ids;
}

static NSArray *CRKChildren(id item) {
    id context = item ? CRKGet(item, @"subtaskContext") : nil;
    if (!context)
        return @[];
    id rows = CRKQuery(context, @"fetchRemindersForMovingWithError:");
    CRKExpect([rows isKindOfClass:NSArray.class], @"complete child tree");
    NSMutableArray *children = [rows mutableCopy];
    NSSet *ids = [NSSet setWithArray:CRKIDs(rows)];
    for (id child in CRKQuery(context, @"fetchObjectIDsOfCompletedSubtasksWithError:")) {
        NSString *childUUID = CRKUUIDString(child);
        if (childUUID && ![ids containsObject:childUUID]) {
            [children addObject:CRKFetch(CRKGet(item, @"store"), @"Reminder", childUUID)];
        }
    }
    return children;
}
static NSArray *CRKSiblingOrder(id list, id parent) {
    NSArray *rows = parent ? CRKChildren(parent) : CRKQuery(list, @"fetchRemindersWithError:");
    NSMutableOrderedSet *available = [NSMutableOrderedSet orderedSet];
    for (id item in rows) {
        if (parent || !CRKGet(CRKGet(item, @"storage"), @"parentReminderID"))
            [available addObject:CRKUUID(item)];
    }
    NSMutableArray *ids = [NSMutableArray array];
    for (id oid in CRKGet(list, @"reminderIDsOrdering")) {
        NSString *uuid = CRKUUIDString(oid);
        if (uuid && [available containsObject:uuid]) {
            [ids addObject:uuid];
            [available removeObject:uuid];
        }
    }
    [ids addObjectsFromArray:available.array];
    return ids;
}
static NSArray *CRKStrings(id records, NSString *property) {
    NSMutableArray *values = [NSMutableArray array];
    for (id row in records) {
        id value = CRKGet(row, property);
        if ([value isKindOfClass:NSURL.class])
            value = [value absoluteString];
        if (value)
            [values addObject:value];
    }
    return values;
}
static NSArray *CRKHashtagNames(id item) {
    id context = CRKGet(item, @"hashtagContext");
    return context ? CRKStrings(CRKGet(context, @"hashtags"), @"name") : @[];
}

// Mutation plans already carry a native UUID. A relocated or deleted target must not resolve to an alias.
static id CRKNativeReminderInList(id store, NSString *uuid, NSString *listUUID) {
    id item = CRKFetch(store, @"Reminder", uuid);
    CRKExpect([CRKUUID(item) isEqual:[CRKReminderBridge normalizeBareUUID:uuid]], @"native Reminder identity");
    if (listUUID && ![CRKUUIDString(CRKGet(CRKGet(item, @"storage"), @"listID")) isEqual:[CRKReminderBridge normalizeBareUUID:listUUID]]) {
        CRKAbort(CRKErrorPreconditionFailed, @"Reminder is in another list.");
    }
    return item;
}

static NSArray *CRKEarlyReminderDeltas(id item, id store) {
    id storage = CRKGet(item, @"storage");
    NSString *unfetched = @"hasUnfetchedDueDateDeltaAlerts";
    if ([storage respondsToSelector:NSSelectorFromString(unfetched)] && [CRKSend(storage, unfetched, "B", @[]) boolValue]) {
        // A normal object-ID fetch can leave the alert relationship unloaded even immediately after a save.
        id objectID = CRKGet(item, @"remObjectID");
        id options = CRKGet(NSClassFromString(@"REMReminderFetchOptions"), @"fetchOptionsIncludingDueDateDeltaAlerts");
        CRKExpect(objectID && options, @"Early Reminder fetch options and identity");
        item = CRKSend(store, @"fetchReminderWithObjectID:fetchOptions:error:", "@@@^", @[objectID, options]);
        CRKExpect(item && [CRKGet(item, @"remObjectID") isEqual:objectID], @"Early Reminder readback identity");
        storage = CRKGet(item, @"storage");
        CRKExpect(![CRKSend(storage, unfetched, "B", @[]) boolValue], @"loaded Early Reminders");
    }
    id deltaContext = CRKGet(item, @"dueDateDeltaAlertContext");
    NSArray *fetchedAlerts = deltaContext ? CRKGet(deltaContext, @"dueDateDeltaAlerts") : nil;
    if (!fetchedAlerts.count)
        fetchedAlerts = CRKGet(storage, @"fetchedDueDateDeltaAlerts");
    if (!fetchedAlerts.count && deltaContext) {
        id singleAlert = CRKGet(deltaContext, @"fetchedCurrentDueDateDeltaAlert");
        fetchedAlerts = singleAlert ? @[ singleAlert ] : @[];
    }
    NSMutableArray *deltas = [NSMutableArray array];
    for (id early in fetchedAlerts) {
        id delta = CRKGet(early, @"dueDateDelta");
        NSInteger unit = [CRKSend(delta, @"unit", "q", @[]) integerValue];
        NSInteger count = [CRKSend(delta, @"count", "q", @[]) integerValue];
        if (unit >= 0 && unit <= 4) {
            [deltas addObject:@{@"unit" : @(unit), @"count" : @(count)}];
        }
    }
    return deltas;
}

static NSArray<NSString *> *CRKFrequencies(void) {
    return @[@"daily", @"weekly", @"monthly", @"yearly"];
}

static BOOL CRKAllDay(NSDateComponents *parts) {
    return parts && parts.hour == NSDateComponentUndefined && parts.minute == NSDateComponentUndefined;
}

static NSDate *CRKDate(NSDateComponents *parts, NSTimeZone *zone) {
    if (!parts) return nil;
    NSCalendar *calendar = [parts.calendar copy] ?: [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = parts.timeZone ?: zone ?: NSTimeZone.localTimeZone;
    return [calendar dateFromComponents:parts];
}

static BOOL CRKSameDate(NSDateComponents *actual, NSDateComponents *expected) {
    if (!actual || !expected) return actual == expected;
    if (CRKAllDay(actual) != CRKAllDay(expected)) return NO;
    if (CRKAllDay(expected))
        return actual.year == expected.year && actual.month == expected.month && actual.day == expected.day;
    return [CRKDate(actual, expected.timeZone) isEqual:CRKDate(expected, actual.timeZone)];
}

static NSDictionary *CRKAlarmRecord(id trigger) {
    if ([trigger isKindOfClass:NSClassFromString(@"REMAlarmDateTrigger")])
        return @{@"kind": @"absolute", @"dateComponents": CRKGet(trigger, @"dateComponents")};
    if ([trigger isKindOfClass:NSClassFromString(@"REMAlarmTimeIntervalTrigger")])
        return @{@"kind": @"relative", @"relativeOffsetSeconds": CRKSend(trigger, @"timeInterval", "d", @[])};
    if ([trigger isKindOfClass:NSClassFromString(@"REMAlarmLocationTrigger")]) {
        id place = CRKGet(trigger, @"structuredLocation");
        NSInteger proximity = [CRKSend(trigger, @"proximity", "q", @[]) integerValue];
        CRKExpect(proximity == 1 || proximity == 2, @"alarm proximity");
        return @{@"kind": @"location", @"locationTitle": CRKGet(place, @"title") ?: @"",
                 @"proximity": proximity == 1 ? @"arriving" : @"leaving",
                 @"latitude": CRKSend(place, @"latitude", "d", @[]),
                 @"longitude": CRKSend(place, @"longitude", "d", @[]),
                 @"radius": CRKSend(place, @"radius", "d", @[])};
    }
    // Contact, vehicle and Early Reminder triggers are outside the public alarm schema.
    return nil;
}

static id CRKAlarmTrigger(NSDictionary *alarm) {
    NSString *kind = alarm[@"kind"];
    if ([kind isEqual:@"absolute"] && [alarm[@"dateComponents"] isKindOfClass:NSDateComponents.class])
        return CRKInit(@"REMAlarmDateTrigger", @"initWithDateComponents:", "@@", @[alarm[@"dateComponents"]]);
    if ([kind isEqual:@"relative"] && [alarm[@"relativeOffsetSeconds"] isKindOfClass:NSNumber.class])
        return CRKInit(@"REMAlarmTimeIntervalTrigger", @"initWithTimeInterval:", "@d", @[alarm[@"relativeOffsetSeconds"]]);
    if ([kind isEqual:@"location"] && alarm[@"locationTitle"] && alarm[@"latitude"] && alarm[@"longitude"] &&
        alarm[@"radius"] && [@[@"arriving", @"leaving"] containsObject:alarm[@"proximity"]]) {
        id place = CRKInit(@"REMStructuredLocation", @"initWithTitle:", "@@", @[alarm[@"locationTitle"]]);
        CRKSend(place, @"setLatitude:", "vd", @[alarm[@"latitude"]]);
        CRKSend(place, @"setLongitude:", "vd", @[alarm[@"longitude"]]);
        CRKSend(place, @"setRadius:", "vd", @[alarm[@"radius"]]);
        return CRKInit(@"REMAlarmLocationTrigger", @"initWithStructuredLocation:proximity:", "@@q",
                       @[place, [alarm[@"proximity"] isEqual:@"arriving"] ? @1 : @2]);
    }
    CRKAbort(CRKErrorPreconditionFailed, @"Invalid alarm.");
}

static NSArray *CRKMutateAlarms(id change, CRKReminderMutationSpec *spec) {
    BOOL dates = spec.replaceDateAlarms || spec.clearAlarms;
    BOOL location = spec.replaceLocationAlarm || spec.clearLocation;
    if (!dates && !location) return nil;
    NSMutableArray *remove = [NSMutableArray array], *add = [NSMutableArray array], *expected = [NSMutableArray array];
    for (id alarm in CRKGet(CRKGet(change, @"storage"), @"alarms")) {
        id trigger = CRKGet(alarm, @"trigger");
        NSDictionary *record = CRKAlarmRecord(trigger);
        if (record && ([record[@"kind"] isEqual:@"location"] ? location : dates)) {
            [remove addObject:alarm];
        } else if (record) {
            [expected addObject:record];
        }
    }
    for (NSDictionary *alarm in spec.replaceDateAlarms) {
        if ([alarm[@"kind"] isEqual:@"location"]) CRKAbort(CRKErrorPreconditionFailed, @"Expected a date alarm.");
        [add addObject:CRKAlarmTrigger(alarm)];
        [expected addObject:alarm];
    }
    if (spec.replaceLocationAlarm) {
        if (![spec.replaceLocationAlarm[@"kind"] isEqual:@"location"])
            CRKAbort(CRKErrorPreconditionFailed, @"Expected a location alarm.");
        [add addObject:CRKAlarmTrigger(spec.replaceLocationAlarm)];
        [expected addObject:spec.replaceLocationAlarm];
    }
    for (id alarm in remove)
        CRKSend(change, @"removeAlarm:", "v@", @[alarm]);
    for (id trigger in add)
        CRKExpect(CRKSend(change, @"addAlarmWithTrigger:", "@@", @[trigger]) != nil, @"alarm addition");
    return expected;
}

static BOOL CRKSameAlarms(NSArray *actual, NSArray *expected) {
    if (actual.count != expected.count) return NO;
    NSMutableArray *remaining = [actual mutableCopy];
    for (NSDictionary *alarm in expected) {
        NSUInteger index = [remaining indexOfObjectPassingTest:^BOOL(NSDictionary *other, NSUInteger i, BOOL *stop) {
            if ([alarm[@"kind"] isEqual:@"absolute"] && [other[@"kind"] isEqual:@"absolute"])
                return CRKSameDate(other[@"dateComponents"], alarm[@"dateComponents"]);
            return [alarm isEqual:other];
        }];
        if (index == NSNotFound) return NO;
        [remaining removeObjectAtIndex:index];
    }
    return YES;
}

static NSDictionary *CRKRuleRecord(id rule) {
    NSInteger frequency = [CRKSend(rule, @"frequency", "q", @[]) integerValue];
    CRKExpect(frequency >= 0 && (NSUInteger)frequency < CRKFrequencies().count, @"recurrence frequency");
    NSMutableDictionary *record = [@{@"frequency": CRKFrequencies()[frequency],
                                     @"interval": CRKSend(rule, @"interval", "q", @[])} mutableCopy];
    NSMutableArray *days = [NSMutableArray array];
    for (id day in CRKGet(rule, @"daysOfTheWeek")) {
        [days addObject:@{@"dayOfWeek": CRKSend(day, @"dayOfTheWeek", "q", @[]),
                          @"weekNumber": CRKSend(day, @"weekNumber", "q", @[])}];
    }
    record[@"daysOfTheWeek"] = days;
    for (NSString *key in @[@"daysOfTheMonth", @"monthsOfTheYear", @"setPositions"])
        record[key] = CRKGet(rule, key) ?: @[];
    id end = CRKGet(rule, @"recurrenceEnd");
    if (end) {
        record[@"endDate"] = CRKGet(end, @"endDate");
        NSNumber *count = CRKSend(end, @"occurrenceCount", "Q", @[]);
        if (count.unsignedIntegerValue) record[@"occurrenceCount"] = count;
    }
    return record;
}

static void CRKSetRecurrence(id change, NSDictionary *rule) {
    CRKSend(change, @"removeAllRecurrenceRules", "v", @[]);
    if (!rule) return;
    NSUInteger frequency = [CRKFrequencies() indexOfObject:rule[@"frequency"]];
    if (frequency == NSNotFound || [rule[@"interval"] integerValue] < 1)
        CRKAbort(CRKErrorPreconditionFailed, @"Invalid recurrence frequency or interval.");
    NSMutableArray *days = [NSMutableArray array];
    for (NSDictionary *day in rule[@"daysOfTheWeek"]) {
        [days addObject:CRKSend(NSClassFromString(@"REMRecurrenceDayOfWeek"), @"dayOfWeek:weekNumber:", "@qq",
                                @[day[@"dayOfWeek"], day[@"weekNumber"] ?: @0])];
    }
    id end = NSNull.null;
    if (rule[@"endDate"])
        end = CRKSend(NSClassFromString(@"REMRecurrenceEnd"), @"recurrenceEndWithEndDate:", "@@", @[rule[@"endDate"]]);
    else if (rule[@"occurrenceCount"])
        end = CRKSend(NSClassFromString(@"REMRecurrenceEnd"), @"recurrenceEndWithOccurrenceCount:", "@Q", @[rule[@"occurrenceCount"]]);
    CRKExpect(CRKSend(change, @"addRecurrenceRuleWithFrequency:interval:daysOfTheWeek:daysOfTheMonth:monthsOfTheYear:weeksOfTheYear:daysOfTheYear:setPositions:end:",
                      "@qq@@@@@@@", @[@(frequency), rule[@"interval"], days.count ? days : NSNull.null,
                       rule[@"daysOfTheMonth"] ?: NSNull.null, rule[@"monthsOfTheYear"] ?: NSNull.null, NSNull.null,
                       NSNull.null, rule[@"setPositions"] ?: NSNull.null, end]) != nil, @"recurrence addition");
}

static BOOL CRKSameRule(NSDictionary *actual, NSDictionary *expected) {
    for (NSString *key in @[@"frequency", @"interval", @"endDate", @"occurrenceCount"]) {
        if (actual[key] != expected[key] && ![actual[key] isEqual:expected[key]]) return NO;
    }
    for (NSString *key in @[@"daysOfTheWeek", @"daysOfTheMonth", @"monthsOfTheYear", @"setPositions"]) {
        if (![[NSCountedSet setWithArray:actual[key] ?: @[]] isEqual:[NSCountedSet setWithArray:expected[key] ?: @[]]])
            return NO;
    }
    return YES;
}

static CRKReminderDTO *CRKRecordFromNativeReminder(id store, id item) {
    id storage = CRKGet(item, @"storage");
    NSString *owner = CRKUUIDString(CRKGet(storage, @"listID"));
    id view = CRKInit(@"REMListSectionsDataView", @"initWithStore:", "@@", @[store]);
    id section = CRKOptionalFetch(view, @"fetchListSectionWithReminderID:error:", CRKGet(item, @"remObjectID"));
    id attachments = CRKGet(item, @"attachmentContext");
    NSArray *links = attachments ? CRKStrings(CRKGet(attachments, @"urlAttachments"), @"url") : @[];
    NSArray *tags = CRKHashtagNames(item);
    id contact = CRKGet(storage, @"contactHandles");
    NSMutableArray *handles = [NSMutableArray array];
    if (contact) {
        [handles addObjectsFromArray:CRKGet(contact, @"phones") ?: @[]];
        [handles addObjectsFromArray:CRKGet(contact, @"emails") ?: @[]];
    }
    id assignment = CRKGet(storage, @"currentAssignment");
    NSString *sharee = assignment ? CRKUUIDString(CRKGet(assignment, @"assigneeID")) : nil;
    BOOL urgent = [storage respondsToSelector:NSSelectorFromString(@"isUrgentStateEnabledForCurrentUser")] &&
                  [CRKSend(storage, @"isUrgentStateEnabledForCurrentUser", "B", @[]) boolValue];
    NSArray *deltas = CRKEarlyReminderDeltas(item, store);
    NSDictionary *firstDelta = deltas.firstObject;
    NSString *token = nil;
    if (firstDelta) {
        NSArray *units = @[ @"m", @"h", @"d", @"w", @"mo" ];
        NSInteger count = [firstDelta[@"count"] integerValue];
        token = [NSString stringWithFormat:@"%@%ld%@", count > 0 ? @"+" : @"", labs(count),
                                           units[[firstDelta[@"unit"] unsignedIntegerValue]]];
    }
    NSArray *children = CRKChildren(item);
    CRKReminderDTO *record = [CRKReminderDTO new];
    record.uuid = CRKUUID(item);
    record.listUUID = owner;
    record.title = CRKGet(item, @"titleAsString");
    CRKExpect(record.uuid && record.listUUID && record.title, @"Reminder identity and title");
    NSString *notes = CRKGet(storage, @"notesAsString");
    record.notes = notes.length ? notes : nil;
    record.dueDateComponents = CRKGet(storage, @"dueDateComponents");
    record.startDateComponents = CRKGet(storage, @"startDateComponents");
    record.allDay = [CRKSend(storage, @"allDay", "B", @[]) boolValue];
    NSMutableArray *alarms = [NSMutableArray array], *rules = [NSMutableArray array];
    for (id alarm in CRKGet(storage, @"alarms")) {
        NSDictionary *row = CRKAlarmRecord(CRKGet(alarm, @"trigger"));
        if (row) [alarms addObject:row];
    }
    for (id rule in CRKGet(storage, @"recurrenceRules")) [rules addObject:CRKRuleRecord(rule)];
    record.alarms = alarms;
    record.recurrenceRules = rules;
    record.isCompleted = [CRKSend(storage, @"isCompleted", "B", @[]) boolValue];
    record.completionDate = CRKGet(storage, @"completionDate");
    record.priority = [CRKSend(storage, @"priority", "Q", @[]) integerValue];
    record.isFlagged = [CRKSend(storage, @"flagged", "q", @[]) boolValue];
    record.isUrgent = urgent;
    record.earlyReminderSummary = token;
    record.parentReminderUUID = CRKUUIDString(CRKGet(storage, @"parentReminderID"));
    record.subtaskUUIDs = CRKIDs(children);
    record.sectionUUID = CRKUUID(section);
    record.hashtags = tags;
    record.richURLStrings = links;
    record.messagingHandles = handles;
    record.assigneeShareeUUID = sharee;
    NSArray *imageAttachments = attachments ? CRKGet(attachments, @"imageAttachments") : @[];
    record.attachmentCount = imageAttachments.count;
    record.sectionTitle = section ? CRKGet(CRKGet(section, @"storage"), @"displayName") : nil;
    record.earlyReminderDeltas = deltas;
    NSMutableArray *summaries = [NSMutableArray array], *images = [NSMutableArray array];
    for (id child in children) {
        id info = CRKGet(child, @"storage");
        NSDateComponents *due = CRKGet(info, @"dueDateComponents");
        [summaries addObject:@{
            @"id" : CRKUUID(child),
            @"title" : CRKGet(child, @"titleAsString"),
            @"notes" : CRKGet(info, @"notesAsString") ?: NSNull.null,
            @"due" : due ?: NSNull.null,
            @"priority" : CRKSend(info, @"priority", "Q", @[]),
            @"completed" : CRKSend(info, @"isCompleted", "B", @[]),
            @"flagged" : CRKSend(info, @"flagged", "q", @[]),
            @"tags" : CRKHashtagNames(child)
        }];
    }
    NSMutableOrderedSet *files = [NSMutableOrderedSet orderedSetWithArray:imageAttachments ?: @[]];
    for (id file in (attachments ? CRKGet(attachments, @"fileAttachments") : nil))
        [files addObject:file];
    for (id image in files) {
        NSMutableDictionary *entry = [NSMutableDictionary dictionary];
        for (NSString *key in @[ @"uti", @"width", @"height", @"fileSize" ]) {
            if ([image respondsToSelector:NSSelectorFromString(key)])
                entry[key] = CRKSend(image, key, [key isEqual:@"uti"] ? "@" : "Q", @[]);
        }
        NSURL *imageURL = CRKGet(image, @"fileURL");
        entry[@"fileName"] = imageURL.lastPathComponent;
        entry[@"kind"] = [imageAttachments containsObject:image] ? @"image" : @"file";
        [images addObject:entry];
    }
    record.subtaskRecords = summaries;
    record.imageRecords = images;
    return record;
}

static CRKReminderDTO *CRKReminderRecord(id store, NSString *uuid, NSString *listUUID) {
    return CRKRecordFromNativeReminder(store, CRKNativeReminderInList(store, uuid, listUUID));
}

static NSArray *CRKGroupRows(id store, NSString *accountUUID) {
    NSMutableArray *rows = [NSMutableArray array];
    for (id account in CRKQuery(store, @"fetchAccountsWithError:")) {
        if (accountUUID && ![CRKUUID(account) isEqual:accountUUID])
            continue;
        NSArray *groups = CRKQuery(CRKGet(account, @"groupContext"), @"fetchGroupsWithError:");
        NSMutableArray *ordering = [NSMutableArray array];
        for (id oid in CRKGet(account, @"listIDsOrdering")) {
            NSString *oidUUID = CRKUUIDString(oid);
            if (oidUUID) { [ordering addObject:oidUUID]; }
        }
        NSMutableArray *sorted = [NSMutableArray array];
        for (NSString *uuid in ordering) {
            for (id group in groups)
                if ([CRKUUID(group) isEqual:uuid])
                    [sorted addObject:group];
        }
        for (id group in groups)
            if (![sorted containsObject:group])
                [sorted addObject:group];
        for (id group in sorted) {
            NSArray *children = CRKQuery(CRKGet(group, @"sublistContext"), @"fetchListsWithError:");
            CRKGroupDTO *record = [CRKGroupDTO new];
            record.uuid = CRKUUID(group);
            record.title = CRKGet(CRKGet(group, @"storage"), @"name");
            record.accountUUID = CRKUUID(account);
            record.accountName = CRKGet(CRKGet(account, @"storage"), @"name");
            record.childListUUIDs = CRKIDs(children);
            [rows addObject:record];
        }
    }
    return rows;
}
static id CRKMatchingRow(NSArray *rows, NSString *uuid) {
    for (id row in rows)
        if ([[row valueForKey:@"uuid"] isEqual:uuid])
            return row;
    return nil;
}
static CRKSmartListDTO *CRKSmartRecord(id row) {
    CRKSmartListDTO *record = [CRKSmartListDTO new];
    record.uuid = CRKUUID(row);
    record.title = CRKGet(CRKGet(row, @"storage"), @"name");
    record.accountUUID = CRKUUID(CRKGet(row, @"account"));
    record.filterData = CRKGet(CRKGet(row, @"storage"), @"filterData");
    record.isPinned = [CRKSend(row, @"isPinned", "B", @[]) boolValue];
    return record;
}
static CRKTemplateDTO *CRKTemplateRecord(id row) {
    id storage = CRKGet(row, @"storage"), store = CRKGet(row, @"store");
    NSArray *sections = CRKSend(store, @"fetchTemplateSectionsForTemplateSectionContext:error:", "@@^",
                                @[ CRKGet(row, @"sectionContext") ]);
    id list = CRKSend(store, @"fetchListRepresentationOfTemplateWithObjectID:error:", "@@^", @[ CRKGet(row, @"remObjectID") ]);
    NSNumber *itemCount = CRKQuery(list, @"fetchRemindersCountWithError:");
    CRKTemplateDTO *record = [CRKTemplateDTO new];
    record.uuid = CRKUUID(row);
    record.title = CRKGet(storage, @"name");
    record.accountUUID = CRKUUIDString(CRKGet(storage, @"accountID"));
    record.sectionCount = sections.count;
    record.itemCount = itemCount.integerValue;
    return record;
}

static void CRKTags(id change, NSArray *names) {
    if (!names.count) return;
    id ctx = CRKGet(change, @"hashtagContext");
    for (NSString *name in names) {
        CRKExpect(CRKSend(ctx, @"addHashtagWithType:name:", "@q@", @[ @1, name ]) != nil, @"new hashtag");
    }
}
static void CRKSetObject(id target, NSString *key, id value) { CRKSend(target, key, "v@", @[ value ?: NSNull.null ]); }
static void CRKPosition(id store, id save, id list, id parent, id change, NSArray *order, NSString *uuid) {
    if (order.count <= 1)
        return;
    NSUInteger position = [order indexOfObject:uuid];
    NSString *anchor = position == 0 ? order[1] : order[position - 1];
    id sibling = CRKUpdate(save, @"updateReminder:", CRKFetch(store, @"Reminder", anchor));
    id listChange = parent ? CRKGet(CRKUpdate(save, @"updateReminder:", parent), @"subtaskContext")
                           : CRKUpdate(save, @"updateList:", list);
    NSString *selector = position == 0 ? @"insertReminderChangeItem:beforeReminderChangeItem:"
                                       : @"insertReminderChangeItem:afterReminderChangeItem:";
    CRKSend(listChange, selector, "v@@", @[ change, sibling ]);
}
static void CRKSectionMembership(id store, id save, id list, NSString *uuid, NSString *section) {
    NSUUID *group = section ? [[NSUUID alloc] initWithUUIDString:section] : nil;
    if (section && !group) CRKAbort(CRKErrorPreconditionFailed, @"Invalid section UUID.");
    if (group) {
        NSArray *sections = CRKSend(store, @"fetchListSectionsWithListObjectID:error:", "@@^", @[ CRKGet(list, @"remObjectID") ]);
        if (!CRKFindSection(sections, section))
            CRKAbort(CRKErrorObjectNotFound, @"Section not in this list.");
    }
    id member = CRKInit(@"REMMembership", @"initWithMemberIdentifier:groupIdentifier:isObsolete:modifiedOn:", "@@@B@",
                        @[[[NSUUID alloc] initWithUUIDString:uuid], group ?: NSNull.null, @NO, NSDate.date]);
    id memberships = CRKInit(@"REMMemberships", @"initWithMemberships:", "@@", @[@[member]]);
    CRKSetObject(CRKGet(CRKUpdate(save, @"updateList:", list), @"sectionsContextChangeItem"),
                 @"setUnsavedMembershipsOfRemindersInSections:", memberships);
}

static void CRKAlerts(id change, CRKReminderMutationSpec *spec) {
    if (spec.flaggedState)
        CRKSend(CRKGet(change, @"flaggedContext"), @"setFlagged:", "vq", @[ spec.flaggedState ]);
    if (spec.urgentState)
        CRKSend(CRKGet(change, @"urgentAlarmContext"), @"setIsUrgentStateEnabledForCurrentUser:", "vB",
                @[ spec.urgentState ]);
    if (spec.clearMessagingContact || spec.messagingEmails.count || spec.messagingPhones.count) {
        id handles = nil;
        if (!spec.clearMessagingContact) {
            handles = CRKInit(@"REMContactRepresentation", @"initWithPhones:emails:", "@@@",
                              @[spec.messagingPhones ?: @[], spec.messagingEmails ?: @[]]);
        }
        CRKSetObject(change, @"setContactHandles:", handles);
    }
    if (spec.clearEarlyReminder || spec.earlyReminderToken) {
        id context = CRKGet(change, @"dueDateDeltaAlertContext");
        CRKSend(context, @"removeAllFetchedDueDateDeltaAlerts", "v", @[]);
        if (spec.earlyReminderToken) {
            NSArray *units = @[ @"m", @"h", @"d", @"w", @"mo" ];
            NSInteger unit =
                [units indexOfObject:[spec.earlyReminderToken
                                         stringByTrimmingCharactersInSet:NSCharacterSet.decimalDigitCharacterSet]];
            NSInteger count = spec.earlyReminderToken.integerValue;
            if (unit == NSNotFound || count < 1)
                CRKAbort(CRKErrorPreconditionFailed, @"Invalid Early Reminder.");
            id delta = CRKInit(@"REMDueDateDeltaInterval", @"initWithUnit:count:", "@qq", @[@(unit), @(-count)]);
            CRKExpect(CRKSend(context, @"addDueDateDeltaAlertWithDueDateDelta:", "@@", @[ delta ]) != nil,
                      @"Early Reminder");
        }
    }
    if (spec.clearAssignment || spec.assignShareeUUID) {
        id context = CRKGet(change, @"assignmentContext");
        CRKSend(context, @"removeAllAssignments", "v", @[]);
        if (spec.assignShareeUUID) {
            CRKExpect(CRKSend(context, @"addAssignmentWithAssigneeID:originatorID:status:", "@@@q",
                              @[
                                  CRKID(@"Sharee", spec.assignShareeUUID),
                                  CRKID(@"Sharee", spec.assignOriginatorShareeUUID), @1
                              ]) != nil,
                      @"assignment");
        }
    }
}
static NSArray *CRKAttach(id change, CRKReminderMutationSpec *spec, CRKReminderDTO *old) {
    NSMutableOrderedSet *urls = [NSMutableOrderedSet orderedSet];
    for (NSString *existing in old.richURLStrings ?: @[]) {
        NSURL *parsed = [NSURL URLWithString:existing];
        [urls addObject:parsed.absoluteString ?: existing];
    }
    if (spec.clearAllRichURLs || spec.richURLsToReplaceAll) {
        CRKSend(CRKGet(change, @"attachmentContext"), @"removeURLAttachments", "v", @[]);
        [urls removeAllObjects];
    }
    for (NSString *url in
         [(spec.richURLsToReplaceAll ?: @[]) arrayByAddingObjectsFromArray:spec.richURLsToAdd ?: @[]]) {
        NSURL *parsed = [NSURL URLWithString:url];
        NSString *canonical = parsed.absoluteString ?: url;
        if ([urls containsObject:canonical])
            continue;
        CRKExpect(parsed != nil && CRKSend(CRKGet(change, @"attachmentContext"), @"addURLAttachmentWithURL:", "@@",
                          @[ parsed ]) != nil,
                  @"link card");
        [urls addObject:canonical];
    }
    for (NSDictionary *image in spec.images) {
        CRKExpect(CRKSend(CRKGet(change, @"attachmentContext"), @"addImageAttachmentWithData:uti:width:height:",
                          "@@@QQ", @[ image[@"data"], image[@"uti"], image[@"width"], image[@"height"] ]) != nil,
                  @"image attachment");
    }
    return urls.array;
}
static NSSet<NSString *> *CRKLowerSet(NSArray<NSString *> *values) {
    NSMutableSet<NSString *> *lower = [NSMutableSet set];
    for (NSString *value in values ?: @[]) {
        [lower addObject:value.lowercaseString];
    }
    return lower;
}

static NSArray *CRKMutateTags(id change, CRKReminderMutationSpec *spec, CRKReminderDTO *old) {
    NSArray<NSString *> *seed = spec.clearAllTags ? @[] : (spec.replaceAllTags ?: old.hashtags);
    NSSet<NSString *> *removedLower = CRKLowerSet(spec.tagsToRemove);
    NSMutableSet<NSString *> *seenLower = [NSMutableSet set];
    NSMutableArray<NSString *> *tags = [NSMutableArray array];
    for (NSString *tag in seed) {
        NSString *key = tag.lowercaseString;
        if (![removedLower containsObject:key] && ![seenLower containsObject:key]) {
            [seenLower addObject:key];
            [tags addObject:tag];
        }
    }
    for (NSString *tag in spec.tagsToAdd) {
        if (![seenLower containsObject:tag.lowercaseString]) {
            [seenLower addObject:tag.lowercaseString];
            [tags addObject:tag];
        }
    }
    if (!spec.clearAllTags && !spec.replaceAllTags && !spec.tagsToRemove.count && !spec.tagsToAdd.count) return tags;
    id context = CRKGet(change, @"hashtagContext");
    NSMutableDictionary *existing = [NSMutableDictionary dictionary];
    for (id hashtag in CRKGet(context, @"hashtags")) {
        existing[[CRKGet(hashtag, @"name") lowercaseString]] = hashtag;
    }
    if (spec.clearAllTags) {
        CRKSend(context, @"removeAllHashtags", "v", @[]);
        [existing removeAllObjects];
    } else {
        for (NSString *key in existing) {
            if (![seenLower containsObject:key])
                CRKSetObject(context, @"removeHashtag:", existing[key]);
        }
    }
    for (NSString *name in tags) {
        if (!existing[name.lowercaseString]) CRKTags(change, @[name]);
    }
    return tags;
}

static NSDictionary *CRKSubtasks(id item, id save, id change, NSArray *drafts) {
    if (!drafts.count)
        return @{};
    NSMutableDictionary *children = [NSMutableDictionary dictionary];
    id ctx = CRKGet(change, @"subtaskContext");
    id last = [CRKChildren(item) lastObject];
    id previous = last ? CRKUpdate(save, @"updateReminder:", last) : nil;
    for (NSDictionary *draft in drafts) {
        id child = CRKSend(save, @"addReminderWithTitle:toReminderSubtaskContextChangeItem:", "@@@",
                           @[ draft[@"title"], ctx ]);
        if (draft[@"notes"])
            CRKSetObject(child, @"setNotesAsString:", draft[@"notes"]);
        if (draft[@"due"])
            CRKSetObject(child, @"setDueDateComponents:", draft[@"due"]);
        if (draft[@"flagged"])
            CRKSend(CRKGet(child, @"flaggedContext"), @"setFlagged:", "vq", @[ draft[@"flagged"] ]);
        if (draft[@"priority"])
            CRKSend(CRKGet(child, @"storage"), @"setPriority:", "vQ", @[ draft[@"priority"] ]);
        CRKTags(child, draft[@"tags"]);
        if (previous)
            CRKSend(ctx, @"insertReminderChangeItem:afterReminderChangeItem:", "v@@", @[ child, previous ]);
        children[CRKUUID(child)] = draft;
        previous = child;
    }
    return children;
}

static BOOL CRKAdvancedDate(NSDateComponents *after, NSDateComponents *before) {
    NSDate *from = CRKDate(before, after.timeZone), *to = CRKDate(after, before.timeZone);
    return from && to && [to compare:from] == NSOrderedDescending;
}

static void CRKVerifyPublicFields(CRKReminderDTO *saved, CRKReminderDTO *old, CRKReminderMutationSpec *spec,
                                  NSDictionary *recurrence, NSArray *alarms) {
    CRKExpect(!spec.title || [saved.title isEqual:spec.title], @"title");
    if (spec.notes || spec.clearNotes)
        CRKExpect((spec.clearNotes || !spec.notes.length) ? !saved.notes : [saved.notes isEqual:spec.notes], @"notes");
    NSDateComponents *due = spec.clearDueDate ? nil : (spec.dueDateComponents ?: old.dueDateComponents);
    NSDateComponents *start = spec.clearStartDate ? nil : (spec.startDateComponents ?: old.startDateComponents);
    BOOL recurring = spec.completedState.boolValue && recurrence;
    BOOL rolled = recurring && !saved.isCompleted;
    if (rolled) {
        CRKExpect(saved.recurrenceRules.count &&
                  (CRKAdvancedDate(saved.dueDateComponents, due) || CRKAdvancedDate(saved.startDateComponents, start)),
                  @"next open recurring occurrence");
    } else {
        if (spec.dueDateComponents || spec.clearDueDate)
            CRKExpect(CRKSameDate(saved.dueDateComponents, due) && (!due || saved.allDay == CRKAllDay(due)), @"due date");
        if (spec.startDateComponents || spec.clearStartDate)
            CRKExpect(CRKSameDate(saved.startDateComponents, start), @"start date");
        if (recurring)
            CRKExpect(recurrence[@"endDate"] || [recurrence[@"occurrenceCount"] unsignedIntegerValue] > 0,
                      @"terminal bounded recurrence");
        if (spec.completedState) CRKExpect(saved.isCompleted == spec.completedState.boolValue, @"completion");
    }
    CRKExpect(!spec.priority || saved.priority == spec.priority.integerValue, @"priority");
    if (alarms) CRKExpect(CRKSameAlarms(saved.alarms, alarms), @"alarms");
    if (spec.clearRecurrence) CRKExpect(!saved.recurrenceRules.count, @"cleared recurrence");
    else if (spec.recurrenceRuleToSet)
        CRKExpect(saved.recurrenceRules.count == 1 && CRKSameRule(saved.recurrenceRules.firstObject, spec.recurrenceRuleToSet),
                  @"recurrence");
}

static CRKReminderDTO *CRKApply(CRKReminderBridge *bridge, id store, CRKReminderMutationSpec *spec) {
    id item = spec.reminderUUID ? CRKNativeReminderInList(store, spec.reminderUUID, spec.listUUID) : nil;
    if (!item && (!spec.title.length || spec.reparentToListUUID))
        CRKAbort(CRKErrorPreconditionFailed, @"New Reminders require a title and a destination list.");
    CRKReminderDTO *old = item ? CRKRecordFromNativeReminder(store, item) : nil;
    NSString *destination = spec.reparentToListUUID ?: (old.listUUID ?: spec.listUUID);
    id list = CRKFetch(store, @"List", destination);
    if ([CRKSend(CRKGet(list, @"storage"), @"isGroup", "B", @[]) boolValue])
        CRKAbort(CRKErrorPreconditionFailed, @"Expected a destination Reminder List.");
    id save = CRKSaveRequest(store);
    id change = item ? CRKUpdate(save, @"updateReminder:", item)
                     : CRKSend(save, @"addReminderWithTitle:toListChangeItem:", "@@@",
                               @[spec.title, CRKUpdate(save, @"updateList:", list)]);
    NSString *uuid = old.uuid ?: CRKUUID(change);
    CRKExpect(uuid.length, @"Reminder identifier");
    if (item && spec.title) CRKSetObject(change, @"setTitleAsString:", spec.title);
    if (spec.notes || spec.clearNotes) CRKSetObject(change, @"setNotesAsString:", spec.clearNotes ? nil : spec.notes);
    if (spec.dueDateComponents || spec.clearDueDate)
        CRKSetObject(change, @"setDueDateComponents:", spec.clearDueDate ? nil : spec.dueDateComponents);
    if (spec.startDateComponents || spec.clearStartDate)
        CRKSetObject(CRKGet(change, @"storage"), @"setStartDateComponents:", spec.clearStartDate ? nil : spec.startDateComponents);
    if (spec.priority) CRKSend(CRKGet(change, @"storage"), @"setPriority:", "vQ", @[spec.priority]);
    NSArray *alarms = CRKMutateAlarms(change, spec);
    if (spec.recurrenceRuleToSet || spec.clearRecurrence)
        CRKSetRecurrence(change, spec.clearRecurrence ? nil : spec.recurrenceRuleToSet);
    NSDictionary *recurrence = spec.clearRecurrence ? nil : (spec.recurrenceRuleToSet ?: old.recurrenceRules.firstObject);
    BOOL recurringCompletion = spec.completedState.boolValue && recurrence != nil;
    if (spec.completedState) {
        if (recurringCompletion) CRKSend(save, @"setCloneCompletedRecurrentRemindersAtSave:", "vB", @[@YES]);
        CRKSend(change, @"setCompleted:", "vB", @[spec.completedState]);
    }
    CRKAlerts(change, spec);
    NSArray *urls = CRKAttach(change, spec, old);
    NSArray *tags = CRKMutateTags(change, spec, old);
    BOOL detach = spec.promoteToTopLevel || (spec.reparentToListUUID && old.parentReminderUUID);
    if (detach) CRKSend(change, @"removeFromParentReminder", "v", @[]);
    if (spec.reparentToListUUID) {
        id source = CRKFetch(store, @"List", old.listUUID);
        id account = CRKGet(list, @"account");
        if (![CRKUUID(CRKGet(source, @"account")) isEqual:CRKUUID(account)])
            CRKAbort(CRKErrorPreconditionFailed, @"Cross-account moves are unsupported.");
        if (([CRKSend(source, @"isShared", "B", @[]) boolValue] || [CRKSend(list, @"isShared", "B", @[]) boolValue]) &&
            ![CRKSend(CRKGet(account, @"capabilities"), @"supportsMoveAcrossSharedLists", "B", @[]) boolValue])
            CRKAbort(CRKErrorPreconditionFailed, @"This account does not support moves across shared lists.");
        CRKSetObject(CRKUpdate(save, @"updateList:", list), @"addReminderChangeItem:", change);
        for (id child in CRKChildren(item))
            CRKSetObject(CRKGet(change, @"subtaskContext"), @"addReminderChangeItem:", CRKUpdate(save, @"updateReminder:", child));
    }
    if (spec.clearSection || spec.targetSectionUUID)
        CRKSectionMembership(store, save, list, uuid, spec.targetSectionUUID);
    NSString *expectedParent = detach ? nil : old.parentReminderUUID;
    if (spec.targetParentReminderUUID) {
        id parent = CRKNativeReminderInList(store, spec.targetParentReminderUUID, destination);
        expectedParent = CRKUUID(parent);
        if (CRKGet(CRKGet(parent, @"storage"), @"parentReminderID") || old.subtaskUUIDs.count || spec.subtasksToCreate.count ||
            [uuid isEqual:spec.targetParentReminderUUID]) {
            CRKAbort(CRKErrorPreconditionFailed, @"Invalid Subtask parent.");
        }
        CRKSetObject(CRKGet(CRKUpdate(save, @"updateReminder:", parent), @"subtaskContext"),
                     @"addReminderChangeItem:", change);
    }
    if (expectedParent && spec.subtasksToCreate.count)
        CRKAbort(CRKErrorPreconditionFailed, @"A Subtask cannot have Subtasks.");
    NSDictionary *children = CRKSubtasks(item, save, change, spec.subtasksToCreate);
    NSArray *order = nil;
    if (spec.beforeUUID || spec.afterUUID || spec.moveFirst || spec.moveLast) {
        id parent = expectedParent ? CRKFetch(store, @"Reminder", expectedParent) : nil;
        NSMutableArray *siblings = [CRKSiblingOrder(list, parent) mutableCopy];
        if (![siblings containsObject:uuid]) [siblings addObject:uuid];
        order = CRKOrder(siblings, uuid, spec.beforeUUID, spec.afterUUID, spec.moveFirst, spec.moveLast);
        CRKPosition(store, save, list, parent, change, order, uuid);
    }
    return CRKCommitVerified(bridge, save, uuid, ^id(id store) {
        CRKReminderDTO *saved = CRKReminderRecord(store, uuid, destination);
        CRKVerifyPublicFields(saved, old, spec, recurrence, alarms);
        if (spec.reparentToListUUID) {
            CRKExpect(expectedParent ? [saved.parentReminderUUID isEqual:expectedParent] : !saved.parentReminderUUID, @"moved parent");
            for (NSDictionary *row in old.subtaskRecords) {
                id child = CRKNativeReminderInList(store, row[@"id"], destination);
                id storage = CRKGet(child, @"storage");
                CRKExpect([CRKUUID(CRKGet(storage, @"parentReminderID")) isEqual:uuid] &&
                          [CRKSend(storage, @"isCompleted", "B", @[]) isEqual:row[@"completed"]], @"moved Subtask");
            }
        }
        CRKExpect(!spec.flaggedState || saved.isFlagged == spec.flaggedState.boolValue, @"flag");
        CRKExpect(!spec.urgentState || saved.isUrgent == spec.urgentState.boolValue, @"urgent alert");
        CRKExpect(!spec.earlyReminderToken || [saved.earlyReminderSummary isEqual:spec.earlyReminderToken],
                  @"Early Reminder");
        CRKExpect(!spec.clearEarlyReminder || !saved.earlyReminderSummary, @"cleared Early Reminder");
        if (old && !spec.earlyReminderToken && !spec.clearEarlyReminder && !recurringCompletion)
            CRKExpect([saved.earlyReminderDeltas isEqual:old.earlyReminderDeltas], @"preserved Early Reminders");
        CRKExpect(!spec.targetParentReminderUUID || [saved.parentReminderUUID isEqual:expectedParent], @"parent");
        CRKExpect(!spec.promoteToTopLevel || !saved.parentReminderUUID, @"top-level Reminder");
        CRKExpect(!spec.targetSectionUUID || [saved.sectionUUID isEqual:spec.targetSectionUUID], @"section");
        CRKExpect(!spec.clearSection || !saved.sectionUUID, @"cleared section");
        CRKExpect(!spec.assignShareeUUID || [saved.assigneeShareeUUID isEqual:spec.assignShareeUUID], @"sharee");
        CRKExpect(!spec.clearAssignment || !saved.assigneeShareeUUID, @"cleared assignment");
        NSArray *handles = [(spec.messagingPhones ?: @[]) arrayByAddingObjectsFromArray:spec.messagingEmails ?: @[]];
        if (!handles.count && !spec.clearMessagingContact) handles = old.messagingHandles ?: @[];
        CRKExpect([[NSSet setWithArray:saved.messagingHandles] isEqual:[NSSet setWithArray:handles]],
                  @"messaging handles");
        CRKExpect([CRKLowerSet(saved.hashtags) isEqual:CRKLowerSet(tags)], @"tags");
        CRKExpect([[NSSet setWithArray:saved.richURLStrings] isEqual:[NSSet setWithArray:urls]], @"link cards");
        CRKExpect(saved.attachmentCount == old.attachmentCount + (NSInteger)spec.images.count, @"image count");
        CRKExpect([[NSSet setWithArray:children.allKeys] isSubsetOfSet:[NSSet setWithArray:saved.subtaskUUIDs]],
                  @"subtasks");
        for (NSDictionary *row in saved.subtaskRecords) {
            NSDictionary *draft = children[row[@"id"]];
            if (!draft)
                continue;
            for (NSString *key in @[ @"title", @"notes", @"priority", @"flagged" ]) {
                CRKExpect(!draft[key] || [row[key] isEqual:draft[key]], @"Subtask fields");
            }
            if (draft[@"due"]) {
                NSDateComponents *actual = row[@"due"], *expected = draft[@"due"];
                CRKExpect([actual isKindOfClass:NSDateComponents.class] && CRKSameDate(actual, expected),
                          @"Subtask due date");
            }
            CRKExpect([CRKLowerSet(row[@"tags"]) isEqual:CRKLowerSet(draft[@"tags"])], @"Subtask tags");
        }
        if (order) {
            id freshList = CRKFetch(store, @"List", destination);
            id freshParent = expectedParent ? CRKFetch(store, @"Reminder", expectedParent) : nil;
            CRKExpect([CRKSiblingOrder(freshList, freshParent) isEqual:order], @"manual order");
        }
        return saved;
    });
}

static void CRKAppearance(id change, CRKListAppearanceSpec *spec) {
    NSString *name = spec.colorSymbolicName.lowercaseString ?: spec.colorHex.uppercaseString;
    if (name) {
        NSDictionary *colors = @{
            @"red" : @"#FF2968",
            @"orange" : @"#FF8D28",
            @"yellow" : @"#FFCC00",
            @"green" : @"#63DA38",
            @"blue" : @"#0088FF",
            @"purple" : @"#CC73E1",
            @"brown" : @"#A2845E",
            @"gray" : @"#5B626A",
            @"cyan" : @"#5AC8FA",
            @"teal" : @"#30B0C7"
        };
        NSString *hex = colors[name] ?: name, *symbol = colors[name] && ![name isEqual:@"cyan"] ? name : @"custom";
        CRKSetObject(change, @"setColor:", CRKInit(@"REMColor", @"initWithDASymbolicColorName:daHexString:ckSymbolicColorName:",
                                                   "@@@@", @[symbol, hex, symbol]));
    }
    if (spec.emojiBadge || spec.emblemName) {
        id context = [change respondsToSelector:NSSelectorFromString(@"appearanceContext")]
                         ? CRKGet(change, @"appearanceContext")
                         : CRKGet(change, @"customContext");
        id badge = CRKInit(@"REMListBadge", spec.emojiBadge ? @"initWithEmoji:" : @"initWithEmblem:",
                           "@@", @[spec.emojiBadge ?: spec.emblemName]);
        CRKSetObject(context, @"setBadge:", badge);
    }
}
static void CRKCheckAppearance(id row, CRKListAppearanceSpec *spec) {
    id storage = CRKGet(row, @"storage");
    if (spec.colorHex)
        CRKExpect(
            [[CRKGet(CRKGet(storage, @"color"), @"daHexString") uppercaseString] isEqual:spec.colorHex.uppercaseString],
            @"list color");
    if (spec.colorSymbolicName) {
        id color = CRKGet(storage, @"color");
        BOOL cyan = [spec.colorSymbolicName.lowercaseString isEqual:@"cyan"];
        CRKExpect(cyan ? [CRKGet(color, @"daHexString") isEqual:@"#5AC8FA"]
                       : [CRKGet(color, @"ckSymbolicColorName") isEqual:spec.colorSymbolicName.lowercaseString],
                  @"list color");
    }
    if (spec.emblemName || spec.emojiBadge) {
        id badge = [row respondsToSelector:NSSelectorFromString(@"appearanceContext")]
                       ? CRKGet(CRKGet(row, @"appearanceContext"), @"badge")
                       : ([row respondsToSelector:NSSelectorFromString(@"customContext")]
                              ? CRKGet(CRKGet(row, @"customContext"), @"badge")
                              : CRKGet(row, @"badge"));
        CRKExpect([CRKGet(badge, spec.emojiBadge ? @"emoji" : @"emblem") isEqual:spec.emojiBadge ?: spec.emblemName],
                  @"list badge");
    }
}
static CRKListDTO *CRKListSnapshot(id store, id list) {
    NSError *error = nil;
    CRKListDTO *row = CRKListRecord(store, list, CRKGet(list, @"account"), &error);
    if (error) CRKThrow(error);
    return row;
}

static CRKListDTO *CRKSavedList(id store, NSString *uuid, NSString *name, CRKListAppearanceSpec *appearance) {
    id list = CRKFetch(store, @"List", uuid);
    CRKCheckAppearance(list, appearance);
    CRKListDTO *row = CRKListSnapshot(store, list);
    CRKExpect(row && (!name || [row.title isEqual:name]), @"saved list");
    return row;
}
static CRKSmartListDTO *CRKSavedSmart(id store, NSString *uuid, NSString *name, NSData *filter,
                                      CRKListAppearanceSpec *appearance) {
    id item = CRKFetch(store, @"SmartList", uuid);
    CRKCheckAppearance(item, appearance);
    CRKSmartListDTO *row = CRKSmartRecord(item);
    CRKExpect((!name || [row.title isEqual:name]) && (row.filterData == filter || [row.filterData isEqual:filter]),
              @"saved Smart List");
    return row;
}

static void CRKCheckAccount(id list, id account) {
    if (![CRKUUID(CRKGet(list, @"account")) isEqual:CRKUUID(account)])
        CRKAbort(CRKErrorPreconditionFailed, @"Accounts must match.");
}

static id CRKGroup(id store, NSString *uuid) {
    id group = CRKFetch(store, @"List", uuid);
    if (![CRKSend(CRKGet(group, @"storage"), @"isGroup", "B", @[]) boolValue])
        CRKAbort(CRKErrorPreconditionFailed, @"Expected a List Group.");
    return group;
}
static void CRKParent(id save, id list, id group, id account) {
    CRKCheckAccount(list, account);
    if (group)
        CRKCheckAccount(group, account);
    if ([CRKSend(CRKGet(list, @"storage"), @"isGroup", "B", @[]) boolValue])
        CRKAbort(CRKErrorPreconditionFailed, @"Expected a child Reminder List.");
    id change = CRKUpdate(save, @"updateList:", list);
    CRKSetObject(change, @"setParentOwnerID:", CRKGet(account, @"remObjectID"));
    CRKSetObject(change, @"setParentSubContainerID:", (group ? CRKGet(group, @"remObjectID") : nil));
}
static CRKGroupDTO *CRKSavedGroup(id store, NSString *uuid, NSString *name, NSArray *children) {
    CRKGroupDTO *row = CRKMatchingRow(CRKGroupRows(store, nil), uuid);
    CRKExpect(row && (!name || [row.title isEqual:name]) && (!children || [row.childListUUIDs isEqual:children]),
              @"saved group");
    return row;
}
static NSArray *CRKTemplates(id store) {
    NSMutableArray *rows = [NSMutableArray array];
    for (id account in CRKQuery(store, @"fetchAccountsWithError:")) {
        for (id item in CRKQuery(CRKGet(account, @"templatesContext"), @"fetchTemplatesWithError:")) {
            [rows addObject:CRKTemplateRecord(item)];
        }
    }
    return rows;
}
static NSArray *CRKSmartLists(id store) {
    NSMutableArray *rows = [NSMutableArray array];
    for (id item in CRKQuery(store, @"fetchCustomSmartListsWithError:"))
        [rows addObject:CRKSmartRecord(item)];
    return rows;
}

@implementation CRKReminderBridge (REMPrivateOperations)
- (CRKListDTO *)fetchDefaultListWithError:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        return CRKListSnapshot(store, CRKQuery(store, @"fetchDefaultListWithError:"));
    });
}

- (CRKListDTO *)fetchListByUUID:(NSString *)uuid error:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        return CRKListSnapshot(store, CRKFetch(store, @"List", uuid));
    });
}

- (NSNumber *)fetchReminderCountInListUUID:(NSString *)uuid error:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        return CRKQuery(CRKFetch(store, @"List", uuid), @"fetchRemindersCountWithError:");
    });
}

- (NSNumber *)fetchReminderCountInSectionUUID:(NSString *)sectionUUID listUUID:(NSString *)listUUID
                                       error:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        id list = CRKFetch(store, @"List", listUUID);
        id view = CRKInit(@"REMListSectionsDataView", @"initWithStore:", "@@", @[store]);
        NSUInteger count = 0;
        for (id item in CRKQuery(list, @"fetchRemindersAndSubtasksWithError:")) {
            id section = CRKOptionalFetch(view, @"fetchListSectionWithReminderID:error:", CRKGet(item, @"remObjectID"));
            if (section && [CRKUUID(section) isEqual:sectionUUID]) count++;
        }
        return @(count);
    });
}

- (NSArray<CRKReminderCandidateDTO *> *)fetchReminderCandidatesInListUUID:(NSString *)uuid
                                                         includeCompleted:(BOOL)includeCompleted error:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        id list = CRKFetch(store, @"List", uuid);
        NSString *listUUID = CRKUUID(list);
        NSMutableArray *rows = [NSMutableArray array];
        for (id item in CRKQuery(list, @"fetchRemindersAndSubtasksWithError:")) {
            id storage = CRKGet(item, @"storage");
            BOOL completed = [CRKSend(storage, @"isCompleted", "B", @[]) boolValue];
            if (completed && !includeCompleted) continue;
            CRKReminderCandidateDTO *row = [CRKReminderCandidateDTO new];
            row.uuid = CRKUUID(item);
            row.listUUID = CRKUUID(CRKGet(storage, @"listID"));
            row.title = CRKGet(item, @"titleAsString");
            row.isCompleted = completed;
            row.parentReminderUUID = CRKUUID(CRKGet(storage, @"parentReminderID"));
            CRKExpect(row.uuid && row.title && [row.listUUID isEqual:listUUID], @"list candidate");
            [rows addObject:row];
        }
        return rows;
    });
}

- (BOOL)deleteReminderUUID:(NSString *)uuid inListUUID:(NSString *)listUUID error:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        id item = CRKNativeReminderInList(store, uuid, listUUID), save = CRKSaveRequest(store);
        CRKSend(CRKUpdate(save, @"updateReminder:", item), @"removeFromList", "v", @[]);
        return CRKCommitVerified(self, save, uuid, ^id(id fresh) {
            CRKExpect(!CRKOptionalFetch(fresh, @"fetchReminderWithObjectID:error:", CRKID(@"Reminder", uuid)),
                      @"deleted Reminder");
            return @YES;
        });
    }) != nil;
}

- (BOOL)deleteListUUID:(NSString *)uuid error:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        id list = CRKFetch(store, @"List", uuid), save = CRKSaveRequest(store);
        if ([CRKSend(CRKGet(list, @"storage"), @"isGroup", "B", @[]) boolValue])
            CRKAbort(CRKErrorPreconditionFailed, @"Expected a Reminder List.");
        CRKSend(CRKUpdate(save, @"updateList:", list), @"removeFromParent", "v", @[]);
        return CRKCommitVerified(self, save, uuid, ^id(id fresh) {
            CRKExpect(!CRKOptionalFetch(fresh, @"fetchListWithObjectID:error:", CRKID(@"List", uuid)), @"deleted list");
            return @YES;
        });
    }) != nil;
}

- (NSArray<NSDictionary<NSString *, id> *> *)shareesInListUUID:(NSString *)listUUID error:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        id list = CRKFetch(store, @"List", listUUID),
           current = CRKGet(CRKGet(list, @"storage"), @"currentUserShareParticipantID");
        NSMutableArray *rows = [NSMutableArray array];
        for (id person in CRKGet(CRKGet(list, @"shareeContext"), @"sharees")) {
            NSString *uuid = CRKUUID(person), *address = CRKGet(person, @"address");
            BOOL me = [CRKUUIDString(current) isEqual:uuid];
            if (!me && [CRKSend(list, @"isOwnedByMe", "B", @[]) boolValue]) {
                me = [CRKUUIDString(CRKGet(CRKGet(list, @"storage"), @"sharedOwnerID")) isEqual:uuid];
            }
            [rows addObject:@{@"id": uuid, @"name": CRKGet(person, @"displayName") ?: address ?: uuid,
                @"address": address ?: @"", @"currentUser": @(me), @"status": CRKSend(person, @"status", "q", @[]),
                @"accessLevel": CRKSend(person, @"accessLevel", "q", @[])}];
        }
        return rows;
    });
}

- (CRKListDTO *)updateListMetadata:(NSString *)uuid
                             title:(NSString *)title
                             group:(NSString *)group
                        clearGroup:(BOOL)clear
                        appearance:(CRKListAppearanceSpec *)appearance
                             error:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        id list = CRKFetch(store, @"List", uuid), save = CRKSaveRequest(store);
        if (title) CRKSetObject(CRKGet(CRKUpdate(save, @"updateList:", list), @"storage"), @"setName:", title);
        if (group || clear)
            CRKParent(save, list, group ? CRKGroup(store, group) : nil, CRKGet(list, @"account"));
        if (appearance)
            CRKAppearance(CRKUpdate(save, @"updateList:", list), appearance);
        return CRKCommitVerified(self, save, uuid, ^id(id store) {
            CRKListDTO *row = CRKSavedList(store, uuid, title, appearance);
            if (group || clear)
                CRKExpect(row.parentGroupUUID == group || [row.parentGroupUUID isEqual:group], @"list group");
            return row;
        });
    });
}

- (NSArray<CRKSmartListDTO *> *)fetchSmartListsWithError:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        return CRKSmartLists(store);
    });
}

- (NSArray<CRKTemplateDTO *> *)fetchTemplatesWithError:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        return CRKTemplates(store);
    });
}

- (nullable CRKReminderDTO *)fetchReminderByUUID:(NSString *)reminderUUID
                                      inListUUID:(nullable NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        return CRKReminderRecord(store, reminderUUID, listUUID);
    });
}

- (nullable NSArray<CRKDeletedReminderDTO *> *)fetchDeletedRemindersWithError:(NSError * _Nullable * _Nullable)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        static void *framework;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            framework = dlopen("/System/Library/PrivateFrameworks/ReminderKitInternal.framework/ReminderKitInternal",
                               RTLD_LAZY | RTLD_LOCAL);
        });
        if (!framework) {
            return CRKFail(inner, CRKErrorFrameworkLoadFailed, @"Could not load ReminderKitInternal.framework.");
        }
        id store = CRKOpenStore() ?: self.remStore;
        NSArray *accounts = CRKQuery(store, @"fetchAccountsWithError:");
        if (!accounts || *inner) { return nil; }
        NSMutableArray *records = [NSMutableArray array];
        NSMutableDictionary *listNames = [NSMutableDictionary dictionary];
        for (id account in accounts) {
            if (![CRKSend(CRKGet(account, @"capabilities"), @"supportsRecentlyDeletedList", "B", @[]) boolValue]) { continue; }
            NSArray *rows = CRKDeletedRows(store, account, inner);
            if (!rows || *inner) { return nil; }
            for (id row in rows) {
                CRKDeletedReminderDTO *record = CRKDeletedRecord(row, store, account, listNames, inner);
                if (!record) { return nil; }
                [records addObject:record];
            }
        }
        return [records copy];
    });
}

- (nullable NSArray<CRKSectionDTO *> *)fetchSectionsInListUUID:(NSString *)listUUID
                                                         error:(NSError * _Nullable * _Nullable)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        id store = CRKOpenStore() ?: self.remStore;
        id listID = CRKID(@"List", listUUID);
        if (!listID || !CRKFetch(store, @"List", listUUID)) { return nil; }
        return CRKSectionRecords(store, listID, inner);
    });
}

- (nullable NSArray<CRKGroupDTO *> *)fetchGroupsWithError:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        return CRKGroupRows(store, nil);
    });
}

- (nullable NSArray<CRKListDTO *> *)fetchListsWithError:(NSError * _Nullable * _Nullable)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        id store = CRKOpenStore() ?: self.remStore;
        NSArray *accounts = CRKQuery(store, @"fetchAccountsWithError:");
        if (!accounts || *inner) { return nil; }
        NSMutableArray *records = [NSMutableArray array];
        for (id account in accounts) {
            NSArray *lists = CRKQuery(account, @"fetchListsAndSublistsWithError:");
            if (!lists || *inner) { return nil; }
            for (id list in lists) {
                if ([CRKSend(CRKGet(list, @"storage"), @"isGroup", "B", @[]) boolValue]) { continue; }
                CRKListDTO *record = CRKListRecord(store, list, account, inner);
                if (!record) { return nil; }
                [records addObject:record];
            }
        }
        return [records copy];
    });
}

- (nullable CRKReminderDTO *)applyReminderMutation:(CRKReminderMutationSpec *)spec
                                            error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        return CRKApply(self, store, spec);
    });
}

- (nullable CRKSectionDTO *)createSectionNamed:(NSString *)displayName
                                    inListUUID:(NSString *)listUUID
                                         error:(NSError * _Nullable * _Nullable)error {
    return CRKChangeSection(self, CRKSectionCreate, listUUID, nil, displayName, error);
}

- (nullable CRKSectionDTO *)renameSectionUUID:(NSString *)sectionUUID
                                   inListUUID:(NSString *)listUUID
                                  displayName:(NSString *)newDisplayName
                                        error:(NSError * _Nullable * _Nullable)error {
    return CRKChangeSection(self, CRKSectionRename, listUUID, sectionUUID, newDisplayName, error);
}

- (BOOL)deleteSectionUUID:(NSString *)sectionUUID
               inListUUID:(NSString *)listUUID
                    error:(NSError * _Nullable * _Nullable)error {
    return CRKChangeSection(self, CRKSectionDelete, listUUID, sectionUUID, nil, error) != nil;
}

- (nullable NSArray<CRKSectionDTO *> *)reorderSectionUUID:(NSString *)sectionUUID
                                               inListUUID:(NSString *)listUUID
                                        beforeSectionUUID:(nullable NSString *)beforeUUID
                                         afterSectionUUID:(nullable NSString *)afterUUID
                                                moveFirst:(BOOL)moveFirst
                                                 moveLast:(BOOL)moveLast
                                                    error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        id list = CRKFetch(store, @"List", listUUID), oid = CRKGet(list, @"remObjectID");
        NSArray *sections = CRKSend(store, @"fetchListSectionsWithListObjectID:error:", "@@^", @[ oid ]);
        NSArray *order = CRKOrder(CRKIDs(sections), sectionUUID, beforeUUID, afterUUID, moveFirst, moveLast);
        NSMutableArray *ids = [NSMutableArray array];
        for (NSString *uuid in order)
            [ids addObject:CRKGet(CRKFindSection(sections, uuid), @"remObjectID")];
        id save = CRKSaveRequest(store);
        id ctx = CRKGet(CRKUpdate(save, @"updateList:", list), @"sectionsContextChangeItem");
        CRKSetObject(ctx, @"setUnsavedSectionIDsOrdering:", ids);
        CRKSend(ctx, @"setShouldUpdateSectionsOrdering:", "vB", @[ @YES ]);
        return CRKCommitVerified(self, save, sectionUUID, ^id(id store) {
            NSError *readError = nil;
            NSArray *result = CRKSectionRecords(store, oid, &readError);
            CRKExpect(result && [[result valueForKey:@"uuid"] isEqual:order], @"section order");
            return result;
        });
    });
}

- (nullable NSArray<NSString *> *)reorderReminderUUID:(NSString *)reminderUUID
                                           inListUUID:(NSString *)listUUID
                                   beforeReminderUUID:(nullable NSString *)beforeUUID
                                    afterReminderUUID:(nullable NSString *)afterUUID
                                            moveFirst:(BOOL)moveFirst
                                             moveLast:(BOOL)moveLast
                                                error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        id list = CRKFetch(store, @"List", listUUID);
        id item = CRKNativeReminderInList(store, reminderUUID, listUUID);
        id parent = CRKGet(item, @"parentReminder");
        NSString *parentUUID = CRKUUID(parent);
        NSString *uuid = CRKUUID(item);
        NSArray *order = CRKOrder(CRKSiblingOrder(list, parent), uuid, beforeUUID, afterUUID, moveFirst, moveLast);
        id save = CRKSaveRequest(store), change = CRKUpdate(save, @"updateReminder:", item);
        CRKPosition(store, save, list, parent, change, order, uuid);
        return CRKCommitVerified(self, save, reminderUUID, ^id(id store) {
            id freshParent = parentUUID ? CRKFetch(store, @"Reminder", parentUUID) : nil;
            NSArray *read = CRKSiblingOrder(CRKFetch(store, @"List", listUUID), freshParent);
            CRKExpect([order isEqual:read], @"manual order");
            return read;
        });
    });
}

- (nullable CRKListDTO *)createListNamed:(NSString *)title
                           inAccountUUID:(nullable NSString *)accountUUID
                         parentGroupUUID:(nullable NSString *)parentGroupUUID
                              appearance:(nullable CRKListAppearanceSpec *)appearance
                                   error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        id account = CRKAccount(store, accountUUID), save = CRKSaveRequest(store);
        id owner = CRKUpdate(save, @"updateAccount:", account);
        id change =
            CRKSend(save, @"addListWithName:toAccountChangeItem:listObjectID:", "@@@@", @[ title, owner, NSNull.null ]);
        CRKSetObject(change, @"setParentOwnerID:", CRKGet(account, @"remObjectID"));
        CRKSetObject(owner, @"addListChangeItem:", change);
        if (parentGroupUUID) {
            id group = CRKGroup(store, parentGroupUUID);
            CRKCheckAccount(group, account);
            CRKSetObject(change, @"setParentSubContainerID:", (group ? CRKGet(group, @"remObjectID") : nil));
        }
        CRKAppearance(change, appearance);
        NSString *uuid = CRKUUID(change);
        return CRKCommitVerified(self, save, uuid, ^id(id store) {
            CRKListDTO *row = CRKSavedList(store, uuid, title, appearance);
            CRKExpect(!parentGroupUUID || [row.parentGroupUUID isEqual:parentGroupUUID], @"list group");
            return row;
        });
    });
}

- (BOOL)setListPinned:(BOOL)pinned
             listUUID:(NSString *)listUUID
                error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
               id save = CRKSaveRequest(store);
               CRKSend(CRKUpdate(save, @"updateList:", CRKFetch(store, @"List", listUUID)), @"setIsPinned:", "vB",
                       @[ @(pinned) ]);
               return CRKCommitVerified(self, save, listUUID, ^id(id store) {
                   CRKExpect([CRKSend(CRKFetch(store, @"List", listUUID), @"isPinned", "B", @[]) boolValue] == pinned, @"list pin");
                   return @YES;
               });
           }) != nil;
}

- (nullable CRKGroupDTO *)createGroupNamed:(NSString *)title
                             inAccountUUID:(nullable NSString *)accountUUID
                                 listUUIDs:(nullable NSArray<NSString *> *)initialListUUIDs
                                     error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        id account = CRKAccount(store, accountUUID), save = CRKSaveRequest(store);
        id owner = CRKUpdate(save, @"updateAccount:", account);
        id group = CRKSend(save, @"addGroupWithName:toAccountGroupContextChangeItem:", "@@@",
                           @[ title, CRKGet(owner, @"groupContext") ]);
        for (NSString *uuid in initialListUUIDs) {
            id list = CRKFetch(store, @"List", uuid);
            CRKCheckAccount(list, account);
            CRKSetObject(CRKGet(group, @"sublistContext"),
                         @"addListChangeItem:", CRKUpdate(save, @"updateList:", list));
        }
        NSString *uuid = CRKUUID(group);
        return CRKCommitVerified(self, save, uuid, ^id(id store) {
            return CRKSavedGroup(store, uuid, title, initialListUUIDs);
        });
    });
}

- (CRKGroupDTO *)updateGroupMetadata:(NSString *)groupUUID
                               title:(NSString *)title
                             ordered:(NSArray<NSString *> *)orderedListUUIDs
                               error:(NSError **)error {
    return CRKOperation(self, error, ^id(id store) {
        id group = CRKGroup(store, groupUUID), save = CRKSaveRequest(store);
        id groupChange = CRKUpdate(save, @"updateList:", group);
        if (title)
            CRKSetObject(groupChange, @"setName:", title);
        if (orderedListUUIDs) {
            NSArray *old = CRKIDs(CRKQuery(CRKGet(group, @"sublistContext"), @"fetchListsWithError:"));
            if (old.count != orderedListUUIDs.count ||
                ![[NSSet setWithArray:old] isEqual:[NSSet setWithArray:orderedListUUIDs]])
                CRKAbort(CRKErrorPreconditionFailed, @"Include exactly the existing child lists.");
            id ctx = CRKGet(groupChange, @"sublistContext"), previous = nil;
            for (NSString *uuid in orderedListUUIDs) {
                id change = CRKUpdate(save, @"updateList:", CRKFetch(store, @"List", uuid));
                if (previous)
                    CRKSend(ctx, @"insertListChangeItem:afterListChangeItem:", "v@@", @[ change, previous ]);
                previous = change;
            }
        }
        return CRKCommitVerified(self, save, groupUUID, ^id(id store) {
            return CRKSavedGroup(store, groupUUID, title, orderedListUUIDs);
        });
    });
}

- (nullable NSArray<CRKGroupDTO *> *)reorderGroupUUID:(NSString *)groupUUID
                                        inAccountUUID:(nullable NSString *)accountUUID
                                      beforeGroupUUID:(nullable NSString *)beforeUUID
                                       afterGroupUUID:(nullable NSString *)afterUUID
                                            moveFirst:(BOOL)moveFirst
                                             moveLast:(BOOL)moveLast
                                                error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        id group = CRKGroup(store, groupUUID), account = CRKGet(group, @"account");
        if (accountUUID)
            CRKCheckAccount(group, CRKAccount(store, accountUUID));
        NSString *owner = CRKUUID(account);
        NSArray *ids = [CRKGroupRows(store, owner) valueForKey:@"uuid"];
        NSArray *order = CRKOrder(ids, groupUUID, beforeUUID, afterUUID, moveFirst, moveLast);
        if ([order isEqual:ids])
            return CRKGroupRows(store, owner);
        NSUInteger pos = [order indexOfObject:groupUUID];
        id save = CRKSaveRequest(store), ctx = CRKUpdate(save, @"updateAccount:", account);
        id change = CRKUpdate(save, @"updateList:", group);
        id anchor = CRKUpdate(save, @"updateList:", CRKGroup(store, order[pos ? pos - 1 : 1]));
        CRKSend(ctx, pos ? @"insertListChangeItem:afterListChangeItem:" : @"insertListChangeItem:beforeListChangeItem:",
                "v@@", @[ change, anchor ]);
        return CRKCommitVerified(self, save, groupUUID, ^id(id store) {
            NSArray *rows = CRKGroupRows(store, owner);
            CRKExpect([[rows valueForKey:@"uuid"] isEqual:order], @"group order");
            return rows;
        });
    });
}

- (BOOL)deleteGroupUUID:(NSString *)groupUUID
   deleteContainedLists:(BOOL)deleteContainedLists
                  error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
               id group = CRKGroup(store, groupUUID), account = CRKGet(group, @"account");
               id save = CRKSaveRequest(store), owner = CRKUpdate(save, @"updateAccount:", account);
               NSArray *children = CRKQuery(CRKGet(group, @"sublistContext"), @"fetchListsWithError:");
               NSArray *ids = CRKIDs(children);
               NSString *accountUUID = CRKUUID(account);
               for (id child in children) {
                   id change = CRKUpdate(save, @"updateList:", child);
                   if (deleteContainedLists)
                       CRKSend(change, @"removeFromParent", "v", @[]);
                   else
                       CRKSetObject(owner, @"addListChangeItem:", change);
               }
               CRKSend(CRKUpdate(save, @"updateList:", group), @"removeFromParent", "v", @[]);
               return CRKCommitVerified(self, save, groupUUID, ^id(id store) {
                   id fresh = CRKAccount(store, accountUUID);
                   NSArray *remaining = CRKIDs(CRKQuery(fresh, @"fetchListsAndSublistsWithError:"));
                   CRKExpect(![remaining containsObject:groupUUID], @"deleted group");
                   for (NSString *uuid in ids) {
                       CRKExpect([remaining containsObject:uuid] != deleteContainedLists,
                                 @"child list after group removal");
                       if (!deleteContainedLists)
                           CRKExpect(!CRKSavedList(store, uuid, nil, nil).parentGroupUUID, @"ungrouped child");
                   }
                   return @YES;
               });
           }) != nil;
}

- (nullable CRKSmartListDTO *)createSmartListNamed:(NSString *)title
                                     inAccountUUID:(nullable NSString *)accountUUID
                                        filterData:(NSData *)filterData
                                        appearance:(nullable CRKListAppearanceSpec *)appearance
                                             error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        id account = CRKAccount(store, accountUUID), save = CRKSaveRequest(store);
        id owner = CRKUpdate(save, @"updateAccount:", account);
        id change = CRKSend(save, @"addCustomSmartListWithName:toAccountChangeItem:smartListObjectID:", "@@@@",
                            @[ title, owner, NSNull.null ]);
        CRKSetObject(change, @"setParentOwnerID:", CRKGet(account, @"remObjectID"));
        CRKSetObject(owner, @"addSmartListChangeItem:", change);
        CRKSetObject(CRKGet(change, @"customContext"), @"setName:", title);
        CRKSend(change, @"setMinimumSupportedVersion:", "vq", @[ @20220430 ]);
        CRKSend(change, @"setEffectiveMinimumSupportedVersion:", "vq", @[ @20220430 ]);
        CRKSetObject(change, @"setSmartListType:", @"com.apple.reminders.smartlist.custom");
        CRKSetObject(change, @"setFilterData:", filterData);
        CRKAppearance(change, appearance);
        NSString *uuid = CRKUUID(change);
        return CRKCommitVerified(self, save, uuid, ^id(id store) {
            return CRKSavedSmart(store, uuid, title, filterData, appearance);
        });
    });
}

- (nullable CRKSmartListDTO *)updateSmartListUUID:(NSString *)smartListUUID
                                            title:(nullable NSString *)title
                                       filterData:(nullable NSData *)filterData
                                       appearance:(nullable CRKListAppearanceSpec *)appearance
                                            error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        id item = CRKFetch(store, @"SmartList", smartListUUID);
        NSData *expected = filterData ?: [CRKGet(CRKGet(item, @"storage"), @"filterData") copy];
        id save = CRKSaveRequest(store), change = CRKUpdate(save, @"updateSmartList:", item);
        if (title) {
            CRKSetObject(change, @"setName:", title);
            if ([change respondsToSelector:NSSelectorFromString(@"customContext")])
                CRKSetObject(CRKGet(change, @"customContext"), @"setName:", title);
        }
        if (filterData)
            CRKSetObject(change, @"setFilterData:", filterData);
        CRKAppearance(change, appearance);
        return CRKCommitVerified(self, save, smartListUUID, ^id(id store) {
            return CRKSavedSmart(store, smartListUUID, title, expected, appearance);
        });
    });
}

- (BOOL)deleteSmartListUUID:(NSString *)smartListUUID
                      error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
               id item = CRKFetch(store, @"SmartList", smartListUUID), save = CRKSaveRequest(store);
               id owner = CRKUpdate(save, @"updateAccount:", CRKGet(item, @"account"));
               CRKSetObject(CRKUpdate(save, @"updateSmartList:", item),
                            @"removeFromParentWithAccountChangeItem:", owner);
               return CRKCommitVerified(self, save, smartListUUID, ^id(id store) {
                   CRKExpect(!CRKMatchingRow(CRKSmartLists(store), smartListUUID), @"deleted Smart List");
                   return @YES;
               });
           }) != nil;
}

- (BOOL)setSmartListPinned:(BOOL)pinned
             smartListUUID:(NSString *)smartListUUID
                     error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
               id item = CRKFetch(store, @"SmartList", smartListUUID), save = CRKSaveRequest(store);
               NSData *original = [CRKGet(CRKGet(item, @"storage"), @"filterData") copy];
               CRKSend(CRKUpdate(save, @"updateSmartList:", item), @"setIsPinned:", "vB", @[ @(pinned) ]);
               return CRKCommitVerified(self, save, smartListUUID, ^id(id store) {
                   CRKExpect(CRKSavedSmart(store, smartListUUID, nil, original, nil).isPinned == pinned,
                             @"Smart List pin");
                   return @YES;
               });
           }) != nil;
}

- (nullable CRKTemplateDTO *)createTemplateNamed:(NSString *)title
                                    fromListUUID:(NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        id list = CRKFetch(store, @"List", listUUID), save = CRKSaveRequest(store);
        id owner = CRKUpdate(save, @"updateAccount:", CRKGet(list, @"account"));
        id config = CRKInit(@"REMTemplateConfiguration", @"initWithSourceListID:shouldSaveCompleted:", "@@B",
                            @[CRKGet(list, @"remObjectID"), @NO]);
        id change =
            CRKSend(save, @"addTemplateWithName:configuration:toAccountChangeItem:", "@@@@", @[ title, config, owner ]);
        NSString *uuid = CRKUUID(change);
        return CRKCommitVerified(self, save, uuid, ^id(id store) {
            CRKTemplateDTO *saved = CRKTemplateRecord(CRKFetch(store, @"Template", uuid));
            CRKExpect([saved.title isEqual:title], @"new template");
            return saved;
        });
    });
}

- (nullable CRKListDTO *)applyTemplateUUID:(NSString *)templateUUID
                            toNewListNamed:(NSString *)listTitle
                             inAccountUUID:(nullable NSString *)accountUUID
                                     error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        id item = CRKFetch(store, @"Template", templateUUID), save = CRKSaveRequest(store);
        id account =
            CRKAccount(store, accountUUID ?: CRKUUIDString(CRKGet(CRKGet(item, @"storage"), @"accountID")));
        id owner = CRKUpdate(save, @"updateAccount:", account);
        id list = CRKSend(save, @"addListUsingTemplate:toAccountChangeItem:", "@@@", @[ item, owner ]);
        CRKSetObject(list, @"setName:", listTitle);
        NSString *uuid = CRKUUID(list);
        return CRKCommitVerified(self, save, uuid, ^id(id store) {
            return CRKSavedList(store, uuid, listTitle, nil);
        });
    });
}

- (BOOL)deleteTemplateUUID:(NSString *)templateUUID
                     error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
               id save = CRKSaveRequest(store);
               CRKSend(CRKUpdate(save, @"updateTemplate:", CRKFetch(store, @"Template", templateUUID)),
                       @"removeFromParentAccount", "v", @[]);
               return CRKCommitVerified(self, save, templateUUID, ^id(id store) {
                   CRKExpect(!CRKMatchingRow(CRKTemplates(store), templateUUID), @"deleted template");
                   return @YES;
               });
           }) != nil;
}

- (nullable CRKReminderDTO *)restoreDeletedReminderUUID:(NSString *)reminderUUID
                                             toListUUID:(NSString *)destinationListUUID
                                                  error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, error, ^id(id store) {
        id list = CRKFetch(store, @"List", destinationListUUID), account = CRKGet(list, @"account");
        NSError *readError = nil;
        // This also loads the Recently Deleted invocation framework and checks its selectors.
        if (![self fetchDeletedRemindersWithError:&readError]) CRKThrow(readError);
        NSArray *rows = CRKDeletedRows(store, account, &readError);
        if (!rows) CRKThrow(readError);
        NSDictionary *root = nil;
        for (NSDictionary *row in rows)
            if ([CRKDeletedUUID(row[@"objectID"]) isEqual:reminderUUID])
                root = row;
        if (!root)
            CRKAbort(CRKErrorObjectNotFound, @"Deleted Reminder not found in the destination account.");
        id save = CRKSaveRequest(store), listID = CRKGet(list, @"remObjectID");
        id change = CRKUpdate(save, @"updateList:", list);
        CRKSetObject(change, @"undeleteRemindersWithoutUndoWithIDs:", @[ CRKID(@"Reminder", reminderUUID) ]);
        NSMutableArray *children = [NSMutableArray arrayWithArray:root[@"subtasks"] ?: @[]];
        NSMutableArray *ids = [NSMutableArray array];
        while (children.count) {
            NSDictionary *row = children.lastObject;
            [children removeLastObject];
            NSString *uuid = CRKDeletedUUID(row[@"objectID"]);
            id child = CRKSend(store, @"fetchReminderIncludingMarkedForDeleteWithObjectID:error:", "@@^",
                               @[ CRKID(@"Reminder", uuid) ]);
            CRKSetObject(CRKUpdate(save, @"updateReminder:", child), @"setListID:", listID);
            [ids addObject:uuid];
            [children addObjectsFromArray:row[@"subtasks"] ?: @[]];
        }
        return CRKCommitVerified(self, save, reminderUUID, ^id(id store) {
            for (NSString *uuid in ids)
                CRKReminderRecord(store, uuid, destinationListUUID);
            return CRKReminderRecord(store, reminderUUID, destinationListUUID);
        });
    });
}

@end


#if DEBUG
@interface CRKTestAlarm : NSObject
@property (nonatomic, strong) id trigger;
@end

@implementation CRKTestAlarm
@end

@interface CRKTestAlarmChange : NSObject
@property (nonatomic, strong) NSMutableArray<CRKTestAlarm *> *alarms;
@end

@implementation CRKTestAlarmChange
- (id)storage { return self; }
- (void)removeAlarm:(id)alarm { [self.alarms removeObject:alarm]; }
- (void)removeAllAlarms { [self.alarms removeAllObjects]; }
- (id)addAlarmWithTrigger:(id)trigger {
    CRKTestAlarm *alarm = [CRKTestAlarm new];
    alarm.trigger = trigger;
    [self.alarms addObject:alarm];
    return alarm;
}
@end

@implementation CRKReminderBridge (CRKMutationTestHooks)
+ (NSArray *)testMutatedAlarms:(NSArray *)alarms mutation:(CRKReminderMutationSpec *)mutation error:(NSError **)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        if (![self probeRuntimeHealth].frameworkLoaded)
            return CRKFail(inner, CRKErrorFrameworkLoadFailed, @"Could not load ReminderKit.framework.");
        CRKTestAlarmChange *change = [CRKTestAlarmChange new];
        change.alarms = [NSMutableArray array];
        for (NSDictionary *alarm in alarms)
            [change addAlarmWithTrigger:CRKAlarmTrigger(alarm)];
        CRKMutateAlarms(change, mutation);
        NSMutableArray *records = [NSMutableArray array];
        for (CRKTestAlarm *alarm in change.alarms)
            [records addObject:CRKAlarmRecord(alarm.trigger)];
        return records;
    });
}

+ (BOOL)testSaveRequest:(id)save error:(NSError **)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        CRKSaveSynchronously(save);
        return @YES;
    }) != nil;
}
@end
#endif
