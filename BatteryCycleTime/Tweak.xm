#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <notify.h>
#import <math.h>

// BatteryCycleTime 0.2.1
// SpringBoard 侧负责采样与累计；Preferences 侧只负责读取与展示。
//
// 0.2.1 修复要点：
//   1. 屏幕亮/灭不再只依赖 hasBlankedScreen / hasUnblankedScreen 两个 Darwin 通知，
//      改为「实时探测 + 事件触发 + 周期校正」三层结构，通知只用来提前触发采样。
//   2. 启动时用真实探测值初始化，绝不沿用上一次持久化的 lastTickScreenOn
//      （旧逻辑一旦把 NO 写进文件，后续每次启动都是 NO，亮屏时间永远为 0）。
//   3. 屏幕状态未知时不记账，避免把时间全部倒进熄屏桶。
//   4. 状态文件移出 cfprefsd 管辖的 Preferences 根目录，防止被系统缓存覆盖；
//      旧文件自动迁移。

static NSString * const BCStateDir   = @"/var/mobile/Library/Preferences/BatteryCycleTime";
static NSString * const BCStateFile  = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static NSString * const BCLegacyFile = @"/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist";

static const NSTimeInterval BCPollInterval  = 5.0;    // 屏幕 / 电池采样周期
static const NSTimeInterval BCFlushInterval = 30.0;   // 无变化时的落盘间隔
static const NSTimeInterval BCMaxGap        = 3600.0; // 单次可补记的最大空档
static const NSTimeInterval BCRestartGap    = 600.0;  // 进程重启后允许补记的空档

static BOOL gReady = NO;
static NSMutableDictionary *gState = nil;
static int gScreenOn = -1;                 // 1 亮屏 / 0 熄屏 / -1 未知
static NSString *gLastApp = nil;           // 上一次结算时最前台的应用 bundle id
static NSString *gScreenSource = @"none";
static BOOL gCharging = NO;
static BOOL gSawFull = NO;
static BOOL gDirty = NO;
static NSTimeInterval gLastFlush = 0;
static dispatch_source_t gTimer = NULL;
static int gDisplayCheckToken = 0;
static int gDisplayDispatchToken = 0;

#pragma mark - 状态读写

static BOOL BCFlag(NSString *key) {
    id v = gState[key];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO;
}
static double BCNumber(NSString *key) {
    id v = gState[key];
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 0;
}
static NSDate *BCDate(NSString *key) {
    id v = gState[key];
    return [v isKindOfClass:[NSDate class]] ? v : nil;
}
static NSMutableDictionary *BCLoadState(void) {
    NSData *data = [NSData dataWithContentsOfFile:BCStateFile];
    if (!data) data = [NSData dataWithContentsOfFile:BCLegacyFile]; // 0.2.0 -> 0.2.1 迁移
    id value = nil;
    if (data) {
        value = [NSPropertyListSerialization propertyListWithData:data
                                                          options:NSPropertyListMutableContainersAndLeaves
                                                           format:NULL
                                                            error:NULL];
    }
    return [value isKindOfClass:[NSMutableDictionary class]] ? value : [NSMutableDictionary dictionary];
}
static void BCSaveState(BOOL force) {
    if (!gState) return;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (!force && !gDirty && (now - gLastFlush) < BCFlushInterval) return;
    static BOOL dirReady = NO;
    if (!dirReady) {
        [[NSFileManager defaultManager] createDirectoryAtPath:BCStateDir
                                  withIntermediateDirectories:YES
                                                   attributes:@{NSFilePosixPermissions: @0755}
                                                        error:NULL];
        dirReady = YES;
    }
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:gState
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:&error];
    if (!data) return;
    if ([data writeToFile:BCStateFile options:NSDataWritingAtomic error:&error]) {
        [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0644}
                                         ofItemAtPath:BCStateFile
                                                error:NULL];
        gDirty = NO;
        gLastFlush = now;
    }
}

#pragma mark - 前台应用

// 全部走 respondsToSelector 探测，避开不同系统版本上方法名的差异。
static id BCAppForBundleID(NSString *bid) {
    if (!bid.length) return nil;
    Class cls = NSClassFromString(@"SBApplicationController");
    if (!cls || ![cls respondsToSelector:@selector(sharedInstance)]) return nil;
    id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
    for (NSString *name in @[@"applicationWithBundleIdentifier:", @"applicationWithDisplayIdentifier:"]) {
        SEL sel = NSSelectorFromString(name);
        if ([ctrl respondsToSelector:sel]) {
            id app = ((id (*)(id, SEL, id))objc_msgSend)(ctrl, sel, bid);
            if (app) return app;
        }
    }
    return nil;
}

