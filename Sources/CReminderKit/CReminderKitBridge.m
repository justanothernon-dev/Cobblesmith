// Sources/CReminderKit/CReminderKitBridge.m
// Adapted from apple-pim, reminderkit-cli, and remctl (MIT License).
// Copyright (c) 2025 Omar Shahine; Copyright (c) 2026 John Matthew Tennant; Copyright (c) 2026 RemCTL contributors.

#import "CReminderKitBridge.h"
#import "REMPrivateDeclarations.h"
#import <dlfcn.h>

NSErrorDomain const CRKErrorDomain = @"dev.cobblesmith.CReminderKit";

NSError *CRKMakeError(CRKErrorCode code, NSString *message) {
    return [NSError errorWithDomain:CRKErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"CReminderKit error"}];
}

id CRKFail(CRKErrorOut error, CRKErrorCode code, NSString *message) {
    *error = CRKMakeError(code, message);
    return nil;
}

id CRKExecuteWithExceptionFirewall(NSError **outError, id (^body)(CRKErrorOut)) {
    NSError *error = nil;
    id result = nil;
    @autoreleasepool {
        @try {
            result = body(&error);
        } @catch (NSException *exception) {
            error = CRKMakeError(CRKErrorObjCException, [NSString stringWithFormat:@"%@: %@",
                                 exception.name, exception.reason ?: @"Unknown reason"]);
        }
    }
    if (!result && outError) {
        *outError = error ?: CRKMakeError(CRKErrorSaveFailed, @"ReminderKit returned no result.");
    }
    return result;
}

static NSString *const frameworkPath = @"/System/Library/PrivateFrameworks/ReminderKit.framework/ReminderKit";

static BOOL CRKLoadFramework(void) {
    static dispatch_once_t once;
    static BOOL loaded;
    dispatch_once(&once, ^{
        loaded = dlopen(frameworkPath.fileSystemRepresentation, RTLD_LAZY | RTLD_LOCAL) != NULL;
    });
    // Keep Objective-C bundle loading outside dispatch_once so an exception cannot strand the token.
    return loaded || [[NSBundle bundleWithPath:frameworkPath.stringByDeletingLastPathComponent] load];
}

BOOL CRKVerifySignature(NSString *className, NSString *name, BOOL classMethod,
                        NSString *returnPrefix, NSInteger count, const char *arguments, CRKErrorOut error) {
    Class cls = NSClassFromString(className);
    if (!cls) {
        CRKFail(error, CRKErrorClassUnavailable, [NSString stringWithFormat:@"Missing class %@.", className]);
        return NO;
    }
    SEL sel = NSSelectorFromString(name);
    NSMethodSignature *signature = nil;
    if (classMethod ? [cls respondsToSelector:sel] : [cls instancesRespondToSelector:sel]) {
        signature = classMethod ? [cls methodSignatureForSelector:sel] : [cls instanceMethodSignatureForSelector:sel];
    }
    if (!signature) {
        CRKFail(error, CRKErrorSelectorUnavailable, [NSString stringWithFormat:@"Missing %@ on %@.", name, className]);
        return NO;
    }
    BOOL valid = (count < 0 || signature.numberOfArguments == (NSUInteger)count)
        && (!returnPrefix || [@(signature.methodReturnType) hasPrefix:returnPrefix]);
    // Each table argument is an object, scalar, or an NSError ** (encoded as ^@).
    for (NSUInteger i = 0; valid && arguments && arguments[i]; i++) {
        const char *type = [signature getArgumentTypeAtIndex:i + 2];
        valid = arguments[i] == '^' ? strcmp(type, "^@") == 0 : type[0] == arguments[i];
    }
    if (!valid) {
        CRKFail(error, CRKErrorSignatureMismatch, [NSString stringWithFormat:@"Unexpected signature for %@ on %@.",
                                                   name, className]);
    }
    return valid;
}

BOOL CRKVerifyForwardedSetter(id receiver, SEL selector, CRKErrorOut error) {
    NSMethodSignature *signature = [receiver methodSignatureForSelector:selector];
    if (!signature) {
        CRKFail(error, CRKErrorSelectorUnavailable, NSStringFromSelector(selector));
        return NO;
    }
    if (signature.numberOfArguments != 3 || signature.methodReturnType[0] != 'v'
        || [signature getArgumentTypeAtIndex:2][0] != '@') {
        CRKFail(error, CRKErrorSignatureMismatch, NSStringFromSelector(selector));
        return NO;
    }
    return YES;
}

