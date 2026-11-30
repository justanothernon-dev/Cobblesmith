// Sources/CReminderKit/REMPrivateOperations.m
// Adapted from apple-pim, reminderkit-cli, and remctl (MIT License).
// Copyright (c) 2025 Omar Shahine; Copyright (c) 2026 John Matthew Tennant; Copyright (c) 2026 RemCTL contributors.

#import "CReminderKitBridge.h"
#import "REMPrivateDeclarations.h"
#include <dlfcn.h>

// These helpers run inside their public entry point's exception firewall.
static NSString *CRKUUIDString(id raw) {
    if (!raw || raw == NSNull.null) { return nil; }
    if ([raw isKindOfClass:NSString.class]) {
        return [CRKReminderBridge normalizeBareUUID:raw] ?: [(NSString *)raw uppercaseString];
    }
    if ([raw isKindOfClass:NSUUID.class]) { return [(NSUUID *)raw UUIDString]; }
    if ([raw respondsToSelector:@selector(uuid)]) {
        id inner = [raw uuid];
        if ([inner isKindOfClass:NSUUID.class]) { return [(NSUUID *)inner UUIDString]; }
        if ([inner isKindOfClass:NSString.class]) {
            return [CRKReminderBridge normalizeBareUUID:inner] ?: [(NSString *)inner uppercaseString];
        }
    }
    if ([raw respondsToSelector:@selector(remObjectID)]) {
        return CRKUUIDString([raw remObjectID]);
    }
    return nil;
}

static REMObjectID *CRKListID(NSString *raw, CRKErrorOut error) {
    NSString *uuid = [CRKReminderBridge normalizeBareUUID:raw];
    if (!uuid) { return CRKFail(error, CRKErrorPreconditionFailed, @"Expected a valid list UUID."); }
    NSURL *url = [NSURL URLWithString:[@"x-apple-reminderkit://REMCDList/" stringByAppendingString:uuid]];
    return [NSClassFromString(@"REMObjectID") objectIDWithURL:url];
}

static id CRKFetchList(id store, REMObjectID *listID, CRKErrorOut error) {
    id list = [store fetchListWithObjectID:listID error:error];
    if (!list && !*error) { return CRKFail(error, CRKErrorObjectNotFound, @"Reminder list not found."); }
    return *error ? nil : list;
}

static CRKSectionDTO *CRKSectionRecord(id section, NSString *listUUID, CRKErrorOut error) {
    NSString *uuid = [[[section remObjectID] uuid] UUIDString];
    id storage = [section storage];
    NSString *displayName = [storage displayName];
    if (!uuid || !displayName) {
        return CRKFail(error, CRKErrorVerificationMismatch, @"ReminderKit returned an incomplete section.");
    }
    return [[CRKSectionDTO alloc] initWithUUID:uuid displayName:displayName listUUID:listUUID
                                  creationDate:[storage creationDate]];
}

static NSArray *CRKSectionRecords(id store, REMObjectID *listID, CRKErrorOut error) {
    NSArray *sections = [store fetchListSectionsWithListObjectID:listID error:error];
    if (!sections || *error) { return nil; }
    NSMutableArray *records = [NSMutableArray arrayWithCapacity:sections.count];
    NSString *listUUID = [[listID uuid] UUIDString];
    for (id section in sections) {
        CRKSectionDTO *record = CRKSectionRecord(section, listUUID, error);
        if (!record) { return nil; }
        [records addObject:record];
    }
    return [records copy];
}

static CRKListDTO *CRKListRecord(id store, id list, id account, CRKErrorOut error) {
    REMObjectID *listID = [list remObjectID];
    NSString *uuid = [[listID uuid] UUIDString];
    NSString *accountUUID = [[[account remObjectID] uuid] UUIDString];
    NSString *accountName = [[account storage] name];
    id storage = [list storage];
    NSString *title = [storage name];
    if (!uuid || !accountUUID || !accountName || !title) {
        return CRKFail(error, CRKErrorVerificationMismatch, @"ReminderKit returned an incomplete list.");
    }
    NSArray *sections = CRKSectionRecords(store, listID, error);
    if (!sections) { return nil; }
    return [[CRKListDTO alloc] initWithUUID:uuid externalIdentifier:[storage externalIdentifier] title:title
                              accountUUID:accountUUID accountName:accountName
                          parentGroupUUID:CRKUUIDString([storage parentListID])
                        colorSymbolicName:[[storage color] ckSymbolicColorName] badgeEmblem:[storage badgeEmblem]
                                 isPinned:[list isPinned] isShared:[list isShared] isSharedToMe:[list isSharedToMe]
             supportsMoveAcrossSharedLists:[[account capabilities] supportsMoveAcrossSharedLists] sections:sections];
}

typedef NS_ENUM(NSUInteger, CRKSectionOperation) {
    CRKSectionCreate, CRKSectionRename, CRKSectionDelete
};

static id CRKFindSection(NSArray *sections, NSString *uuid) {
    for (id section in sections) {
        if ([[[[section remObjectID] uuid] UUIDString] isEqual:uuid]) { return section; }
    }
    return nil;
}

static id CRKCommitVerified(id save, NSString *uuid, id (^readback)(void));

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
        if (![bridge preflightCapabilities:CRKCapabilityCoreStoreReads | CRKCapabilitySections error:error]) { return nil; }
        id store = [[NSClassFromString(@"REMStore") alloc] init] ?: bridge.remStore;
        REMObjectID *listID = CRKListID(rawList, error);
        if (!listID) { return nil; }
        id list = CRKFetchList(store, listID, error);
        if (!list) { return nil; }
        id save = [[NSClassFromString(@"REMSaveRequest") alloc] initWithStore:store];
        if (!save) { return nil; }
        if (operation == CRKSectionCreate) {
            id context = [[save updateList:list] sectionsContextChangeItem];
            if (!context) { return nil; }
            id change = [save addListSectionWithDisplayName:name toListSectionContextChangeItem:context];
            uuid = [[[[change storage] remObjectID] uuid] UUIDString];
            if (!uuid) { return CRKFail(error, CRKErrorSaveFailed, @"No identifier for new section."); }
        } else {
            // Resolve within this list so a UUID from another list can never be mutated.
            NSArray *sections = [store fetchListSectionsWithListObjectID:listID error:error];
            if (!sections || *error) { return nil; }
            id section = CRKFindSection(sections, uuid);
            if (!section) { return CRKFail(error, CRKErrorObjectNotFound, @"Section not found in this list."); }
            id change = [save updateListSection:section];
            if (!change) { return nil; }
            if (operation == CRKSectionRename) {
                if (!CRKVerifyForwardedSetter(change, @selector(setDisplayName:), error)) { return nil; }
                [change setDisplayName:name];
            } else {
                [change removeFromList];
            }
        }
        @try {
            return CRKCommitVerified(save, uuid, ^id {
                NSError *readError = nil;
                NSArray *sections = [store fetchListSectionsWithListObjectID:listID error:&readError];
                if (!sections || readError) return nil;
                id saved = CRKFindSection(sections, uuid);
                if (operation == CRKSectionDelete) return saved ? nil : @YES;
                if (!saved || ![[[saved storage] displayName] isEqual:name]) return nil;
                return CRKSectionRecord(saved, [[listID uuid] UUIDString], &readError);
            });
        } @catch (NSException *exception) {
            NSError *cause = exception.userInfo[NSUnderlyingErrorKey];
            if (!cause) @throw;
            *error = cause;
            return nil;
        }
    });
}

// Recently Deleted binary property-list protocol adapted from remctl (MIT).
@interface NSObject (CRKRecentlyDeletedSelectors)
- (BOOL)supportsRecentlyDeletedList;
- (NSString *)entityName;
- (id)initWithFetchResultTokenToDiffAgainst:(id)token;
- (id)resultFromPerformingSwiftInvocation:(id)invocation parametersData:(NSData *)data
                                storages:(id)storages error:(NSError **)error;
- (NSData *)resultData;
- (id)fetchReminderIncludingMarkedForDeleteWithObjectID:(id)objectID error:(NSError **)error;
- (id)fetchListIncludingMarkedForDeleteWithObjectID:(id)objectID error:(NSError **)error;
- (NSString *)titleAsString;
- (REMObjectID *)listID;
@end

static id CRKDeletedValue(id object, NSString *key, Class type) {
    id value = [object isKindOfClass:NSDictionary.class] ? object[key] : nil;
    return [value isKindOfClass:type] ? value : nil;
}

static NSString *CRKDeletedUUID(id objectID) {
    NSString *uuid = CRKDeletedValue(objectID, @"uuid", NSString.class);
    return uuid ? [CRKReminderBridge normalizeBareUUID:uuid] : nil;
}

