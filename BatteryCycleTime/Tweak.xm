#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <notify.h>
#import <math.h>
#import <sys/sysctl.h>
#import <sys/resource.h>
#import <mach/mach_time.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>

// iOS SDK 没有公开 libproc.h，但这些符号都在 libSystem 里，按签名自行声明。
// .xm 走 ObjC++，必须用 extern "C" 否则会被按 C++ 规则改编成 _Z13proc_listpids...
extern "C" {
int proc_listpids(uint32_t type, uint32_t typeinfo, void *buffer, int buffersize);
int proc_pid_rusage(int pid, int flavor, rusage_info_t *buffer);
int proc_name(int pid, void *buffer, uint32_t buffersize);
}

#ifndef PROC_ALL_PIDS
#define PROC_ALL_PIDS 1
#endif
#ifndef RUSAGE_INFO_V4
#define RUSAGE_INFO_V4 4
#endif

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
static NSArray<NSString *> *gLastApps = nil; // 上一次结算时的前台应用（分屏时可能多个）
static NSString *gFrontProbe = @"none";    // 前台应用是通过哪条路探测到的（排障用）
static NSString *gScreenSource = @"none";
static BOOL gCharging = NO;
static BOOL gSawFull = NO;
static BOOL gDirty = NO;
static NSTimeInterval gLastFlush = 0;
static NSDate *gLastSampleDate = nil;      // 上一次采样时刻，用于电量积分
static NSMutableDictionary *gProcBase = nil; // pid -> 该进程上次采到的 CPU 秒数
static NSUInteger gProcTick = 0;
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