// The table describes metadata only. Each capability requires every listed signature.
typedef struct {
    CRKCapabilityMask mask;
    NSString * __unsafe_unretained capability;
    NSString * __unsafe_unretained className;
    NSString * __unsafe_unretained selector;
    const char *result;
    const char *arguments;
    BOOL classMethod;
} CRKProbeEntry;

static const CRKProbeEntry probes[] = {
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMStore", @"init", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMStore", @"fetchAccountsWithError:", "@", "^", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMStore", @"fetchListWithObjectID:error:", "@", "@^", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMStore", @"fetchReminderWithObjectID:error:", "@", "@^", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMAccount", @"fetchListsAndSublistsWithError:", "@", "^", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMAccount", @"remObjectID", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMAccount", @"capabilities", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMAccountCapabilities", @"supportsMoveAcrossSharedLists", @encode(BOOL), "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMAccount", @"storage", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMAccountStorage", @"name", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMObjectID", @"objectIDWithURL:", "@", "@", YES},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMObjectID", @"uuid", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMList", @"storage", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMList", @"remObjectID", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMList", @"isShared", @encode(BOOL), "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMList", @"isSharedToMe", @encode(BOOL), "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMList", @"isPinned", @encode(BOOL), "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListStorage", @"isGroup", @encode(BOOL), "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListStorage", @"name", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListStorage", @"externalIdentifier", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListStorage", @"parentListID", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListStorage", @"badgeEmblem", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListStorage", @"color", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMColor", @"ckSymbolicColorName", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMSaveRequest", @"initWithStore:", "@", "@", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMSaveRequest", @"saveSynchronouslyWithError:", @encode(BOOL), "^", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMStore", @"fetchListSectionsWithListObjectID:error:", "@", "@^", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListSection", @"remObjectID", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListSection", @"storage", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListSectionStorage", @"displayName", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListSectionStorage", @"creationDate", "@", "", NO},
    {CRKCapabilitySections, @"sections", @"REMListSectionStorage", @"setDisplayName:", "v", "@", NO},
    {CRKCapabilitySections, @"sections", @"REMListSectionChangeItem", @"storage", "@", "", NO},
    {CRKCapabilitySections, @"sections", @"REMListSectionStorage", @"remObjectID", "@", "", NO},
    {CRKCapabilitySections, @"sections", @"REMListSectionChangeItem", @"removeFromList", "v", "", NO},
    {CRKCapabilitySections, @"sections", @"REMSaveRequest", @"updateList:", "@", "@", NO},
    {CRKCapabilitySections, @"sections", @"REMListChangeItem", @"sectionsContextChangeItem", "@", "", NO},
    {CRKCapabilitySections, @"sections", @"REMSaveRequest", @"addListSectionWithDisplayName:toListSectionContextChangeItem:", "@", "@@", NO},
    {CRKCapabilitySections, @"sections", @"REMSaveRequest", @"updateListSection:", "@", "@", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMAccountChangeItem", @"groupContext", "@", "", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMAccountGroupContextChangeItem", @"accountChangeItem", "@", "", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMSaveRequest", @"addGroupWithName:toAccountGroupContextChangeItem:", "@", "@@", NO},
    {CRKCapabilitySectionMembership, @"section_membership", @"REMListSectionContextChangeItem", @"setUnsavedMembershipsOfRemindersInSections:", "v", "@", NO},
    {CRKCapabilitySubtasks, @"subtasks", @"REMReminderChangeItem", @"subtaskContext", "@", "", NO},
    {CRKCapabilitySubtasks, @"subtasks", @"REMReminderSubtaskContextChangeItem", @"addReminderChangeItem:", "v", "@", NO},
    {CRKCapabilitySubtasks, @"subtasks", @"REMSaveRequest", @"addReminderWithTitle:toReminderSubtaskContextChangeItem:", "@", "@@", NO},
    {CRKCapabilityHashtags, @"hashtags", @"REMReminderChangeItem", @"hashtagContext", "@", "", NO},
    {CRKCapabilityHashtags, @"hashtags", @"REMReminderHashtagContextChangeItem", @"addHashtagWithType:name:", "@", "q@", NO},
    {CRKCapabilityHashtags, @"hashtags", @"REMReminderHashtagContextChangeItem", @"removeHashtag:", "v", "@", NO},
    {CRKCapabilityFlagged, @"flagged", @"REMReminderChangeItem", @"flaggedContext", "@", "", NO},
    {CRKCapabilityFlagged, @"flagged", @"REMReminderFlaggedContextChangeItem", @"setFlagged:", "v", "q", NO},
    {CRKCapabilityRichURLs, @"rich_urls", @"REMReminderChangeItem", @"attachmentContext", "@", "", NO},
    {CRKCapabilityRichURLs, @"rich_urls", @"REMReminderAttachmentContextChangeItem", @"addURLAttachmentWithURL:", "@", "@", NO},
    {CRKCapabilityListReparent, @"list_reparent", @"REMListChangeItem", @"addReminderChangeItem:", "v", "@", NO},
    {CRKCapabilityEarlyReminders, @"early_reminders", @"REMReminderChangeItem", @"dueDateDeltaAlertContext", "@", "", NO},
    {CRKCapabilityAssignments, @"assignments", @"REMReminderChangeItem", @"assignmentContext", "@", "", NO},
    {CRKCapabilityAssignments, @"assignments", @"REMReminderAssignmentContextChangeItem", @"addAssignmentWithAssigneeID:originatorID:status:", "@", "@@q", NO},
    {CRKCapabilityUrgentAlarms, @"urgent_alarms", @"REMReminderChangeItem", @"urgentAlarmContext", "@", "", NO},
    {CRKCapabilityUrgentAlarms, @"urgent_alarms", @"REMReminderUrgentAlarmContextChangeItem", @"setIsUrgentStateEnabledForCurrentUser:", "v", @encode(BOOL), NO},
    {CRKCapabilitySmartLists, @"smart_lists", @"REMStore", @"fetchCustomSmartListWithObjectID:error:", "@", "@^", NO},
    {CRKCapabilitySmartLists, @"smart_lists", @"REMSmartListChangeItem", @"updateManualOrdering:", "v", "@", NO},
    {CRKCapabilityTemplates, @"templates", @"REMStore", @"fetchTemplateWithObjectID:error:", "@", "@^", NO},
    {CRKCapabilityTemplates, @"templates", @"REMTemplate", @"remObjectID", "@", "", NO},
    {CRKCapabilityTemplates, @"templates", @"REMSaveRequest", @"updateTemplate:", "@", "@", NO},
    {CRKCapabilityRecentlyDeleted, @"recently_deleted", @"REMStore", @"resultFromPerformingSwiftInvocation:parametersData:storages:error:", "@", "@@@^", NO},
    {CRKCapabilityRecentlyDeleted, @"recently_deleted", @"REMStore", @"fetchReminderIncludingMarkedForDeleteWithObjectID:error:", "@", "@^", NO},
    {CRKCapabilityRecentlyDeleted, @"recently_deleted", @"REMStore", @"fetchListIncludingMarkedForDeleteWithObjectID:error:", "@", "@^", NO},
    {CRKCapabilityRecentlyDeleted, @"recently_deleted", @"REMAccountCapabilities", @"supportsRecentlyDeletedList", @encode(BOOL), "", NO},
    {CRKCapabilityRecentlyDeleted, @"recently_deleted", @"REMListChangeItem", @"undeleteRemindersWithoutUndoWithIDs:", "v", "@", NO},
    {CRKCapabilityRecentlyDeleted, @"recently_deleted", @"REMReminderStorage", @"setListID:", "v", "@", NO},
    {CRKCapabilityMessagingTriggers, @"messaging_triggers", @"REMReminderStorage", @"setContactHandles:", "v", "@", NO},
    {CRKCapabilityMessagingTriggers, @"messaging_triggers", @"REMContactRepresentation", @"initWithPhones:emails:", "@", "@@", NO},
    {CRKCapabilityImageAttachments, @"image_attachments", @"REMReminderAttachmentContextChangeItem", @"addImageAttachmentWithData:uti:width:height:", "@", "@@QQ", NO},
    {CRKCapabilityManualOrdering, @"manual_ordering", @"REMList", @"reminderIDsOrdering", "@", "", NO},
    {CRKCapabilityManualOrdering, @"manual_ordering", @"REMList", @"fetchRemindersWithError:", "@", "^", NO},
    {CRKCapabilityManualOrdering, @"manual_ordering", @"REMListChangeItem", @"insertReminderChangeItem:beforeReminderChangeItem:", "v", "@@", NO},
    {CRKCapabilityManualOrdering, @"manual_ordering", @"REMListChangeItem", @"insertReminderChangeItem:afterReminderChangeItem:", "v", "@@", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListSectionsDataView", @"initWithStore:", "@", "@", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMListSectionsDataView", @"fetchListSectionWithReminderID:error:", "@", "@^", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMSaveRequest", @"updateReminder:", "@", "@", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMStore", @"fetchReminderWithDACalendarItemUniqueIdentifier:inList:error:", "@", "@@^", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminder", @"titleAsString", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminder", @"storage", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminder", @"remObjectID", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminder", @"store", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminder", @"attachmentContext", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminder", @"hashtagContext", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminder", @"dueDateDeltaAlertContext", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminder", @"subtaskContext", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"notesAsString", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"dueDateComponents", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"completionDate", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"isCompleted", @encode(BOOL), "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"priority", "Q", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"flagged", "q", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"daCalendarItemUniqueIdentifier", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"listID", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"parentReminderID", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"contactHandles", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMContactRepresentation", @"phones", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMContactRepresentation", @"emails", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"currentAssignment", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMAssignment", @"assigneeID", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderAttachmentContext", @"imageAttachments", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderAttachmentContext", @"fileAttachments", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderAttachmentContext", @"urlAttachments", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMURLAttachment", @"url", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderSubtaskContext", @"fetchRemindersForMovingWithError:", "@", "^", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderSubtaskContext", @"fetchObjectIDsOfCompletedSubtasksWithError:", "@", "^", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderDueDateDeltaAlertContext", @"fetchedCurrentDueDateDeltaAlert", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderDueDateDeltaAlertContext", @"dueDateDeltaAlerts", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderStorage", @"fetchedDueDateDeltaAlerts", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMDueDateDeltaAlert", @"dueDateDelta", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMDueDateDeltaInterval", @"unit", "q", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMDueDateDeltaInterval", @"count", "q", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMReminderHashtagContext", @"hashtags", "@", "", NO},
    {CRKCapabilityCoreStoreReads, @"core_reads", @"REMHashtag", @"name", "@", "", NO},
    {CRKCapabilitySections, @"sections", @"REMListSectionContextChangeItem", @"setShouldUpdateSectionsOrdering:", "v", @encode(BOOL), NO},
    {CRKCapabilitySections, @"sections", @"REMListSectionContextChangeItem", @"setUnsavedSectionIDsOrdering:", "v", "@", NO},
    {CRKCapabilitySectionMembership, @"section_membership", @"REMMembership", @"initWithMemberIdentifier:groupIdentifier:isObsolete:modifiedOn:", "@", "@@B@", NO},
    {CRKCapabilitySectionMembership, @"section_membership", @"REMMemberships", @"initWithMemberships:", "@", "@", NO},
    {CRKCapabilitySubtasks, @"subtasks", @"REMReminderSubtaskContextChangeItem", @"insertReminderChangeItem:afterReminderChangeItem:", "v", "@@", NO},
    {CRKCapabilitySubtasks, @"subtasks", @"REMReminderChangeItem", @"removeFromParentReminder", "v", "", NO},
    {CRKCapabilitySubtasks, @"subtasks", @"REMReminderChangeItem", @"setNotesAsString:", "v", "@", NO},
    {CRKCapabilitySubtasks, @"subtasks", @"REMReminderChangeItem", @"setDueDateComponents:", "v", "@", NO},
    {CRKCapabilitySubtasks, @"subtasks", @"REMReminderStorage", @"setPriority:", "v", "Q", NO},
    {CRKCapabilityHashtags, @"hashtags", @"REMReminderHashtagContextChangeItem", @"removeAllHashtags", "v", "", NO},
    {CRKCapabilityRichURLs, @"rich_urls", @"REMReminderAttachmentContextChangeItem", @"removeURLAttachments", "v", "", NO},
    {CRKCapabilityEarlyReminders, @"early_reminders", @"REMDueDateDeltaInterval", @"initWithUnit:count:", "@", "qq", NO},
    {CRKCapabilityEarlyReminders, @"early_reminders", @"REMReminderDueDateDeltaAlertContextChangeItem", @"addDueDateDeltaAlertWithDueDateDelta:", "@", "@", NO},
    {CRKCapabilityEarlyReminders, @"early_reminders", @"REMReminderDueDateDeltaAlertContextChangeItem", @"removeAllFetchedDueDateDeltaAlerts", "v", "", NO},
    {CRKCapabilityAssignments, @"assignments", @"REMReminderAssignmentContextChangeItem", @"removeAllAssignments", "v", "", NO},
    {CRKCapabilityAssignments, @"assignments", @"REMListShareeContext", @"sharees", "@", "", NO},
    {CRKCapabilityListReparent, @"list_reparent", @"REMSaveRequest", @"_copyReminder:toListChangeItem:", "@", "@@", NO},
    {CRKCapabilityListReparent, @"list_reparent", @"REMSaveRequest", @"_copyReminder:toReminderSubtaskContextChangeItem:", "@", "@@", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMListAppearanceContextChangeItem", @"setBadge:", "v", "@", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMListBadge", @"initWithEmoji:", "@", "@", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMListBadge", @"initWithEmblem:", "@", "@", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMColor", @"initWithDASymbolicColorName:daHexString:ckSymbolicColorName:", "@", "@@@", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMListChangeItem", @"setIsPinned:", "v", @encode(BOOL), NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMListChangeItem", @"sublistContext", "@", "", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMListChangeItem", @"setParentSubContainerID:", "v", "@", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMListSublistContext", @"fetchListsWithError:", "@", "^", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMStore", @"fetchDefaultAccountWithError:", "@", "^", NO},
    {CRKCapabilityListsAndGroups, @"lists_and_groups", @"REMAccountGroupContext", @"fetchGroupsWithError:", "@", "^", NO},
    {CRKCapabilitySmartLists, @"smart_lists", @"REMStore", @"fetchCustomSmartListsWithError:", "@", "^", NO},
    {CRKCapabilitySmartLists, @"smart_lists", @"REMSaveRequest", @"addCustomSmartListWithName:toAccountChangeItem:smartListObjectID:", "@", "@@@", NO},
    {CRKCapabilitySmartLists, @"smart_lists", @"REMSaveRequest", @"updateSmartList:", "@", "@", NO},
    {CRKCapabilitySmartLists, @"smart_lists", @"REMSmartListStorage", @"setFilterData:", "v", "@", NO},
    {CRKCapabilitySmartLists, @"smart_lists", @"REMSmartListChangeItem", @"setIsPinned:", "v", @encode(BOOL), NO},
    {CRKCapabilityTemplates, @"templates", @"REMAccountTemplatesContext", @"fetchTemplatesWithError:", "@", "^", NO},
    {CRKCapabilityTemplates, @"templates", @"REMTemplateConfiguration", @"initWithSourceListID:shouldSaveCompleted:", "@", "@B", NO},
    {CRKCapabilityTemplates, @"templates", @"REMSaveRequest", @"addTemplateWithName:configuration:toAccountChangeItem:", "@", "@@@", NO},
    {CRKCapabilityTemplates, @"templates", @"REMSaveRequest", @"addListUsingTemplate:toAccountChangeItem:", "@", "@@", NO},
    {CRKCapabilityTemplates, @"templates", @"REMTemplateChangeItem", @"removeFromParentAccount", "v", "", NO},
};

static NSError *CRKProbeFailure(CRKProbeEntry entry) {
    NSError *failure = nil;
    CRKVerifySignature(entry.className, entry.selector, entry.classMethod, @(entry.result),
                       2 + strlen(entry.arguments), entry.arguments, &failure);
    return failure;
}

static CRKRuntimeHealthDTO *CRKHealth(BOOL loaded) {
    NSMutableArray *results = [NSMutableArray array];
    CRKCapabilityMask supported = CRKCapabilityNone, failed = CRKCapabilityNone;
    for (size_t i = 0; i < sizeof(probes) / sizeof(*probes); i++) {
        CRKProbeEntry entry = probes[i];
        BOOL available = loaded && !CRKProbeFailure(entry);
        supported |= entry.mask;
        if (!available) { failed |= entry.mask; }
        [results addObject:[[CRKSelectorProbeDTO alloc] initWithCapabilityName:entry.capability
                            className:entry.className selectorName:entry.selector isClassMethod:entry.classMethod
                            available:available optionalProbe:entry.mask == CRKCapabilityUrgentAlarms]];
    }
    return [[CRKRuntimeHealthDTO alloc] initWithFrameworkLoaded:loaded frameworkPath:loaded ? frameworkPath : nil
                          supportedCapabilities:supported & ~failed remStoreInstantiated:NO saveCalled:NO probes:results];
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
    return CRKExecuteWithExceptionFirewall(NULL, ^id(CRKErrorOut error) {
        return CRKHealth(CRKLoadFramework());
    }) ?: CRKHealth(NO);
}

+ (nullable NSString *)normalizeBareUUID:(NSString *)rawIdentifier {
    return CRKExecuteWithExceptionFirewall(NULL, ^id(CRKErrorOut error) {
        NSString *value = [rawIdentifier stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([value.lowercaseString hasPrefix:@"x-apple-reminderkit://"]) {
            NSURLComponents *uri = [NSURLComponents componentsWithString:value];
            if (![uri.host.lowercaseString hasPrefix:@"remcd"] || uri.host.length <= 5
                || uri.user || uri.password || uri.port || uri.query || uri.fragment
                || ![uri.percentEncodedPath hasPrefix:@"/"]) { return nil; }
            value = [uri.percentEncodedPath substringFromIndex:1];
        }
        if (value.length != 36) { return nil; }
        NSString *uuid = [[NSUUID alloc] initWithUUIDString:value].UUIDString;
        return uuid && [uuid caseInsensitiveCompare:value] == NSOrderedSame ? uuid : nil;
    });
}

+ (BOOL)verifySelectorNamed:(NSString *)selectorName
               onClassNamed:(NSString *)className
              isClassMethod:(BOOL)isClassMethod
       expectedReturnPrefix:(nullable NSString *)expectedReturnPrefix
      expectedArgumentCount:(NSInteger)expectedArgumentCount
                      error:(NSError **)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        return CRKVerifySignature(className, selectorName, isClassMethod, expectedReturnPrefix,
                                  expectedArgumentCount, NULL, inner) ? @YES : nil;
    }) != nil;
}