static NSArray *CRKDeletedRows(id store, id account, CRKErrorOut error) {
    REMObjectID *accountID = [account remObjectID];
    NSString *uuid = [[accountID uuid] UUIDString];
    NSString *entity = [accountID entityName];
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
    id invocation = [[NSClassFromString(@"REMRemindersListDataView_RecentlyDeletedInvocation") alloc]
                     initWithFetchResultTokenToDiffAgainst:nil];
    if (!invocation) {
        return CRKFail(error, CRKErrorSelectorUnavailable, @"Could not initialize the Recently Deleted query.");
    }
    id result = [store resultFromPerformingSwiftInvocation:invocation parametersData:data storages:nil error:error];
    if (*error) { return nil; }
    if (!result) {
        return CRKFail(error, CRKErrorVerificationMismatch, @"Recently Deleted returned no result.");
    }
    NSMethodSignature *resultSig = [result methodSignatureForSelector:@selector(resultData)];
    if (!resultSig || resultSig.numberOfArguments != 2 || resultSig.methodReturnType[0] != '@') {
        return CRKFail(error, CRKErrorSignatureMismatch, @"Unexpected signature for resultData on Recently Deleted result.");
    }
    NSData *payload = [result resultData];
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
    id objectID = [NSClassFromString(@"REMObjectID") objectIDWithURL:url];
    id reminder = [store fetchReminderIncludingMarkedForDeleteWithObjectID:objectID error:error];
    if (*error) { return nil; }
    if (!reminder) {
        return CRKFail(error, CRKErrorObjectNotFound, @"Recently Deleted changed while reading. Retry the command.");
    }
    NSString *title = [reminder titleAsString];
    id listID = [[reminder storage] listID];
    NSString *listUUID = CRKUUIDString(listID);
    NSString *listName = listUUID ? listNames[listUUID] : nil;
    if (listUUID && !listName) {
        id listObjID = [listID respondsToSelector:@selector(uuid)]
            ? listID
            : [NSClassFromString(@"REMObjectID")
                objectIDWithURL:[NSURL URLWithString:[@"x-apple-reminderkit://REMCDList/" stringByAppendingString:listUUID]]];
        // A failed source-list read leaves the name unknown, never an empty title that list exclusions would allow.
        id list = [store fetchListIncludingMarkedForDeleteWithObjectID:listObjID error:error];
        if (*error) { return nil; }
        listName = [[list storage] name];
        if (listName) { listNames[listUUID] = listName; }
    }
    NSString *parentUUID = CRKDeletedUUID(CRKDeletedValue(row, @"parentReminderID", NSDictionary.class));
    NSArray *children = CRKDeletedValue(row, @"subtasks", NSArray.class);
    return [[CRKDeletedReminderDTO alloc] initWithUUID:uuid title:title ?: @""
                                             listUUID:listUUID listTitle:listName.length ? listName : nil
                                          accountUUID:[[[account remObjectID] uuid] UUIDString]
                                          accountName:[[account storage] name] parentReminderUUID:parentUUID
                                         subtaskCount:children.count
                                         deletionDate:CRKDeletedValue(row, @"deletionDate", NSDate.class)];
}

static BOOL CRKVerifyDeletedSelectors(CRKErrorOut error) {
    static const struct {
        __unsafe_unretained NSString *className;
        __unsafe_unretained NSString *selector;
        const char *result;
        const char *arguments;
        BOOL classMethod;
    } checks[] = {
        {@"REMRemindersListDataView_RecentlyDeletedInvocation", @"initWithFetchResultTokenToDiffAgainst:", "@", "@", NO},
        {@"REMObjectID", @"entityName", "@", "", NO},
        {@"REMObjectID", @"uuid", "@", "", NO},
        {@"REMObjectID", @"objectIDWithURL:", "@", "@", YES},
        {@"REMStore", @"fetchAccountsWithError:", "@", "^", NO},
        {@"REMAccount", @"remObjectID", "@", "", NO},
        {@"REMAccount", @"capabilities", "@", "", NO},
        {@"REMAccountCapabilities", @"supportsRecentlyDeletedList", @encode(BOOL), "", NO},
        {@"REMAccount", @"storage", "@", "", NO},
        {@"REMAccountStorage", @"name", "@", "", NO},
        {@"REMList", @"storage", "@", "", NO},
        {@"REMListStorage", @"name", "@", "", NO},
        {@"REMStore", @"fetchReminderIncludingMarkedForDeleteWithObjectID:error:", "@", "@^", NO},
        {@"REMStore", @"fetchListIncludingMarkedForDeleteWithObjectID:error:", "@", "@^", NO},
        {@"REMReminder", @"titleAsString", "@", "", NO},
        {@"REMReminder", @"storage", "@", "", NO},
        {@"REMReminderStorage", @"listID", "@", "", NO},
    };
    for (size_t i = 0; i < sizeof(checks) / sizeof(*checks); i++) {
        if (!CRKVerifySignature(checks[i].className, checks[i].selector, checks[i].classMethod,
                                @(checks[i].result), 2 + strlen(checks[i].arguments),
                                checks[i].arguments, error)) {
            return NO;
        }
    }
    return YES;
}

// Each private invocation checks the actual receiver, including forwarded change-item methods.
// The local exception unwinds an unsaved request. The public firewall translates framework exceptions.
@interface CRKOperationFailure : NSException
@end
@implementation CRKOperationFailure
@end

