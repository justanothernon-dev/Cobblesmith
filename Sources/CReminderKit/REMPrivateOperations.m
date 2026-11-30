// Sources/CReminderKit/REMPrivateOperations.m
// List and section operations adapted from apple-pim, reminderkit-cli and remctl (MIT).

#import "CReminderKitBridge.h"
#import "REMPrivateDeclarations.h"
#include <dlfcn.h>

static id _Nullable CRKUnimplementedNil(NSError * _Nullable * _Nullable error, NSString *name) {
    if (error != NULL) {
        *error = CRKMakeError(CRKErrorSelectorUnavailable,
                              [NSString stringWithFormat:@"%@ is not yet implemented.", name]);
    }
    return nil;
}

static BOOL CRKUnimplementedBool(NSError * _Nullable * _Nullable error, NSString *name) {
    if (error != NULL) {
        *error = CRKMakeError(CRKErrorSelectorUnavailable,
                              [NSString stringWithFormat:@"%@ is not yet implemented.", name]);
    }
    return NO;
}

// These helpers run inside their public entry point's exception firewall.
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
                          parentGroupUUID:[[[storage parentListID] uuid] UUIDString]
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
        id store = bridge.remStore;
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
        NSError *saveError = nil;
        if (![save saveSynchronouslyWithError:&saveError]) {
            return CRKFail(error, CRKErrorSaveFailed, saveError.localizedDescription ?: @"Section save failed.");
        }
        NSError *readError = nil;
        NSArray *sections = [store fetchListSectionsWithListObjectID:listID error:&readError];
        if (sections && !readError) {
            id saved = CRKFindSection(sections, uuid);
            if (operation == CRKSectionDelete) {
                if (!saved) { return @YES; }
            } else if (saved && [[[saved storage] displayName] isEqual:name]) {
                return CRKSectionRecord(saved, [[listID uuid] UUIDString], error);
            }
        }
        return CRKFail(error, CRKErrorVerificationMismatch,
                       [NSString stringWithFormat:@"Could not verify saved section %@. %@", uuid,
                        readError.localizedDescription ?: @"Inspect the list before retrying."]);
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
    NSData *payload = [result respondsToSelector:@selector(resultData)] ? [result resultData] : nil;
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
    REMObjectID *listID = [[reminder storage] listID];
    NSString *listUUID = [[listID uuid] UUIDString];
    NSString *listName = listUUID ? listNames[listUUID] : nil;
    if (listUUID && !listName) {
        id list = [store fetchListIncludingMarkedForDeleteWithObjectID:listID error:NULL];
        listName = [[list storage] name] ?: @"";
        listNames[listUUID] = listName;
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
    NSArray<NSArray *> *selectors = @[
        @[@"REMRemindersListDataView_RecentlyDeletedInvocation", @"initWithFetchResultTokenToDiffAgainst:", @3],
        @[@"REMObjectID", @"entityName", @2],
        @[@"REMObjectID", @"uuid", @2],
        @[@"REMStore", @"fetchAccountsWithError:", @3],
        @[@"REMAccount", @"remObjectID", @2],
        @[@"REMAccount", @"capabilities", @2],
        @[@"REMAccount", @"storage", @2],
        @[@"REMAccountStorage", @"name", @2],
        @[@"REMList", @"storage", @2],
        @[@"REMListStorage", @"name", @2],
        @[@"REMStore", @"fetchReminderIncludingMarkedForDeleteWithObjectID:error:", @4],
        @[@"REMStore", @"fetchListIncludingMarkedForDeleteWithObjectID:error:", @4],
        @[@"REMReminder", @"titleAsString", @2],
        @[@"REMReminder", @"storage", @2],
        @[@"REMReminderStorage", @"listID", @2],
    ];
    for (NSArray *selector in selectors) {
        if (![CRKReminderBridge verifySelectorNamed:selector[1] onClassNamed:selector[0] isClassMethod:NO
                              expectedReturnPrefix:@"@" expectedArgumentCount:[selector[2] integerValue] error:error]) {
            return NO;
        }
    }
    if (![CRKReminderBridge verifySelectorNamed:@"objectIDWithURL:" onClassNamed:@"REMObjectID" isClassMethod:YES
                          expectedReturnPrefix:@"@" expectedArgumentCount:3 error:error]) {
        return NO;
    }
    return [CRKReminderBridge verifySelectorNamed:@"supportsRecentlyDeletedList" onClassNamed:@"REMAccountCapabilities"
                                     isClassMethod:NO expectedReturnPrefix:@(@encode(BOOL))
                             expectedArgumentCount:2 error:error];
}

@implementation CRKReminderBridge (REMPrivateOperations)

