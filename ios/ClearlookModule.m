#import <React/RCTBridgeModule.h>

// The Objective-C face of ClearlookModule.swift, so React Native finds NativeModules.Clearlook.
@interface RCT_EXTERN_REMAP_MODULE(Clearlook, ClearlookModule, NSObject)
RCT_EXTERN_METHOD(init:(NSString *)key options:(NSDictionary *)options)
RCT_EXTERN_METHOD(track:(NSString *)name props:(NSDictionary *)props)
RCT_EXTERN_METHOD(screen:(NSString *)name props:(NSDictionary *)props)
RCT_EXTERN_METHOD(identify:(NSString *)userId)
RCT_EXTERN_METHOD(reset)
RCT_EXTERN_METHOD(setConsent:(BOOL)analytics replay:(BOOL)replay identify:(BOOL)identify)
RCT_EXTERN_METHOD(optOut)
RCT_EXTERN_METHOD(optIn)
RCT_EXTERN_METHOD(isOptedOut:(RCTPromiseResolveBlock)resolve reject:(RCTPromiseRejectBlock)reject)
RCT_EXTERN_METHOD(addBreadcrumb:(NSString *)message props:(NSDictionary *)props)
RCT_EXTERN_METHOD(flush)
RCT_EXTERN_METHOD(contact:(NSString *)url)
RCT_EXTERN_METHOD(captureError:(NSDictionary *)error)
RCT_EXTERN_METHOD(testCrash)
@end