static void CRKAbort(CRKErrorCode code, NSString *message) __attribute__((noreturn));
static void CRKAbort(CRKErrorCode code, NSString *message) {
    @throw [CRKOperationFailure exceptionWithName:@"ReminderKitOperationFailure"
                                           reason:message
                                         userInfo:@{NSUnderlyingErrorKey : CRKMakeError(code, message)}];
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

static Class CRKConstructor(NSString *name, NSString *selector, const char *types) {
    Class cls = NSClassFromString(name);
    CRKSignature(cls, selector, types, YES);
    return cls;
}

static id CRKSend(id receiver, NSString *name, const char *types, NSArray *args) {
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
    if (error)
        CRKAbort(CRKErrorSaveFailed, error.localizedDescription);
    switch (types[0]) {
    case 'v':
        return @YES;
    case '@': {
        __unsafe_unretained id value = nil;
        [inv getReturnValue:&value];
        return value;
    }
    case 'B': {
        BOOL value;
        [inv getReturnValue:&value];
        return @(value);
    }
    case 'q': {
        NSInteger value;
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

static id CRKGet(id object, NSString *key) { return CRKSend(object, key, "@", @[]); }
static id CRKUpdate(id save, NSString *method, id object) { return CRKSend(save, method, "@@", @[ object ]); }
static id CRKQuery(id object, NSString *method) {
    id result = CRKSend(object, method, "@^", @[]);
    if (!result) CRKAbort(CRKErrorVerificationMismatch, [@"No result from " stringByAppendingString:method]);
    return result;
}
static NSString *CRKUUID(id object) { return CRKUUIDString(object); }
static id CRKID(NSString *entity, NSString *raw) {
    NSString *uuid = [CRKReminderBridge normalizeBareUUID:raw];
    if (!uuid)
        CRKAbort(CRKErrorPreconditionFailed, @"Expected a valid UUID.");
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"x-apple-reminderkit://REMCD%@/%@", entity, uuid]];
    return [NSClassFromString(@"REMObjectID") objectIDWithURL:url];
}
static id CRKFetch(id store, NSString *entity, NSString *uuid) {
    NSString *type = [entity isEqual:@"SmartList"] ? @"CustomSmartList" : entity;
    NSString *method = [NSString stringWithFormat:@"fetch%@WithObjectID:error:", type];
    id row = CRKSend(store, method, "@@^", @[ CRKID(entity, uuid) ]);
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
            if ([CRKUUID(account) isEqual:target] ||
                [[[account storage] name] caseInsensitiveCompare:target] == NSOrderedSame) {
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
    id save = [[NSClassFromString(@"REMSaveRequest") alloc] initWithStore:store];
    if (!save)
        CRKAbort(CRKErrorSaveFailed, @"Could not initialize the save request.");
    return save;
}
static void CRKSave(id save) {
    NSError *error = nil;
    if (![save saveSynchronouslyWithError:&error])
        CRKAbort(CRKErrorSaveFailed, error.localizedDescription ?: @"Save failed.");
}

static id CRKCommitVerified(id save, NSString *uuid, id (^readback)(void)) {
    CRKExpect(uuid.length > 0, @"pending object identifier");
    BOOL acknowledged = NO;
    @try {
        CRKSave(save);
        acknowledged = YES;
        id saved = readback();
        CRKExpect(saved != nil, @"saved object");
        return saved;
    } @catch (NSException *exception) {
        NSError *cause = exception.userInfo[NSUnderlyingErrorKey];
        CRKErrorCode code = cause ? (CRKErrorCode)cause.code : CRKErrorObjCException;
        NSString *message = cause.localizedDescription ?: exception.reason ?: @"ReminderKit write could not be verified.";
        NSError *error = [NSError errorWithDomain:CRKErrorDomain
                                             code:code
                                         userInfo:@{
                                             NSLocalizedDescriptionKey : message,
                                             @"CRKMutationID" : uuid,
                                             @"CRKSaveAcknowledged" : @(acknowledged)
                                         }];
        @throw [CRKOperationFailure exceptionWithName:@"ReminderKitUncertainWrite"
                                               reason:message
                                             userInfo:@{NSUnderlyingErrorKey : error}];
    }
}

static id CRKFreshStore(id fallback) {
    Class cls = NSClassFromString(@"REMStore");
    return (cls ? [[cls alloc] init] : nil) ?: fallback;
}

static id CRKOperation(CRKReminderBridge *bridge, CRKCapabilityMask caps, NSError **outError, id (^work)(id store)) {
    return CRKExecuteWithExceptionFirewall(outError, ^id(CRKErrorOut error) {
        if (![bridge preflightCapabilities:caps | CRKCapabilityCoreStoreReads error:error])
            return nil;
        @try {
            return work(CRKFreshStore(bridge.remStore));
        } @catch (CRKOperationFailure *failure) {
            *error = failure.userInfo[NSUnderlyingErrorKey];
            return nil;
        }
    });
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
    id context = [item respondsToSelector:NSSelectorFromString(@"subtaskContext")]
                     ? CRKGet(item, @"subtaskContext")
                     : nil;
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
        if (parent || !CRKGet([item storage], @"parentReminderID"))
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
@interface CRKReminderSnapshot : CRKReminderDTO
@property(nonatomic, copy, readwrite) NSArray<NSDictionary<NSString *, id> *> *subtaskRecords;
@property(nonatomic, copy, readwrite) NSArray<NSDictionary<NSString *, id> *> *imageRecords;
@property(nonatomic, copy, readwrite) NSArray<NSDictionary<NSString *, NSNumber *> *> *earlyReminderDeltas;
@property(nonatomic, copy, readwrite) NSString *sectionTitle;
@end
@implementation CRKReminderSnapshot
@synthesize subtaskRecords = _children, imageRecords = _images,
            earlyReminderDeltas = _deltas, sectionTitle = _section;
@end

// Mutation plans already carry a native UUID. A relocated or deleted target must not resolve to an alias.
static id CRKNativeReminderInList(id store, NSString *uuid, NSString *listUUID) {
    id item = CRKFetch(store, @"Reminder", uuid);
    CRKExpect([CRKUUID(item) isEqual:uuid], @"native Reminder identity");
    if (listUUID && ![CRKUUIDString([[item storage] listID]) isEqual:listUUID]) {
        CRKAbort(CRKErrorPreconditionFailed, @"Reminder is in another list.");
    }
    return item;
}

static NSArray *CRKEarlyReminderDeltas(id item, id store) {
    id storage = [item storage];
    NSString *unfetched = @"hasUnfetchedDueDateDeltaAlerts";
    if ([storage respondsToSelector:NSSelectorFromString(unfetched)] && [CRKSend(storage, unfetched, "B", @[]) boolValue]) {
        // A normal object-ID fetch can leave the alert relationship unloaded even immediately after a save.
        id objectID = [item remObjectID];
        id options = CRKGet(NSClassFromString(@"REMReminderFetchOptions"), @"fetchOptionsIncludingDueDateDeltaAlerts");
        CRKExpect(objectID && options, @"Early Reminder fetch options and identity");
        item = CRKSend(store, @"fetchReminderWithObjectID:fetchOptions:error:", "@@@^", @[objectID, options]);
        CRKExpect(item && [[item remObjectID] isEqual:objectID], @"Early Reminder readback identity");
        storage = [item storage];
        CRKExpect(![CRKSend(storage, unfetched, "B", @[]) boolValue], @"loaded Early Reminders");
    }
    id deltaContext = CRKGet(item, @"dueDateDeltaAlertContext");
    NSArray *fetchedAlerts = CRKGet(deltaContext, @"dueDateDeltaAlerts");
    if (!fetchedAlerts.count)
        fetchedAlerts = CRKGet(storage, @"fetchedDueDateDeltaAlerts");
    if (!fetchedAlerts.count) {
        id singleAlert = CRKGet(deltaContext, @"fetchedCurrentDueDateDeltaAlert");
        fetchedAlerts = singleAlert ? @[ singleAlert ] : @[];
    }
    NSMutableArray *deltas = [NSMutableArray array];
    for (id early in fetchedAlerts) {
        id delta = CRKGet(early, @"dueDateDelta");
        NSInteger unit = [CRKSend(delta, @"unit", "q", @[]) integerValue];
        NSInteger count = [CRKSend(delta, @"count", "q", @[]) integerValue];
        if (unit >= 0 && unit <= 4 && count != 0) {
            [deltas addObject:@{@"unit" : @(unit), @"count" : @(count)}];
        }
    }
    return deltas;
}

static CRKReminderDTO *CRKRecordFromNativeReminder(id store, id item) {
    id storage = [item storage];
    NSString *owner = CRKUUIDString([storage listID]);
    id view = [[CRKConstructor(@"REMListSectionsDataView", @"initWithStore:", "@@") alloc] initWithStore:store];
    NSError *sectionError = nil;
    id section = [view fetchListSectionWithReminderID:[item remObjectID] error:&sectionError];
    if (sectionError && sectionError.code != -3009)
        CRKAbort(CRKErrorVerificationMismatch, sectionError.localizedDescription);
    id attachments = CRKGet(item, @"attachmentContext");
    NSArray *links = CRKStrings(CRKGet(attachments, @"urlAttachments"), @"url");
    NSArray *tags = CRKStrings(CRKGet(CRKGet(item, @"hashtagContext"), @"hashtags"), @"name");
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
    NSError *alertError = nil;
    NSArray *deltas = [CRKReminderBridge earlyReminderDeltasForReminder:item inStore:store error:&alertError];
    if (!deltas) { CRKAbort((CRKErrorCode)alertError.code, alertError.localizedDescription); }
    NSDictionary *firstDelta = deltas.firstObject;
    NSString *token = nil;
    if (firstDelta) {
        NSArray *units = @[ @"m", @"h", @"d", @"w", @"mo" ];
        NSInteger count = [firstDelta[@"count"] integerValue];
        token = [NSString stringWithFormat:@"%@%ld%@", count > 0 ? @"+" : @"", labs(count),
                                           units[[firstDelta[@"unit"] unsignedIntegerValue]]];
    }
    NSArray *children = CRKChildren(item);
    CRKReminderSnapshot *record = [[CRKReminderSnapshot alloc]
                          initWithUUID:CRKUUID(item)
        daCalendarItemUniqueIdentifier:CRKGet(storage, @"daCalendarItemUniqueIdentifier")
                              listUUID:owner
                                 title:[item titleAsString]
                                 notes:CRKGet(storage, @"notesAsString")
                           isCompleted:[CRKSend(storage, @"isCompleted", "B", @[]) boolValue]
                        completionDate:CRKGet(storage, @"completionDate")
                              priority:[CRKSend(storage, @"priority", "Q", @[]) integerValue]
                             isFlagged:[CRKSend(storage, @"flagged", "q", @[]) boolValue]
                              isUrgent:urgent
                  earlyReminderSummary:token
                    parentReminderUUID:CRKUUIDString(CRKGet(storage, @"parentReminderID"))
                          subtaskUUIDs:CRKIDs(children)
                           sectionUUID:CRKUUID(section)
                              hashtags:tags
                        richURLStrings:links
                      messagingHandles:handles
                    assigneeShareeUUID:sharee
                       attachmentCount:[CRKGet(attachments, @"imageAttachments") count]];
    record.sectionTitle = section ? [[section storage] displayName] : nil;
    record.earlyReminderDeltas = deltas;
    NSMutableArray *summaries = [NSMutableArray array], *images = [NSMutableArray array];
    for (id child in children) {
        id info = [child storage];
        NSDateComponents *due = CRKGet(info, @"dueDateComponents");
        [summaries addObject:@{
            @"id" : CRKUUID(child),
            @"title" : [child titleAsString],
            @"notes" : CRKGet(info, @"notesAsString") ?: NSNull.null,
            @"due" : due ?: NSNull.null,
            @"priority" : CRKSend(info, @"priority", "Q", @[]),
            @"completed" : CRKSend(info, @"isCompleted", "B", @[]),
            @"flagged" : CRKSend(info, @"flagged", "q", @[]),
            @"tags" : CRKStrings(CRKGet(CRKGet(child, @"hashtagContext"), @"hashtags"), @"name")
        }];
    }
    NSArray *imageAttachments = CRKGet(attachments, @"imageAttachments");
    NSMutableOrderedSet *files = [NSMutableOrderedSet orderedSetWithArray:imageAttachments];
    for (id file in CRKGet(attachments, @"fileAttachments"))
        [files addObject:file];
    for (id image in files) {
        NSMutableDictionary *entry = [NSMutableDictionary dictionary];
        for (NSString *key in @[ @"uti", @"width", @"height", @"fileSize" ]) {
            if ([image respondsToSelector:NSSelectorFromString(key)])
                entry[key] = [image valueForKey:key];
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
            [rows addObject:[[CRKGroupDTO alloc] initWithUUID:CRKUUID(group)
                                                        title:[[group storage] name]
                                                  accountUUID:CRKUUID(account)
                                                  accountName:[[account storage] name]
                                               childListUUIDs:CRKIDs(children)]];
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
    return [[CRKSmartListDTO alloc] initWithUUID:CRKUUID(row)
                                           title:[[row storage] name]
                                     accountUUID:CRKUUID(CRKGet(row, @"account"))
                                      filterData:CRKGet([row storage], @"filterData")
                                        isPinned:[row isPinned]];
}
static CRKTemplateDTO *CRKTemplateRecord(id row) {
    id storage = [row storage], store = CRKGet(row, @"store");
    NSArray *sections = CRKSend(store, @"fetchTemplateSectionsForTemplateSectionContext:error:", "@@^",
                                @[ CRKGet(row, @"sectionContext") ]);
    id list = CRKSend(store, @"fetchListRepresentationOfTemplateWithObjectID:error:", "@@^", @[ [row remObjectID] ]);
    NSNumber *itemCount = CRKQuery(list, @"fetchRemindersCountWithError:");
    return [[CRKTemplateDTO alloc] initWithUUID:CRKUUID(row)
                                          title:[storage name]
                                    accountUUID:CRKUUIDString(CRKGet(storage, @"accountID"))
                                   sectionCount:sections.count
                                      itemCount:itemCount.integerValue];
}

static void CRKTags(id change, NSArray *names) {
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
static void CRKSectionMembership(id store, id save, id list, id item, NSString *section) {
    NSUUID *group = section ? [[NSUUID alloc] initWithUUIDString:section] : nil;
    if (group) {
        NSArray *sections = CRKSend(store, @"fetchListSectionsWithListObjectID:error:", "@@^", @[ [list remObjectID] ]);
        if (!CRKFindSection(sections, section))
            CRKAbort(CRKErrorObjectNotFound, @"Section not in this list.");
    }
    Class cls =
        CRKConstructor(@"REMMembership", @"initWithMemberIdentifier:groupIdentifier:isObsolete:modifiedOn:", "@@@B@");
    id member = [[cls alloc] initWithMemberIdentifier:[[item remObjectID] uuid]
                                      groupIdentifier:group
                                           isObsolete:NO
                                           modifiedOn:NSDate.date];
    id memberships =
        [[CRKConstructor(@"REMMemberships", @"initWithMemberships:", "@@") alloc] initWithMemberships:@[ member ]];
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
            Class cls = CRKConstructor(@"REMContactRepresentation", @"initWithPhones:emails:", "@@@");
            handles = [[cls alloc] initWithPhones:spec.messagingPhones ?: @[] emails:spec.messagingEmails ?: @[]];
        }
        CRKSetObject(change, @"setContactHandles:", handles);
    }
    if (spec.clearEarlyReminder || spec.earlyReminderToken || spec.restoreEarlyReminderDeltas.count) {
        id context = CRKGet(change, @"dueDateDeltaAlertContext");
        CRKSend(context, @"removeAllFetchedDueDateDeltaAlerts", "v", @[]);
        if (spec.restoreEarlyReminderDeltas.count) {
            Class deltaCls = CRKConstructor(@"REMDueDateDeltaInterval", @"initWithUnit:count:", "@qq");
            for (NSDictionary *entry in spec.restoreEarlyReminderDeltas) {
                NSInteger unit = [entry[@"unit"] integerValue];
                NSInteger signedCount = [entry[@"count"] integerValue];
                id delta = [[deltaCls alloc] initWithUnit:unit count:signedCount];
                CRKExpect(CRKSend(context, @"addDueDateDeltaAlertWithDueDateDelta:", "@@", @[ delta ]) != nil,
                          @"restored Early Reminder");
            }
        } else if (spec.earlyReminderToken) {
            NSArray *units = @[ @"m", @"h", @"d", @"w", @"mo" ];
            NSInteger unit =
                [units indexOfObject:[spec.earlyReminderToken
                                         stringByTrimmingCharactersInSet:NSCharacterSet.decimalDigitCharacterSet]];
            NSInteger count = spec.earlyReminderToken.integerValue;
            if (unit == NSNotFound || count < 1)
                CRKAbort(CRKErrorPreconditionFailed, @"Invalid Early Reminder.");
            id delta =
                [[CRKConstructor(@"REMDueDateDeltaInterval", @"initWithUnit:count:", "@qq") alloc] initWithUnit:unit
                                                                                                          count:-count];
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
    NSMutableOrderedSet *urls = [NSMutableOrderedSet orderedSetWithArray:old.richURLStrings];
    if (spec.clearAllRichURLs || spec.richURLsToReplaceAll) {
        CRKSend(CRKGet(change, @"attachmentContext"), @"removeURLAttachments", "v", @[]);
        [urls removeAllObjects];
    }
    for (NSString *url in
         [(spec.richURLsToReplaceAll ?: @[]) arrayByAddingObjectsFromArray:spec.richURLsToAdd ?: @[]]) {
        if ([urls containsObject:url])
            continue;
        CRKExpect(CRKSend(CRKGet(change, @"attachmentContext"), @"addURLAttachmentWithURL:", "@@",
                          @[ [NSURL URLWithString:url] ]) != nil,
                  @"link card");
        [urls addObject:url];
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
    NSMutableArray<NSString *> *added = [NSMutableArray array];
    for (NSString *tag in spec.tagsToAdd ?: @[]) {
        NSString *key = tag.lowercaseString;
        if (![seenLower containsObject:key]) {
            [seenLower addObject:key];
            [tags addObject:tag];
            [added addObject:tag];
        }
    }
    if (spec.replaceAllTags || spec.clearAllTags || spec.tagsToRemove.count) {
        CRKSend(CRKGet(change, @"hashtagContext"), @"removeAllHashtags", "v", @[]);
        CRKTags(change, tags);
    } else if (added.count) {
        CRKTags(change, added);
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
            CRKSend(child, @"setPriority:", "vQ", @[ draft[@"priority"] ]);
        CRKTags(child, draft[@"tags"]);
        if (previous)
            CRKSend(ctx, @"insertReminderChangeItem:afterReminderChangeItem:", "v@@", @[ child, previous ]);
        children[CRKUUID(child)] = draft;
        previous = child;
    }
    return children;
}

static CRKReminderDTO *CRKApply(id store, CRKReminderMutationSpec *spec) {
    id item = CRKNativeReminderInList(store, spec.reminderUUID, spec.listUUID);
    CRKReminderDTO *old = CRKRecordFromNativeReminder(store, item);
    id list = CRKFetch(store, @"List", old.listUUID);
    id save = CRKSaveRequest(store), change = CRKUpdate(save, @"updateReminder:", item);
    CRKAlerts(change, spec);
    if (spec.imagePathsToAdd.count && spec.imagePathsToAdd.count != spec.images.count) {
        CRKAbort(CRKErrorPreconditionFailed, @"Image files must be decoded and staged before saving.");
    }
    NSArray *urls = CRKAttach(change, spec, old);
    NSArray *tags = CRKMutateTags(change, spec, old);
    if (spec.clearSection || spec.targetSectionUUID)
        CRKSectionMembership(store, save, list, item, spec.targetSectionUUID);
    if (spec.promoteToTopLevel)
        CRKSend(change, @"removeFromParentReminder", "v", @[]);
    NSString *expectedParent = spec.promoteToTopLevel ? nil : old.parentReminderUUID;
    if (spec.targetParentReminderUUID) {
        id parent = CRKNativeReminderInList(store, spec.targetParentReminderUUID, old.listUUID);
        expectedParent = CRKUUID(parent);
        if (![[[[parent storage] listID] uuid] isEqual:[[list remObjectID] uuid]] ||
            CRKGet([parent storage], @"parentReminderID") || old.subtaskUUIDs.count ||
            [old.uuid isEqual:spec.targetParentReminderUUID]) {
            CRKAbort(CRKErrorPreconditionFailed, @"Invalid Subtask parent.");
        }
        CRKSetObject(CRKGet(CRKUpdate(save, @"updateReminder:", parent), @"subtaskContext"),
                     @"addReminderChangeItem:", change);
    }
    NSDictionary *children = CRKSubtasks(item, save, change, spec.subtasksToCreate);
    NSArray *order = nil;
    if (spec.beforeUUID || spec.afterUUID || spec.moveFirst || spec.moveLast) {
        id parent = expectedParent ? CRKFetch(store, @"Reminder", expectedParent) : nil;
        NSMutableArray *siblings = [CRKSiblingOrder(list, parent) mutableCopy];
        if (![siblings containsObject:old.uuid])
            [siblings addObject:old.uuid];
        order = CRKOrder(siblings, old.uuid, spec.beforeUUID, spec.afterUUID, spec.moveFirst, spec.moveLast);
        CRKPosition(store, save, list, parent, change, order, old.uuid);
    }
    if (spec.reparentToListUUID)
        CRKSetObject(CRKUpdate(save, @"updateList:", CRKFetch(store, @"List", spec.reparentToListUUID)),
                     @"addReminderChangeItem:", change);
    return CRKCommitVerified(save, old.uuid, ^id {
        CRKReminderDTO *saved = CRKReminderRecord(store, old.uuid, spec.reparentToListUUID ?: old.listUUID);
        CRKExpect(!spec.flaggedState || saved.isFlagged == spec.flaggedState.boolValue, @"flag");
        CRKExpect(!spec.urgentState || saved.isUrgent == spec.urgentState.boolValue, @"urgent alert");
        CRKExpect(!spec.earlyReminderToken || [saved.earlyReminderSummary isEqual:spec.earlyReminderToken],
                  @"Early Reminder");
        CRKExpect(!spec.restoreEarlyReminderDeltas.count ||
                      [saved.earlyReminderDeltas isEqual:spec.restoreEarlyReminderDeltas],
                  @"restored Early Reminders");
        CRKExpect(!spec.clearEarlyReminder || !saved.earlyReminderSummary, @"cleared Early Reminder");
        CRKExpect(!spec.targetParentReminderUUID || [saved.parentReminderUUID isEqual:expectedParent], @"parent");
        CRKExpect(!spec.promoteToTopLevel || !saved.parentReminderUUID, @"top-level Reminder");
        CRKExpect(!spec.targetSectionUUID || [saved.sectionUUID isEqual:spec.targetSectionUUID], @"section");
        CRKExpect(!spec.clearSection || !saved.sectionUUID, @"cleared section");
        CRKExpect(!spec.assignShareeUUID || [saved.assigneeShareeUUID isEqual:spec.assignShareeUUID], @"sharee");
        CRKExpect(!spec.clearAssignment || !saved.assigneeShareeUUID, @"cleared assignment");
        NSArray *handles = [(spec.messagingPhones ?: @[]) arrayByAddingObjectsFromArray:spec.messagingEmails ?: @[]];
        if (handles.count || spec.clearMessagingContact)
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
                CRKExpect([actual isKindOfClass:NSDateComponents.class] && actual.year == expected.year &&
                              actual.month == expected.month && actual.day == expected.day &&
                              actual.hour == expected.hour && actual.minute == expected.minute,
                          @"Subtask due date");
            }
            CRKExpect([CRKLowerSet(row[@"tags"]) isEqual:CRKLowerSet(draft[@"tags"])], @"Subtask tags");
        }
        if (order) {
            id freshList = CRKFetch(store, @"List", old.listUUID);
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
        Class cls =
            CRKConstructor(@"REMColor", @"initWithDASymbolicColorName:daHexString:ckSymbolicColorName:", "@@@@");
        CRKSetObject(change, @"setColor:",
                     [[cls alloc] initWithDASymbolicColorName:symbol daHexString:hex ckSymbolicColorName:symbol]);
    }
    if (spec.emojiBadge || spec.emblemName) {
        id context = [change respondsToSelector:NSSelectorFromString(@"appearanceContext")]
                         ? CRKGet(change, @"appearanceContext")
                         : CRKGet(change, @"customContext");
        id badge =
            spec.emojiBadge
                ? [[CRKConstructor(@"REMListBadge", @"initWithEmoji:", "@@") alloc] initWithEmoji:spec.emojiBadge]
                : [[CRKConstructor(@"REMListBadge", @"initWithEmblem:", "@@") alloc] initWithEmblem:spec.emblemName];
        CRKSetObject(context, @"setBadge:", badge);
    }
}
static void CRKCheckAppearance(id row, CRKListAppearanceSpec *spec) {
    id storage = [row storage];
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
static CRKListDTO *CRKSavedList(id store, NSString *uuid, NSString *name, CRKListAppearanceSpec *appearance) {
    id list = CRKFetch(store, @"List", uuid);
    CRKCheckAppearance(list, appearance);
    NSError *error = nil;
    CRKListDTO *row = CRKListRecord(store, list, CRKGet(list, @"account"), &error);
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
    if (![[group storage] isGroup])
        CRKAbort(CRKErrorPreconditionFailed, @"Expected a List Group.");
    return group;
}
static void CRKParent(id save, id list, id group, id account) {
    CRKCheckAccount(list, account);
    if (group)
        CRKCheckAccount(group, account);
    if ([[list storage] isGroup])
        CRKAbort(CRKErrorPreconditionFailed, @"Expected a child Reminder List.");
    id change = CRKUpdate(save, @"updateList:", list);
    CRKSetObject(change, @"setParentOwnerID:", [account remObjectID]);
    CRKSetObject(change, @"setParentSubContainerID:", [group remObjectID]);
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

// Compare independently fetched source and destination content before granting permission to remove the source.
static BOOL CRKEqual(id left, id right) { return left == right || [left isEqual:right]; }

static void CRKVerifyCopy(id original, CRKReminderDTO *source, id copy, CRKReminderDTO *destination) {
    CRKExpect(
        CRKEqual(source.title, destination.title) && CRKEqual(source.notes, destination.notes) &&
            source.isCompleted == destination.isCompleted && source.priority == destination.priority &&
            source.isFlagged == destination.isFlagged && source.isUrgent == destination.isUrgent &&
            CRKEqual(source.earlyReminderSummary, destination.earlyReminderSummary) &&
            CRKEqual([NSSet setWithArray:source.hashtags], [NSSet setWithArray:destination.hashtags]) &&
            CRKEqual([NSSet setWithArray:source.richURLStrings], [NSSet setWithArray:destination.richURLStrings]) &&
            CRKEqual([NSSet setWithArray:source.messagingHandles], [NSSet setWithArray:destination.messagingHandles]) &&
            CRKEqual(source.imageRecords, destination.imageRecords),
        @"cloned Reminder fields");
    for (NSString *key in @[ @"startDateComponents", @"dueDateComponents" ]) {
        CRKExpect(CRKEqual(CRKGet([original storage], key), CRKGet([copy storage], key)), @"cloned schedule");
    }
    CRKExpect([CRKGet([original storage], @"recurrenceRules") count] ==
                      [CRKGet([copy storage], @"recurrenceRules") count] &&
                  [CRKGet([original storage], @"alarms") count] == [CRKGet([copy storage], @"alarms") count],
              @"cloned schedule");
}

static id CRKClone(id store, NSString *uuid, NSString *sourceUUID, NSString *destinationUUID) {
    id item = CRKNativeReminderInList(store, uuid, sourceUUID);
    id destination = CRKFetch(store, @"List", destinationUUID);
    id source = CRKGet(item, @"list");
    if (![CRKUUID(source) isEqual:sourceUUID] || [sourceUUID isEqual:destinationUUID])
        CRKAbort(CRKErrorPreconditionFailed, @"Source or destination changed.");
    CRKCheckAccount(source, CRKGet(destination, @"account"));
    id save = CRKSaveRequest(store), dest = CRKUpdate(save, @"updateList:", destination);
    CRKSignature(save, @"_copyReminder:toListChangeItem:", "@@@", NO);
    id root = [save _copyReminder:item toListChangeItem:dest];
    id context = CRKGet(root, @"subtaskContext"), previous = nil;
    NSMutableDictionary *map = [NSMutableDictionary dictionary], *titles = [NSMutableDictionary dictionary];
    NSMutableArray *expectedChildOrder = [NSMutableArray array];
    for (id child in CRKChildren(item)) {
        if (CRKChildren(child).count)
            CRKAbort(CRKErrorPreconditionFailed, @"Cannot copy a tree deeper than one level.");
        CRKSignature(save, @"_copyReminder:toReminderSubtaskContextChangeItem:", "@@@", NO);
        id copy = [save _copyReminder:child toReminderSubtaskContextChangeItem:context];
        if (previous)
            CRKSend(context, @"insertReminderChangeItem:afterReminderChangeItem:", "v@@", @[ copy, previous ]);
        NSString *copyUUID = CRKUUID(copy);
        map[CRKUUID(child)] = copyUUID;
        titles[copyUUID] = [child titleAsString];
        [expectedChildOrder addObject:copyUUID];
        previous = copy;
    }
    CRKReminderDTO *original = CRKReminderRecord(store, uuid, sourceUUID);
    NSString *newId = CRKUUID(root);
    CRKExpect(newId && ![uuid isEqual:newId], @"new destination identifier");
    return CRKCommitVerified(save, newId, ^id {
        CRKReminderDTO *saved = CRKReminderRecord(store, newId, destinationUUID);
        CRKExpect([saved.title isEqual:[item titleAsString]] && !saved.parentReminderUUID &&
                      [saved.subtaskUUIDs isEqualToArray:expectedChildOrder],
                  @"cloned tree");
        CRKVerifyCopy(item, original, CRKFetch(store, @"Reminder", newId), saved);
        for (NSString *oldId in map) {
            NSString *childUUID = map[oldId];
            CRKReminderDTO *child = CRKReminderRecord(store, childUUID, destinationUUID);
            CRKVerifyCopy(CRKFetch(store, @"Reminder", oldId), CRKReminderRecord(store, oldId, sourceUUID),
                          CRKFetch(store, @"Reminder", childUUID), child);
            CRKExpect([child.parentReminderUUID isEqual:newId] && [child.title isEqual:titles[childUUID]],
                      @"cloned child");
        }
        return [[CRKCloneResultDTO alloc] initWithSourceUUID:uuid destinationUUID:newId subtaskIDMap:map];
    });
}

static void CRKIndexNativeReminder(id item, NSMutableDictionary *natives) {
    id storage = [item storage];
    NSString *listID = CRKUUIDString([storage listID]);
    NSString *alias = CRKUUIDString(CRKGet(storage, @"daCalendarItemUniqueIdentifier"));
    NSString *native = CRKUUID(item);
    if (!listID || !alias || !native) { return; }
    NSMutableDictionary *aliases = natives[listID];
    if (!aliases) { natives[listID] = aliases = [NSMutableDictionary dictionary]; }
    CRKExpect(!aliases[alias] || [aliases[alias] isEqual:native], @"unique alias within a list");
    aliases[alias] = native;
}

@implementation CRKReminderBridge (REMPrivateOperations)
+ (nullable NSString *)nativeUUIDOfSavedEventKitReminder:(id)reminder error:(NSError **)outError {
    return CRKExecuteWithExceptionFirewall(outError, ^id(CRKErrorOut error) {
        @try {
            id backing = CRKGet(reminder, @"backingObject");
            id objectID = CRKGet(backing, @"remObjectID");
            id uuid = CRKGet(objectID, @"uuid");
            CRKExpect([uuid isKindOfClass:NSUUID.class], @"saved ReminderKit object ID");
            return [uuid UUIDString];
        } @catch (CRKOperationFailure *failure) {
            *error = failure.userInfo[NSUnderlyingErrorKey];
            return nil;
        }
    });
}

+ (nullable NSArray<NSDictionary<NSString *, NSNumber *> *> *)earlyReminderDeltasForReminder:(id)item
                                                                                     inStore:(id)store
                                                                                       error:(NSError **)outError {
    return CRKExecuteWithExceptionFirewall(outError, ^id(CRKErrorOut error) {
        @try {
            return CRKEarlyReminderDeltas(item, store);
        } @catch (CRKOperationFailure *failure) {
            *error = failure.userInfo[NSUnderlyingErrorKey];
            return nil;
        }
    });
}

+ (nullable NSArray<NSString *> *)orderedIDs:(NSArray<NSString *> *)ids moving:(NSString *)target
                                     before:(nullable NSString *)before after:(nullable NSString *)after
                                      first:(BOOL)first last:(BOOL)last error:(NSError **)outError {
    return CRKExecuteWithExceptionFirewall(outError, ^id(CRKErrorOut error) {
        @try {
            return CRKOrder(ids, target, before, after, first, last);
        } @catch (CRKOperationFailure *failure) {
            *error = failure.userInfo[NSUnderlyingErrorKey];
            return nil;
        }
    });
}

- (NSArray<NSDictionary<NSString *, id> *> *)shareesInListUUID:(NSString *)listUUID error:(NSError **)error {
    return CRKOperation(self, CRKCapabilityAssignments, error, ^id(id store) {
        id list = CRKFetch(store, @"List", listUUID),
           current = CRKGet([list storage], @"currentUserShareParticipantID");
        NSMutableArray *rows = [NSMutableArray array];
        for (id person in CRKGet(CRKGet(list, @"shareeContext"), @"sharees")) {
            NSString *uuid = CRKUUID(person), *address = CRKGet(person, @"address");
            BOOL me = [CRKUUIDString(current) isEqual:uuid];
            if (!me && [CRKSend(list, @"isOwnedByMe", "B", @[]) boolValue]) {
                me = [CRKUUIDString(CRKGet([list storage], @"sharedOwnerID")) isEqual:uuid];
            }
            [rows addObject:@{@"id": uuid, @"name": CRKGet(person, @"displayName") ?: address ?: uuid,
                @"address": address ?: @"", @"currentUser": @(me), @"status": CRKSend(person, @"status", "q", @[]),
                @"accessLevel": CRKSend(person, @"accessLevel", "q", @[])}];
        }
        return rows;
    });
}

- (CRKListDTO *)updateListMetadata:(NSString *)uuid
                             group:(NSString *)group
                        clearGroup:(BOOL)clear
                        appearance:(CRKListAppearanceSpec *)appearance
                             error:(NSError **)error {
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
        id list = CRKFetch(store, @"List", uuid), save = CRKSaveRequest(store);
        if (group || clear)
            CRKParent(save, list, group ? CRKGroup(store, group) : nil, CRKGet(list, @"account"));
        if (appearance)
            CRKAppearance(CRKUpdate(save, @"updateList:", list), appearance);
        return CRKCommitVerified(save, uuid, ^id {
            CRKListDTO *row = CRKSavedList(store, uuid, nil, appearance);
            if (group || clear)
                CRKExpect(row.parentGroupUUID == group || [row.parentGroupUUID isEqual:group], @"list group");
            return row;
        });
    });
}

- (NSArray<CRKSmartListDTO *> *)fetchSmartListsWithError:(NSError **)error {
    return CRKOperation(self, CRKCapabilitySmartLists, error, ^id(id store) {
        return CRKSmartLists(store);
    });
}

- (NSArray<CRKTemplateDTO *> *)fetchTemplatesWithError:(NSError **)error {
    return CRKOperation(self, CRKCapabilityTemplates, error, ^id(id store) {
        return CRKTemplates(store);
    });
}

- (nullable NSDictionary<NSString *, NSString *> *)identityForPublicReminderUUID:(NSString *)uuid
                                                                      inListUUID:(nullable NSString *)listUUID
                                                                           error:(NSError **)error {
    return CRKOperation(self, CRKCapabilityCoreStoreReads, error, ^id(id store) {
        NSMutableArray *lists = [NSMutableArray array];
        if (listUUID) {
            [lists addObject:CRKFetch(store, @"List", listUUID)];
        } else {
            // An uncertain create may not know its default list. Never treat its public alias as a bare native ID.
            for (id account in CRKQuery(store, @"fetchAccountsWithError:")) {
                for (id list in CRKQuery(account, @"fetchListsAndSublistsWithError:")) {
                    if (![[list storage] isGroup]) { [lists addObject:list]; }
                }
            }
        }
        NSMutableDictionary *matches = [NSMutableDictionary dictionary];
        for (id list in lists) {
            for (id item in CRKQuery(list, @"fetchRemindersWithError:")) {
                NSString *native = CRKUUID(item);
                NSString *alias = CRKUUIDString(CRKGet([item storage], @"daCalendarItemUniqueIdentifier"));
                if ([native isEqual:uuid] || [alias isEqual:uuid]) {
                    matches[native] = alias ? @{@"native": native, @"alias": alias} : @{@"native": native};
                }
            }
        }
        if (!matches.count) { CRKAbort(CRKErrorObjectNotFound, @"Saved Reminder identity not found."); }
        CRKExpect(matches.count == 1, @"unique saved Reminder identity");
        return matches.allValues.firstObject;
    });
}

- (nullable CRKReminderDTO *)fetchReminderByUUID:(NSString *)reminderUUID
                                      inListUUID:(nullable NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityCoreStoreReads, error, ^id(id store) {
        return CRKReminderRecord(store, reminderUUID, listUUID);
    });
}

- (nullable NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *)nativeUUIDsInListUUIDs:(NSArray<NSString *> *)listUUIDs
                                                                                             exactUUID:(nullable NSString *)exact
                                                                                  publicMatchListUUIDs:(NSArray<NSString *> *)publicLists
                                                                                                 error:(NSError **)error {
    return CRKOperation(self, CRKCapabilityCoreStoreReads, error, ^id(id store) {
        NSMutableDictionary *natives = [NSMutableDictionary dictionary];
        NSArray *listsToRead = listUUIDs;
        if (exact) {
            // A direct object-ID lookup rules in or out the native side of an exact-ID collision.
            // Only the lists containing public matches need an alias lookup when that read succeeds.
            NSError *lookupError = nil;
            id item = [store fetchReminderWithObjectID:CRKID(@"Reminder", exact) error:&lookupError];
            if (!lookupError) {
                listsToRead = publicLists;
                if (item) { CRKIndexNativeReminder(item, natives); }
            }
        }
        for (NSString *listUUID in listsToRead) {
            id list = CRKFetch(store, @"List", listUUID);
            for (id item in CRKQuery(list, @"fetchRemindersWithError:")) {
                CRKIndexNativeReminder(item, natives);
            }
        }
        return [natives copy];
    });
}

- (nullable NSArray<CRKDeletedReminderDTO *> *)fetchDeletedRemindersWithError:(NSError * _Nullable * _Nullable)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        if (![self preflightCapabilities:CRKCapabilityRecentlyDeleted error:inner]) { return nil; }
        static void *framework;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            framework = dlopen("/System/Library/PrivateFrameworks/ReminderKitInternal.framework/ReminderKitInternal",
                               RTLD_LAZY | RTLD_LOCAL);
        });
        if (!framework) {
            return CRKFail(inner, CRKErrorFrameworkLoadFailed, @"Could not load ReminderKitInternal.framework.");
        }
        if (!CRKVerifyDeletedSelectors(inner)) { return nil; }
        id store = CRKFreshStore(self.remStore);
        NSArray *accounts = [store fetchAccountsWithError:inner];
        if (!accounts || *inner) { return nil; }
        NSMutableArray *records = [NSMutableArray array];
        NSMutableDictionary *listNames = [NSMutableDictionary dictionary];
        for (id account in accounts) {
            if (![[account capabilities] supportsRecentlyDeletedList]) { continue; }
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
        if (![self preflightCapabilities:CRKCapabilityCoreStoreReads error:inner]) { return nil; }
        id store = CRKFreshStore(self.remStore);
        REMObjectID *listID = CRKListID(listUUID, inner);
        if (!listID || !CRKFetchList(store, listID, inner)) { return nil; }
        return CRKSectionRecords(store, listID, inner);
    });
}

- (nullable NSArray<CRKGroupDTO *> *)fetchGroupsWithError:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
        return CRKGroupRows(store, nil);
    });
}

