#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <substrate.h>

@interface SBFLockScreenDateView : UIView
@property(nonatomic, getter=isSubtitleHidden) BOOL subtitleHidden;
@property(nonatomic, retain) UIView *inlineComplicationView;
@end

static CFStringRef const LHDomain = CFSTR("com.netskao.lockscreenheader");
static CFStringRef const LHChanged = CFSTR("com.netskao.lockscreenheader/preferences.changed");
static const void *LHDesiredHiddenKey = &LHDesiredHiddenKey;
static const void *LHTrackedHeaderViewKey = &LHTrackedHeaderViewKey;
static const void *LHRequestedSubtitleKey = &LHRequestedSubtitleKey;
static BOOL LHSystemSetterActive = NO;
static BOOL LHRawVisibilityChange = NO;
static BOOL LHEnabled(void);
static void (*LHOrigUIViewSetHidden)(id, SEL, BOOL);
static void (*LHOrigInlineSetter)(id, SEL, UIView *);

static BOOL LHSystemSupported(void) {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    if (v.majorVersion < 15 || v.majorVersion > 17) return NO;
    if (v.majorVersion == 17 && v.minorVersion > 3) return NO;
    return !(v.majorVersion == 17 && v.minorVersion == 3 && v.patchVersion > 1);
}

static BOOL LHEnabled(void) {
    if (!LHSystemSupported()) return NO;
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("HideHeaderInfo"), LHDomain);
    BOOL enabled = YES;
    if (v) {
        if (CFGetTypeID(v) == CFBooleanGetTypeID()) enabled = CFBooleanGetValue((CFBooleanRef)v);
        else if (CFGetTypeID(v) == CFNumberGetTypeID()) {
            int n = 0; CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &n); enabled = n != 0;
        }
        CFRelease(v);
    }
    return enabled;
}

static UIView *LHTimeLabel(SBFLockScreenDateView *dateView) {
    SEL getter = NSSelectorFromString(@"_timeLabel");
    if ([dateView respondsToSelector:getter]) return ((id (*)(id, SEL))objc_msgSend)(dateView, getter);
    Ivar ivar = class_getInstanceVariable([dateView class], "_timeLabel");
    return ivar ? object_getIvar(dateView, ivar) : nil;
}

static BOOL LHContains(UIView *root, UIView *target) {
    if (!root || !target) return NO;
    if (root == target) return YES;
    for (UIView *child in root.subviews) if (LHContains(child, target)) return YES;
    return NO;
}

static void LHSetHiddenWithoutTracking(UIView *view, BOOL hidden) {
    if (!view || !LHOrigUIViewSetHidden) return;
    LHRawVisibilityChange = YES;
    LHOrigUIViewSetHidden(view, @selector(setHidden:), hidden);
    LHRawVisibilityChange = NO;
}

static void LHUIViewSetHidden(id self, SEL cmd, BOOL hidden) {
    UIView *view = (UIView *)self;
    if (!LHRawVisibilityChange && objc_getAssociatedObject(view, LHTrackedHeaderViewKey)) {
        if (!LHSystemSetterActive) objc_setAssociatedObject(view, LHDesiredHiddenKey, @(hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (LHEnabled()) hidden = YES;
    }
    if (LHOrigUIViewSetHidden) LHOrigUIViewSetHidden(self, cmd, hidden);
}

static void LHTrackDateViewChildren(SBFLockScreenDateView *dateView) {
    UIView *clock = LHTimeLabel(dateView);
    if (!clock) return; // fail closed only for header, never hide the clock blindly
    BOOL enabled = LHEnabled();
    for (UIView *child in [dateView.subviews copy]) {
        if (LHContains(child, clock)) continue;
        if (!objc_getAssociatedObject(child, LHTrackedHeaderViewKey)) {
            objc_setAssociatedObject(child, LHTrackedHeaderViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(child, LHDesiredHiddenKey, @(child.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSNumber *requested = objc_getAssociatedObject(child, LHDesiredHiddenKey);
        LHSetHiddenWithoutTracking(child, enabled ? YES : requested.boolValue);
    }
}

static void LHApplyDateView(SBFLockScreenDateView *dateView) {
    BOOL enabled = LHEnabled();
    // Snapshot and conceal add-on children before the system setter can mutate
    // their visibility, so disabling the switch can restore their prior state.
    LHTrackDateViewChildren(dateView);
    if ([dateView respondsToSelector:@selector(setSubtitleHidden:)]) {
        NSNumber *requested = objc_getAssociatedObject(dateView, LHRequestedSubtitleKey);
        if (!requested) {
            requested = @(dateView.isSubtitleHidden);
            objc_setAssociatedObject(dateView, LHRequestedSubtitleKey, requested, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        LHSystemSetterActive = YES;
        dateView.subtitleHidden = enabled ? YES : requested.boolValue;
        LHSystemSetterActive = NO;
    }
    // Some weather tweaks insert their icon and temperature as independent direct
    // children of SBFLockScreenDateView, not in inlineComplicationView/subtitle.
    LHTrackDateViewChildren(dateView);
}

static void LHVisit(UIView *view, Class dateClass) {
    if ([view isKindOfClass:dateClass]) LHApplyDateView((SBFLockScreenDateView *)view);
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

%hook SBFLockScreenDateView

- (void)setSubtitleHidden:(BOOL)hidden {
    // Capture the add-on's intended visibility before the native setter updates it.
    LHTrackDateViewChildren(self);
    if (!LHSystemSetterActive) {
        objc_setAssociatedObject(self, LHRequestedSubtitleKey, @(hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig(LHEnabled() ? YES : hidden);
    LHTrackDateViewChildren(self);
}

- (void)layoutSubviews {
    %orig;
    LHApplyDateView(self);
}

- (void)didMoveToSuperview {
    %orig;
    LHApplyDateView(self);
}

- (void)didAddSubview:(UIView *)subview {
    %orig;
    // Weather addons create their icon/temperature labels after initial layout.
    // Catch each insertion into the lock-screen date row immediately.
    LHTrackDateViewChildren(self);
}

%end

static void LHSetInlineComplicationView(id self, SEL cmd, UIView *widget) {
    if (LHOrigInlineSetter) LHOrigInlineSetter(self, cmd, widget);
    if (widget) {
        if (!objc_getAssociatedObject(widget, LHTrackedHeaderViewKey)) {
            objc_setAssociatedObject(widget, LHTrackedHeaderViewKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(widget, LHDesiredHiddenKey, @(widget.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSNumber *requested = objc_getAssociatedObject(widget, LHDesiredHiddenKey);
        LHSetHiddenWithoutTracking(widget, LHEnabled() ? YES : requested.boolValue);
    }
}

static void LHPreferencesChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{ LHRefresh(); });
}

%ctor {
    if (!LHSystemSupported()) return;
    %init;
    MSHookMessageEx(UIView.class, @selector(setHidden:), (IMP)LHUIViewSetHidden, (IMP *)&LHOrigUIViewSetHidden);
    Class dateClass = NSClassFromString(@"SBFLockScreenDateView");
    SEL inlineSetter = NSSelectorFromString(@"setInlineComplicationView:");
    if (dateClass && [dateClass instancesRespondToSelector:inlineSetter]) {
        MSHookMessageEx(dateClass, inlineSetter, (IMP)LHSetInlineComplicationView, (IMP *)&LHOrigInlineSetter);
    }
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, LHPreferencesChanged,
                                    LHChanged, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    dispatch_async(dispatch_get_main_queue(), ^{ LHRefresh(); });
}
