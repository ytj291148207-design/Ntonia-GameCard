#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>

// BatteryCycleTime: SpringBoard owns tracking; Preferences only renders/toggles.
static NSString * const BCFile = @"/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist";
static NSString * const BCBatteryChanged = @"com.netskao.batterycycletime.changed";
static const void *BCNativeTextKey = &BCNativeTextKey;
static const void *BCNativeTitleKey = &BCNativeTitleKey;
static const void *BCTapOverlayKey = &BCTapOverlayKey;
static NSTimeInterval gLastPageScan = 0;
static dispatch_source_t gPageScanTimer;
static BOOL gTrackingReady = NO;
static NSMutableDictionary *gState;
static BOOL gScreenOn = NO;
static BOOL gCharging = NO;
static BOOL gSawFull = NO;
static dispatch_source_t gBatteryTimer;
static NSHashTable<UIView *> *gPageRootTable;
static void BCRefreshBatteryPage(UIView *root);
static void BCScanVisibleWindows(void);
static UIView *BCCurrentPageRoot(void) { return gPageRootTable.allObjects.firstObject; }
static void BCRememberPageRoot(UIView *root) {
    if (!gPageRootTable) gPageRootTable = [NSHashTable weakObjectsHashTable];
    [gPageRootTable removeAllObjects];
    if (root) [gPageRootTable addObject:root];
}

