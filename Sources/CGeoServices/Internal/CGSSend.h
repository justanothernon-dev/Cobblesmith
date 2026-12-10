#import "CGeoServicesBridge.h"

#import <objc/message.h>
#import <objc/runtime.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    CFAbsoluteTime _currentUserTime;
    CFAbsoluteTime _time;
    int _type;
    struct {
        unsigned int currentUserTime : 1;
        unsigned int time : 1;
        unsigned int type : 1;
    } _has;
} CGSTimepoint;

_Static_assert(sizeof(CGSTimepoint) == 24 && offsetof(CGSTimepoint, _has) == 20,
               "CGSTimepoint must match the verified GEOTimepoint layout");

typedef __attribute__((ns_returns_retained)) id _Nullable (*CGSInitObjFn)(
    __attribute__((ns_consumed)) id, SEL, id);
typedef __attribute__((ns_returns_retained)) id _Nullable (*CGSInitObjBoolFn)(
    __attribute__((ns_consumed)) id, SEL, id, BOOL);

typedef void (^CGSRouteHandler)(NSArray * _Nullable routes,
                                NSError * _Nullable error,
                                id _Nullable directionsError);

static NSString *const CGSObjectEncoding = @"@|@|:";
static NSString *const CGSBoolEncoding = @"B|@|:";
static NSString *const CGSInt32Encoding = @"i|@|:";
static NSString *const CGSUInt32Encoding = @"I|@|:";
static NSString *const CGSInt64Encoding = @"q|@|:";
static NSString *const CGSUInt64Encoding = @"Q|@|:";
static NSString *const CGSDoubleEncoding = @"d|@|:";
static NSString *const CGSVoidEncoding = @"v|@|:";
static NSString *const CGSInitObjectEncoding = @"@|@|:|@";
static NSString *const CGSInitObjectBoolEncoding = @"@|@|:|@|B";
static NSString *const CGSObjectWithInt32Encoding = @"@|@|:|i";
static NSString *const CGSVoidWithInt32Encoding = @"v|@|:|i";
static NSString *const CGSVoidWithUInt64Encoding = @"v|@|:|Q";
static NSString *const CGSVoidWithObjectEncoding = @"v|@|:|@";
static NSString *const CGSVoidWithTimepointEncoding = @"v|@|:|{GEOTimepoint=ddi{?=b1b1b1}}";
static NSString *const CGSRequestEncoding = @"@|@|:|@|@?";

static inline NSString * _Nullable CGSMethodEncoding(Method method) {
    char *returnType = method_copyReturnType(method);
    NSMutableString *encoding = nil;
    if (returnType) {
        encoding = [NSMutableString stringWithUTF8String:returnType];
        free(returnType);
    }
    unsigned int argumentCount = method_getNumberOfArguments(method);
    for (unsigned int index = 0; encoding && index < argumentCount; index++) {
        char *argumentType = method_copyArgumentType(method, index);
        if (!argumentType) {
            return nil;
        }
        [encoding appendFormat:@"|%s", argumentType];
        free(argumentType);
    }
    return encoding;
}

static NSError *CGSMakeError(CGSErrorCode code, NSString *message);
static void CGSRaiseError(CGSErrorCode code, NSString *message) __attribute__((noreturn));

static inline NSError * _Nullable CGSVerifyMethod(Method _Nullable method, Class _Nullable cls,
                                                SEL selector, NSString * _Nullable expected) {
    if (!method) {
        NSString *className = cls ? NSStringFromClass(cls) : @"unavailable receiver";
        return CGSMakeError(CGSErrorSelectorUnavailable,
                            [NSString stringWithFormat:@"%@ is unavailable on %@.",
                             NSStringFromSelector(selector), className]);
    }
    if (expected && ![CGSMethodEncoding(method) isEqualToString:expected]) {
        return CGSMakeError(CGSErrorSignatureMismatch,
                            [NSString stringWithFormat:@"%@ has an unexpected signature on %@.",
                             NSStringFromSelector(selector), NSStringFromClass(cls)]);
    }
    return nil;
}