static NSString *BCBundleIDOf(id app) {
    if (!app) return nil;
    for (NSString *name in @[@"bundleIdentifier", @"displayIdentifier"]) {
        SEL sel = NSSelectorFromString(name);
        if ([app respondsToSelector:sel]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(app, sel);
            if ([v isKindOfClass:[NSString class]] && [v length]) return v;
        }
    }
    return nil;
}

// 前台应用：先遍历 runningApplications 找 isFrontmost，再退回 SBWorkspace。
static id BCFrontmostApp(void) {
    Class cls = NSClassFromString(@"SBApplicationController");
    if (cls && [cls respondsToSelector:@selector(sharedInstance)]) {
        id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
        if ([ctrl respondsToSelector:@selector(runningApplications)]) {
            NSArray *apps = ((id (*)(id, SEL))objc_msgSend)(ctrl, @selector(runningApplications));
            if ([apps isKindOfClass:[NSArray class]]) {
                for (id app in apps) {
                    for (NSString *name in @[@"isFrontmost", @"isFrontmostApplication"]) {
                        SEL sel = NSSelectorFromString(name);
                        if ([app respondsToSelector:sel] &&
                            ((BOOL (*)(id, SEL))objc_msgSend)(app, sel)) return app;
                    }
                }
            }
        }
    }
    Class ws = NSClassFromString(@"SBWorkspace");
    if (ws && [ws respondsToSelector:@selector(mainWorkspace)]) {
        id workspace = ((id (*)(id, SEL))objc_msgSend)(ws, @selector(mainWorkspace));
        for (NSString *name in @[@"frontmostApplication", @"_frontmostApplication"]) {
            SEL sel = NSSelectorFromString(name);
            if ([workspace respondsToSelector:sel]) {
                id app = ((id (*)(id, SEL))objc_msgSend)(workspace, sel);
                if (app) return app;
            }
        }
    }
    return nil;
}

static NSString *BCDisplayNameOf(id app) {
    if (!app) return nil;
    for (NSString *name in @[@"displayName", @"applicationName"]) {
        SEL sel = NSSelectorFromString(name);
        if ([app respondsToSelector:sel]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(app, sel);
            if ([v isKindOfClass:[NSString class]] && [v length]) return v;
        }
    }
    return nil;
}

// 把一段时间记到指定应用的桶里；名称只在第一次见到时查询并缓存。
static void BCAddAppTime(NSString *bid, NSTimeInterval delta) {
    if (!bid.length || delta <= 0) return;
    NSMutableDictionary *usage = gState[@"appUsage"];
    if (![usage isKindOfClass:[NSMutableDictionary class]]) {
        usage = [NSMutableDictionary dictionary];
        gState[@"appUsage"] = usage;
    }
    usage[bid] = @([usage[bid] doubleValue] + delta);

    NSMutableDictionary *names = gState[@"appNames"];
    if (![names isKindOfClass:[NSMutableDictionary class]]) {
        names = [NSMutableDictionary dictionary];
        gState[@"appNames"] = names;
    }
    if (![names[bid] isKindOfClass:[NSString class]]) {
        NSString *display = BCDisplayNameOf(BCAppForBundleID(bid));
        if (display.length) names[bid] = display;
    }

    // 防止长期使用后字典无限膨胀，只保留用时最长的 30 个。
    if (usage.count > 40) {
        NSArray *sorted = [usage keysSortedByValueUsingSelector:@selector(compare:)];
        for (NSUInteger i = 0; i + 30 < sorted.count; i++) {
            [usage removeObjectForKey:sorted[i]];
            [names removeObjectForKey:sorted[i]];
        }
    }
    gDirty = YES;
}

#pragma mark - 记账