- (nullable NSArray<CRKListDTO *> *)fetchListsWithError:(NSError * _Nullable * _Nullable)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        if (![self preflightCapabilities:CRKCapabilityCoreStoreReads error:inner]) { return nil; }
        id store = CRKFreshStore(self.remStore);
        NSArray *accounts = [store fetchAccountsWithError:inner];
        if (!accounts || *inner) { return nil; }
        NSMutableArray *records = [NSMutableArray array];
        for (id account in accounts) {
            NSArray *lists = [account fetchListsAndSublistsWithError:inner];
            if (!lists || *inner) { return nil; }
            for (id list in lists) {
                if ([[list storage] isGroup]) { continue; }
                CRKListDTO *record = CRKListRecord(store, list, account, inner);
                if (!record) { return nil; }
                [records addObject:record];
            }
        }
        return [records copy];
    });
}

- (nullable NSArray<NSString *> *)fetchReminderOrderInListUUID:(NSString *)listUUID
                                                         error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityManualOrdering, error, ^id(id store) {
        return CRKSiblingOrder(CRKFetch(store, @"List", listUUID), nil);
    });
}

- (nullable CRKReminderDTO *)applyPrivateMutation:(CRKReminderMutationSpec *)spec
                                            error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityCoreStoreReads, error, ^id(id store) {
        return CRKApply(store, spec);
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
    return CRKOperation(self, CRKCapabilitySections, error, ^id(id store) {
        id list = CRKFetch(store, @"List", listUUID), oid = [list remObjectID];
        NSArray *sections = CRKSend(store, @"fetchListSectionsWithListObjectID:error:", "@@^", @[ oid ]);
        NSArray *order = CRKOrder(CRKIDs(sections), sectionUUID, beforeUUID, afterUUID, moveFirst, moveLast);
        NSMutableArray *ids = [NSMutableArray array];
        for (NSString *uuid in order)
            [ids addObject:[CRKFindSection(sections, uuid) remObjectID]];
        id save = CRKSaveRequest(store);
        id ctx = CRKGet(CRKUpdate(save, @"updateList:", list), @"sectionsContextChangeItem");
        CRKSetObject(ctx, @"setUnsavedSectionIDsOrdering:", ids);
        CRKSend(ctx, @"setShouldUpdateSectionsOrdering:", "vB", @[ @YES ]);
        return CRKCommitVerified(save, sectionUUID, ^id {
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
    return CRKOperation(self, CRKCapabilityManualOrdering, error, ^id(id store) {
        id list = CRKFetch(store, @"List", listUUID);
        id item = CRKNativeReminderInList(store, reminderUUID, listUUID);
        id parent = CRKGet(item, @"parentReminder");
        NSString *uuid = CRKUUID(item);
        NSArray *order = CRKOrder(CRKSiblingOrder(list, parent), uuid, beforeUUID, afterUUID, moveFirst, moveLast);
        id save = CRKSaveRequest(store), change = CRKUpdate(save, @"updateReminder:", item);
        CRKPosition(store, save, list, parent, change, order, uuid);
        return CRKCommitVerified(save, reminderUUID, ^id {
            id freshParent = parent ? CRKFetch(store, @"Reminder", CRKUUID(parent)) : nil;
            NSArray *read = CRKSiblingOrder(CRKFetch(store, @"List", listUUID), freshParent);
            CRKExpect([order isEqual:read], @"manual order");
            return read;
        });
    });
}

- (nullable CRKCloneResultDTO *)cloneReminderTreeUUID:(NSString *)reminderUUID
                                         fromListUUID:(NSString *)sourceListUUID
                                           toListUUID:(NSString *)destinationListUUID
                                                error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityListReparent | CRKCapabilitySubtasks, error, ^id(id store) {
        return CRKClone(store, reminderUUID, sourceListUUID, destinationListUUID);
    });
}

- (nullable CRKListDTO *)createListNamed:(NSString *)title
                           inAccountUUID:(nullable NSString *)accountUUID
                         parentGroupUUID:(nullable NSString *)parentGroupUUID
                              appearance:(nullable CRKListAppearanceSpec *)appearance
                                   error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
        id account = CRKAccount(store, accountUUID), save = CRKSaveRequest(store);
        id owner = CRKUpdate(save, @"updateAccount:", account);
        id change =
            CRKSend(save, @"addListWithName:toAccountChangeItem:listObjectID:", "@@@@", @[ title, owner, NSNull.null ]);
        CRKSetObject(change, @"setParentOwnerID:", [account remObjectID]);
        CRKSetObject(owner, @"addListChangeItem:", change);
        if (parentGroupUUID) {
            id group = CRKGroup(store, parentGroupUUID);
            CRKCheckAccount(group, account);
            CRKSetObject(change, @"setParentSubContainerID:", [group remObjectID]);
        }
        CRKAppearance(change, appearance);
        NSString *uuid = CRKUUID(change);
        return CRKCommitVerified(save, uuid, ^id {
            CRKListDTO *row = CRKSavedList(store, uuid, title, appearance);
            CRKExpect(!parentGroupUUID || [row.parentGroupUUID isEqual:parentGroupUUID], @"list group");
            return row;
        });
    });
}