// Callers surround private dispatch with an exception boundary. Validate the actual receiver,
// which can be a different concrete class from the one checked by the passive probe.
static inline SEL CGSRequireMethod(id _Nullable receiver, const char *name, NSString *expected) {
    SEL selector = sel_registerName(name);
    BOOL isClass = object_isClass(receiver);
    Class cls = isClass ? receiver : object_getClass(receiver);
    Method method = isClass ? class_getClassMethod(cls, selector) : class_getInstanceMethod(cls, selector);
    NSError *error = CGSVerifyMethod(method, cls, selector, expected);
    if (error) {
        CGSRaiseError((CGSErrorCode)error.code, error.localizedDescription);
    }
    return selector;
}

static inline id _Nullable CGSObject(id _Nullable receiver, const char *name) {
    SEL selector = CGSRequireMethod(receiver, name, CGSObjectEncoding);
    return ((id (*)(id, SEL))objc_msgSend)(receiver, selector);
}

// Keep the checked encoding and the native return type together for each scalar ABI.
#define CGS_SCALAR_GETTER(function, type, encoding) \
    static inline type function(id receiver, const char *name) { \
        SEL selector = CGSRequireMethod(receiver, name, encoding); \
        return ((type (*)(id, SEL))objc_msgSend)(receiver, selector); \
    }
CGS_SCALAR_GETTER(CGSBool, BOOL, CGSBoolEncoding)
CGS_SCALAR_GETTER(CGSInt32, int32_t, CGSInt32Encoding)
CGS_SCALAR_GETTER(CGSUInt32, uint32_t, CGSUInt32Encoding)
CGS_SCALAR_GETTER(CGSInt64, int64_t, CGSInt64Encoding)
CGS_SCALAR_GETTER(CGSUInt64, uint64_t, CGSUInt64Encoding)
CGS_SCALAR_GETTER(CGSDouble, double, CGSDoubleEncoding)
#undef CGS_SCALAR_GETTER

static inline void CGSVoid(id receiver, const char *name) {
    SEL selector = CGSRequireMethod(receiver, name, CGSVoidEncoding);
    ((void (*)(id, SEL))objc_msgSend)(receiver, selector);
}

static inline id _Nullable CGSInitObject(Class cls, const char *name, id value) {
    id receiver = [cls alloc];
    SEL selector = CGSRequireMethod(receiver, name, CGSInitObjectEncoding);
    return ((CGSInitObjFn)objc_msgSend)(receiver, selector, value);
}

static inline id _Nullable CGSInitObjectBool(Class cls, const char *name, id value, BOOL flag) {
    id receiver = [cls alloc];
    SEL selector = CGSRequireMethod(receiver, name, CGSInitObjectBoolEncoding);
    return ((CGSInitObjBoolFn)objc_msgSend)(receiver, selector, value, flag);
}

static inline id _Nullable CGSObjectWithInt32(id receiver, const char *name, int32_t value) {
    SEL selector = CGSRequireMethod(receiver, name, CGSObjectWithInt32Encoding);
    return ((id (*)(id, SEL, int32_t))objc_msgSend)(receiver, selector, value);
}

#define CGS_SETTER(function, type, encoding) \
    static inline void function(id receiver, const char *name, type value) { \
        SEL selector = CGSRequireMethod(receiver, name, encoding); \
        ((void (*)(id, SEL, type))objc_msgSend)(receiver, selector, value); \
    }
CGS_SETTER(CGSSetInt32, int32_t, CGSVoidWithInt32Encoding)
CGS_SETTER(CGSSetUInt64, uint64_t, CGSVoidWithUInt64Encoding)
CGS_SETTER(CGSSetObject, id, CGSVoidWithObjectEncoding)
CGS_SETTER(CGSSetTimepoint, CGSTimepoint, CGSVoidWithTimepointEncoding)
#undef CGS_SETTER

static inline id _Nullable CGSRequestRoutes(id _Nullable service, id parameters, CGSRouteHandler handler) {
    SEL selector = CGSRequireMethod(service, "requestRoutes:handler:", CGSRequestEncoding);
    return ((id (*)(id, SEL, id, CGSRouteHandler))objc_msgSend)(service, selector, parameters, handler);
}

NS_ASSUME_NONNULL_END
