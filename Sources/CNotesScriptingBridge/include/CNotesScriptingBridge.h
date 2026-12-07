#ifndef CNotesScriptingBridge_h
#define CNotesScriptingBridge_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSInteger CNSBScriptingBridgeStubVersion(void);

FOUNDATION_EXPORT NSString * _Nullable CNSBCreateNote(NSString *containerCoreDataID, BOOL isFolder,
    NSString *htmlBody, NSInteger * _Nullable outAEError, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL CNSBUpdateNote(NSString *noteCoreDataID, NSString * _Nullable newTitle,
    NSString * _Nullable htmlBody, NSInteger * _Nullable outAEError, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL CNSBMoveNote(NSString *noteCoreDataID, NSString *destinationFolderCoreDataID,
    NSInteger * _Nullable outAEError, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL CNSBTrashNote(NSString *noteCoreDataID,
    NSInteger * _Nullable outAEError, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSString * _Nullable CNSBCreateFolder(NSString *parentCoreDataID, BOOL parentIsFolder,
    NSString *name, NSInteger * _Nullable outAEError, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL CNSBRenameFolder(NSString *folderCoreDataID, NSString *newName,
    NSInteger * _Nullable outAEError, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL CNSBTrashFolder(NSString *folderCoreDataID,
    NSInteger * _Nullable outAEError, NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif /* CNotesScriptingBridge_h */