- (nullable CRKReminderDTO *)fetchReminderByUUID:(NSString *)reminderUUID
                                      inListUUID:(nullable NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error {
    (void)reminderUUID; (void)listUUID;
    return CRKUnimplementedNil(error, @"fetchReminderByUUID");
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
        id store = self.remStore;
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
        REMObjectID *listID = CRKListID(listUUID, inner);
        if (!listID || !CRKFetchList(self.remStore, listID, inner)) { return nil; }
        return CRKSectionRecords(self.remStore, listID, inner);
    });
}

- (nullable NSArray<CRKGroupDTO *> *)fetchGroupsWithError:(NSError * _Nullable * _Nullable)error {
    return CRKUnimplementedNil(error, @"fetchGroupsWithError");
}

- (nullable NSArray<CRKListDTO *> *)fetchListsWithError:(NSError * _Nullable * _Nullable)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        if (![self preflightCapabilities:CRKCapabilityCoreStoreReads error:inner]) { return nil; }
        NSArray *accounts = [self.remStore fetchAccountsWithError:inner];
        if (!accounts || *inner) { return nil; }
        NSMutableArray *records = [NSMutableArray array];
        for (id account in accounts) {
            NSArray *lists = [account fetchListsAndSublistsWithError:inner];
            if (!lists || *inner) { return nil; }
            for (id list in lists) {
                if ([[list storage] isGroup]) { continue; }
                CRKListDTO *record = CRKListRecord(self.remStore, list, account, inner);
                if (!record) { return nil; }
                [records addObject:record];
            }
        }
        return [records copy];
    });
}

- (nullable NSArray<NSString *> *)fetchReminderOrderInListUUID:(NSString *)listUUID
                                                         error:(NSError * _Nullable * _Nullable)error {
    (void)listUUID;
    return CRKUnimplementedNil(error, @"fetchReminderOrderInListUUID");
}

- (nullable CRKReminderDTO *)applyPrivateMutation:(CRKReminderMutationSpec *)spec
                                            error:(NSError * _Nullable * _Nullable)error {
    (void)spec;
    return CRKUnimplementedNil(error, @"applyPrivateMutation");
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
    (void)sectionUUID; (void)listUUID; (void)beforeUUID; (void)afterUUID; (void)moveFirst; (void)moveLast;
    return CRKUnimplementedNil(error, @"reorderSectionUUID");
}

- (nullable NSArray<NSString *> *)reorderReminderUUID:(NSString *)reminderUUID
                                           inListUUID:(NSString *)listUUID
                                   beforeReminderUUID:(nullable NSString *)beforeUUID
                                    afterReminderUUID:(nullable NSString *)afterUUID
                                            moveFirst:(BOOL)moveFirst
                                             moveLast:(BOOL)moveLast
                                                error:(NSError * _Nullable * _Nullable)error {
    (void)reminderUUID; (void)listUUID; (void)beforeUUID; (void)afterUUID; (void)moveFirst; (void)moveLast;
    return CRKUnimplementedNil(error, @"reorderReminderUUID");
}

- (nullable CRKCloneResultDTO *)cloneReminderTreeUUID:(NSString *)reminderUUID
                                         fromListUUID:(NSString *)sourceListUUID
                                           toListUUID:(NSString *)destinationListUUID
                                                error:(NSError * _Nullable * _Nullable)error {
    (void)reminderUUID; (void)sourceListUUID; (void)destinationListUUID;
    return CRKUnimplementedNil(error, @"cloneReminderTreeUUID");
}

- (nullable CRKListDTO *)createListNamed:(NSString *)title
                           inAccountUUID:(nullable NSString *)accountUUID
                         parentGroupUUID:(nullable NSString *)parentGroupUUID
                              appearance:(nullable CRKListAppearanceSpec *)appearance
                                   error:(NSError * _Nullable * _Nullable)error {
    (void)title; (void)accountUUID; (void)parentGroupUUID; (void)appearance;
    return CRKUnimplementedNil(error, @"createListNamed");
}

- (nullable CRKListDTO *)updateListUUID:(NSString *)listUUID
                                  title:(nullable NSString *)title
                             appearance:(nullable CRKListAppearanceSpec *)appearance
                                  error:(NSError * _Nullable * _Nullable)error {
    (void)listUUID; (void)title; (void)appearance;
    return CRKUnimplementedNil(error, @"updateListUUID");
}

- (BOOL)setListPinned:(BOOL)pinned
             listUUID:(NSString *)listUUID
                error:(NSError * _Nullable * _Nullable)error {
    (void)pinned; (void)listUUID;
    return CRKUnimplementedBool(error, @"setListPinned");
}

- (nullable CRKGroupDTO *)createGroupNamed:(NSString *)title
                             inAccountUUID:(nullable NSString *)accountUUID
                                 listUUIDs:(nullable NSArray<NSString *> *)initialListUUIDs
                                     error:(NSError * _Nullable * _Nullable)error {
    (void)title; (void)accountUUID; (void)initialListUUIDs;
    return CRKUnimplementedNil(error, @"createGroupNamed");
}