// 把「上次结算点 -> now」这段时间记到当前屏幕状态对应的桶里。
// 屏幕状态未知（gScreenOn < 0）时不记账，只推进结算点。
static void BCAdvanceTo(NSDate *now) {
    if (!gState) return;
    NSDate *last = BCDate(@"lastTick");
    if (!last) { gState[@"lastTick"] = now; return; }
    NSTimeInterval delta = [now timeIntervalSinceDate:last];
    if (delta <= 0) { gState[@"lastTick"] = now; return; }
    if (delta > BCMaxGap) delta = 0;   // 进程长时间缺位（重启/关机），不估算
    if (delta > 0 && BCFlag(@"active") && gScreenOn >= 0) {
        NSString *bucket = (gScreenOn == 1) ? @"screenOnSeconds" : @"screenOffSeconds";
        gState[bucket] = @(BCNumber(bucket) + delta);
        if (gScreenOn == 1) BCAddAppTime(gLastApp, delta);   // 亮屏时间同时归属到最前台应用
        gDirty = YES;
    }
    gState[@"lastTick"] = now;
}
static void BCStartCycle(NSDate *now) {
    gState[@"active"] = @YES;
    gState[@"hasStarted"] = @YES;
    gState[@"cycleStart"] = now;
    [gState removeObjectForKey:@"cycleEnd"];
    gState[@"screenOnSeconds"] = @0;
    gState[@"screenOffSeconds"] = @0;
    [gState removeObjectForKey:@"appUsage"];
    [gState removeObjectForKey:@"appNames"];
    gState[@"lastTick"] = now;
    gState[@"lastTickScreenOn"] = @(gScreenOn == 1);
    gState[@"waitingForUnplug"] = @NO;
    gState[@"waitingForFullCharge"] = @NO;
    gSawFull = NO;
    gDirty = YES;
    BCSaveState(YES);
}
// 接入电源：结束本轮但保留数值，方便仍能看到刚结束那一轮的结果。
static void BCFreezeCycle(NSDate *now) {
    if (!BCFlag(@"active")) return;
    BCAdvanceTo(now);
    gState[@"active"] = @NO;
    gState[@"cycleEnd"] = now;
    gState[@"lastTick"] = now;
    gState[@"waitingForUnplug"] = @YES;
    gDirty = YES;
    BCSaveState(YES);
}

#pragma mark - 屏幕状态探测

// 依次尝试：SpringBoard 背光控制器 -> displayStatus 通知状态 -> 锁屏管理器。
// 返回 1 亮屏 / 0 熄屏 / -1 无法判断。
static int BCProbeScreenOn(void) {
    Class backlightClass = NSClassFromString(@"SBBacklightController");
    if (backlightClass && [backlightClass respondsToSelector:@selector(sharedInstance)]) {
        id controller = ((id (*)(id, SEL))objc_msgSend)(backlightClass, @selector(sharedInstance));
        if (controller) {
            if ([controller respondsToSelector:@selector(screenIsOn)]) {
                gScreenSource = @"backlight";
                return ((BOOL (*)(id, SEL))objc_msgSend)(controller, @selector(screenIsOn)) ? 1 : 0;
            }
            if ([controller respondsToSelector:@selector(isScreenOn)]) {
                gScreenSource = @"backlight";
                return ((BOOL (*)(id, SEL))objc_msgSend)(controller, @selector(isScreenOn)) ? 1 : 0;
            }
            if ([controller respondsToSelector:@selector(backlightLevel)]) {
                gScreenSource = @"backlight";
                float level = ((float (*)(id, SEL))objc_msgSend)(controller, @selector(backlightLevel));
                return level > 0.01f ? 1 : 0;
            }
        }
    }
    if (gDisplayCheckToken) {
        uint64_t state = 0;
        if (notify_get_state(gDisplayCheckToken, &state) == NOTIFY_STATUS_OK) {
            gScreenSource = @"displayStatus";
            return state ? 1 : 0;
        }
    }
    Class lockClass = NSClassFromString(@"SBLockScreenManager");
    if (lockClass && [lockClass respondsToSelector:@selector(sharedInstance)]) {
        id manager = ((id (*)(id, SEL))objc_msgSend)(lockClass, @selector(sharedInstance));
        if (manager && [manager respondsToSelector:@selector(isLocked)]) {
            gScreenSource = @"lockstate";
            return ((BOOL (*)(id, SEL))objc_msgSend)(manager, @selector(isLocked)) ? 0 : 1;
        }
    }
    gScreenSource = @"unknown";
    return -1;
}

#pragma mark - 电池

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

#pragma mark - 采样