- (nullable CRKListDTO *)updateListUUID:(NSString *)listUUID
                                  title:(nullable NSString *)title
                             appearance:(nullable CRKListAppearanceSpec *)appearance
                                  error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
        id save = CRKSaveRequest(store);
        id change = CRKUpdate(save, @"updateList:", CRKFetch(store, @"List", listUUID));
        if (title) {
            CRKSetObject(change, @"setName:", title);
            if ([change respondsToSelector:NSSelectorFromString(@"customContext")])
                CRKSetObject(CRKGet(change, @"customContext"), @"setName:", title);
        }
        CRKAppearance(change, appearance);
        return CRKCommitVerified(save, listUUID, ^id {
            return CRKSavedList(store, listUUID, title, appearance);
        });
    });
}

- (BOOL)setListPinned:(BOOL)pinned
             listUUID:(NSString *)listUUID
                error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
               id save = CRKSaveRequest(store);
               CRKSend(CRKUpdate(save, @"updateList:", CRKFetch(store, @"List", listUUID)), @"setIsPinned:", "vB",
                       @[ @(pinned) ]);
               return CRKCommitVerified(save, listUUID, ^id {
                   CRKExpect([CRKFetch(store, @"List", listUUID) isPinned] == pinned, @"list pin");
                   return @YES;
               });
           }) != nil;
}