// 前台应用：多条路依次尝试，每条都记下来源，方便真机上判断哪条可用。
// 单值路径放在前面兜底；scene 路径单独再走一遍，用来补齐分屏 / 台前调度下的第二个应用。
static id BCFrontmostApp(void) {
    // 1) SpringBoard 自己的私有接口，内部走 SBSceneManagerCoordinator，最贴近“用户正在看的界面”
    UIApplication *springboard = UIApplication.sharedApplication;
    for (NSString *name in @[@"_accessibilityFrontMostApplication", @"_accessibilityFrontmostApplication"]) {
        SEL sel = NSSelectorFromString(name);
        if ([springboard respondsToSelector:sel]) {
            id app = ((id (*)(id, SEL))objc_msgSend)(springboard, sel);
            if (BCBundleIDOf(app).length) {
                gFrontProbe = [@"springboard/" stringByAppendingString:name];
                return app;
            }
        }
    }

    Class cls = NSClassFromString(@"SBApplicationController");
    if (cls && [cls respondsToSelector:@selector(sharedInstance)]) {
        id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
        if ([ctrl respondsToSelector:@selector(runningApplications)]) {
            NSArray *apps = ((id (*)(id, SEL))objc_msgSend)(ctrl, @selector(runningApplications));
            if ([apps isKindOfClass:[NSArray class]]) {
                for (id app in apps) {
                    for (NSString *name in @[@"isFrontmost", @"isFrontmostApplication", @"_isFrontmost"]) {
                        SEL sel = NSSelectorFromString(name);
                        if ([app respondsToSelector:sel] &&
                            ((BOOL (*)(id, SEL))objc_msgSend)(app, sel)) {
                            gFrontProbe = [@"running/" stringByAppendingString:name];
                            return app;
                        }
                    }
                    // 老路子：SBApplication.process.isFrontmost
                    SEL procSel = @selector(process);
                    if ([app respondsToSelector:procSel]) {
                        id process = ((id (*)(id, SEL))objc_msgSend)(app, procSel);
                        SEL frontSel = NSSelectorFromString(@"isFrontmost");
                        if (process && [process respondsToSelector:frontSel] &&
                            ((BOOL (*)(id, SEL))objc_msgSend)(process, frontSel)) {
                            gFrontProbe = @"process/isFrontmost";
                            return app;
                        }
                    }
                }
            }
        }
        // 某些版本 SBApplicationController 直接提供前台应用
        for (NSString *name in @[@"frontmostApplication", @"_frontmostApplication"]) {
            SEL sel = NSSelectorFromString(name);
            if ([ctrl respondsToSelector:sel]) {
                id app = ((id (*)(id, SEL))objc_msgSend)(ctrl, sel);
                if (BCBundleIDOf(app).length) {
                    gFrontProbe = [@"controller/" stringByAppendingString:name];
                    return app;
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
                if (BCBundleIDOf(app).length) {
                    gFrontProbe = [@"workspace/" stringByAppendingString:name];
                    return app;
                }
            }
        }
    }
    gFrontProbe = @"none";
    return nil;
}

// scene 路径：分屏、台前调度下会有多个前台 scene，逐个数出它们各自的应用。
static NSArray<NSString *> *BCForegroundAppIDsFromScenes(void) {
    Class cls = NSClassFromString(@"SBMainDisplaySceneManager");
    if (!cls || ![cls respondsToSelector:@selector(sharedInstance)]) return nil;
    id manager = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
    NSArray *scenes = nil;
    for (NSString *name in @[@"_allForegroundScenes", @"foregroundScenes", @"_foregroundScenes"]) {
        SEL sel = NSSelectorFromString(name);
        if ([manager respondsToSelector:sel]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(manager, sel);
            if ([v isKindOfClass:[NSArray class]] && [v count]) { scenes = v; break; }
        }
    }
    if (!scenes.count) return nil;

    NSMutableArray *bids = [NSMutableArray array];
    for (id scene in scenes) {
        NSString *bid = nil;
        // SBSceneSettings.applicationBundleIdentifier
        for (NSString *name in @[@"settings", @"_sceneSettings"]) {
            SEL sel = NSSelectorFromString(name);
            if ([scene respondsToSelector:sel]) {
                id settings = ((id (*)(id, SEL))objc_msgSend)(scene, sel);
                for (NSString *key in @[@"applicationBundleIdentifier", @"applicationIdentifier"]) {
                    SEL keySel = NSSelectorFromString(key);
                    if ([settings respondsToSelector:keySel]) {
                        id v = ((id (*)(id, SEL))objc_msgSend)(settings, keySel);
                        if ([v isKindOfClass:[NSString class]] && [v length]) { bid = v; break; }
                    }
                }
            }
            if (bid.length) break;
        }
        // SBSceneHandle.application.bundleIdentifier
        if (!bid.length) {
            SEL handleSel = @selector(_applicationSceneHandle);
            if ([scene respondsToSelector:handleSel]) {
                id handle = ((id (*)(id, SEL))objc_msgSend)(scene, handleSel);
                SEL appSel = @selector(application);
                if ([handle respondsToSelector:appSel]) {
                    id app = ((id (*)(id, SEL))objc_msgSend)(handle, appSel);
                    bid = BCBundleIDOf(app);
                }
            }
        }
        if (bid.length && ![bid isEqualToString:@"com.apple.springboard"] &&
            ![bids containsObject:bid]) {
            [bids addObject:bid];
        }
    }
    return bids.count ? bids : nil;
}

// 汇总本次采样里所有正在前台被使用的应用。分屏时返回两个，普通情况返回一个。
static NSArray<NSString *> *BCFrontmostApps(void) {
    NSMutableArray *bids = [NSMutableArray array];

    // scene 列表优先，它是唯一能同时给出多个前台应用的路子
    NSArray *fromScenes = BCForegroundAppIDsFromScenes();
    if (fromScenes.count) {
        [bids addObjectsFromArray:fromScenes];
        gFrontProbe = fromScenes.count > 1 ? @"scenes/multi" : @"scenes";
    }

    NSString *single = BCBundleIDOf(BCFrontmostApp());
    if (single.length && ![single isEqualToString:@"com.apple.springboard"] &&
        ![bids containsObject:single]) {
        [bids addObject:single];
    }

    if (!bids.count) gFrontProbe = @"none";
    return bids;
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

    gDirty = YES;
}

#pragma mark - 记账

static NSInteger BCBatteryPercent(void);
static BOOL BCIsCharging(UIDeviceBatteryState state);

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
        // 亮屏时间按当时同时在前台的应用平分：分屏时两个应用各记一半，合计不会超过亮屏。
        if (gScreenOn == 1 && gLastApps.count) {
            double share = delta / (double)gLastApps.count;
            for (NSString *bid in gLastApps) BCAddAppTime(bid, share);
        }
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
    gState[@"cycleMah"] = @0;
    gState[@"cycleStartPercent"] = @(BCBatteryPercent());
    [gState removeObjectForKey:@"appUsage"];
    [gState removeObjectForKey:@"appNames"];
    [gState removeObjectForKey:@"procUsage"];
    [gState removeObjectForKey:@"procNames"];
    [gProcBase removeAllObjects];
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

// 电源信息：瞬时电流（mA，放电为负）与电池满充容量（mAh）。取不到返回 -1。
// 先读 AppleSmartBattery 的原始属性（越狱环境 SpringBoard 有权限），拿不到再退回 IOPowerSources。
static NSDictionary *BCPowerSourceInfo(void) {
    double current = -1, capacity = -1;

    io_service_t svc = IOServiceGetMatchingService(kIOMasterPortDefault,
                                                   IOServiceMatching("AppleSmartBattery"));
    if (svc) {
        CFTypeRef v = IORegistryEntryCreateCFProperty(svc, CFSTR("Amperage"),
                                                      kCFAllocatorDefault, 0);
        if (v) {
            if (CFGetTypeID(v) == CFNumberGetTypeID()) {
                int x = 0;
                if (CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &x)) current = x;
            }
            CFRelease(v);
        }
        v = IORegistryEntryCreateCFProperty(svc, CFSTR("AppleRawMaxCapacity"),
                                            kCFAllocatorDefault, 0);
        if (v) {
            if (CFGetTypeID(v) == CFNumberGetTypeID()) {
                int x = 0;
                if (CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &x)) capacity = x;
            }
            CFRelease(v);
        }
        IOObjectRelease(svc);
    }

    if (current < 0 || capacity < 100) {
        CFTypeRef blob = IOPSCopyPowerSourcesInfo();
        if (blob) {
            CFArrayRef list = IOPSCopyPowerSourcesList(blob);
            if (list && CFArrayGetCount(list) > 0) {
                CFDictionaryRef desc = IOPSGetPowerSourceDescription(blob, CFArrayGetValueAtIndex(list, 0));
                if (desc) {
                    CFNumberRef num = (CFNumberRef)CFDictionaryGetValue(desc, CFSTR(kIOPSCurrentKey));
                    if (num && current < 0) {
                        int x = 0;
                        if (CFNumberGetValue(num, kCFNumberIntType, &x)) current = x;
                    }
                    num = (CFNumberRef)CFDictionaryGetValue(desc, CFSTR(kIOPSMaxCapacityKey));
                    if (num && capacity < 100) {
                        int x = 0;
                        if (CFNumberGetValue(num, kCFNumberIntType, &x)) capacity = x;
                    }
                }
            }
            if (list) CFRelease(list);
            CFRelease(blob);
        }
    }

    if (current < 0 && capacity < 0) return nil;
    return @{@"current": @(current), @"capacity": @(capacity)};
}