static void BCSample(void) {
    if (!gReady || !gState) return;
    NSDate *now = [NSDate date];

    // 1) 屏幕状态校正（每轮都以实测为准）
    int probed = BCProbeScreenOn();
    gState[@"screenSource"] = gScreenSource ?: @"unknown";
    if (probed >= 0 && probed != gScreenOn) {
        BCAdvanceTo(now);                       // 先按旧状态结算
        gScreenOn = probed;
        gState[@"lastTick"] = now;
        gState[@"lastTickScreenOn"] = @(probed == 1);
        gDirty = YES;
    }

    // 2) 电池状态
    UIDeviceBatteryState batteryState = BCBatteryState();
    BOOL charging = BCIsCharging(batteryState);
    NSInteger percent = BCBatteryPercent();
    BOOL wasCharging = gCharging;

    if (charging && (percent >= 100 || batteryState == UIDeviceBatteryStateFull)) gSawFull = YES;

    if (!wasCharging && charging) {
        BCFreezeCycle(now);                     // 插电：结束本轮，数值保留
        gState[@"waitingForUnplug"] = @YES;
        gDirty = YES;
    } else if (wasCharging && !charging) {
        // 首次必须真正见过满电；之后任何一次充电后的拔线都开启新一轮。
        if (BCFlag(@"hasStarted") || gSawFull) BCStartCycle(now);
        else { gState[@"waitingForFullCharge"] = @YES; gDirty = YES; }
    }
    gCharging = charging;

    // 3) 剩余时间结算
    if (BCFlag(@"active")) BCAdvanceTo(now);

    // 4) 记录本时刻最前台应用，下一段亮屏时间记到它头上
    id front = BCFrontmostApp();
    NSString *frontID = BCBundleIDOf(front);
    if (![frontID isEqualToString:gLastApp]) {
        gLastApp = frontID;
        gState[@"frontApp"] = frontID ?: @"";
        gDirty = YES;
    }

    gState[@"lastCharging"] = @(charging);
    gState[@"lastBatteryPercent"] = @(percent);
    gState[@"sawFull"] = @(gSawFull);
    gState[@"screenOnNow"] = @(gScreenOn == 1);
    gState[@"lastHeartbeat"] = now;
    BCSaveState(NO);
}

#pragma mark - 事件源

static void BCOnScreenNote(CFNotificationCenterRef center, void *observer, CFStringRef name,
                           const void *object, CFDictionaryRef userInfo) {
    // 通知只当作「立刻采样一次」的触发器，判定仍以 BCProbeScreenOn 为准。
    dispatch_async(dispatch_get_main_queue(), ^{ BCSample(); });
}
static void BCOnDisplayStatusChanged(int token) {
    BCSample();
}

#pragma mark - 启动

static void BCStartTracker(void) {
    if (gReady) return;
    gReady = YES;
    gState = BCLoadState();
    UIDevice.currentDevice.batteryMonitoringEnabled = YES;

    notify_register_check("com.apple.iokit.hid.displayStatus", &gDisplayCheckToken);
    notify_register_dispatch("com.apple.iokit.hid.displayStatus", &gDisplayDispatchToken,
                             dispatch_get_main_queue(), ^(int token) { BCOnDisplayStatusChanged(token); });

    gCharging = BCIsCharging(BCBatteryState());
    gSawFull = BCFlag(@"sawFull") ||
               (gCharging && (BCBatteryPercent() >= 100 || BCBatteryState() == UIDeviceBatteryStateFull));

    // 关键修复：以实时探测值为准初始化，不继承文件里可能已经错掉的屏幕标志。
    int probed = BCProbeScreenOn();
    gScreenOn = probed;
    if (probed >= 0) gState[@"lastTickScreenOn"] = @(probed == 1);

    NSDate *now = [NSDate date];
    if (BCFlag(@"active")) {
        NSDate *last = BCDate(@"lastTick");
        if (gCharging) {
            BCFreezeCycle(now);
        } else if (last && [now timeIntervalSinceDate:last] <= BCRestartGap && gScreenOn >= 0) {
            BCAdvanceTo(now);                   // 仅补记很短的进程缺位
        } else {
            gState[@"lastTick"] = now;          // 长空档无法判断屏幕状态，直接丢弃
        }
    } else if (!gCharging && (gSawFull || BCFlag(@"waitingForUnplug"))) {
        BCStartCycle(now);
    }

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                    BCOnScreenNote, CFSTR("com.apple.springboard.hasBlankedScreen"),
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                    BCOnScreenNote, CFSTR("com.apple.springboard.hasUnblankedScreen"),
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceBatteryStateDidChangeNotification
                                                      object:nil queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *note) { BCSample(); }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceBatteryLevelDidChangeNotification
                                                      object:nil queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *note) { BCSample(); }];

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC),
                              (uint64_t)(BCPollInterval * NSEC_PER_SEC),
                              NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, ^{ BCSample(); });
    gTimer = timer;
    dispatch_resume(gTimer);

    gLastApp = BCBundleIDOf(BCFrontmostApp());
    BCSample();
    BCSaveState(YES);
}

%ctor {
    @autoreleasepool {
        if ([NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]) {
            dispatch_async(dispatch_get_main_queue(), ^{ BCStartTracker(); });
        }
    }
}