- (nullable CRKGroupDTO *)createGroupNamed:(NSString *)title
                             inAccountUUID:(nullable NSString *)accountUUID
                                 listUUIDs:(nullable NSArray<NSString *> *)initialListUUIDs
                                     error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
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
        return CRKCommitVerified(save, uuid, ^id {
            return CRKSavedGroup(store, uuid, title, initialListUUIDs);
        });
    });
}

- (nullable CRKGroupDTO *)renameGroupUUID:(NSString *)groupUUID
                                    title:(NSString *)title
                                    error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
        id save = CRKSaveRequest(store);
        CRKSetObject(CRKUpdate(save, @"updateList:", CRKGroup(store, groupUUID)), @"setName:", title);
        return CRKCommitVerified(save, groupUUID, ^id {
            return CRKSavedGroup(store, groupUUID, title, nil);
        });
    });
}

- (BOOL)setParentGroupUUID:(nullable NSString *)groupUUID
               forListUUID:(NSString *)listUUID
                     error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
               id list = CRKFetch(store, @"List", listUUID), save = CRKSaveRequest(store);
               CRKParent(save, list, groupUUID ? CRKGroup(store, groupUUID) : nil, CRKGet(list, @"account"));
               return CRKCommitVerified(save, listUUID, ^id {
                   NSString *parent = CRKSavedList(store, listUUID, nil, nil).parentGroupUUID;
                   CRKExpect(parent == groupUUID || [parent isEqual:groupUUID], @"list group");
                   return @YES;
               });
           }) != nil;
}

