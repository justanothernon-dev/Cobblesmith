// Sources/CReminderKit/Internal/REMPrivateDeclarations.h
// Internal-only declarations for dynamically loaded ReminderKit.framework classes.
// Never expose this header through Sources/CReminderKit/include/.

#import <Foundation/Foundation.h>
#import "CReminderKitBridge.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSError *CRKMakeError(CRKErrorCode code, NSString *message);

NS_ASSUME_NONNULL_END
