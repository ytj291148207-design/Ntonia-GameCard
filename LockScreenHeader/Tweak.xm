#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <substrate.h>

@interface SBFLockScreenDateView : UIView
@property(nonatomic, getter=isSubtitleHidden) BOOL subtitleHidden;
@property(nonatomic, retain) UIView *inlineComplicationView;
@property(nonatomic, retain) UIView *customSubtitleView;
@end
@interface SBFLockScreenDateSubtitleView : UIView
@end

static CFStringRef const LHDomain = CFSTR("com.netskao.lockscreenheader");
static CFStringRef const LHChanged = CFSTR("com.netskao.lockscreenheader/preferences.changed");
static const void *LHTrackedKey = &LHTrackedKey;
static const void *LHOriginalHiddenKey = &LHOriginalHiddenKey;
static const void *LHOriginalSubtitleHiddenKey = &LHOriginalSubtitleHiddenKey;
static BOOL LHApplyingHeader = NO;
static BOOL LHApplyingViewHidden = NO;
static BOOL (*LHOrigSetHidden)(id, SEL, BOOL);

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
            int n = 0; CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &n); enabled = n != 0;
        }
        CFRelease(value);
    }
    return enabled;
}

static UIView *LHViewForSelector(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static UIView *LHViewForIvar(SBFLockScreenDateView *view, const char *name) {
    for (Class cls = [view class]; cls; cls = class_getSuperclass(cls)) {
        Ivar ivar = class_getInstanceVariable(cls, name);
        if (!ivar) continue;
        id value = object_getIvar(view, ivar);
        if ([value isKindOfClass:UIView.class]) return value;
    }
    return nil;
}

static UIView *LHClock(SBFLockScreenDateView *view) {
    UIView *clock = LHViewForSelector(view, @"_timeLabel");
    return clock ?: LHViewForIvar(view, "_timeLabel");
}

static BOOL LHContains(UIView *container, UIView *child) {
    return container && child && (container == child || [child isDescendantOfView:container]);
}

static void LHSetHiddenRaw(UIView *view, BOOL hidden) {
    if (!view || !LHOrigSetHidden) return;
    LHApplyingViewHidden = YES;
    LHOrigSetHidden(view, @selector(setHidden:), hidden);
    LHApplyingViewHidden = NO;
}

static void LHTrackAndApply(SBFLockScreenDateView *dateView, UIView *target) {
    if (!dateView || !target) return;
    UIView *clock = LHClock(dateView);
    // Safety invariant: never conceal the clock or any view containing it.
    if (clock && LHContains(target, clock)) return;
    if (!objc_getAssociatedObject(target, LHTrackedKey)) {
        objc_setAssociatedObject(target, LHTrackedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(target, LHOriginalHiddenKey, @(target.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSNumber *original = objc_getAssociatedObject(target, LHOriginalHiddenKey);
    LHSetHiddenRaw(target, LHEnabled() ? YES : original.boolValue);
}

static SBFLockScreenDateView *LHDateAncestor(UIView *view) {
    Class dateClass = NSClassFromString(@"SBFLockScreenDateView");
    for (UIView *p = view; p; p = p.superview) {
        if (dateClass && [p isKindOfClass:dateClass]) return (SBFLockScreenDateView *)p;
    }
    return nil;
}

static void LHTrackKnownSubtitleDescendants(SBFLockScreenDateView *dateView, UIView *root) {
    if (!root) return;
    Class subtitleClass = NSClassFromString(@"SBFLockScreenDateSubtitleView");
    Class alternateClass = NSClassFromString(@"SBFLockScreenAlternateDateLabel");
    if ((subtitleClass && [root isKindOfClass:subtitleClass]) ||
        (alternateClass && [root isKindOfClass:alternateClass])) {
        LHTrackAndApply(dateView, root);
    }
    for (UIView *child in [root.subviews copy]) LHTrackKnownSubtitleDescendants(dateView, child);
}

static void LHApplyDateHeader(SBFLockScreenDateView *view) {
    if (!view || LHApplyingHeader) return;
    LHApplyingHeader = YES;

    // iOS 16 switches among active/date/custom subtitle views. Hide each known
    // subtitle view and its subtitle-class descendants, but do not touch the
    // date-view container or the time label.
    LHTrackAndApply(view, LHViewForIvar(view, "_activeSubtitleView"));
    LHTrackAndApply(view, LHViewForIvar(view, "_dateSubtitleView"));
    LHTrackAndApply(view, LHViewForIvar(view, "_customSubtitleView"));
    LHTrackKnownSubtitleDescendants(view, view);
    LHTrackAndApply(view, LHViewForSelector(view, @"inlineComplicationView"));
    LHTrackAndApply(view, LHViewForSelector(view, @"conditionsImageView"));
    LHTrackAndApply(view, LHViewForSelector(view, @"temperatureLabel"));

    // Native, narrowly scoped fallback; retains the large clock.
    if ([view respondsToSelector:@selector(setSubtitleHidden:)]) {
        if (!objc_getAssociatedObject(view, LHOriginalSubtitleHiddenKey)) {
            objc_setAssociatedObject(view, LHOriginalSubtitleHiddenKey, @(view.isSubtitleHidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSNumber *original = objc_getAssociatedObject(view, LHOriginalSubtitleHiddenKey);
        view.subtitleHidden = LHEnabled() ? YES : original.boolValue;
    }
    LHApplyingHeader = NO;
}

static void LHVisit(UIView *view, Class dateClass) {
    if ([view isKindOfClass:dateClass]) LHApplyDateHeader((SBFLockScreenDateView *)view);
    for (UIView *child in [view.subviews copy]) LHVisit(child, dateClass);
}

static void LHRefresh(void) {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ LHRefresh(); }); return; }
    Class dateClass = NSClassFromString(@"SBFLockScreenDateView");
    if (!dateClass) return;
    UIApplication *application = UIApplication.sharedApplication;
    NSMutableSet<UIWindow *> *windows = [NSMutableSet set];
    for (UIScene *scene in application.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
    }
    // SpringBoard on some iOS 16 builds still exposes its lock-screen windows
    // through UIApplication.windows rather than the app scene registry.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [windows addObjectsFromArray:application.windows ?: @[]];
#pragma clang diagnostic pop
    for (UIWindow *window in windows) LHVisit(window, dateClass);
}

static void LHUIViewSetHidden(id self, SEL cmd, BOOL hidden) {
    UIView *view = (UIView *)self;
    if (!LHApplyingViewHidden && objc_getAssociatedObject(view, LHTrackedKey) && LHEnabled()) hidden = YES;
    if (LHOrigSetHidden) LHOrigSetHidden(self, cmd, hidden);
}

%hook SBFLockScreenDateView

- (void)setSubtitleHidden:(BOOL)hidden { %orig(LHEnabled() ? YES : hidden); }
- (void)layoutSubviews { %orig; LHApplyDateHeader(self); }
- (void)didMoveToSuperview { %orig; LHApplyDateHeader(self); }
- (void)didAddSubview:(UIView *)subview { %orig; LHApplyDateHeader(self); }
- (void)_updateActiveSubtitleView { %orig; LHApplyDateHeader(self); }
- (void)_updateLabels { %orig; LHApplyDateHeader(self); }
- (void)updateFormat { %orig; LHApplyDateHeader(self); }
- (void)setCustomSubtitleView:(UIView *)view { %orig; LHApplyDateHeader(self); }
- (void)setInlineComplicationView:(UIView *)view { %orig; LHApplyDateHeader(self); }

%end

%hook SBFLockScreenDateSubtitleView

- (void)layoutSubviews {
    %orig;
    SBFLockScreenDateView *dateView = LHDateAncestor(self);
    if (dateView && LHEnabled() && !LHApplyingHeader) LHTrackAndApply(dateView, self);
}

- (void)didMoveToSuperview {
    %orig;
    SBFLockScreenDateView *dateView = LHDateAncestor(self);
    if (dateView && !LHApplyingHeader) LHApplyDateHeader(dateView);
}

%end

static void LHPreferencesChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{ LHRefresh(); });
}

%ctor {
    if (!LHSupported()) return;
    %init;
    MSHookMessageEx(UIView.class, @selector(setHidden:), (IMP)LHUIViewSetHidden, (IMP *)&LHOrigSetHidden);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, LHPreferencesChanged,
                                    LHChanged, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    dispatch_async(dispatch_get_main_queue(), ^{ LHRefresh(); });
}
