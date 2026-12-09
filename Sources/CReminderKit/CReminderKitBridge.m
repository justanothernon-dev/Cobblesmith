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
        } @catch (CRKOperationFailure *failure) {
            error = failure.userInfo[NSUnderlyingErrorKey];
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

// Doctor inspects class metadata without opening a store.
typedef struct {
    NSString * __unsafe_unretained capability;
    NSString * __unsafe_unretained className;
    NSString * __unsafe_unretained selector;
    const char *result;
    const char *arguments;
    BOOL classMethod;
    // Nested value readers keep their doctor feature name and share the pre-save check.
    BOOL usedByReadbackHelper;
} CRKProbeEntry;

static const CRKProbeEntry probes[] = {
    {@"core_reads", @"REMStore", @"init", "@", "", NO},
    {@"core_reads", @"REMStore", @"fetchAccountsWithError:", "@", "^", NO},
    {@"core_reads", @"REMStore", @"fetchListWithObjectID:error:", "@", "@^", NO},
    {@"core_reads", @"REMStore", @"fetchReminderWithObjectID:error:", "@", "@^", NO, YES},
    {@"core_reads", @"REMAccount", @"fetchListsAndSublistsWithError:", "@", "^", NO},
    {@"core_reads", @"REMAccount", @"remObjectID", "@", "", NO},
    {@"core_reads", @"REMAccount", @"capabilities", "@", "", NO},
    {@"core_reads", @"REMAccountCapabilities", @"supportsMoveAcrossSharedLists", @encode(BOOL), "", NO},
    {@"core_reads", @"REMAccount", @"storage", "@", "", NO},
    {@"core_reads", @"REMAccountStorage", @"name", "@", "", NO},
    {@"core_reads", @"REMObjectID", @"objectIDWithURL:", "@", "@", YES, YES},
    {@"core_reads", @"REMObjectID", @"uuid", "@", "", NO, YES},
    {@"core_reads", @"REMList", @"storage", "@", "", NO},
    {@"core_reads", @"REMList", @"remObjectID", "@", "", NO},
    {@"core_reads", @"REMList", @"isShared", @encode(BOOL), "", NO},
    {@"core_reads", @"REMList", @"isSharedToMe", @encode(BOOL), "", NO},
    {@"core_reads", @"REMList", @"isPinned", @encode(BOOL), "", NO},
    {@"core_reads", @"REMListStorage", @"isGroup", @encode(BOOL), "", NO},
    {@"core_reads", @"REMListStorage", @"name", "@", "", NO},
    {@"core_reads", @"REMListStorage", @"parentListID", "@", "", NO},
    {@"core_reads", @"REMListStorage", @"badgeEmblem", "@", "", NO},
    {@"core_reads", @"REMListStorage", @"color", "@", "", NO},
    {@"core_reads", @"REMColor", @"ckSymbolicColorName", "@", "", NO},
    {@"core_reads", @"REMSaveRequest", @"initWithStore:", "@", "@", NO},
    {@"core_reads", @"REMSaveRequest", @"saveSynchronouslyWithError:", @encode(BOOL), "^", NO},
    {@"core_reads", @"REMStore", @"fetchListSectionsWithListObjectID:error:", "@", "@^", NO},
    {@"sections", @"REMListSection", @"remObjectID", "@", "", NO, YES},
    {@"sections", @"REMListSection", @"storage", "@", "", NO, YES},
    {@"sections", @"REMListSectionStorage", @"displayName", "@", "", NO, YES},
    {@"sections", @"REMListSectionStorage", @"setDisplayName:", "v", "@", NO},
    {@"sections", @"REMListSectionChangeItem", @"storage", "@", "", NO},
    {@"sections", @"REMListSectionStorage", @"remObjectID", "@", "", NO},
    {@"sections", @"REMListSectionChangeItem", @"removeFromList", "v", "", NO},
    {@"sections", @"REMSaveRequest", @"updateList:", "@", "@", NO},
    {@"sections", @"REMListChangeItem", @"sectionsContextChangeItem", "@", "", NO},
    {@"sections", @"REMSaveRequest", @"addListSectionWithDisplayName:toListSectionContextChangeItem:", "@", "@@", NO},
    {@"sections", @"REMSaveRequest", @"updateListSection:", "@", "@", NO},
    {@"lists_and_groups", @"REMAccountChangeItem", @"groupContext", "@", "", NO},
    {@"lists_and_groups", @"REMAccountGroupContextChangeItem", @"accountChangeItem", "@", "", NO},
    {@"lists_and_groups", @"REMSaveRequest", @"addGroupWithName:toAccountGroupContextChangeItem:", "@", "@@", NO},
    {@"section_membership", @"REMListSectionContextChangeItem", @"setUnsavedMembershipsOfRemindersInSections:", "v", "@", NO},
    {@"subtasks", @"REMReminderChangeItem", @"subtaskContext", "@", "", NO},
    {@"subtasks", @"REMReminderSubtaskContextChangeItem", @"addReminderChangeItem:", "v", "@", NO},
    {@"subtasks", @"REMSaveRequest", @"addReminderWithTitle:toReminderSubtaskContextChangeItem:", "@", "@@", NO},
    {@"hashtags", @"REMReminderChangeItem", @"hashtagContext", "@", "", NO},
    {@"hashtags", @"REMReminderHashtagContextChangeItem", @"addHashtagWithType:name:", "@", "q@", NO},
    {@"hashtags", @"REMReminderHashtagContextChangeItem", @"removeHashtag:", "v", "@", NO},
    {@"flagged", @"REMReminderChangeItem", @"flaggedContext", "@", "", NO},
    {@"flagged", @"REMReminderFlaggedContextChangeItem", @"setFlagged:", "v", "q", NO},
    {@"rich_urls", @"REMReminderChangeItem", @"attachmentContext", "@", "", NO},
    {@"rich_urls", @"REMReminderAttachmentContextChangeItem", @"addURLAttachmentWithURL:", "@", "@", NO},
    {@"list_reparent", @"REMListChangeItem", @"addReminderChangeItem:", "v", "@", NO},
    {@"early_reminders", @"REMReminderChangeItem", @"dueDateDeltaAlertContext", "@", "", NO},
    {@"assignments", @"REMReminderChangeItem", @"assignmentContext", "@", "", NO},
    {@"assignments", @"REMReminderAssignmentContextChangeItem", @"addAssignmentWithAssigneeID:originatorID:status:", "@", "@@q", NO},
    {@"urgent_alarms", @"REMReminderChangeItem", @"urgentAlarmContext", "@", "", NO},
    {@"urgent_alarms", @"REMReminderUrgentAlarmContextChangeItem", @"setIsUrgentStateEnabledForCurrentUser:", "v", @encode(BOOL), NO},
    {@"smart_lists", @"REMStore", @"fetchCustomSmartListWithObjectID:error:", "@", "@^", NO},
    {@"smart_lists", @"REMSmartListChangeItem", @"updateManualOrdering:", "v", "@", NO},
    {@"templates", @"REMStore", @"fetchTemplateWithObjectID:error:", "@", "@^", NO},
    {@"templates", @"REMTemplate", @"remObjectID", "@", "", NO},
    {@"templates", @"REMSaveRequest", @"updateTemplate:", "@", "@", NO},
    {@"recently_deleted", @"REMStore", @"resultFromPerformingSwiftInvocation:parametersData:storages:error:", "@", "@@@^", NO},
    {@"recently_deleted", @"REMStore", @"fetchReminderIncludingMarkedForDeleteWithObjectID:error:", "@", "@^", NO},
    {@"recently_deleted", @"REMStore", @"fetchListIncludingMarkedForDeleteWithObjectID:error:", "@", "@^", NO},
    {@"recently_deleted", @"REMAccountCapabilities", @"supportsRecentlyDeletedList", @encode(BOOL), "", NO},
    {@"recently_deleted", @"REMListChangeItem", @"undeleteRemindersWithoutUndoWithIDs:", "v", "@", NO},
    {@"recently_deleted", @"REMReminderStorage", @"setListID:", "v", "@", NO},
    {@"messaging_triggers", @"REMReminderStorage", @"setContactHandles:", "v", "@", NO},
    {@"messaging_triggers", @"REMContactRepresentation", @"initWithPhones:emails:", "@", "@@", NO},
    {@"image_attachments", @"REMReminderAttachmentContextChangeItem", @"addImageAttachmentWithData:uti:width:height:", "@", "@@QQ", NO},
    {@"manual_ordering", @"REMList", @"reminderIDsOrdering", "@", "", NO},
    {@"manual_ordering", @"REMList", @"fetchRemindersWithError:", "@", "^", NO},
    {@"manual_ordering", @"REMListChangeItem", @"insertReminderChangeItem:beforeReminderChangeItem:", "v", "@@", NO},
    {@"manual_ordering", @"REMListChangeItem", @"insertReminderChangeItem:afterReminderChangeItem:", "v", "@@", NO},
    {@"mutation_readback", @"REMListSectionsDataView", @"initWithStore:", "@", "@", NO},
    {@"mutation_readback", @"REMListSectionsDataView", @"fetchListSectionWithReminderID:error:", "@", "@^", NO},
    {@"core_reads", @"REMSaveRequest", @"updateReminder:", "@", "@", NO},
    {@"mutation_readback", @"REMReminder", @"titleAsString", "@", "", NO},
    {@"mutation_readback", @"REMReminder", @"storage", "@", "", NO},
    {@"mutation_readback", @"REMReminder", @"remObjectID", "@", "", NO},
    {@"core_reads", @"REMReminder", @"store", "@", "", NO, YES},
    {@"mutation_readback", @"REMReminder", @"attachmentContext", "@", "", NO},
    {@"mutation_readback", @"REMReminder", @"hashtagContext", "@", "", NO},
    {@"mutation_readback", @"REMReminder", @"dueDateDeltaAlertContext", "@", "", NO},
    {@"mutation_readback", @"REMReminder", @"subtaskContext", "@", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"notesAsString", "@", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"dueDateComponents", "@", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"completionDate", "@", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"isCompleted", @encode(BOOL), "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"priority", "Q", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"flagged", "q", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"listID", "@", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"parentReminderID", "@", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"contactHandles", "@", "", NO},
    {@"messaging_triggers", @"REMContactRepresentation", @"phones", "@", "", NO, YES},
    {@"messaging_triggers", @"REMContactRepresentation", @"emails", "@", "", NO, YES},
    {@"mutation_readback", @"REMReminderStorage", @"currentAssignment", "@", "", NO},
    {@"assignments", @"REMAssignment", @"assigneeID", "@", "", NO, YES},
    {@"mutation_readback", @"REMReminderAttachmentContext", @"imageAttachments", "@", "", NO},
    {@"mutation_readback", @"REMReminderAttachmentContext", @"fileAttachments", "@", "", NO},
    {@"mutation_readback", @"REMReminderAttachmentContext", @"urlAttachments", "@", "", NO},
    {@"rich_urls", @"REMURLAttachment", @"url", "@", "", NO, YES},
    {@"mutation_readback", @"REMReminderSubtaskContext", @"fetchRemindersForMovingWithError:", "@", "^", NO},
    {@"mutation_readback", @"REMReminderSubtaskContext", @"fetchObjectIDsOfCompletedSubtasksWithError:", "@", "^", NO},
    {@"early_reminders", @"REMReminderDueDateDeltaAlertContext", @"fetchedCurrentDueDateDeltaAlert", "@", "", NO, YES},
    {@"early_reminders", @"REMReminderDueDateDeltaAlertContext", @"dueDateDeltaAlerts", "@", "", NO, YES},
    {@"early_reminders", @"REMReminderStorage", @"fetchedDueDateDeltaAlerts", "@", "", NO, YES},
    {@"early_reminders", @"REMDueDateDeltaAlert", @"dueDateDelta", "@", "", NO, YES},
    {@"early_reminders", @"REMDueDateDeltaInterval", @"unit", "q", "", NO, YES},
    {@"early_reminders", @"REMDueDateDeltaInterval", @"count", "q", "", NO, YES},
    {@"mutation_readback", @"REMReminderHashtagContext", @"hashtags", "@", "", NO},
    {@"hashtags", @"REMHashtag", @"name", "@", "", NO, YES},
    {@"sections", @"REMListSectionContextChangeItem", @"setShouldUpdateSectionsOrdering:", "v", @encode(BOOL), NO},
    {@"sections", @"REMListSectionContextChangeItem", @"setUnsavedSectionIDsOrdering:", "v", "@", NO},
    {@"section_membership", @"REMMembership", @"initWithMemberIdentifier:groupIdentifier:isObsolete:modifiedOn:", "@", "@@B@", NO},
    {@"section_membership", @"REMMemberships", @"initWithMemberships:", "@", "@", NO},
    {@"subtasks", @"REMReminderSubtaskContextChangeItem", @"insertReminderChangeItem:afterReminderChangeItem:", "v", "@@", NO},
    {@"subtasks", @"REMReminderChangeItem", @"removeFromParentReminder", "v", "", NO},
    {@"subtasks", @"REMReminderChangeItem", @"setNotesAsString:", "v", "@", NO},
    {@"subtasks", @"REMReminderChangeItem", @"setDueDateComponents:", "v", "@", NO},
    {@"subtasks", @"REMReminderStorage", @"setPriority:", "v", "Q", NO},
    {@"hashtags", @"REMReminderHashtagContextChangeItem", @"removeAllHashtags", "v", "", NO},
    {@"rich_urls", @"REMReminderAttachmentContextChangeItem", @"removeURLAttachments", "v", "", NO},
    {@"early_reminders", @"REMDueDateDeltaInterval", @"initWithUnit:count:", "@", "qq", NO},
    {@"early_reminders", @"REMReminderDueDateDeltaAlertContextChangeItem", @"addDueDateDeltaAlertWithDueDateDelta:", "@", "@", NO},
    {@"early_reminders", @"REMReminderDueDateDeltaAlertContextChangeItem", @"removeAllFetchedDueDateDeltaAlerts", "v", "", NO},
    {@"assignments", @"REMReminderAssignmentContextChangeItem", @"removeAllAssignments", "v", "", NO},
    {@"assignments", @"REMListShareeContext", @"sharees", "@", "", NO},
    {@"lists_and_groups", @"REMListAppearanceContextChangeItem", @"setBadge:", "v", "@", NO},
    {@"lists_and_groups", @"REMListBadge", @"initWithEmoji:", "@", "@", NO},
    {@"lists_and_groups", @"REMListBadge", @"initWithEmblem:", "@", "@", NO},
    {@"lists_and_groups", @"REMColor", @"initWithDASymbolicColorName:daHexString:ckSymbolicColorName:", "@", "@@@", NO},
    {@"lists_and_groups", @"REMListChangeItem", @"setIsPinned:", "v", @encode(BOOL), NO},
    {@"lists_and_groups", @"REMListChangeItem", @"sublistContext", "@", "", NO},
    {@"lists_and_groups", @"REMListChangeItem", @"setParentSubContainerID:", "v", "@", NO},
    {@"lists_and_groups", @"REMListSublistContext", @"fetchListsWithError:", "@", "^", NO},
    {@"lists_and_groups", @"REMStore", @"fetchDefaultAccountWithError:", "@", "^", NO},
    {@"lists_and_groups", @"REMAccountGroupContext", @"fetchGroupsWithError:", "@", "^", NO},
    {@"smart_lists", @"REMStore", @"fetchCustomSmartListsWithError:", "@", "^", NO},
    {@"smart_lists", @"REMSaveRequest", @"addCustomSmartListWithName:toAccountChangeItem:smartListObjectID:", "@", "@@@", NO},
    {@"smart_lists", @"REMSaveRequest", @"updateSmartList:", "@", "@", NO},
    {@"smart_lists", @"REMSmartListStorage", @"setFilterData:", "v", "@", NO},
    {@"smart_lists", @"REMSmartListChangeItem", @"setIsPinned:", "v", @encode(BOOL), NO},
    {@"templates", @"REMAccountTemplatesContext", @"fetchTemplatesWithError:", "@", "^", NO},
    {@"templates", @"REMTemplateConfiguration", @"initWithSourceListID:shouldSaveCompleted:", "@", "@B", NO},
    {@"templates", @"REMSaveRequest", @"addTemplateWithName:configuration:toAccountChangeItem:", "@", "@@@", NO},
    {@"templates", @"REMSaveRequest", @"addListUsingTemplate:toAccountChangeItem:", "@", "@@", NO},
    {@"templates", @"REMTemplateChangeItem", @"removeFromParentAccount", "v", "", NO},
    {@"core_reads", @"REMStore", @"fetchDefaultListWithError:", "@", "^", NO},
    {@"core_reads", @"REMList", @"fetchRemindersAndSubtasksWithError:", "@", "^", NO},
    {@"core_reads", @"REMList", @"fetchRemindersCountWithError:", "@", "^", NO},
    {@"reminder_writes", @"REMSaveRequest", @"addReminderWithTitle:toListChangeItem:", "@", "@@", NO},
    {@"reminder_writes", @"REMSaveRequest", @"setCloneCompletedRecurrentRemindersAtSave:", "v", "B", NO},
    {@"reminder_writes", @"REMReminderChangeItem", @"setTitleAsString:", "v", "@", NO},
    {@"reminder_writes", @"REMReminderStorage", @"setStartDateComponents:", "v", "@", NO},
    {@"reminder_writes", @"REMReminderChangeItem", @"setCompleted:", "v", "B", NO},
    {@"reminder_writes", @"REMReminderChangeItem", @"removeFromList", "v", "", NO},
    {@"reminder_writes", @"REMReminderChangeItem", @"storage", "@", "", NO},
    {@"hashtags", @"REMReminderHashtagContextChangeItem", @"hashtags", "@", "", NO},
    {@"lists_and_groups", @"REMListChangeItem", @"removeFromParent", "v", "", NO},
    {@"lists_and_groups", @"REMListChangeItem", @"storage", "@", "", NO},
    {@"lists_and_groups", @"REMListStorage", @"setName:", "v", "@", NO},
    {@"alarms", @"REMReminderChangeItem", @"addAlarmWithTrigger:", "@", "@", NO},
    {@"alarms", @"REMReminderChangeItem", @"removeAlarm:", "v", "@", NO},
    {@"alarms", @"REMReminderChangeItem", @"removeAllAlarms", "v", "", NO},
    {@"alarms", @"REMAlarmDateTrigger", @"initWithDateComponents:", "@", "@", NO},
    {@"alarms", @"REMAlarmTimeIntervalTrigger", @"initWithTimeInterval:", "@", "d", NO},
    {@"alarms", @"REMAlarmLocationTrigger", @"initWithStructuredLocation:proximity:", "@", "@q", NO},
    {@"alarms", @"REMStructuredLocation", @"initWithTitle:", "@", "@", NO},
    {@"alarms", @"REMStructuredLocation", @"setLatitude:", "v", "d", NO},
    {@"alarms", @"REMStructuredLocation", @"setLongitude:", "v", "d", NO},
    {@"alarms", @"REMStructuredLocation", @"setRadius:", "v", "d", NO},
    {@"recurrence", @"REMReminderChangeItem", @"removeAllRecurrenceRules", "v", "", NO},
    {@"recurrence", @"REMReminderChangeItem", @"addRecurrenceRuleWithFrequency:interval:daysOfTheWeek:daysOfTheMonth:monthsOfTheYear:weeksOfTheYear:daysOfTheYear:setPositions:end:", "@", "qq@@@@@@@", NO},
    {@"recurrence", @"REMRecurrenceDayOfWeek", @"dayOfWeek:weekNumber:", "@", "qq", YES},
    {@"recurrence", @"REMRecurrenceEnd", @"recurrenceEndWithEndDate:", "@", "@", YES},
    {@"recurrence", @"REMRecurrenceEnd", @"recurrenceEndWithOccurrenceCount:", "@", "Q", YES},
    {@"mutation_readback", @"REMReminderStorage", @"startDateComponents", "@", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"allDay", "B", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"alarms", "@", "", NO},
    {@"mutation_readback", @"REMReminderStorage", @"recurrenceRules", "@", "", NO},
    {@"mutation_readback", @"REMAlarm", @"trigger", "@", "", NO},
    {@"alarms", @"REMAlarmDateTrigger", @"dateComponents", "@", "", NO, YES},
    {@"alarms", @"REMAlarmTimeIntervalTrigger", @"timeInterval", "d", "", NO, YES},
    {@"alarms", @"REMAlarmLocationTrigger", @"structuredLocation", "@", "", NO, YES},
    {@"alarms", @"REMAlarmLocationTrigger", @"proximity", "q", "", NO, YES},
    {@"alarms", @"REMStructuredLocation", @"title", "@", "", NO, YES},
    {@"alarms", @"REMStructuredLocation", @"latitude", "d", "", NO, YES},
    {@"alarms", @"REMStructuredLocation", @"longitude", "d", "", NO, YES},
    {@"alarms", @"REMStructuredLocation", @"radius", "d", "", NO, YES},
    {@"recurrence", @"REMRecurrenceRule", @"frequency", "q", "", NO, YES},
    {@"recurrence", @"REMRecurrenceRule", @"interval", "q", "", NO, YES},
    {@"recurrence", @"REMRecurrenceRule", @"daysOfTheWeek", "@", "", NO, YES},
    {@"recurrence", @"REMRecurrenceRule", @"daysOfTheMonth", "@", "", NO, YES},
    {@"recurrence", @"REMRecurrenceRule", @"monthsOfTheYear", "@", "", NO, YES},
    {@"recurrence", @"REMRecurrenceRule", @"setPositions", "@", "", NO, YES},
    {@"recurrence", @"REMRecurrenceRule", @"recurrenceEnd", "@", "", NO, YES},
    {@"recurrence", @"REMRecurrenceEnd", @"endDate", "@", "", NO, YES},
    {@"recurrence", @"REMRecurrenceEnd", @"occurrenceCount", "Q", "", NO, YES},
    {@"recurrence", @"REMRecurrenceDayOfWeek", @"dayOfTheWeek", "q", "", NO, YES},
    {@"recurrence", @"REMRecurrenceDayOfWeek", @"weekNumber", "q", "", NO, YES},
    {@"core_reads", @"REMStore", @"fetchReminderWithObjectID:fetchOptions:error:", "@", "@@^", NO, YES},
    {@"early_reminders", @"REMReminderFetchOptions", @"fetchOptionsIncludingDueDateDeltaAlerts", "@", "", YES, YES},
    {@"image_attachments", @"REMFileAttachment", @"fileURL", "@", "", NO, YES},
    {@"early_reminders", @"REMReminderStorage", @"hasUnfetchedDueDateDeltaAlerts", "B", "", NO},
    {@"urgent_alarms", @"REMReminderStorage", @"isUrgentStateEnabledForCurrentUser", "B", "", NO},
    {@"image_attachments", @"REMFileAttachment", @"uti", "@", "", NO},
    {@"image_attachments", @"REMFileAttachment", @"fileSize", "Q", "", NO},
    {@"image_attachments", @"REMImageAttachment", @"width", "Q", "", NO},
    {@"image_attachments", @"REMImageAttachment", @"height", "Q", "", NO},
    {@"recently_deleted", @"REMObjectID", @"entityName", "@", "", NO},
};

static NSError *CRKProbeFailure(CRKProbeEntry entry) {
    NSError *failure = nil;
    CRKVerifySignature(entry.className, entry.selector, entry.classMethod, @(entry.result),
                       2 + strlen(entry.arguments), entry.arguments, &failure);
    return failure;
}

NS_ASSUME_NONNULL_BEGIN

@interface CRKSelectorProbeDTO ()
@property (nonatomic, copy) NSString *capabilityName;
@property (nonatomic, copy) NSString *className;
@property (nonatomic, copy) NSString *selectorName;
@property (nonatomic, assign) BOOL isClassMethod;
@property (nonatomic, assign) BOOL available;
@property (nonatomic, assign) BOOL optionalProbe;
@end
@implementation CRKSelectorProbeDTO
@end
@interface CRKRuntimeHealthDTO ()
@property (nonatomic, assign) BOOL frameworkLoaded;
@property (nonatomic, copy, nullable) NSString *frameworkPath;
@property (nonatomic, copy) NSArray<CRKSelectorProbeDTO *> *probes;
@end
@implementation CRKRuntimeHealthDTO
@end

NS_ASSUME_NONNULL_END

static CRKRuntimeHealthDTO *CRKHealth(BOOL loaded) {
    NSMutableArray *results = [NSMutableArray array];
    for (size_t i = 0; i < sizeof(probes) / sizeof(*probes); i++) {
        CRKProbeEntry entry = probes[i];
        CRKSelectorProbeDTO *probe = [CRKSelectorProbeDTO new];
        probe.capabilityName = entry.capability;
        probe.className = entry.className;
        probe.selectorName = entry.selector;
        probe.isClassMethod = entry.classMethod;
        probe.available = loaded && !CRKProbeFailure(entry);
        probe.optionalProbe = [entry.capability isEqual:@"urgent_alarms"];
        [results addObject:probe];
    }
    CRKRuntimeHealthDTO *health = [CRKRuntimeHealthDTO new];
    health.frameworkLoaded = loaded;
    health.frameworkPath = loaded ? frameworkPath : nil;
    health.probes = results;
    return health;
}

@implementation CRKListAppearanceSpec
@end

@implementation CRKReminderMutationSpec
@end

static NSError *CRKMutationReadbackFailure(NSError *(^check)(CRKProbeEntry)) {
    for (size_t i = 0; i < sizeof(probes) / sizeof(*probes); i++) {
        if (!probes[i].usedByReadbackHelper && ![probes[i].capability isEqual:@"mutation_readback"]) continue;
        NSError *failure = check(probes[i]);
        if (failure) return failure;
    }
    return nil;
}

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

- (nullable instancetype)initAndReturnError:(NSError **)error {
    self = [super init];
    if (self) {
        _remStore = CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
            if (!CRKLoadFramework()) {
                return CRKFail(inner, CRKErrorFrameworkLoadFailed, @"Could not load ReminderKit.framework.");
            }
            return CRKOpenStore();
        });
        if (!_remStore) { return nil; }
    }
    return self;
}

