#import "CNotesScriptingBridge.h"
#import "Internal/NotesSDEFDeclarations.h"

NSInteger CNSBScriptingBridgeStubVersion(void) { return 1; }

@interface CNSBDelegate : NSObject <SBApplicationDelegate>
@property (nonatomic, strong) NSError *failure;
@property (nonatomic) BOOL inserted;
@property (nonatomic) NSTimeInterval deadline;
@end

@implementation CNSBDelegate
- (id)eventDidFail:(const AppleEvent *)event withError:(NSError *)error {
    if (!self.failure) self.failure = error;
    return nil;
}
@end

typedef SBApplication<NotesApplication> CNSBApp;
static NSError *CNSBFailure(NSString *message) {
    return [NSError errorWithDomain:@"CNotesScriptingBridge" code:1
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static id CNSBRun(NSInteger *status, NSError **error, id (^operation)(CNSBApp *)) {
    CNSBDelegate *delegate = [CNSBDelegate new];
    NSError *failure = nil;
    id result = nil;
    @try {
        CNSBApp *app = (CNSBApp *)[SBApplication applicationWithBundleIdentifier:@"com.apple.Notes"];
        app.sendMode = kAENeverInteract | kAEDoNotPromptForUserConsent | kAEWaitReply;
        app.timeout = 240;
        delegate.deadline = NSProcessInfo.processInfo.systemUptime + 4.0;
        app.delegate = delegate;
        @try {
            if (app) result = operation(app);
        } @finally {
            app.delegate = nil;
        }
        if (!result) failure = CNSBFailure(@"Notes returned no object.");
    } @catch (NSException *exception) {
        failure = CNSBFailure(exception.reason ?: exception.name);
    }
    if (status) *status = delegate.failure.code;
    failure = delegate.failure ?: failure;
    if (failure && delegate.inserted) {
        // A later property get can fail independently of the already accepted insertion.
        failure = [NSError errorWithDomain:@"CNotesScriptingBridge.inserted" code:failure.code
                                  userInfo:@{NSUnderlyingErrorKey: failure,
                                             NSLocalizedDescriptionKey: failure.localizedDescription}];
    }
    if (error) *error = failure;
    return failure ? nil : result;
}

static id<NotesContainer> CNSBContainer(CNSBApp *app, NSString *key, BOOL folder) {
    return [(folder ? app.folders : app.accounts) objectWithID:key];
}

static NSString *CNSBInsertedID(CNSBApp *app, id object) {
    CNSBDelegate *delegate = (CNSBDelegate *)app.delegate;
    if (delegate.failure || !object) return nil;
    delegate.inserted = YES;
    NSInteger remainingTicks = (NSInteger)((delegate.deadline - NSProcessInfo.processInfo.systemUptime) * 60);
    if (remainingTicks < 1) {
        delegate.failure = [NSError errorWithDomain:NSOSStatusErrorDomain code:errAETimeout userInfo:nil];
        return nil;
    }
    app.timeout = MIN(240, remainingTicks);
    return [object id];
}

NSString *CNSBCreateNote(NSString *key, BOOL folder, NSString *body, NSInteger *status, NSError **error) {
    return CNSBRun(status, error, ^id(CNSBApp *app) {
        id<NotesNote> note = [[[app classForScriptingClass:@"note"] alloc] initWithProperties:@{@"body": body}];
        [[CNSBContainer(app, key, folder) notes] addObject:note];
        return CNSBInsertedID(app, note);
    });
}

BOOL CNSBUpdateNote(NSString *key, NSString *title, NSString *body, NSInteger *status, NSError **error) {
    return CNSBRun(status, error, ^id(CNSBApp *app) {
        id<NotesNote> note = [app.notes objectWithID:key];
        // When both are supplied the formatted body already carries the title.
        if (body) [note setBody:body];
        else if (title) [note setName:title];
        return note;
    }) != nil;
}

BOOL CNSBMoveNote(NSString *key, NSString *destination, NSInteger *status, NSError **error) {
    return CNSBRun(status, error, ^id(CNSBApp *app) {
        id<NotesNote> note = [app.notes objectWithID:key];
        [note moveTo:[app.folders objectWithID:destination]];
        return note;
    }) != nil;
}

BOOL CNSBTrashNote(NSString *key, NSInteger *status, NSError **error) {
    return CNSBRun(status, error, ^id(CNSBApp *app) {
        id<NotesNote> note = [app.notes objectWithID:key];
        [note delete];
        return note;
    }) != nil;
}

NSString *CNSBCreateFolder(NSString *key, BOOL parentIsFolder, NSString *name, NSInteger *status, NSError **error) {
    return CNSBRun(status, error, ^id(CNSBApp *app) {
        id<NotesFolder> folder = [[[app classForScriptingClass:@"folder"] alloc] initWithProperties:@{@"name": name}];
        [[CNSBContainer(app, key, parentIsFolder) folders] addObject:folder];
        return CNSBInsertedID(app, folder);
    });
}

BOOL CNSBRenameFolder(NSString *key, NSString *name, NSInteger *status, NSError **error) {
    return CNSBRun(status, error, ^id(CNSBApp *app) {
        id<NotesFolder> folder = [app.folders objectWithID:key];
        [folder setName:name];
        return folder;
    }) != nil;
}

BOOL CNSBTrashFolder(NSString *key, NSInteger *status, NSError **error) {
    return CNSBRun(status, error, ^id(CNSBApp *app) {
        id<NotesFolder> folder = [app.folders objectWithID:key];
        [folder delete];
        return folder;
    }) != nil;
}