- (nullable CRKGroupDTO *)reorderChildListUUIDs:(NSArray<NSString *> *)orderedListUUIDs
                                    inGroupUUID:(NSString *)groupUUID
                                          error:(NSError * _Nullable * _Nullable)error {
    return [self updateGroupMetadata:groupUUID title:nil ordered:orderedListUUIDs error:error];
}

- (CRKGroupDTO *)updateGroupMetadata:(NSString *)groupUUID
                               title:(NSString *)title
                             ordered:(NSArray<NSString *> *)orderedListUUIDs
                               error:(NSError **)error {
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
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
        return CRKCommitVerified(save, groupUUID, ^id {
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
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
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
        return CRKCommitVerified(save, groupUUID, ^id {
            NSArray *rows = CRKGroupRows(store, owner);
            CRKExpect([[rows valueForKey:@"uuid"] isEqual:order], @"group order");
            return rows;
        });
    });
}

- (BOOL)deleteGroupUUID:(NSString *)groupUUID
   deleteContainedLists:(BOOL)deleteContainedLists
                  error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityListsAndGroups, error, ^id(id store) {
               id group = CRKGroup(store, groupUUID), account = CRKGet(group, @"account");
               id save = CRKSaveRequest(store), owner = CRKUpdate(save, @"updateAccount:", account);
               NSArray *children = CRKQuery(CRKGet(group, @"sublistContext"), @"fetchListsWithError:");
               NSArray *ids = CRKIDs(children);
               for (id child in children) {
                   id change = CRKUpdate(save, @"updateList:", child);
                   if (deleteContainedLists)
                       CRKSend(change, @"removeFromParent", "v", @[]);
                   else
                       CRKSetObject(owner, @"addListChangeItem:", change);
               }
               CRKSend(CRKUpdate(save, @"updateList:", group), @"removeFromParent", "v", @[]);
               return CRKCommitVerified(save, groupUUID, ^id {
                   id fresh = CRKAccount(store, CRKUUID(account));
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
    return CRKOperation(self, CRKCapabilitySmartLists, error, ^id(id store) {
        id account = CRKAccount(store, accountUUID), save = CRKSaveRequest(store);
        id owner = CRKUpdate(save, @"updateAccount:", account);
        id change = CRKSend(save, @"addCustomSmartListWithName:toAccountChangeItem:smartListObjectID:", "@@@@",
                            @[ title, owner, NSNull.null ]);
        CRKSetObject(change, @"setParentOwnerID:", [account remObjectID]);
        CRKSetObject(owner, @"addSmartListChangeItem:", change);
        CRKSetObject(CRKGet(change, @"customContext"), @"setName:", title);
        CRKSend(change, @"setMinimumSupportedVersion:", "vq", @[ @20220430 ]);
        CRKSend(change, @"setEffectiveMinimumSupportedVersion:", "vq", @[ @20220430 ]);
        CRKSetObject(change, @"setSmartListType:", @"com.apple.reminders.smartlist.custom");
        CRKSetObject(change, @"setFilterData:", filterData);
        CRKAppearance(change, appearance);
        NSString *uuid = CRKUUID(change);
        return CRKCommitVerified(save, uuid, ^id {
            return CRKSavedSmart(store, uuid, title, filterData, appearance);
        });
    });
}

- (nullable CRKSmartListDTO *)updateSmartListUUID:(NSString *)smartListUUID
                                            title:(nullable NSString *)title
                                       filterData:(nullable NSData *)filterData
                                       appearance:(nullable CRKListAppearanceSpec *)appearance
                                            error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilitySmartLists, error, ^id(id store) {
        id item = CRKFetch(store, @"SmartList", smartListUUID);
        NSData *expected = filterData ?: [CRKGet([item storage], @"filterData") copy];
        id save = CRKSaveRequest(store), change = CRKUpdate(save, @"updateSmartList:", item);
        if (title) {
            CRKSetObject(change, @"setName:", title);
            if ([change respondsToSelector:NSSelectorFromString(@"customContext")])
                CRKSetObject(CRKGet(change, @"customContext"), @"setName:", title);
        }
        if (filterData)
            CRKSetObject(change, @"setFilterData:", filterData);
        CRKAppearance(change, appearance);
        return CRKCommitVerified(save, smartListUUID, ^id {
            return CRKSavedSmart(store, smartListUUID, title, expected, appearance);
        });
    });
}

