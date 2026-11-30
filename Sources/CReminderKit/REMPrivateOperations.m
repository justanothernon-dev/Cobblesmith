// Sources/CReminderKit/REMPrivateOperations.m
// Unimplemented private ReminderKit operation stubs for Wave 4 scaffold.

#import "CReminderKitBridge.h"
#import "REMPrivateDeclarations.h"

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

@implementation CRKReminderBridge (REMPrivateOperations)

- (nullable CRKReminderDTO *)fetchReminderByUUID:(NSString *)reminderUUID
                                      inListUUID:(nullable NSString *)listUUID
                                           error:(NSError * _Nullable * _Nullable)error {
    (void)reminderUUID; (void)listUUID;
    return CRKUnimplementedNil(error, @"fetchReminderByUUID");
}

- (nullable NSArray<CRKDeletedReminderDTO *> *)fetchDeletedRemindersWithError:(NSError * _Nullable * _Nullable)error {
    return CRKUnimplementedNil(error, @"fetchDeletedRemindersWithError");
}

- (nullable NSArray<CRKSectionDTO *> *)fetchSectionsInListUUID:(NSString *)listUUID
                                                         error:(NSError * _Nullable * _Nullable)error {
    (void)listUUID;
    return CRKUnimplementedNil(error, @"fetchSectionsInListUUID");
}

- (nullable NSArray<CRKGroupDTO *> *)fetchGroupsWithError:(NSError * _Nullable * _Nullable)error {
    return CRKUnimplementedNil(error, @"fetchGroupsWithError");
}

- (nullable NSArray<CRKListDTO *> *)fetchListsWithError:(NSError * _Nullable * _Nullable)error {
    return CRKUnimplementedNil(error, @"fetchListsWithError");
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
    (void)displayName; (void)listUUID;
    return CRKUnimplementedNil(error, @"createSectionNamed");
}

- (nullable CRKSectionDTO *)renameSectionUUID:(NSString *)sectionUUID
                                   inListUUID:(NSString *)listUUID
                                  displayName:(NSString *)newDisplayName
                                        error:(NSError * _Nullable * _Nullable)error {
    (void)sectionUUID; (void)listUUID; (void)newDisplayName;
    return CRKUnimplementedNil(error, @"renameSectionUUID");
}

- (BOOL)deleteSectionUUID:(NSString *)sectionUUID
               inListUUID:(NSString *)listUUID
                    error:(NSError * _Nullable * _Nullable)error {
    (void)sectionUUID; (void)listUUID;
    return CRKUnimplementedBool(error, @"deleteSectionUUID");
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
