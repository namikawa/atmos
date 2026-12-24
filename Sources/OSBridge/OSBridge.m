#import "OSBridge.h"
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const char *const kFrameworkPath =
    "/System/Library/PrivateFrameworks/AVFCapture.framework/AVFCapture";

static SEL ReadSelector(void) { return sel_registerName("objectForKey:"); }
static SEL WriteSelector(void) { return sel_registerName("setObject:forKey:"); }
static SEL ImageSelector(void) { return sel_registerName("imageForKey:fillWidth:fillHeight:"); }

static BOOL HasClassMethod(Class cls, SEL selector, const char *expectedTypes) {
    Method method = class_getClassMethod(cls, selector);
    const char *types = method ? method_getTypeEncoding(method) : NULL;
    return types != NULL && strcmp(types, expectedTypes) == 0;
}

static Class DefaultsClass(void) {
    static Class verified;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (dlopen(kFrameworkPath, RTLD_NOW) == NULL) return;
        Class cls = NSClassFromString(@"AVCaptureProprietaryDefaultsSingleton");
        if (HasClassMethod(cls, ReadSelector(), "@24@0:8@16") &&
            HasClassMethod(cls, WriteSelector(), "v32@0:8@16@24") &&
            HasClassMethod(cls, ImageSelector(), "^{__CVBuffer=}32@0:8@16i24i28")) {
            verified = cls;
        }
    });
    return verified;
}

static BOOL Fail(NSString *reason, NSError **error) {
    if (error) {
        *error = [NSError errorWithDomain:@"OSBridge"
                                     code:1
                                 userInfo:@{NSLocalizedDescriptionKey : reason}];
    }
    return NO;
}

@implementation OSBackgroundDefaults

+ (BOOL)checkAvailabilityWithError:(NSError **)error {
    return DefaultsClass() != Nil || Fail(@"macOS の背景設定の窓口を使えません", error);
}

+ (BOOL)readValue:(id _Nullable __autoreleasing *)value
           forKey:(NSString *)key
            error:(NSError **)error {
    if (![self checkAvailabilityWithError:error]) return NO;
    @try {
        *value = ((id (*)(Class, SEL, NSString *))objc_msgSend)(DefaultsClass(), ReadSelector(), key);
        return YES;
    } @catch (NSException *exception) {
        return Fail(@"macOS の背景設定を読み取れません", error);
    }
}

+ (BOOL)writeData:(NSData *)data forKey:(NSString *)key error:(NSError **)error {
    if (![self checkAvailabilityWithError:error]) return NO;
    @try {
        ((void (*)(Class, SEL, id, NSString *))objc_msgSend)(DefaultsClass(), WriteSelector(), data, key);
        return YES;
    } @catch (NSException *exception) {
        return Fail(@"macOS の背景設定に書き込めません", error);
    }
}

+ (CVPixelBufferRef)imageForKey:(NSString *)key width:(int)width height:(int)height {
    if (DefaultsClass() == Nil) return NULL;
    @try {
        return ((CVPixelBufferRef (*)(Class, SEL, NSString *, int, int))objc_msgSend)(
            DefaultsClass(), ImageSelector(), key, width, height);
    } @catch (NSException *exception) {
        return NULL;
    }
}

@end