+ (BOOL)simulateExceptionNamed:(NSString *)exceptionName reason:(NSString *)reason error:(NSError **)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        @throw [NSException exceptionWithName:exceptionName reason:reason userInfo:nil];
    }) != nil;
}

- (nullable instancetype)initAndReturnError:(NSError **)error {
    self = [super init];
    if (self) {
        _remStore = CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
            if (!CRKLoadFramework()) {
                return CRKFail(inner, CRKErrorFrameworkLoadFailed, @"Could not load ReminderKit.framework.");
            }
            if (!CRKVerifySignature(@"REMStore", @"init", NO, @"@", 2, "", inner)) { return nil; }
            return [[NSClassFromString(@"REMStore") alloc] init];
        });
        if (!_remStore) { return nil; }
    }
    return self;
}

- (BOOL)preflightCapabilities:(CRKCapabilityMask)requiredMask error:(NSError **)error {
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        CRKCapabilityMask checked = CRKCapabilityNone;
        for (size_t i = 0; i < sizeof(probes) / sizeof(*probes); i++) {
            CRKProbeEntry entry = probes[i];
            if (entry.mask & requiredMask) {
                NSError *failure = CRKProbeFailure(entry);
                if (failure) { *inner = failure; return nil; }
                checked |= entry.mask;
            }
        }
        return checked == requiredMask ? @YES
            : CRKFail(inner, CRKErrorSelectorUnavailable, @"Unknown ReminderKit capability.");
    }) != nil;
}
@end