#pragma mark - 进程

// 进程累计 CPU 时间（秒）。proc_pid_rusage 返回的是 mach 绝对时间，需要按 timebase 折算。
static double BCCPUTimeOfPid(pid_t pid, mach_timebase_info_data_t tb) {
    struct rusage_info_v4 ri;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ri) == 0) {
        uint64_t ticks = ri.ri_user_time + ri.ri_system_time;
        double scale = (double)tb.numer / (double)(tb.denom ? tb.denom : 1);
        return (double)ticks * scale / 1e9;
    }
    struct rusage_info_v2 r2;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&r2) == 0) {
        uint64_t ticks = r2.ri_user_time + r2.ri_system_time;
        double scale = (double)tb.numer / (double)(tb.denom ? tb.denom : 1);
        return (double)ticks * scale / 1e9;
    }
    return -1;
}

// 遍历全部进程，把每个进程自上次采样以来消耗的 CPU 时间累加进本轮。
// 这条就是 cocoatop 用的路子：proc_listpids + proc_pid_rusage，不需要 root 也能读自己权限内的进程。
static void BCSampleProcesses(void) {
    if (!gState || !BCFlag(@"active")) return;
    if (!gProcBase) gProcBase = [NSMutableDictionary dictionary];

    static mach_timebase_info_data_t tb;
    if (tb.denom == 0) mach_timebase_info(&tb);

    int bytes = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (bytes <= 0) return;
    int total = bytes / (int)sizeof(pid_t) + 32;
    pid_t *pids = (pid_t *)calloc((size_t)total, sizeof(pid_t));
    if (!pids) return;
    int n = proc_listpids(PROC_ALL_PIDS, 0, pids, total * (int)sizeof(pid_t));
    n = n > 0 ? n / (int)sizeof(pid_t) : 0;

    NSMutableDictionary *usage = gState[@"procUsage"];
    if (![usage isKindOfClass:[NSMutableDictionary class]]) {
        usage = [NSMutableDictionary dictionary];
        gState[@"procUsage"] = usage;
    }
    NSMutableDictionary *names = gState[@"procNames"];
    if (![names isKindOfClass:[NSMutableDictionary class]]) {
        names = [NSMutableDictionary dictionary];
        gState[@"procNames"] = names;
    }

    for (int i = 0; i < n; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        double cpu = BCCPUTimeOfPid(pid, tb);
        if (cpu < 0) continue;

        NSNumber *key = @(pid);
        NSNumber *prev = gProcBase[key];
        if (!prev) { gProcBase[key] = @(cpu); continue; }   // 第一次见到只记基线
        double delta = cpu - [prev doubleValue];
        gProcBase[key] = @(cpu);
        if (delta <= 0.02) continue;                        // pid 复用或没活动

        NSString *k = key.stringValue;
        usage[k] = @([usage[k] doubleValue] + delta);
        if (![names[k] isKindOfClass:[NSString class]]) {
            char buf[128] = {0};
            if (proc_name(pid, buf, sizeof(buf)) > 0 && buf[0]) {
                names[k] = [NSString stringWithUTF8String:buf];
            } else {
                names[k] = [NSString stringWithFormat:@"pid %d", pid];
            }
        }
    }
    free(pids);
    gDirty = YES;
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

    // 4) 本轮放电量：按瞬时电流积分。放电时 Current 为负值。
    NSDictionary *ps = BCPowerSourceInfo();
    if (ps) {
        double capacity = [ps[@"capacity"] doubleValue];
        if (capacity > 100) gState[@"batteryCapacityMah"] = @(capacity);
        double current = [ps[@"current"] doubleValue];
        if (BCFlag(@"active") && !charging && current < 0 && gLastSampleDate) {
            NSTimeInterval dt = [now timeIntervalSinceDate:gLastSampleDate];
            if (dt > 0 && dt < 60) {
                gState[@"cycleMah"] = @(BCNumber(@"cycleMah") + fabs(current) * dt / 3600.0);
                gDirty = YES;
            }
        }
    }
    gLastSampleDate = now;

    // 5) 记录本时刻所有前台应用，下一段亮屏时间平分给它们（分屏时会有两个）
    NSArray<NSString *> *frontIDs = BCFrontmostApps();
    if (![frontIDs isEqualToArray:gLastApps ?: @[]]) {
        gLastApps = frontIDs;
        gState[@"frontApps"] = frontIDs ?: @[];
        gState[@"frontApp"] = frontIDs.firstObject ?: @"";
        gDirty = YES;
    }
    gState[@"frontProbe"] = gFrontProbe ?: @"none";

    // 6) 进程明细：每两次采样（10 秒）扫一遍，避免主线程被几百次 rusage 拖住
    if ((gProcTick++ % 2) == 0) BCSampleProcesses();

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
    // 应用切换通知：探测拿不到前台时，用通知里带的 SBApplication 兜底。
    for (NSString *noteName in @[@"SBApplicationDidChangeActiveNotification",
                                 @"SBApplicationDidBecomeActiveNotification"]) {
        [[NSNotificationCenter defaultCenter] addObserverForName:noteName
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            id app = note.userInfo[@"SBApplicationKey"];
            if (!app) app = note.object;
            NSString *bid = BCBundleIDOf(app);
            if (bid.length && ![bid isEqualToString:@"com.apple.springboard"]) {
                gLastApps = @[bid];
                gState[@"frontApps"] = gLastApps;
                gState[@"frontApp"] = bid;
                gState[@"frontProbe"] = @"notification";
                gDirty = YES;
            }
        }];
    }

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

    gLastApps = BCFrontmostApps();
    gLastSampleDate = [NSDate date];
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
