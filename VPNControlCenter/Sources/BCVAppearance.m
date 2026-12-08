#import "BCVAppearance.h"
#import "BCVAppearanceValidation.h"
#import <CoreFoundation/CoreFoundation.h>

NSString * const BCVAppearanceDomain = @"com.brkr1.tweaks.betterccvpn.appearance";
NSString * const BCVAppearanceDidChangeNotification = @"BCVAppearanceDidChangeNotification";
NSString * const BCVCometSizeKey = @"cometSize";
NSString * const BCVCometColorKey = @"cometColor";
NSString * const BCVRippleSizeKey = @"rippleSize";
NSString * const BCVRippleColorKey = @"rippleColor";
NSString * const BCVGlyphSizeKey = @"glyphSize";
NSString * const BCVGlyphOnColorKey = @"glyphOnColor";
NSString * const BCVGlyphOffColorKey = @"glyphOffColor";
NSString * const BCVVectorSizeKey = @"vectorSize";
NSString * const BCVVectorOnColorKey = @"vectorOnColor";
NSString * const BCVVectorOffColorKey = @"vectorOffColor";
static CFStringRef const kBCVDarwinNotification = CFSTR("com.brkr1.tweaks.betterccvpn.appearance.changed");
static NSObject *BCVLock;
static NSDictionary<NSString *, id> *BCVCached;