static NSMutableDictionary *BCReadState(void) {
    NSData *data = [NSData dataWithContentsOfFile:BCFile];
    id value = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainersAndLeaves format:nil error:nil] : nil;
    return [value isKindOfClass:[NSMutableDictionary class]] ? value : [NSMutableDictionary dictionary];
}
static void BCWriteState(void) {
    if (!gState) return;
    if ([NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]) {
        NSDictionary *latest = [NSDictionary dictionaryWithContentsOfFile:BCFile];
        if (latest[@"showCycle"]) gState[@"showCycle"] = latest[@"showCycle"];
    }
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:gState format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    if (!data) return;
    NSString *dir = [BCFile stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0755} error:nil];
    [data writeToFile:BCFile options:NSDataWritingAtomic error:nil];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge CFStringRef)BCBatteryChanged, NULL, NULL, YES);
}
static NSTimeInterval BCNumber(NSString *key) { return [gState[key] respondsToSelector:@selector(doubleValue)] ? [gState[key] doubleValue] : 0; }
static BOOL BCFlag(NSString *key) { return [gState[key] respondsToSelector:@selector(boolValue)] ? [gState[key] boolValue] : NO; }
static void BCAdvanceTo(NSDate *now) {
    if (!gState || !BCFlag(@"active")) return;
    NSDate *last = [gState[@"lastTick"] isKindOfClass:[NSDate class]] ? gState[@"lastTick"] : now;
    NSTimeInterval delta = MAX(0, [now timeIntervalSinceDate:last]);
    NSString *bucket = gScreenOn ? @"screenOnSeconds" : @"screenOffSeconds";
    gState[bucket] = @(BCNumber(bucket) + delta);
    gState[@"lastTick"] = now;
}
static UIDeviceBatteryState BCBatteryState(void) {
    UIDevice.currentDevice.batteryMonitoringEnabled = YES;
    return UIDevice.currentDevice.batteryState;
}
static NSInteger BCBatteryPercent(void) {
    float level = UIDevice.currentDevice.batteryLevel;
    return level < 0 ? -1 : (NSInteger)lrintf(level * 100.0f);
}
static BOOL BCIsCharging(UIDeviceBatteryState state) {
    return state == UIDeviceBatteryStateCharging || state == UIDeviceBatteryStateFull;
}
static void BCStartCycle(NSDate *now) {
    gState[@"active"] = @YES;
    gState[@"hasStarted"] = @YES;
    gState[@"screenOnSeconds"] = @0;
    gState[@"screenOffSeconds"] = @0;
    gState[@"cycleStart"] = now;
    gState[@"lastTick"] = now;
    gState[@"lastTickScreenOn"] = @(gScreenOn);
    gState[@"waitingForUnplug"] = @NO;
    gSawFull = NO;
    BCWriteState();
}
static void BCResetForCharge(void) {
    gState[@"active"] = @NO;
    gState[@"screenOnSeconds"] = @0;
    gState[@"screenOffSeconds"] = @0;
    gState[@"cycleStart"] = [NSDate date];
    gState[@"waitingForUnplug"] = @YES;
    BCWriteState();
}
static void BCStateChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    if ([NSProcessInfo.processInfo.processName isEqualToString:@"Preferences"]) {
        gState = BCReadState();
        dispatch_async(dispatch_get_main_queue(), ^{ UIView *root = BCCurrentPageRoot(); if (root) BCRefreshBatteryPage(root); });
    }
}
static void BCCheckBattery(void) {
    if (!gTrackingReady || !gState) return;
    UIDeviceBatteryState state = BCBatteryState();
    BOOL charging = BCIsCharging(state);
    NSInteger percent = BCBatteryPercent();
    NSDate *now = [NSDate date];
    BOOL hadActiveCycle = BCFlag(@"active");
    BOOL wasCharging = gCharging;

    if (charging && (percent >= 100 || state == UIDeviceBatteryStateFull)) gSawFull = YES;
    if (!wasCharging && charging && hadActiveCycle) {
        BCAdvanceTo(now);
        BCResetForCharge();
    } else if (wasCharging && !charging) {
        // First cycle starts only after we have actually observed a full charge.
        // After that, any intervening charge restarts the cycle on unplug.
        if (BCFlag(@"hasStarted") || gSawFull) BCStartCycle(now);
        else gState[@"waitingForFullCharge"] = @YES;
    }
    gCharging = charging;
    gState[@"lastCharging"] = @(charging);
    gState[@"lastBatteryPercent"] = @(percent);
    gState[@"sawFull"] = @(gSawFull);
    if (BCFlag(@"active")) {
        BCAdvanceTo(now);
        BCWriteState();
    } else if (charging && percent >= 99) {
        BCWriteState();
    }
}
static void BCScreenBlanked(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    if (!gTrackingReady || !gState) return;
    NSDate *now = [NSDate date];
    BCAdvanceTo(now);
    gScreenOn = NO;
    gState[@"lastTick"] = now;
    gState[@"lastTickScreenOn"] = @NO;
    BCWriteState();
}
static void BCScreenUnblanked(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    if (!gTrackingReady || !gState) return;
    NSDate *now = [NSDate date];
    BCAdvanceTo(now);
    gScreenOn = YES;
    gState[@"lastTick"] = now;
    gState[@"lastTickScreenOn"] = @YES;
    BCWriteState();
}
static void BCStartTracker(void) {
    if (gTrackingReady) return;
    gTrackingReady = YES;
    gState = BCReadState();
    UIDevice.currentDevice.batteryMonitoringEnabled = YES;
    gCharging = BCIsCharging(BCBatteryState());
    gSawFull = BCFlag(@"sawFull") || (gCharging && (BCBatteryPercent() >= 100 || BCBatteryState() == UIDeviceBatteryStateFull));
    // SpringBoard's blank/unblank Darwin notifications are authoritative. On
    // process restart keep the last known state; do not infer from brightness.
    gScreenOn = gState[@"lastTickScreenOn"] ? [gState[@"lastTickScreenOn"] boolValue] : YES;
    if (BCFlag(@"active") && gCharging) {
        // A cable may have been connected while SpringBoard was restarting.
        BCResetForCharge();
    } else if (BCFlag(@"active")) {
        // Resume from persisted totals; do not count time while SpringBoard was absent.
        gState[@"lastTick"] = [NSDate date];
        gState[@"lastTickScreenOn"] = @(gScreenOn);
        BCWriteState();
    } else if (!gCharging && (gSawFull || BCFlag(@"waitingForUnplug"))) {
        // SpringBoard may have restarted between cable removal and launch.
        BCStartCycle([NSDate date]);
    }
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, BCScreenBlanked, CFSTR("com.apple.springboard.hasBlankedScreen"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, BCScreenUnblanked, CFSTR("com.apple.springboard.hasUnblankedScreen"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceBatteryStateDidChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) { BCCheckBattery(); }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceBatteryLevelDidChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) { BCCheckBattery(); }];
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 20 * NSEC_PER_SEC, NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, ^{ BCCheckBattery(); });
    gBatteryTimer = timer;
    dispatch_resume(gBatteryTimer);
    BCCheckBattery();
}