- (nullable CRKGroupDTO *)renameGroupUUID:(NSString *)groupUUID
                                    title:(NSString *)title
                                    error:(NSError * _Nullable * _Nullable)error {
    (void)groupUUID; (void)title;
    return CRKUnimplementedNil(error, @"renameGroupUUID");
}

- (BOOL)setParentGroupUUID:(nullable NSString *)groupUUID
               forListUUID:(NSString *)listUUID
                     error:(NSError * _Nullable * _Nullable)error {
    (void)groupUUID; (void)listUUID;
    return CRKUnimplementedBool(error, @"setParentGroupUUID");
}

- (nullable CRKGroupDTO *)reorderChildListUUIDs:(NSArray<NSString *> *)orderedListUUIDs
                                    inGroupUUID:(NSString *)groupUUID
                                          error:(NSError * _Nullable * _Nullable)error {
    (void)orderedListUUIDs; (void)groupUUID;
    return CRKUnimplementedNil(error, @"reorderChildListUUIDs");
}

- (nullable NSArray<CRKGroupDTO *> *)reorderGroupUUID:(NSString *)groupUUID
                                        inAccountUUID:(nullable NSString *)accountUUID
                                      beforeGroupUUID:(nullable NSString *)beforeUUID
                                       afterGroupUUID:(nullable NSString *)afterUUID
                                            moveFirst:(BOOL)moveFirst
                                             moveLast:(BOOL)moveLast
                                                error:(NSError * _Nullable * _Nullable)error {
    (void)groupUUID; (void)accountUUID; (void)beforeUUID; (void)afterUUID; (void)moveFirst; (void)moveLast;
    return CRKUnimplementedNil(error, @"reorderGroupUUID");
}

- (BOOL)deleteGroupUUID:(NSString *)groupUUID
   deleteContainedLists:(BOOL)deleteContainedLists
                  error:(NSError * _Nullable * _Nullable)error {
    (void)groupUUID; (void)deleteContainedLists;
    return CRKUnimplementedBool(error, @"deleteGroupUUID");
}

- (nullable CRKSmartListDTO *)createSmartListNamed:(NSString *)title
                                     inAccountUUID:(nullable NSString *)accountUUID
                                        filterData:(NSData *)filterData
                                        appearance:(nullable CRKListAppearanceSpec *)appearance
                                             error:(NSError * _Nullable * _Nullable)error {
    (void)title; (void)accountUUID; (void)filterData; (void)appearance;
    return CRKUnimplementedNil(error, @"createSmartListNamed");
}

- (nullable CRKSmartListDTO *)updateSmartListUUID:(NSString *)smartListUUID
                                            title:(nullable NSString *)title
                                       filterData:(nullable NSData *)filterData
                                       appearance:(nullable CRKListAppearanceSpec *)appearance
                                            error:(NSError * _Nullable * _Nullable)error {
    (void)smartListUUID; (void)title; (void)filterData; (void)appearance;
    return CRKUnimplementedNil(error, @"updateSmartListUUID");
}

- (BOOL)deleteSmartListUUID:(NSString *)smartListUUID
                      error:(NSError * _Nullable * _Nullable)error {
    (void)smartListUUID;
    return CRKUnimplementedBool(error, @"deleteSmartListUUID");
}

- (BOOL)setSmartListPinned:(BOOL)pinned
             smartListUUID:(NSString *)smartListUUID
                     error:(NSError * _Nullable * _Nullable)error {
    (void)pinned; (void)smartListUUID;
    return CRKUnimplementedBool(error, @"setSmartListPinned");
}

- (nullable CRKTemplateDTO *)createTemplateNamed:(NSString *)title
                                    fromListUUID:(NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error {
    (void)title; (void)listUUID;
    return CRKUnimplementedNil(error, @"createTemplateNamed");
}

- (nullable CRKListDTO *)applyTemplateUUID:(NSString *)templateUUID
                            toNewListNamed:(NSString *)listTitle
                             inAccountUUID:(nullable NSString *)accountUUID
                                     error:(NSError * _Nullable * _Nullable)error {
    (void)templateUUID; (void)listTitle; (void)accountUUID;
    return CRKUnimplementedNil(error, @"applyTemplateUUID");
}

- (BOOL)deleteTemplateUUID:(NSString *)templateUUID
                     error:(NSError * _Nullable * _Nullable)error {
    (void)templateUUID;
    return CRKUnimplementedBool(error, @"deleteTemplateUUID");
}

- (nullable CRKReminderDTO *)restoreDeletedReminderUUID:(NSString *)reminderUUID
                                             toListUUID:(NSString *)destinationListUUID
                                                  error:(NSError * _Nullable * _Nullable)error {
    (void)reminderUUID; (void)destinationListUUID;
    return CRKUnimplementedNil(error, @"restoreDeletedReminderUUID");
}

@end
