#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <math.h>

// BatteryCycleTime: SpringBoard owns tracking; Preferences only renders/toggles.
static NSString * const BCFile = @"/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist";

static BOOL gTrackingReady = NO;
static NSMutableDictionary *gState;
static BOOL gScreenOn = NO;
static BOOL gCharging = NO;
static BOOL gSawFull = NO;
static dispatch_source_t gBatteryTimer;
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
    } else {
        // Persist tracker heartbeat and battery status even before the first
        // qualifying full-charge/unplug cycle, so the Settings page can explain
        // why it is waiting instead of showing an empty file.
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

%ctor {
    @autoreleasepool {
        if ([NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]) {
            dispatch_async(dispatch_get_main_queue(), ^{ BCStartTracker(); });
        }
    }
}