static NSString *BCNormalize(NSString *text) {
    if (![text isKindOfClass:[NSString class]]) return @"";
    return [[text stringByReplacingOccurrencesOfString:@"\u00a0" withString:@""] stringByReplacingOccurrencesOfString:@" " withString:@""];
}
static BOOL BCIsOnTitle(NSString *text) {
    NSString *s = BCNormalize(text).lowercaseString;
    return [s containsString:@"屏幕打开"] || [s containsString:@"屏幕开启"] || [s containsString:@"screenon"] || [s containsString:@"screen on"];
}
static BOOL BCIsOffTitle(NSString *text) {
    NSString *s = BCNormalize(text).lowercaseString;
    return [s containsString:@"屏幕关闭"] || [s containsString:@"screenoff"] || [s containsString:@"screen off"];
}
static BOOL BCIsDuration(NSString *text) {
    NSString *s = BCNormalize(text);
    if (s.length < 2 || s.length > 24) return NO;
    NSCharacterSet *digits = NSCharacterSet.decimalDigitCharacterSet;
    BOOL hasDigit = NO;
    for (NSUInteger i = 0; i < s.length; i++) if ([digits characterIsMember:[s characterAtIndex:i]]) { hasDigit = YES; break; }
    if (!hasDigit) return NO;
    return [s containsString:@"小时"] || [s containsString:@"分钟"] || [s containsString:@"秒"] || [s.lowercaseString containsString:@"hour"] || [s.lowercaseString containsString:@"min"];
}
static NSString *BCFormatDuration(NSTimeInterval seconds) {
    NSInteger total = MAX(0, (NSInteger)seconds);
    NSInteger hours = total / 3600;
    NSInteger minutes = (total % 3600) / 60;
    if (hours > 0) return [NSString stringWithFormat:@"%ld小时%ld分钟", (long)hours, (long)minutes];
    return [NSString stringWithFormat:@"%ld分钟", (long)minutes];
}
static NSString *BCLabelText(UILabel *label) {
    if (![label isKindOfClass:[UILabel class]]) return @"";
    if (label.text.length) return label.text;
    return label.attributedText.string ?: @"";
}
static NSArray<UILabel *> *BCCollectLabels(UIView *view) {
    NSMutableArray *result = [NSMutableArray array];
    if ([view isKindOfClass:[UILabel class]]) [result addObject:(UILabel *)view];
    for (UIView *child in view.subviews) [result addObjectsFromArray:BCCollectLabels(child)];
    return result;
}
static BOOL BCShowCycle(void) { return BCFlag(@"showCycle"); }
static void BCToggleMode(void) {
    // Reload the latest tracker state before writing this UI-only setting.
    gState = BCReadState();
    gState[@"showCycle"] = @(!BCShowCycle());
    BCWriteState();
    UIView *root = BCCurrentPageRoot();
    if (root) BCRefreshBatteryPage(root);
}
@interface BCTapTarget : NSObject
- (void)tapped:(UITapGestureRecognizer *)recognizer;
- (void)buttonTapped:(UIButton *)button;
@end
@implementation BCTapTarget
- (void)tapped:(UITapGestureRecognizer *)recognizer { if (recognizer.state == UIGestureRecognizerStateRecognized) BCToggleMode(); }
- (void)buttonTapped:(UIButton *)button { BCToggleMode(); }
@end
static BCTapTarget *gTapTarget;
static void BCAttachTapOverlay(UILabel *title, UILabel *value) {
    if (!title || !title.superview) return;
    UIView *host = title.superview;
    if (value && value.window == title.window) {
        for (UIView *ancestor = title.superview; ancestor; ancestor = ancestor.superview) {
            if (value == ancestor || [value isDescendantOfView:ancestor]) { host = ancestor; break; }
        }
    }
    gTapTarget = gTapTarget ?: [BCTapTarget new];
    UIButton *overlay = objc_getAssociatedObject(title, BCTapOverlayKey);
    if (!overlay || overlay.superview != host) {
        [overlay removeFromSuperview];
        overlay = [UIButton buttonWithType:UIButtonTypeCustom];
        overlay.backgroundColor = UIColor.clearColor;
        overlay.accessibilityLabel = @"切换屏幕亮灭统计（轻点屏幕打开/关闭标题或时长）";
        [overlay addTarget:gTapTarget action:@selector(buttonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [host addSubview:overlay];
        objc_setAssociatedObject(title, BCTapOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGRect frame = [title convertRect:title.bounds toView:host];
    if (value && value.window == title.window) frame = CGRectUnion(frame, [value convertRect:value.bounds toView:host]);
    overlay.frame = CGRectInset(frame, -18.0, -12.0);
    overlay.hidden = NO;
}
static UILabel *BCNearestValue(UILabel *title, NSArray<UILabel *> *labels) {
    CGRect tr = [title convertRect:title.bounds toView:title.window];
    UILabel *best = nil;
    CGFloat bestScore = CGFLOAT_MAX;
    for (UILabel *candidate in labels) {
        NSString *native = objc_getAssociatedObject(candidate, BCNativeTextKey);
        if (candidate == title || (!BCIsDuration(candidate.text) && !BCIsDuration(native))) continue;
        CGRect cr = [candidate convertRect:candidate.bounds toView:title.window];
        CGFloat dx = fabs(CGRectGetMidX(cr) - CGRectGetMidX(tr));
        CGFloat dy = CGRectGetMinY(cr) - CGRectGetMinY(tr);
        if (dy < -4 || dy > 100 || dx > 260) continue;
        CGFloat score = dy + dx * 0.7;
        if (score < bestScore) { bestScore = score; best = candidate; }
    }
    return best;
}
static void BCScanVisibleWindows(void) {
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (now - gLastPageScan < 0.8) return;
    gLastPageScan = now;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]] || scene.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                if (!window.hidden && window.alpha > 0.01 && window.rootViewController) BCRefreshBatteryPage(window.rootViewController.view);
            }
        }
    }
}
static void BCRefreshBatteryPage(UIView *root) {
    if (!root || !root.window) return;
    NSArray<UILabel *> *labels = BCCollectLabels(root);
    if (!gState) gState = BCReadState();
    UILabel *onTitle = nil, *offTitle = nil;
    for (UILabel *label in labels) {
        NSString *text = BCLabelText(label);
        if (BCIsOnTitle(text)) onTitle = label;
        if (BCIsOffTitle(text)) offTitle = label;
    }
    // The row labels themselves are the most reliable page marker. Some iOS
    // builds do not expose the chart caption as a UILabel at all.
    if (!onTitle || !offTitle) return;
    BCRememberPageRoot(root);
    NSArray<UILabel *> *titles = @[onTitle ?: (id)[NSNull null], offTitle ?: (id)[NSNull null]];
    for (NSUInteger i = 0; i < 2; i++) {
        id item = titles[i];
        if (item == [NSNull null]) continue;
        UILabel *title = item;
        NSString *visibleTitle = BCLabelText(title);
        NSString *baseTitle = objc_getAssociatedObject(title, BCNativeTitleKey);
        if (!baseTitle) {
            baseTitle = visibleTitle;
            NSRange marker = [baseTitle rangeOfString:@"（本轮）"];
            if (marker.location == NSNotFound) marker = [baseTitle rangeOfString:@"（上次充电）"];
            if (marker.location != NSNotFound) baseTitle = [baseTitle substringToIndex:marker.location];
            objc_setAssociatedObject(title, BCNativeTitleKey, baseTitle, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        NSString *wantedTitle = BCShowCycle() ? [baseTitle stringByAppendingString:@"（上次充电）"] : [baseTitle stringByAppendingString:@"（系统统计）"];
        if (![visibleTitle isEqualToString:wantedTitle]) title.text = wantedTitle;
        UILabel *value = BCNearestValue(title, labels);
        if (!value) continue;
        if (!objc_getAssociatedObject(value, BCNativeTextKey)) objc_setAssociatedObject(value, BCNativeTextKey, BCLabelText(value), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSString *nativeValue = objc_getAssociatedObject(value, BCNativeTextKey);
        BCAttachTapOverlay(title, value);
        if (BCShowCycle()) {
            NSString *key = i == 0 ? @"screenOnSeconds" : @"screenOffSeconds";
            NSTimeInterval seconds = BCNumber(key);
            if (BCFlag(@"active")) {
                NSDate *last = [gState[@"lastTick"] isKindOfClass:[NSDate class]] ? gState[@"lastTick"] : [NSDate date];
                NSTimeInterval delta = MAX(0, MIN(3600, [[NSDate date] timeIntervalSinceDate:last]));
                BOOL on = [gState[@"lastTickScreenOn"] respondsToSelector:@selector(boolValue)] ? [gState[@"lastTickScreenOn"] boolValue] : NO;
                if ((i == 0 && on) || (i == 1 && !on)) seconds += delta;
            }
            if (BCFlag(@"active")) value.text = BCFormatDuration(seconds);
            else if (!BCFlag(@"hasStarted")) value.text = @"待100%充满";
            else value.text = @"待拔线开始";
        } else {
            value.text = nativeValue ?: @"—";
        }
    }
}

%group BatteryCycleTimeUI
%hook UIViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BCRefreshBatteryPage(self.view);
    });
}
- (void)viewDidLayoutSubviews {
    %orig;
    dispatch_async(dispatch_get_main_queue(), ^{ BCRefreshBatteryPage(self.view); });
}
%end
%hook UITableView
- (void)layoutSubviews {
    %orig;
    dispatch_async(dispatch_get_main_queue(), ^{ BCScanVisibleWindows(); });
}
%end
%end

%ctor {
    @autoreleasepool {
        NSString *process = NSProcessInfo.processInfo.processName;
        if ([process isEqualToString:@"SpringBoard"]) {
            dispatch_async(dispatch_get_main_queue(), ^{ BCStartTracker(); });
        } else if ([process isEqualToString:@"Preferences"]) {
            gState = BCReadState();
            %init(BatteryCycleTimeUI);
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, BCStateChanged, (__bridge CFStringRef)BCBatteryChanged, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
            dispatch_async(dispatch_get_main_queue(), ^{
                gPageScanTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
                dispatch_source_set_timer(gPageScanTimer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 3);
                dispatch_source_set_event_handler(gPageScanTimer, ^{ BCScanVisibleWindows(); });
                dispatch_resume(gPageScanTimer);
            });
        }
    }
}