- (BOOL)verifyMutationReadback:(NSError **)error {
    if (_verifiedMutationReadback) return YES;
    NSError *failure = CRKMutationReadbackFailure(^NSError *(CRKProbeEntry entry) {
        return CRKProbeFailure(entry);
    });
    if (failure) {
        if (error) *error = failure;
        return NO;
    }
    _verifiedMutationReadback = YES;
    return YES;
}
@end

@implementation CRKReminderBridge (CRKTestHooks)
#if DEBUG
+ (BOOL)testMutationReadbackWithMissingCapability:(NSString *)capability error:(NSError **)error {
    NSError *failure = CRKMutationReadbackFailure(^NSError *(CRKProbeEntry entry) {
        return [entry.capability isEqual:capability] ? CRKMakeError(CRKErrorSelectorUnavailable, entry.selector) : nil;
    });
    if (error) *error = failure;
    return failure == nil;
}
#endif


+ (BOOL)verifySelectorNamed:(NSString *)selectorName
               onClassNamed:(NSString *)className
              isClassMethod:(BOOL)isClassMethod
       expectedReturnPrefix:(nullable NSString *)expectedReturnPrefix
      expectedArgumentCount:(NSInteger)expectedArgumentCount
                      error:(NSError **)error {
#if DEBUG
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        return CRKVerifySignature(className, selectorName, isClassMethod, expectedReturnPrefix,
                                  expectedArgumentCount, NULL, inner) ? @YES : nil;
    }) != nil;
#else
    if (error) *error = CRKMakeError(CRKErrorPreconditionFailed, @"Test hooks require a debug build.");
    return NO;
#endif
}

+ (BOOL)simulateExceptionNamed:(NSString *)exceptionName reason:(NSString *)reason error:(NSError **)error {
#if DEBUG
    return CRKExecuteWithExceptionFirewall(error, ^id(CRKErrorOut inner) {
        @throw [NSException exceptionWithName:exceptionName reason:reason userInfo:nil];
    }) != nil;
#else
    if (error) *error = CRKMakeError(CRKErrorPreconditionFailed, @"Test hooks require a debug build.");
    return NO;
#endif
}
@end
