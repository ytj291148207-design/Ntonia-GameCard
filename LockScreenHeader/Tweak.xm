#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <substrate.h>

@interface SBFLockScreenDateView : UIView
@property(nonatomic, getter=isSubtitleHidden) BOOL subtitleHidden;
@property(nonatomic, retain) UIView *inlineComplicationView;
@end

static CFStringRef const LHDomain = CFSTR("com.netskao.lockscreenheader");
static CFStringRef const LHChanged = CFSTR("com.netskao.lockscreenheader/preferences.changed");
static const void *LHRequestedSubtitleHiddenKey = &LHRequestedSubtitleHiddenKey;
static const void *LHOriginalWidgetHiddenKey = &LHOriginalWidgetHiddenKey;
static BOOL LHApplyingSystemValue = NO;
static BOOL LHEnabled(void);
static void (*LHOrigSetInlineComplicationView)(id, SEL, UIView *);

static void LHSetInlineComplicationView(id self, SEL _cmd, UIView *widget) {
    if (widget && !objc_getAssociatedObject(widget, LHOriginalWidgetHiddenKey)) {
        objc_setAssociatedObject(widget, LHOriginalWidgetHiddenKey, @(widget.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (LHOrigSetInlineComplicationView) LHOrigSetInlineComplicationView(self, _cmd, widget);
    if (widget) {
        NSNumber *wasHidden = objc_getAssociatedObject(widget, LHOriginalWidgetHiddenKey);
        widget.hidden = LHEnabled() ? YES : wasHidden.boolValue;
    }
}

static BOOL LHSystemSupported(void) {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    if (v.majorVersion < 15 || v.majorVersion > 17) return NO;
    if (v.majorVersion == 17 && v.minorVersion > 3) return NO;
    if (v.majorVersion == 17 && v.minorVersion == 3 && v.patchVersion > 1) return NO;
    return YES;
}

static BOOL LHEnabled(void) {
    if (!LHSystemSupported()) return NO;
    CFPropertyListRef value = CFPreferencesCopyAppValue(CFSTR("HideHeaderInfo"), LHDomain);
    BOOL enabled = YES;
    if (value) {
        if (CFGetTypeID(value) == CFBooleanGetTypeID()) enabled = CFBooleanGetValue((CFBooleanRef)value);
        else if (CFGetTypeID(value) == CFNumberGetTypeID()) {
            int number = 0;
            CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &number);
            enabled = number != 0;
        }
        CFRelease(value);
    }
    return enabled;
}

static void LHSetSubtitleHidden(SBFLockScreenDateView *view, BOOL hidden) {
    if (![view respondsToSelector:@selector(setSubtitleHidden:)]) return;
    LHApplyingSystemValue = YES;
    view.subtitleHidden = hidden;
    LHApplyingSystemValue = NO;
}

static void LHApplyToDateView(SBFLockScreenDateView *view) {
    BOOL enabled = LHEnabled();
    NSNumber *requested = objc_getAssociatedObject(view, LHRequestedSubtitleHiddenKey);
    if (!requested) {
        BOOL current = view.isSubtitleHidden;
        requested = @(current);
        objc_setAssociatedObject(view, LHRequestedSubtitleHiddenKey, requested, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    LHSetSubtitleHidden(view, enabled ? YES : requested.boolValue);

    UIView *widget = nil;
    if ([view respondsToSelector:@selector(inlineComplicationView)]) {
        widget = view.inlineComplicationView;
    }
    if (widget) {
        NSNumber *originalHidden = objc_getAssociatedObject(widget, LHOriginalWidgetHiddenKey);
        if (!originalHidden) {
            originalHidden = @(widget.hidden);
            objc_setAssociatedObject(widget, LHOriginalWidgetHiddenKey, originalHidden, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        widget.hidden = enabled ? YES : originalHidden.boolValue;
    }
}

static void LHVisitView(UIView *view, Class dateClass) {
    if ([view isKindOfClass:dateClass]) LHApplyToDateView((SBFLockScreenDateView *)view);
    for (UIView *child in [view.subviews copy]) LHVisitView(child, dateClass);
}

static void LHRefreshVisibleLockScreens(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ LHRefreshVisibleLockScreens(); });
        return;
    }
    Class dateClass = NSClassFromString(@"SBFLockScreenDateView");
    if (!dateClass) return;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) LHVisitView(window, dateClass);
    }
}

%hook SBFLockScreenDateView

- (void)setSubtitleHidden:(BOOL)hidden {
    if (!LHApplyingSystemValue) {
        objc_setAssociatedObject(self, LHRequestedSubtitleHiddenKey, @(hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig(LHEnabled() ? YES : hidden);
    UIView *widget = nil;
    if ([self respondsToSelector:@selector(inlineComplicationView)]) widget = self.inlineComplicationView;
    if (widget) {
        NSNumber *originalHidden = objc_getAssociatedObject(widget, LHOriginalWidgetHiddenKey);
        if (!originalHidden) {
            originalHidden = @(widget.hidden);
            objc_setAssociatedObject(widget, LHOriginalWidgetHiddenKey, originalHidden, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        widget.hidden = LHEnabled() ? YES : originalHidden.boolValue;
    }
}

- (void)layoutSubviews {
    %orig;
    LHApplyToDateView(self);
}


%end

static void LHPreferencesChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{ LHRefreshVisibleLockScreens(); });
}

%ctor {
    if (!LHSystemSupported()) return;
    %init;
    Class dateClass = NSClassFromString(@"SBFLockScreenDateView");
    SEL inlineSetter = NSSelectorFromString(@"setInlineComplicationView:");
    if (dateClass && [dateClass instancesRespondToSelector:inlineSetter]) {
        MSHookMessageEx(dateClass, inlineSetter, (IMP)LHSetInlineComplicationView, (IMP *)&LHOrigSetInlineComplicationView);
    }
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, LHPreferencesChanged,
                                    LHChanged, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    dispatch_async(dispatch_get_main_queue(), ^{ LHRefreshVisibleLockScreens(); });
}
