#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <substrate.h>

@interface SBFLockScreenDateView : UIView
@end

static CFStringRef const LHDomain = CFSTR("com.netskao.lockscreenheader");
static CFStringRef const LHChanged = CFSTR("com.netskao.lockscreenheader/preferences.changed");
static const void *LHTrackedKey = &LHTrackedKey;
static const void *LHOriginalHiddenKey = &LHOriginalHiddenKey;
static BOOL LHInternalSet = NO;
static void (*LHOrigSetHidden)(id, SEL, BOOL);
static void (*LHOrigInlineSetter)(id, SEL, UIView *);

static BOOL LHSupported(void) {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    return v.majorVersion == 15 || v.majorVersion == 16 ||
        (v.majorVersion == 17 && (v.minorVersion < 3 || (v.minorVersion == 3 && v.patchVersion <= 1)));
}

static BOOL LHEnabled(void) {
    if (!LHSupported()) return NO;
    CFPropertyListRef value = CFPreferencesCopyAppValue(CFSTR("HideHeaderInfo"), LHDomain);
    BOOL enabled = YES;
    if (value) {
        if (CFGetTypeID(value) == CFBooleanGetTypeID()) enabled = CFBooleanGetValue((CFBooleanRef)value);
        else if (CFGetTypeID(value) == CFNumberGetTypeID()) {
            int n = 0; CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &n); enabled = (n != 0);
        }
        CFRelease(value);
    }
    return enabled;
}

static UIView *LHViewForSelector(id object, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (!object || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static UIView *LHViewForIvar(SBFLockScreenDateView *dateView, const char *name) {
    Ivar ivar = class_getInstanceVariable([dateView class], name);
    id value = ivar ? object_getIvar(dateView, ivar) : nil;
    return [value isKindOfClass:UIView.class] ? value : nil;
}

static UIView *LHActiveSubtitleView(SBFLockScreenDateView *dateView) {
    // iOS 16 keeps the currently displayed date/custom subtitle in this ivar.
    // It is a sibling of _timeLabel, not a wrapper around the clock.
    UIView *active = LHViewForIvar(dateView, "_activeSubtitleView");
    if (active) return active;
    return LHViewForIvar(dateView, "_dateSubtitleView");
}

static void LHSetHiddenRaw(UIView *view, BOOL hidden) {
    if (!view || !LHOrigSetHidden) return;
    LHInternalSet = YES;
    LHOrigSetHidden(view, @selector(setHidden:), hidden);
    LHInternalSet = NO;
}

static void LHTrackAndApply(UIView *view) {
    if (!view) return;
    if (!objc_getAssociatedObject(view, LHTrackedKey)) {
        objc_setAssociatedObject(view, LHTrackedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, LHOriginalHiddenKey, @(view.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSNumber *wasHidden = objc_getAssociatedObject(view, LHOriginalHiddenKey);
    LHSetHiddenRaw(view, LHEnabled() ? YES : wasHidden.boolValue);
}

static void LHApplyDateHeader(SBFLockScreenDateView *dateView) {
    if (!dateView) return;
    // Target only the date subtitle and weather views. Never hide arbitrary direct
    // children: the clock and its containers must remain untouched.
    LHTrackAndApply(LHActiveSubtitleView(dateView));
    LHTrackAndApply(LHViewForSelector(dateView, @"inlineComplicationView"));
    LHTrackAndApply(LHViewForSelector(dateView, @"conditionsImageView"));
    LHTrackAndApply(LHViewForSelector(dateView, @"temperatureLabel"));
}

static void LHVisit(UIView *view, Class dateClass) {
    if ([view isKindOfClass:dateClass]) LHApplyDateHeader((SBFLockScreenDateView *)view);
    for (UIView *child in [view.subviews copy]) LHVisit(child, dateClass);
}

static void LHRefresh(void) {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ LHRefresh(); }); return; }
    Class dateClass = NSClassFromString(@"SBFLockScreenDateView");
    if (!dateClass) return;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) LHVisit(window, dateClass);
    }
}

static void LHUIViewSetHidden(id self, SEL cmd, BOOL hidden) {
    UIView *view = (UIView *)self;
    if (!LHInternalSet && objc_getAssociatedObject(view, LHTrackedKey) && LHEnabled()) hidden = YES;
    if (LHOrigSetHidden) LHOrigSetHidden(self, cmd, hidden);
}

%hook SBFLockScreenDateView

- (void)layoutSubviews {
    %orig;
    LHApplyDateHeader(self);
}

- (void)didMoveToSuperview {
    %orig;
    LHApplyDateHeader(self);
}

- (void)didAddSubview:(UIView *)subview {
    %orig;
    // In WeatherDate-style tweaks, the image and temperature are inserted as
    // independent children after the date view has already been laid out.
    LHApplyDateHeader(self);
}

- (void)_updateActiveSubtitleView {
    %orig;
    LHApplyDateHeader(self);
}

- (void)setCustomSubtitleView:(UIView *)view {
    %orig;
    LHApplyDateHeader(self);
}

- (void)setInlineComplicationView:(UIView *)view {
    %orig;
    LHApplyDateHeader(self);
}

%end

static void LHSetInlineComplicationView(id self, SEL cmd, UIView *widget) {
    if (LHOrigInlineSetter) LHOrigInlineSetter(self, cmd, widget);
    LHApplyDateHeader((SBFLockScreenDateView *)self);
}

static void LHPreferencesChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{ LHRefresh(); });
}

%ctor {
    if (!LHSupported()) return;
    %init;
    MSHookMessageEx(UIView.class, @selector(setHidden:), (IMP)LHUIViewSetHidden, (IMP *)&LHOrigSetHidden);
    Class dateClass = NSClassFromString(@"SBFLockScreenDateView");
    SEL inlineSetter = NSSelectorFromString(@"setInlineComplicationView:");
    if (dateClass && [dateClass instancesRespondToSelector:inlineSetter]) {
        MSHookMessageEx(dateClass, inlineSetter, (IMP)LHSetInlineComplicationView, (IMP *)&LHOrigInlineSetter);
    }
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, LHPreferencesChanged,
                                    LHChanged, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    dispatch_async(dispatch_get_main_queue(), ^{ LHRefresh(); });
}