- (BOOL)deleteSmartListUUID:(NSString *)smartListUUID
                      error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilitySmartLists, error, ^id(id store) {
               id item = CRKFetch(store, @"SmartList", smartListUUID), save = CRKSaveRequest(store);
               id owner = CRKUpdate(save, @"updateAccount:", CRKGet(item, @"account"));
               CRKSetObject(CRKUpdate(save, @"updateSmartList:", item),
                            @"removeFromParentWithAccountChangeItem:", owner);
               return CRKCommitVerified(save, smartListUUID, ^id {
                   CRKExpect(!CRKMatchingRow(CRKSmartLists(store), smartListUUID), @"deleted Smart List");
                   return @YES;
               });
           }) != nil;
}

- (BOOL)setSmartListPinned:(BOOL)pinned
             smartListUUID:(NSString *)smartListUUID
                     error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilitySmartLists, error, ^id(id store) {
               id item = CRKFetch(store, @"SmartList", smartListUUID), save = CRKSaveRequest(store);
               NSData *original = [CRKGet([item storage], @"filterData") copy];
               CRKSend(CRKUpdate(save, @"updateSmartList:", item), @"setIsPinned:", "vB", @[ @(pinned) ]);
               return CRKCommitVerified(save, smartListUUID, ^id {
                   CRKExpect(CRKSavedSmart(store, smartListUUID, nil, original, nil).isPinned == pinned,
                             @"Smart List pin");
                   return @YES;
               });
           }) != nil;
}

- (nullable CRKTemplateDTO *)createTemplateNamed:(NSString *)title
                                    fromListUUID:(NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityTemplates, error, ^id(id store) {
        id list = CRKFetch(store, @"List", listUUID), save = CRKSaveRequest(store);
        id owner = CRKUpdate(save, @"updateAccount:", CRKGet(list, @"account"));
        Class cls = CRKConstructor(@"REMTemplateConfiguration", @"initWithSourceListID:shouldSaveCompleted:", "@@B");
        id config = [[cls alloc] initWithSourceListID:[list remObjectID] shouldSaveCompleted:NO];
        id change =
            CRKSend(save, @"addTemplateWithName:configuration:toAccountChangeItem:", "@@@@", @[ title, config, owner ]);
        NSString *uuid = CRKUUID(change);
        return CRKCommitVerified(save, uuid, ^id {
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
    return CRKOperation(self, CRKCapabilityTemplates, error, ^id(id store) {
        id item = CRKFetch(store, @"Template", templateUUID), save = CRKSaveRequest(store);
        id account =
            CRKAccount(store, accountUUID ?: CRKUUIDString(CRKGet([item storage], @"accountID")));
        id owner = CRKUpdate(save, @"updateAccount:", account);
        id list = CRKSend(save, @"addListUsingTemplate:toAccountChangeItem:", "@@@", @[ item, owner ]);
        CRKSetObject(list, @"setName:", listTitle);
        NSString *uuid = CRKUUID(list);
        return CRKCommitVerified(save, uuid, ^id {
            return CRKSavedList(store, uuid, listTitle, nil);
        });
    });
}

- (BOOL)deleteTemplateUUID:(NSString *)templateUUID
                     error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityTemplates, error, ^id(id store) {
               id save = CRKSaveRequest(store);
               CRKSend(CRKUpdate(save, @"updateTemplate:", CRKFetch(store, @"Template", templateUUID)),
                       @"removeFromParentAccount", "v", @[]);
               return CRKCommitVerified(save, templateUUID, ^id {
                   CRKExpect(!CRKMatchingRow(CRKTemplates(store), templateUUID), @"deleted template");
                   return @YES;
               });
           }) != nil;
}

- (nullable CRKReminderDTO *)restoreDeletedReminderUUID:(NSString *)reminderUUID
                                             toListUUID:(NSString *)destinationListUUID
                                                  error:(NSError * _Nullable * _Nullable)error {
    return CRKOperation(self, CRKCapabilityRecentlyDeleted, error, ^id(id store) {
        id list = CRKFetch(store, @"List", destinationListUUID), account = CRKGet(list, @"account");
        NSError *readError = nil;
        // This also loads the Recently Deleted invocation framework and checks its selectors.
        if (![self fetchDeletedRemindersWithError:&readError])
            CRKAbort(CRKErrorSaveFailed, readError.localizedDescription);
        NSArray *rows = CRKDeletedRows(store, account, &readError);
        NSDictionary *root = nil;
        for (NSDictionary *row in rows)
            if ([CRKDeletedUUID(row[@"objectID"]) isEqual:reminderUUID])
                root = row;
        if (!root)
            CRKAbort(CRKErrorObjectNotFound, @"Deleted Reminder not found in the destination account.");
        id save = CRKSaveRequest(store), listID = [list remObjectID];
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
        return CRKCommitVerified(save, reminderUUID, ^id {
            for (NSString *uuid in ids)
                CRKReminderRecord(store, uuid, destinationListUUID);
            return CRKReminderRecord(store, reminderUUID, destinationListUUID);
        });
    });
}

@end