static NSDictionary<NSString *, id> *BCVDefaults(void) {
    static NSDictionary *values;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        values = @{BCVCometSizeKey:@1.0, BCVRippleSizeKey:@1.0, BCVGlyphSizeKey:@1.0, BCVVectorSizeKey:@1.0,
                   BCVCometColorKey:@"default", BCVRippleColorKey:@"default",
                   BCVGlyphOnColorKey:@"default", BCVGlyphOffColorKey:@"default",
                   BCVVectorOnColorKey:@"default", BCVVectorOffColorKey:@"default"};
    });
    return values;
}
static BOOL BCVIsScaleKey(NSString *key) {
    return [key isEqualToString:BCVCometSizeKey] || [key isEqualToString:BCVRippleSizeKey]
        || [key isEqualToString:BCVGlyphSizeKey] || [key isEqualToString:BCVVectorSizeKey];
}
static double BCVMaximumScale(NSString *key) {
    return ([key isEqualToString:BCVGlyphSizeKey] || [key isEqualToString:BCVVectorSizeKey]) ? 1.5 : 2.0;
}
static NSString *BCVCanonicalColor(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    if ([value isEqualToString:@"default"]) return @"default";
    if ([value length] != 7 && [value length] != 9) return nil;
    NSData *ascii = [value dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
    uint8_t rgba[4];
    if (!ascii || !BCVAppearanceParseHex(ascii.bytes, ascii.length, rgba)) return nil;
    return [value uppercaseString];
}
static id BCVValidatedValue(NSString *key, id value, BOOL fromDisk) {
    if (!BCVDefaults()[key]) return nil;
    if (!BCVIsScaleKey(key)) return BCVCanonicalColor(value);
    if (![value isKindOfClass:NSNumber.class]
        || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return nil;
    double number = [value doubleValue], maximum = BCVMaximumScale(key);
    if (!fromDisk && (!isfinite(number) || number < 0.5 || number > maximum)) return nil;
    return @(BCVAppearanceClampScale(number, maximum));
}
static BOOL BCVSync(void) {
    return CFPreferencesSynchronize((__bridge CFStringRef)BCVAppearanceDomain,
                                    kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
}
static NSDictionary *BCVReadSnapshot(void) {
    BCVSync();
    NSMutableDictionary *values = [BCVDefaults() mutableCopy];
    for (NSString *key in BCVDefaults()) {
        // Exact same tuple as writes/reset. Do NOT inherit NSGlobalDomain via CopyAppValue.
        CFPropertyListRef stored = CFPreferencesCopyValue((__bridge CFStringRef)key,
            (__bridge CFStringRef)BCVAppearanceDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        id value = CFBridgingRelease(stored);
        id validated = BCVValidatedValue(key, value, YES);
        if (validated) values[key] = validated;
    }
    return [values copy];
}
static void BCVDarwinChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                             const void *object, CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    dispatch_async(dispatch_get_main_queue(), ^{ BCVAppearanceReload(); });
}
static void BCVInitialize(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        BCVLock = [NSObject new];
        BCVCached = BCVReadSnapshot();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            BCVDarwinChanged, kBCVDarwinNotification, NULL, CFNotificationSuspensionBehaviorCoalesce);
    });
}
static void BCVPostLocal(BOOL changed) {
    if (!changed) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:BCVAppearanceDidChangeNotification object:nil];
    });
}
NSDictionary<NSString *, id> *BCVAppearanceValues(void) {
    BCVInitialize();
    @synchronized (BCVLock) { return BCVCached; }
}
void BCVAppearanceReload(void) {
    BCVInitialize();
    BOOL changed;
    @synchronized (BCVLock) {
        NSDictionary *next = BCVReadSnapshot();
        changed = ![next isEqualToDictionary:BCVCached];
        BCVCached = next;
    }
    BCVPostLocal(changed);
}
// Batch under a process-local lock, then synchronize once; not a cross-process transaction.
static BOOL BCVWriteChanges(NSDictionary<NSString *, id> *changes) {
    BCVInitialize();
    BOOL success, changed;
    @synchronized (BCVLock) {
        BCVSync();
        NSMutableDictionary *previous = [NSMutableDictionary dictionary];
        for (NSString *key in changes) {
            CFPropertyListRef old = CFPreferencesCopyValue((__bridge CFStringRef)key,
                (__bridge CFStringRef)BCVAppearanceDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
            previous[key] = CFBridgingRelease(old) ?: NSNull.null;
            id value = changes[key];
            CFPreferencesSetValue((__bridge CFStringRef)key,
                value == NSNull.null ? NULL : (__bridge CFPropertyListRef)value,
                (__bridge CFStringRef)BCVAppearanceDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        }
        success = BCVSync();
        if (!success) {
            for (NSString *key in previous) {
                id old = previous[key];
                CFPreferencesSetValue((__bridge CFStringRef)key,
                    old == NSNull.null ? NULL : (__bridge CFPropertyListRef)old,
                    (__bridge CFStringRef)BCVAppearanceDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
            }
            BCVSync();
        }
        NSDictionary *next = BCVReadSnapshot();
        changed = ![next isEqualToDictionary:BCVCached];
        BCVCached = next;
    }
    BCVPostLocal(changed);
    // Always invalidate remote caches, even if both write and best-effort rollback could not sync.
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        kBCVDarwinNotification, NULL, NULL, true);
    return success;
}
BOOL BCVAppearanceSetValues(NSDictionary<NSString *, id> *values) {
    if (![values isKindOfClass:NSDictionary.class] || values.count == 0) return NO;
    NSMutableDictionary<NSString *, id> *validated = [NSMutableDictionary dictionary];
    for (NSString *key in values) {
        if (![key isKindOfClass:NSString.class]) return NO;
        id value = BCVValidatedValue(key, values[key], NO);
        if (!value) return NO;
        validated[key] = value;
    }
    return BCVWriteChanges(validated);
}
BOOL BCVAppearanceSetValue(NSString *key, id value) {
    if (![key isKindOfClass:NSString.class] || !value) return NO;
    return BCVAppearanceSetValues(@{key: value});
}
BOOL BCVAppearanceReset(void) {
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    for (NSString *key in BCVDefaults()) changes[key] = NSNull.null;
    return BCVWriteChanges(changes);
}
UIColor *BCVAppearanceColor(NSString *encoded, UIColor *fallback) {
    NSString *canonical = BCVCanonicalColor(encoded);
    if (!canonical || [canonical isEqualToString:@"default"]) return fallback;
    NSData *ascii = [canonical dataUsingEncoding:NSASCIIStringEncoding];
    uint8_t rgba[4];
    if (!BCVAppearanceParseHex(ascii.bytes, ascii.length, rgba)) return fallback;
    return [UIColor colorWithRed:rgba[0]/255.0 green:rgba[1]/255.0 blue:rgba[2]/255.0 alpha:rgba[3]/255.0];
}
NSString *BCVAppearanceHexFromColor(UIColor *color) {
    CGFloat red = 0, green = 0, blue = 0, alpha = 1;
    UIColor *resolved = [color resolvedColorWithTraitCollection:UITraitCollection.currentTraitCollection];
    if (![resolved getRed:&red green:&green blue:&blue alpha:&alpha]) return @"default";
    unsigned int r = (unsigned int)lround(fmin(1.0, fmax(0.0, red))*255.0);
    unsigned int g = (unsigned int)lround(fmin(1.0, fmax(0.0, green))*255.0);
    unsigned int b = (unsigned int)lround(fmin(1.0, fmax(0.0, blue))*255.0);
    unsigned int a = (unsigned int)lround(fmin(1.0, fmax(0.0, alpha))*255.0);
    return [NSString stringWithFormat:@"#%02X%02X%02X%02X", r, g, b, a];
}
