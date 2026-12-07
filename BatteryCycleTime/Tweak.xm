#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <notify.h>
#import <math.h>
#import <sys/sysctl.h>
#import <sys/resource.h>
#import <mach/mach_time.h>
#import <dlfcn.h>
#import <errno.h>

// iOS SDK 没有公开 libproc.h，但这些符号都在 libSystem 里，按签名自行声明。
// .xm 走 ObjC++，必须用 extern "C" 否则会被按 C++ 规则改编成 _Z13proc_listpids...
extern "C" {
int proc_listpids(uint32_t type, uint32_t typeinfo, void *buffer, int buffersize);
int proc_pid_rusage(int pid, int flavor, rusage_info_t *buffer);
int proc_pidinfo(int pid, int flavor, uint64_t arg, void *buffer, int buffersize);
int proc_pidpath(int pid, void *buffer, uint32_t buffersize);
int proc_name(int pid, void *buffer, uint32_t buffersize);
}

#ifndef PROC_ALL_PIDS
#define PROC_ALL_PIDS 1
#endif
#ifndef PROC_PIDTBSDINFO
#define PROC_PIDTBSDINFO 3
#endif
#ifndef PROC_PIDTASKINFO
#define PROC_PIDTASKINFO 4
#endif
#ifndef RUSAGE_INFO_V4
#define RUSAGE_INFO_V4 4
#endif

// proc_bsdinfo.pbi_status 的取值
#define BC_PROC_SIDL   1
#define BC_PROC_SSTOP  4
#define BC_PROC_SZOMB  5
// Darwin 的 proc_bsdinfo，iOS SDK 里没有这个头，按 64 位布局照抄。
struct bc_proc_bsdinfo {
    uint32_t pbi_flags;
    uint32_t pbi_status;
    uint32_t pbi_xstatus;
    uint32_t pbi_pid;
    uint32_t pbi_ppid;
    uint32_t pbi_uid;
    uint32_t pbi_gid;
    uint32_t pbi_ruid;
    uint32_t pbi_rgid;
    uint32_t pbi_svuid;
    uint32_t pbi_svgid;
    uint32_t rfu_1;
    char     pbi_comm[16];
    char     pbi_name[32];
    uint32_t pbi_nfiles;
    uint32_t pbi_pgid;
    uint32_t pbi_pjobc;
    uint32_t e_tdev;
    uint32_t e_tpgid;
    int32_t  pbi_nice;
    uint64_t pbi_start_tvsec;
    uint64_t pbi_start_tvusec;
};

// iOS SDK 同样没有 proc_taskinfo 头；PROC_PIDTASKINFO 是 proc_pid_rusage
// 被沙盒拒绝时唯一还能读到 CPU 累计时间的兜底口子。
struct bc_proc_taskinfo {
    uint64_t pti_virtual_size;
    uint64_t pti_resident_size;
    uint64_t pti_total_user;
    uint64_t pti_total_system;
    uint64_t pti_threads_user;
    uint64_t pti_threads_system;
    int32_t  pti_policy;
    int32_t  pti_faults;
    int32_t  pti_pageins;
    int32_t  pti_cow_faults;
    int32_t  pti_messages_sent;
    int32_t  pti_messages_received;
    int32_t  pti_syscalls_mach;
    int32_t  pti_syscalls_unix;
    int32_t  pti_csw;
    int32_t  pti_threadnum;
    int32_t  pti_numrunning;
    int32_t  pti_priority;
};

// BatteryCycleTime 0.3.2
// SpringBoard 侧负责采样与累计；Preferences 侧只负责读取与展示。
//
// 0.3.2 起应用统计换口径：
//   不再看「哪个应用在最前台」，而是每 5 秒扫一遍进程表，
//   只要进程还活着且没有被 suspend，就把这一段时间记给它。
//   因此锁屏听歌、后台下载、分屏同时开两个应用，都会照常累计；
//   这段时长是独立维度，不从亮屏/熄屏里扣，也不与亮屏时长对账。

static NSString * const BCStateDir   = @"/var/mobile/Library/Preferences/BatteryCycleTime";
static NSString * const BCStateFile  = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static NSString * const BCLegacyFile = @"/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist";

static const NSTimeInterval BCPollInterval  = 5.0;    // 屏幕 / 电池 / 进程采样周期
static const NSTimeInterval BCFlushInterval = 30.0;   // 无变化时的落盘间隔
static const NSTimeInterval BCMaxGap        = 3600.0; // 单次可补记的最大空档
static const NSTimeInterval BCRestartGap    = 120.0;  // 进程重启后允许补记的空档（注销一般 10~40 秒）

static BOOL gReady = NO;
static NSMutableDictionary *gState = nil;
static int gScreenOn = -1;                 // 1 亮屏 / 0 熄屏 / -1 未知
static NSString *gScreenSource = @"none";
static BOOL gCharging = NO;
static int gChargePending = 0;             // 连续几次采样与当前电源状态不同（防抖）
static BOOL gSawFull = NO;
static BOOL gDirty = NO;
static NSTimeInterval gLastFlush = 0;
static NSDate *gLastSampleDate = nil;      // 上一次采样时刻，用于电量积分
static NSDate *gLastAppSample = nil;       // 上一次应用采样时刻，用于运行时长累加
static NSMutableDictionary *gProcBase = nil; // pid -> 该进程上次采到的 CPU 秒数
static NSString *gCPUSource = @"none";       // rusage4 / rusage2 / taskinfo / denied / none
static NSString *gMAhSource = @"none";       // gauge / percent / none
static NSTimeInterval gLastMahRead = 0;      // 上一次读库仑计残量的时刻（每 5 秒一次）
static NSDictionary *gBundlePathMap = nil;   // bundle 路径 -> bundle id
static NSDictionary *gBundleNames = nil;     // bundle id -> 显示名
static NSDate *gBundleMapDate = nil;
static dispatch_source_t gTimer = NULL;
static int gDisplayCheckToken = 0;
static int gDisplayDispatchToken = 0;

#pragma mark - 充电记录（独立于本轮的电池循环）

// 记录只在本文件里写，设置页只读，互不干扰。
static NSString * const BCChargeFile       = @"/var/mobile/Library/Preferences/BatteryCycleTime/charging.plist";
// 设置页点「清除历史」时留下的标记。history 全在 SpringBoard 内存里，只删文件的话
// 下一次落盘（15 秒内）会原样写回来，所以清除必须让这边也知道。
static NSString * const BCChargeClearFlag  = @"/var/mobile/Library/Preferences/BatteryCycleTime/charging.clear";
static const NSTimeInterval BCChargeInterval = 1.0;    // 充电采样周期（每秒一个点）
static const NSTimeInterval BCChargeWriteGap = 15.0;   // 落盘间隔：每秒写会磨闪存
static const NSUInteger BCChargePointLimit   = 600;    // 落盘抽稀到 600 点，3 小时曲线仍然平滑
static const NSUInteger BCChargeMemLimit     = 12000;  // 内存里最多 12000 点（约 3.3 小时）

static NSMutableDictionary *gCharge = nil;   // { history: [record], live: {record} }
static dispatch_source_t gChargeTimer = NULL;
static BOOL gCRPlugged = NO;                 // 上一次确认的「是否插着电」
static BOOL gCRKnown = NO;
static int gCRPending = 0;                   // 连续几次读数与 gCRPlugged 不同（3 秒 ×2 防抖）
static NSTimeInterval gLastChargeWrite = 0;
static NSDate *gLastChargeTick = nil;

// BatteryCharge.m 是纯 ObjC/C 编译单元，这里必须按 C 符号链接，
// 否则 ObjC++ 会把名字 mangle 成 _Z19BCReadChargeBatteryv，链接找不到。
extern "C" NSDictionary *BCReadChargeBattery(void);
extern "C" NSDictionary *BCReadHIDSensors(void);
extern "C" NSDictionary *BCReadAdapterDetails(void);
extern "C" NSDictionary *BCHIDPowerRails(NSDictionary *hid, NSDictionary *bat);
extern "C" NSDictionary *BCHIDThermalSummary(NSDictionary *hid);
extern "C" NSString *BCTempZoneTitle(NSString *zone);
extern "C" double BCHIDPowerValue(NSDictionary *power, NSArray<NSString *> *nameFragments);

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

// 取一个可写的子字典，没有就建一个。
static NSMutableDictionary *BCMap(NSString *key) {
    NSMutableDictionary *map = gState[key];
    if (![map isKindOfClass:[NSMutableDictionary class]]) {
        map = [NSMutableDictionary dictionary];
        gState[key] = map;
    }
    return map;
}

#pragma mark - 应用识别

@interface LSApplicationProxy : NSObject
+ (instancetype)applicationProxyForIdentifier:(NSString *)identifier;
- (NSString *)bundleIdentifier;
- (NSURL *)bundleURL;
- (NSString *)localizedName;
- (NSData *)iconDataForVariant:(int)variant;
@end

@interface LSApplicationWorkspace : NSObject
+ (instancetype)defaultWorkspace;
- (NSArray *)allInstalledApplications;
@end

// 建立「bundle 路径 -> bundle id」与「bundle id -> 显示名」两张表。
// 进程的可执行文件路径形如 /private/var/containers/Bundle/Application/<UUID>/QQ.app/QQ，
// 截到 .app 为止正好与 LSApplicationProxy.bundleURL.path 对上，从而反查 bundle id。
// 已装应用可能有几百个，结果缓存 5 分钟，避免每次采样都走一遍 LaunchServices。
static void BCRebuildBundleMap(void) {
    if (gBundlePathMap.count && gBundleMapDate &&
        [[NSDate date] timeIntervalSinceDate:gBundleMapDate] < 300) return;

    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!wsClass || ![wsClass respondsToSelector:@selector(defaultWorkspace)]) return;
    id workspace = ((id (*)(id, SEL))objc_msgSend)(wsClass, @selector(defaultWorkspace));
    if (!workspace || ![workspace respondsToSelector:@selector(allInstalledApplications)]) return;
    NSArray *apps = ((id (*)(id, SEL))objc_msgSend)(workspace, @selector(allInstalledApplications));
    if (![apps isKindOfClass:[NSArray class]] || !apps.count) return;

    NSMutableDictionary *paths = [NSMutableDictionary dictionary];
    NSMutableDictionary *names = [NSMutableDictionary dictionary];
    for (id proxy in apps) {
        NSString *bid = nil, *path = nil, *name = nil;
        if ([proxy respondsToSelector:@selector(bundleIdentifier)]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(proxy, @selector(bundleIdentifier));
            if ([v isKindOfClass:[NSString class]]) bid = v;
        }
        if ([proxy respondsToSelector:@selector(bundleURL)]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(proxy, @selector(bundleURL));
            if ([v isKindOfClass:[NSURL class]]) path = [v path];
        }
        if ([proxy respondsToSelector:@selector(localizedName)]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(proxy, @selector(localizedName));
            if ([v isKindOfClass:[NSString class]]) name = v;
        }
        if (!bid.length) continue;
        if (path.length) paths[path] = bid;
        if (name.length) names[bid] = name;
    }
    if (paths.count) {
        gBundlePathMap = paths;
        gBundleNames = names;
        gBundleMapDate = [NSDate date];
    }
}

// 从进程可执行路径反查 bundle id。扩展进程会归到宿主应用。
static NSString *BCBundleIDFromPath(NSString *path) {
    if (!path.length) return nil;
    NSRange range = [path rangeOfString:@".app/"];
    if (range.location == NSNotFound) return nil;
    NSString *bundlePath = [path substringToIndex:range.location + 4];  // 含 ".app"
    NSString *bid = gBundlePathMap[bundlePath];
    return bid.length ? bid : nil;
}

static NSString *BCBundleIDOfApplication(id app) {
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

// SpringBoard 的运行列表里有 pid 与 bundle id，是比「读进程路径」更直接的一路。
// 即使 proc_pidpath 因沙箱被拒，只要这张表有数据，应用就仍然能归类。
static NSDictionary<NSNumber *, NSString *> *BCRunningPIDs(void) {
    Class cls = NSClassFromString(@"SBApplicationController");
    if (!cls || ![cls respondsToSelector:@selector(sharedInstance)]) return nil;
    id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
    if (!ctrl || ![ctrl respondsToSelector:@selector(runningApplications)]) return nil;
    NSArray *apps = ((id (*)(id, SEL))objc_msgSend)(ctrl, @selector(runningApplications));
    if (![apps isKindOfClass:[NSArray class]] || !apps.count) return nil;

    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    for (id app in apps) {
        if (![app respondsToSelector:@selector(pid)]) continue;
        pid_t pid = ((pid_t (*)(id, SEL))objc_msgSend)(app, @selector(pid));
        NSString *bid = BCBundleIDOfApplication(app);
        if (pid > 0 && bid.length) map[@(pid)] = bid;
    }
    return map.count ? map : nil;
}

// 兜底：LaunchServices 还没建好表时，用 SBApplicationController 查显示名。
static NSString *BCDisplayNameOfBundleID(NSString *bid) {
    if (!bid.length) return nil;
    if (gBundleNames[bid]) return gBundleNames[bid];
    Class cls = NSClassFromString(@"SBApplicationController");
    if (!cls || ![cls respondsToSelector:@selector(sharedInstance)]) return nil;
    id ctrl = ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
    for (NSString *name in @[@"applicationWithBundleIdentifier:", @"applicationWithDisplayIdentifier:"]) {
        SEL sel = NSSelectorFromString(name);
        if (![ctrl respondsToSelector:sel]) continue;
        id app = ((id (*)(id, SEL, id))objc_msgSend)(ctrl, sel, bid);
        if (!app) continue;
        for (NSString *prop in @[@"displayName", @"applicationName"]) {
            SEL propSel = NSSelectorFromString(prop);
            if ([app respondsToSelector:propSel]) {
                id v = ((id (*)(id, SEL))objc_msgSend)(app, propSel);
                if ([v isKindOfClass:[NSString class]] && [v length]) return v;
            }
        }
    }
    return nil;
}

#pragma mark - 记账

static NSInteger BCBatteryPercent(void);
static BOOL BCIsCharging(UIDeviceBatteryState state);

// 把「上次结算点 -> now」这段时间记到当前屏幕状态对应的桶里。
// 屏幕状态未知（gScreenOn < 0）时不记账，只推进结算点。
// 应用运行时长不在这里算，由 BCSampleApps 独立统计，两者互不影响。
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
    // 起点残量：拔线这一刻读一次库仑计，作为本轮放电的基准（mAh 精度）。
    // 只在这里记，绝不在 tick 里补——SpringBoard 重启后补记会把「重启那一刻
    // 的残量」当成起点，本轮放电就会从 300mAh 突然掉到个位数，来回跳。
    NSDictionary *startBat = BCReadChargeBattery();
    double startRemaining = [startBat[@"currentMah"] doubleValue];
    gState[@"cycleStartMah"] = @(startRemaining > 100 ? startRemaining : -1);
    gState[@"lastRemainingMah"] = @(startRemaining > 100 ? startRemaining : -1);
    gLastMahRead = 0;                 // 下一拍再读一次，跟上最新残量
    gState[@"firstPercentAfterStart"] = @(-1);
    gMAhSource = @"percent";
    gState[@"mAhSource"] = gMAhSource;
    for (NSString *key in @[@"appUsage", @"appNames", @"appRun", @"appRunOn", @"appRunOff",
                            @"appFront", @"appSeen", @"appCPU",
                            @"appRunning", @"procRun", @"procCPU", @"procUsage", @"procNames",
                            @"procCPUOK", @"appCPUOK", @"procCPUSource"]) {
        [gState removeObjectForKey:key];
    }
    gState[@"otherRun"] = @0;
    gState[@"otherSeen"] = @0;
    gState[@"otherCPU"] = @0;
    gState[@"cpuTotal"] = @0;
    gState[@"cpuDiag"] = @{@"ok": @0, @"denied": @0, @"fail": @0, @"source": @"none"};
    gCPUSource = @"none";
    [gProcBase removeAllObjects];
    gState[@"lastTick"] = now;
    gState[@"lastTickScreenOn"] = @(gScreenOn == 1);
    gState[@"waitingForUnplug"] = @NO;
    gState[@"waitingForFullCharge"] = @NO;
    gState[@"resumeCount"] = @0;
    gChargePending = 0;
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

#pragma mark - 进程 CPU 时间

// 进程累计 CPU 时间（秒）。三个来源依次尝试：
//   1. proc_pid_rusage(RUSAGE_INFO_V4)  最完整，iOS 15/16 可用；
//   2. proc_pid_rusage(RUSAGE_INFO_V2)  老系统兜底；
//   3. proc_pidinfo(PROC_PIDTASKINFO)   前两者被沙盒拒绝时仍能读到累计 tick。
// 三者都失败通常意味着目标进程不属于当前 uid（root 系统守护进程），
// 这种情况返回 -1，由上层显示「—」，而不是伪装成 0。
static double BCCPUTimeOfPid(pid_t pid, mach_timebase_info_data_t tb,
                             NSString **source, int *errorCode) {
    double scale = (double)tb.numer / (double)(tb.denom ? tb.denom : 1);

    struct rusage_info_v4 ri;
    memset(&ri, 0, sizeof(ri));
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ri) == 0) {
        uint64_t ticks = ri.ri_user_time + ri.ri_system_time;
        if (source) *source = @"rusage4";
        return (double)ticks * scale / 1e9;
    }
    int err4 = errno;

    struct rusage_info_v2 r2;
    memset(&r2, 0, sizeof(r2));
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&r2) == 0) {
        uint64_t ticks = r2.ri_user_time + r2.ri_system_time;
        if (source) *source = @"rusage2";
        return (double)ticks * scale / 1e9;
    }
    int err2 = errno;

    struct bc_proc_taskinfo ti;
    memset(&ti, 0, sizeof(ti));
    int got = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, (int)sizeof(ti));
    if (got == (int)sizeof(ti)) {
        if (source) *source = @"taskinfo";
        return (double)(ti.pti_total_user + ti.pti_total_system) * scale / 1e9;
    }

    if (source) *source = @"denied";
    if (errorCode) *errorCode = errno ? errno : (err2 ? err2 : err4);
    return -1;
}

#pragma mark - 应用运行时长

// 当前前台的 App 的 bundle id。
//
// 注意：不要用 dlsym 调 SBFrontmostApplicationDisplayIdentifier()。
// 这个符号在 iOS 15/16 上需要 mach_port_t 参数，按无参调用会把寄存器里的
// 垃圾值当成 mach port，返回野指针（实测 0x10000003），ARC 一 retain 就是
// EXC_BAD_ACCESS，SpringBoard 直接进安全模式。
//
// 改成读 SpringBoard 自己的 SBApplicationController.applications，
// 找 isFrontmost 为真的那个。任何一步拿不到就返回 nil，调用方会退回
// 「亮屏运行时长」当权重，功能降级但绝不会崩。
static NSString *BCFrontmostBundleID(void) {
    static Class appClass = Nil;
    static Class controllerClass = Nil;
    static int supported = -1;      // -1 没探测过；0 不可用；1 可用
    if (supported == 0) return nil;
    if (supported < 0) {
        supported = 0;
        appClass = NSClassFromString(@"SBApplication");
        controllerClass = NSClassFromString(@"SBApplicationController");
        if (!appClass || !controllerClass) return nil;
        if (![controllerClass respondsToSelector:@selector(sharedInstance)]) return nil;
        if (![appClass instancesRespondToSelector:@selector(isFrontmost)]) return nil;
        if (![appClass instancesRespondToSelector:@selector(bundleIdentifier)]) return nil;
        supported = 1;
    }

    @try {
        id controller = [controllerClass performSelector:@selector(sharedInstance)];
        if (!controller) return nil;
        id apps = [controller performSelector:@selector(applications)];
        NSArray *list = nil;
        if ([apps isKindOfClass:NSDictionary.class]) list = [(NSDictionary *)apps allValues];
        else if ([apps isKindOfClass:NSSet.class]) list = [(NSSet *)apps allObjects];
        else if ([apps isKindOfClass:NSArray.class]) list = apps;
        for (id app in list) {
            if (![app isKindOfClass:appClass]) continue;
            NSNumber *front = [app valueForKey:@"isFrontmost"];
            if (![front isKindOfClass:NSNumber.class] || !front.boolValue) continue;
            NSString *bid = [app valueForKey:@"bundleIdentifier"];
            if ([bid isKindOfClass:NSString.class] && bid.length) return bid;
        }
    } @catch (NSException *e) {
        // 系统改过类结构就安静降级，不要在 SpringBoard 里抛出去。
        return nil;
    }
    return nil;
}

// 每 5 秒扫一遍进程表：
//   - 只跳过僵尸、正在创建、被调试器停住的进程；其余「活着的」进程都算在运行；
//   - uid 是 mobile 且路径能对到 .app 的，记到该应用的运行时长与 CPU 时间；
//   - 其余进程只进「进程明细」，不计入任何应用。
//
// 只要进程还在就记，不看前台后台：锁屏听歌、分屏双开、后台下载都照常累计。
// 系统把后台应用 task_suspend 后进程依然在，也照样记录，符合「只要在运行就算」的口径。
static void BCSampleApps(NSDate *now) {
    if (!gState) { gLastAppSample = now; return; }

    NSTimeInterval delta = gLastAppSample ? [now timeIntervalSinceDate:gLastAppSample] : 0;
    gLastAppSample = now;
    if (delta < 0 || delta > 60) delta = 0;      // 首次采样或停机过久，不补记

    // 前台 App 亮屏计时：只统计「屏幕亮着 + 这个 App 在前台」的时间。
    // 设置页拿它当权重，把屏幕耗电按「谁在用」摊回各个 App。
    if (delta > 0 && gScreenOn == 1 && BCFlag(@"active")) {
        NSString *front = BCFrontmostBundleID();
        if (front.length && [front caseInsensitiveCompare:@"com.apple.springboard"] != NSOrderedSame) {
            NSMutableDictionary *frontMap = BCMap(@"appFront");
            frontMap[front] = @([frontMap[front] doubleValue] + delta);
            gState[@"appFront"] = frontMap;
            gDirty = YES;
        }
    }

    static mach_timebase_info_data_t tb;
    if (tb.denom == 0) mach_timebase_info(&tb);

    int bytes = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (bytes <= 0) return;
    int total = bytes / (int)sizeof(pid_t) + 64;
    pid_t *pids = (pid_t *)calloc((size_t)total, sizeof(pid_t));
    if (!pids) return;
    int n = proc_listpids(PROC_ALL_PIDS, 0, pids, total * (int)sizeof(pid_t));
    n = n > 0 ? n / (int)sizeof(pid_t) : 0;

    BCRebuildBundleMap();
    NSDictionary *pidMap = BCRunningPIDs();

    BOOL active = BCFlag(@"active");
    NSMutableDictionary *run  = BCMap(@"appRun");
    NSMutableDictionary *runOn  = BCMap(@"appRunOn");    // 亮屏运行时长
    NSMutableDictionary *runOff = BCMap(@"appRunOff");   // 熄屏（暗屏）运行时长
    NSMutableDictionary *seen = BCMap(@"appSeen");
    NSMutableDictionary *cpus = BCMap(@"appCPU");
    NSMutableDictionary *names = BCMap(@"appNames");
    NSMutableDictionary *pRun = BCMap(@"procRun");
    NSMutableDictionary *pSeen = BCMap(@"procSeen");
    NSMutableDictionary *pCPU = BCMap(@"procCPU");
    NSMutableDictionary *pCPUOK = BCMap(@"procCPUOK");
    NSMutableDictionary *appCPUOK = BCMap(@"appCPUOK");
    if (!gProcBase) gProcBase = [NSMutableDictionary dictionary];

    NSMutableArray *running = [NSMutableArray array];
    // Multiple live PIDs can belong to one app (main process + extensions).
    // Add wall-clock runtime once per bundle per sample, while still summing CPU per PID.
    NSMutableSet<NSString *> *runtimeCountedBundles = [NSMutableSet set];
    NSMutableSet<NSString *> *runtimeCountedProcessNames = [NSMutableSet set];
    NSMutableSet<NSString *> *otherRuntimeCountedNames = [NSMutableSet set];
    NSMutableSet<NSNumber *> *livePids = [NSMutableSet set];
    double otherRun = 0, otherCPU = 0, cpuTotal = 0;
    NSInteger cpuOK = 0, cpuDenied = 0, cpuFail = 0;

    for (int i = 0; i < n; i++) {
        @autoreleasepool {
            pid_t pid = pids[i];
            if (pid <= 0) continue;

            struct bc_proc_bsdinfo info;
            memset(&info, 0, sizeof(info));
            if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) <= 0) continue;
            [livePids addObject:@(pid)];
            if (info.pbi_status == BC_PROC_SZOMB || info.pbi_status == BC_PROC_SIDL) continue;
            if (info.pbi_status == BC_PROC_SSTOP) continue;

            // proc_pid_rusage / PROC_PIDTASKINFO 只对同 uid 进程有效。
            // SpringBoard 是 mobile(501)，只对应用进程做 CPU 采集；root 守护进程
            // 直接标记为不可读，界面上显示「—」，不再伪装成 0。
            BOOL cpuReadable = (info.pbi_uid == 501);
            double cpu = -1;
            NSString *cpuSource = nil;
            if (cpuReadable) {
                cpu = BCCPUTimeOfPid(pid, tb, &cpuSource, NULL);
            }

            double prev = [gProcBase[@(pid)] doubleValue];
            BOOL firstSeen = (gProcBase[@(pid)] == nil);
            if (cpu >= 0) {
                gProcBase[@(pid)] = @(cpu);
                if (cpuSource.length && ![gCPUSource isEqualToString:cpuSource]) gCPUSource = cpuSource;
            }
            double cpuDelta = (firstSeen || cpu < 0) ? 0 : MAX(0.0, cpu - prev);
            if (cpuReadable && cpu >= 0) cpuOK++;
            else if (cpuReadable) cpuFail++;
            else cpuDenied++;

            // 先查 SpringBoard 的运行列表（pid -> bundle id），拿不到再读进程路径反查
            NSString *bid = pidMap[@(pid)];
            if (!bid.length && info.pbi_uid == 501) {
                char path[PATH_MAX] = {0};
                if (proc_pidpath(pid, path, sizeof(path)) > 0) {
                    bid = BCBundleIDFromPath([NSString stringWithUTF8String:path]);
                }
            }

            if (bid.length) {
                if (active && delta > 0) {
                    if (![runtimeCountedBundles containsObject:bid]) {
                        [runtimeCountedBundles addObject:bid];
                        run[bid] = @([run[bid] doubleValue] + delta);
                        // 亮屏 / 熄屏分开累计，供设置页的双色条与「亮 / 暗 / 总」分解时长使用。
                        // 屏幕状态未知（gScreenOn < 0）时不归桶，只计总时长，口径与 BCAdvanceTo 一致。
                        if (gScreenOn == 1) {
                            runOn[bid] = @([runOn[bid] doubleValue] + delta);
                        } else if (gScreenOn == 0) {
                            runOff[bid] = @([runOff[bid] doubleValue] + delta);
                        }
                        seen[bid] = @(now.timeIntervalSince1970);
                    }
                    // CPU is process time, so continue summing every PID under this bundle.
                    cpus[bid] = @([cpus[bid] doubleValue] + cpuDelta);
                }
                if (![running containsObject:bid]) [running addObject:bid];
                if (![names[bid] isKindOfClass:[NSString class]]) {
                    NSString *display = BCDisplayNameOfBundleID(bid);
                    if (display.length) names[bid] = display;
                }
                if (cpu >= 0) appCPUOK[bid] = @YES;
                else if (!appCPUOK[bid]) appCPUOK[bid] = @NO;
                cpuTotal += cpuDelta;
            } else {
                // 系统进程、以及少数对不上 bundle 的进程：只做明细，不占应用时长
                char nm[64] = {0};
                NSString *name = nil;
                if (proc_name(pid, nm, sizeof(nm)) > 0 && nm[0]) {
                    name = [NSString stringWithUTF8String:nm];
                }
                if (!name.length) name = [NSString stringWithFormat:@"pid %d", pid];
                if (active && delta > 0) {
                    // Process details aggregate PIDs by name, so add wall time once
                    // per displayed name while retaining per-PID CPU totals.
                    if (![runtimeCountedProcessNames containsObject:name]) {
                        [runtimeCountedProcessNames addObject:name];
                        pRun[name] = @([pRun[name] doubleValue] + delta);
                        // 记下这一轮加时间的时刻：设置页用它每秒外推，
                        // 列表才会像秒表一样连续走，而不是 5 秒跳一格。
                        pSeen[name] = @(now.timeIntervalSince1970);
                    }
                    pCPU[name] = @([pCPU[name] doubleValue] + cpuDelta);
                    if (cpu >= 0) pCPUOK[name] = @YES;
                    else if (!pCPUOK[name]) pCPUOK[name] = @NO;
                    if (info.pbi_uid == 501 && ![otherRuntimeCountedNames containsObject:name]) {
                        [otherRuntimeCountedNames addObject:name];
                        otherRun += delta;
                    }
                }
                otherCPU += cpuDelta;
                cpuTotal += cpuDelta;
            }
        }
    }
    free(pids);

    // pid 会被复用；死掉的进程基线必须清掉，否则新进程会继承旧 pid 的 CPU 起点。
    if (gProcBase.count) {
        for (NSNumber *key in gProcBase.allKeys) {
            if (![livePids containsObject:key]) [gProcBase removeObjectForKey:key];
        }
    }

    if (active) {
        gState[@"appRunning"] = running;
        gState[@"otherRun"] = @(BCNumber(@"otherRun") + otherRun);
        gState[@"otherSeen"] = @(now.timeIntervalSince1970);
        gState[@"otherCPU"] = @(BCNumber(@"otherCPU") + otherCPU);
        gState[@"cpuTotal"] = @(BCNumber(@"cpuTotal") + cpuTotal);
        gState[@"cpuDiag"] = @{@"ok": @(cpuOK), @"denied": @(cpuDenied),
                               @"fail": @(cpuFail), @"source": gCPUSource ?: @"none"};
        gState[@"appCount"] = @(running.count);
        gState[@"procCount"] = @(n);
        gDirty = YES;
    }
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
    // 刚启动、或刚打开电量监听时，系统可能先返回 Unknown。Unknown 绝不能
    // 当成「拔线」：注销后如果正好停在这一瞬，旧代码会误开新一轮、把本轮清零。
    BOOL stateKnown = (batteryState != UIDeviceBatteryStateUnknown);
    NSInteger percent = BCBatteryPercent();
    BOOL wasCharging = gCharging;

    if (stateKnown) {
        if (charging && (percent >= 100 || batteryState == UIDeviceBatteryStateFull)) gSawFull = YES;

        // 连续两次采样都确认电源状态变了，才真的开始 / 结束一轮。
        // 5 秒的延迟换来「读数抖一下不会把本轮清空」。
        if (charging == wasCharging) {
            gChargePending = 0;
        } else {
            gChargePending++;
            if (gChargePending >= 2) {
                if (charging) {
                    BCFreezeCycle(now);                 // 插电：结束本轮，数值保留
                    gState[@"waitingForUnplug"] = @YES;
                    gDirty = YES;
                } else {
                    // 拔线就开新一轮，不再要求「首次必须先充满一次」：拔线时的
                    // 电量和电池容量都读得到，满电只是让第一轮成为一次完整放电，
                    // 不是数据前提。起点电量在诊断里能看到。
                    BCStartCycle(now);
                }
                gCharging = charging;
                gChargePending = 0;
            }
        }
    }

    // 3) 剩余屏幕时间结算
    if (BCFlag(@"active")) BCAdvanceTo(now);

    // 4) 本轮放电量：记库仑计残量（AppleRawCurrentCapacity），设置页用
    //    「拔线残量 − 当前残量」得到本轮放电。这是 mAh 精度的差值，拔线几分钟
    //    就有数，不用等电量掉到下一个整 1%。读不到库仑计时设置页会自动退回
    //    「电量差 × 电池容量」。
    if (percent >= 0) {
        if (BCFlag(@"active") && !charging) {
            if (BCNumber(@"cycleStartPercent") <= 0) {
                gState[@"cycleStartPercent"] = @(percent);
            }
            if (BCNumber(@"firstPercentAfterStart") <= 0) {
                gState[@"firstPercentAfterStart"] = @(percent);
            }
        }
    }
    // IOKit 每秒匹配一次不划算，5 秒读一次足够：gas gauge 本身也是秒级、
    // 且残量一步只有几 mAh。
    if (now.timeIntervalSince1970 - gLastMahRead >= 5) {
        gLastMahRead = now.timeIntervalSince1970;
        NSDictionary *b = BCReadChargeBattery();
        double remaining = [b[@"currentMah"] doubleValue];
        if (remaining > 100) {
            gState[@"lastRemainingMah"] = @(remaining);
            // 起点只在 BCStartCycle 里写。这里绝不补：补的话，每次 SpringBoard
            // 重启都会把当时的残量当成新起点，本轮放电瞬间归零再慢慢涨。
            gMAhSource = (BCNumber(@"cycleStartMah") > 0) ? @"gauge" : @"percent";
        } else {
            gMAhSource = @"percent";
        }
    }
    gState[@"mAhSource"] = gMAhSource;
    gLastSampleDate = now;

    // 5) 应用运行时长：与屏幕状态无关，独立累计
    BCSampleApps(now);

    gState[@"lastCharging"] = @(charging);
    gState[@"lastBatteryPercent"] = @(percent);
    gState[@"sawFull"] = @(gSawFull);
    gState[@"screenOnNow"] = @(gScreenOn == 1);
    gState[@"lastHeartbeat"] = now;
    BCSaveState(NO);
}

#pragma mark - 充电记录实现

// IOKit 读不到时的兜底：只有电量，没有温度。
static NSDictionary *BCChargeFallbackSnapshot(void) {
    UIDeviceBatteryState st = BCBatteryState();
    if (st == UIDeviceBatteryStateUnknown) return nil;
    NSInteger p = BCBatteryPercent();
    return @{@"percent": @(p),
             @"currentMah": @(-1), @"maxMah": @(-1),
             @"voltageMv": @(-1), @"amperageMa": @(-1), @"tempC": @(-1),
             @"charging": @(st == UIDeviceBatteryStateCharging),
             @"external": @(st == UIDeviceBatteryStateCharging || st == UIDeviceBatteryStateFull),
             @"full": @(st == UIDeviceBatteryStateFull)};
}

static NSMutableArray *BCChargeHistory(void) {
    id h = gCharge[@"history"];
    if (![h isKindOfClass:[NSMutableArray class]]) {
        h = [NSMutableArray array];
        gCharge[@"history"] = h;
    }
    return h;
}

static NSMutableDictionary *BCChargeLive(void) {
    id live = gCharge[@"live"];
    return [live isKindOfClass:[NSMutableDictionary class]] ? live : nil;
}

// 等间隔抽稀：3 秒一个原始点，1 小时就是 1200 个；落盘只留 260 个，
// 曲线仍然平滑，100 条历史加起来也只有几百 KB。
static NSArray *BCChargeThin(NSArray *points, NSUInteger limit) {
    if (![points isKindOfClass:[NSArray class]] || points.count == 0) return @[];
    if (points.count <= limit) return points;
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:limit];
    double step = (double)(points.count - 1) / (double)(limit - 1);
    for (NSUInteger i = 0; i < limit; i++) {
        NSUInteger idx = (NSUInteger)llround((double)i * step);
        if (idx >= points.count) idx = points.count - 1;
        [out addObject:points[idx]];
    }
    return out;
}

// 温度是否落在电池物理合理区间。旧版本按 0.1K 硬算，把 3919 这种 0.01°C 的读数
// 算成 118.8°C 写进了 plist，加载时统一清掉，免得升级后那条记录还挂着假温度。
static BOOL BCTempPlausible(double t) { return (t > 1.0 && t < 110.0); }

// 机身最高温：优先 HID 里可信的传感器（名字已过滤 Unknown、值已过滤 0），
// 一个都读不到才退回 IOKit 的电池温度，并注明来源是电池。
static NSDictionary *BCChargeHot(NSDictionary *hid, NSDictionary *bat) {
    NSDictionary *thermal = BCHIDThermalSummary(hid);
    NSDictionary *hot = [thermal isKindOfClass:[NSDictionary class]] ? thermal[@"hottest"] : nil;
    if ([hot isKindOfClass:[NSDictionary class]]) {
        double c = [hot[@"v"] doubleValue];
        if (BCTempPlausible(c)) {
            return @{@"c": @(c), @"name": hot[@"title"] ?: @"机身"};
        }
    }
    double t = [bat[@"tempC"] doubleValue];
    if (BCTempPlausible(t)) return @{@"c": @(t), @"name": @"电池"};
    return nil;
}

static void BCChargeSanitizeLive(NSMutableDictionary *live) {
    NSArray *keys = @[@"startTemp", @"endTemp", @"minTemp", @"maxTemp", @"lastTemp"];
    for (NSString *k in keys) {
        double t = [live[k] doubleValue];
        if (!BCTempPlausible(t)) live[k] = @(-1);
    }
    // 2.4 把 0.0°C（Unknown Source）记成了最高温，这里一并清掉。
    NSArray *hotKeys = @[@"maxHotC", @"hotC", @"lastHot"];
    for (NSString *k in hotKeys) {
        double t = [live[k] doubleValue];
        if (!BCTempPlausible(t)) {
            live[k] = @(-1);
            if ([k isEqualToString:@"maxHotC"]) live[@"maxHotName"] = @"";
        }
    }
    NSArray *pts = live[@"points"];
    if ([pts isKindOfClass:[NSArray class]]) {
        NSMutableArray *fixed = [NSMutableArray arrayWithCapacity:pts.count];
        for (NSDictionary *pt in pts) {
            if (![pt isKindOfClass:[NSDictionary class]]) continue;
            NSMutableDictionary *m = [pt mutableCopy];
            if (!BCTempPlausible([m[@"temp"] doubleValue])) m[@"temp"] = @(-1);
            NSNumber *hot = [m[@"hot"] isKindOfClass:[NSNumber class]] ? m[@"hot"] : nil;
            if (!hot || !BCTempPlausible(hot.doubleValue)) m[@"hot"] = @(-1);
            [fixed addObject:m];
        }
        live[@"points"] = fixed;
    }
}

static void BCChargeApplyClearIfNeeded(void);

static void BCChargeLoad(void) {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:BCChargeFile];
    NSMutableDictionary *root = [NSMutableDictionary dictionary];
    NSArray *history = d[@"history"];
    root[@"history"] = [history isKindOfClass:[NSArray class]] ? [history mutableCopy]
                                                               : [NSMutableArray array];
    NSDictionary *live = d[@"live"];
    if ([live isKindOfClass:[NSDictionary class]] && live.count) {
        NSMutableDictionary *m = [live mutableCopy];
        NSArray *pts = m[@"points"];
        m[@"points"] = [pts isKindOfClass:[NSArray class]] ? [pts mutableCopy]
                                                           : [NSMutableArray array];
        BCChargeSanitizeLive(m);
        root[@"live"] = m;
    }
    gCharge = root;
    BCChargeApplyClearIfNeeded();
}

// 设置页要求清空历史：把标记文件消费掉，并丢掉内存里的 history。
// 正在进行的 live 不动 —— 用户清的是「过往记录」，不是当前这次充电。
static void BCChargeApplyClearIfNeeded(void) {
    if (!gCharge) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:BCChargeClearFlag]) return;
    [fm removeItemAtPath:BCChargeClearFlag error:NULL];
    gCharge[@"history"] = [NSMutableArray array];
}

// live 每 15 秒写一次：设置页自己会读实时值，落盘只负责「进程被杀也不丢」，
// 每秒重写整份文件太磨闪存。结束时 force 写。
static void BCChargeSave(BOOL force) {
    if (!gCharge) return;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (!force && now - gLastChargeWrite < BCChargeWriteGap) return;

    BCChargeApplyClearIfNeeded();

    NSMutableDictionary *root = [NSMutableDictionary dictionary];
    root[@"history"] = BCChargeHistory();
    NSMutableDictionary *live = BCChargeLive();
    if (live) {
        NSMutableDictionary *copy = [live mutableCopy];
        copy[@"points"] = BCChargeThin(live[@"points"], BCChargePointLimit);
        root[@"live"] = copy;
    }

    [[NSFileManager defaultManager] createDirectoryAtPath:[BCChargeFile stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:root
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:NULL];
    if (data) {
        [data writeToFile:BCChargeFile options:NSDataWritingAtomic error:NULL];
        [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0644}
                                         ofItemAtPath:BCChargeFile
                                                error:NULL];
    }
    gLastChargeWrite = now;
}

static void BCChargeFinish(NSDate *now, NSDictionary *bat, BOOL aborted);

static void BCChargeBegin(NSDate *now, NSDictionary *bat, NSDictionary *hid) {
    if (BCChargeLive()) BCChargeFinish(now, bat, YES);   // 上一次没走完，先收尾
    if (!gCharge) BCChargeLoad();

    double p = [bat[@"percent"] doubleValue];
    if (p < 0) p = BCBatteryPercent();
    if (p < 0) p = 0;
    double cur = [bat[@"currentMah"] doubleValue];
    // 电池温度与「温度传感器」页、实时卡片走同一路（HID 的 gas gauge）：
    // IOKit 的 Temperature 在 0.01°C 机型上会被算高 11°C，只做兜底。
    NSDictionary *thermal = BCHIDThermalSummary(hid);
    NSDictionary *zones = [thermal isKindOfClass:[NSDictionary class]] ? thermal[@"zones"] : nil;
    double temp = [zones[@"battery"][@"v"] doubleValue];
    if (!BCTempPlausible(temp)) temp = [bat[@"tempC"] doubleValue];
    BOOL hasTemp = BCTempPlausible(temp);
    double t = hasTemp ? temp : -1;

    // 开始那一刻的功率轨道、各区域温度，作为这条记录的基线
    NSDictionary *rails = BCHIDPowerRails(hid, bat);
    NSDictionary *hotInfo = BCChargeHot(hid, bat);

    NSMutableDictionary *live = [NSMutableDictionary dictionary];
    live[@"start"] = now;
    live[@"startPercent"] = @(p);
    live[@"startMah"] = @(cur);
    live[@"maxMah"] = @([bat[@"maxMah"] doubleValue]);
    live[@"startTemp"] = @(t);
    live[@"endTemp"] = @(t);
    live[@"minTemp"] = @(t);
    live[@"maxTemp"] = @(t);
    // 充电器身份只在开始时读一次，中途换头会重新开始一段会话，所以不用每帧读
    NSDictionary *adapter = BCReadAdapterDetails();
    if (adapter) live[@"adapter"] = adapter;
    live[@"mah"] = @0;
    live[@"wh"] = @0;
    live[@"peakW"] = @0;
    live[@"peakWT"] = @0;
    // 充电器输入 / 电芯侧能量与峰值，HID 读不到时这些字段保持 0 / -1，界面自动隐藏
    live[@"inWh"] = @0;
    live[@"batWh"] = @0;
    live[@"peakInW"] = @0;
    live[@"peakInWT"] = @0;
    live[@"maxHotC"] = @(-1);
    live[@"maxHotName"] = @"";
    live[@"hotName"] = hotInfo[@"name"] ?: @"";
    live[@"hotC"] = hotInfo[@"c"] ?: @(-1);
    live[@"lastHot"] = hotInfo[@"c"] ?: @(-1);
    // 三个主要区域各自的高温，详情页用来区分「电池热」还是「充电 IC 热」
    live[@"maxBatteryC"] = zones[@"battery"][@"v"] ?: @(-1);
    live[@"maxChargerC"] = zones[@"charger"][@"v"] ?: @(-1);
    live[@"maxSocC"] = zones[@"soc"][@"v"] ?: @(-1);
    live[@"lastPercent"] = @(p);
    live[@"lastMah"] = @(cur);
    live[@"lastTemp"] = @(t);
    live[@"lastW"] = rails[@"batW"] ?: @0;
    live[@"lastAmp"] = @(cur > 0 ? [bat[@"amperageMa"] doubleValue] : -1);
    live[@"lastRails"] = rails ?: @{};
    NSMutableArray *pts = [NSMutableArray array];
    [pts addObject:@{@"t": @0, @"p": @(p), @"temp": @(t),
                     @"hot": hotInfo[@"c"] ?: @(-1), @"w": rails[@"batW"] ?: @0, @"m": @0}];
    live[@"points"] = pts;
    gCharge[@"live"] = live;
    gLastChargeTick = now;
    gLastChargeWrite = 0;
    BCChargeSave(YES);
}

// 每秒一个点。电量来自 IOKit，功率轨道与温度来自 HID；电芯侧读不到时用 IOKit
// 的电压电流兜底，所以任何机型至少有一条电量曲线，不会出现空洞。
static void BCChargeSample(NSDate *now, NSDictionary *bat, NSDictionary *hid) {
    NSMutableDictionary *live = BCChargeLive();
    if (!live) return;
    NSDate *start = [live[@"start"] isKindOfClass:[NSDate class]] ? live[@"start"] : now;
    double elapsed = MAX(0, [now timeIntervalSinceDate:start]);
    double dt = gLastChargeTick ? [now timeIntervalSinceDate:gLastChargeTick] : BCChargeInterval;
    if (dt <= 0 || dt > 30) dt = BCChargeInterval;   // 进程挂起过，不硬补那段空白
    gLastChargeTick = now;

    double p = [bat[@"percent"] doubleValue];
    if (p < 0) p = BCBatteryPercent();
    if (p < 0) p = [live[@"lastPercent"] doubleValue];   // 这一帧读不到就沿用上一帧，别把曲线打到 0
    double cur = [bat[@"currentMah"] doubleValue];
    double volt = [bat[@"voltageMv"] doubleValue];
    double amp = [bat[@"amperageMa"] doubleValue];
    // 电池温度：与「温度传感器」页、实时卡片同一路（HID gas gauge），IOKit 兜底
    NSDictionary *thermal = BCHIDThermalSummary(hid);
    NSDictionary *zones = [thermal isKindOfClass:[NSDictionary class]] ? thermal[@"zones"] : nil;
    double temp = [zones[@"battery"][@"v"] doubleValue];
    if (!BCTempPlausible(temp)) temp = [bat[@"tempC"] doubleValue];
    BOOL hasTemp = BCTempPlausible(temp);
    BOOL hasCurrent = (volt > 1000 && amp > 10);
    BOOL reachedFull = [live[@"fullAt"] isKindOfClass:[NSDate class]];

    // 功率轨道：充电器口（VQ0u/IQ0u 或 VQ1u/IQ1u）与电芯侧（VQ0l/VP0u + IQ0B）
    NSDictionary *rails = BCHIDPowerRails(hid, bat);
    double batW = rails ? [rails[@"batW"] doubleValue] : 0;
    if (batW <= 0 && hasCurrent) batW = volt * amp / 1000000.0;

    // mAh：按电流每秒积分；raw 容量刷新慢，只在明显更大时抬一下
    double mah = [live[@"mah"] doubleValue];
    double startMah = [live[@"startMah"] doubleValue];
    if (!reachedFull && hasCurrent) mah += amp * dt / 3600.0;
    if (cur > 0 && startMah > 0) {
        double rawDiff = cur - startMah;
        if (rawDiff > mah + 8) mah = rawDiff;
    }

    double wh = [live[@"wh"] doubleValue];
    if (!reachedFull && hasCurrent) wh += (volt / 1000.0) * (amp / 1000.0) * dt / 3600.0;

    if (batW > [live[@"peakW"] doubleValue]) {
        live[@"peakW"] = @(batW);
        live[@"peakWT"] = @(elapsed);
    }
    if (hasTemp) {
        if (temp > [live[@"maxTemp"] doubleValue] || [live[@"maxTemp"] doubleValue] < -100)
            live[@"maxTemp"] = @(temp);
        if (temp < [live[@"minTemp"] doubleValue] || [live[@"minTemp"] doubleValue] < -100)
            live[@"minTemp"] = @(temp);
        live[@"endTemp"] = @(temp);
    }

    if (rails) {
        live[@"lastRails"] = rails;
        if ([rails[@"hasIn"] boolValue] && !reachedFull) {
            double inW = [rails[@"inW"] doubleValue];
            if (inW > [live[@"peakInW"] doubleValue]) {
                live[@"peakInW"] = @(inW);
                live[@"peakInWT"] = @(elapsed);
            }
            live[@"inWh"] = @([live[@"inWh"] doubleValue] + inW * dt / 3600.0);
        }
        if ([rails[@"hasBat"] boolValue] && !reachedFull) {
            live[@"batWh"] = @([live[@"batWh"] doubleValue] + [rails[@"batW"] doubleValue] * dt / 3600.0);
        }
    }

    // 温度：全机最高用可信传感器，三个主要区域各记各的峰值
    NSDictionary *hotInfo = BCChargeHot(hid, bat);
    double hotC = -1;
    if (hotInfo) {
        hotC = [hotInfo[@"c"] doubleValue];
        live[@"hotName"] = hotInfo[@"name"];
        live[@"hotC"] = @(hotC);
        live[@"lastHot"] = @(hotC);
        if (hotC > [live[@"maxHotC"] doubleValue]) {
            live[@"maxHotC"] = @(hotC);
            live[@"maxHotName"] = hotInfo[@"name"];
        }
    }
    if ([zones isKindOfClass:[NSDictionary class]]) {
        NSArray *pairs = @[@[@"battery", @"maxBatteryC"],
                           @[@"charger", @"maxChargerC"],
                           @[@"soc", @"maxSocC"]];
        for (NSArray *pair in pairs) {
            double c = [zones[pair[0]][@"v"] doubleValue];
            if (!BCTempPlausible(c)) continue;
            if (c > [live[pair[1]] doubleValue]) live[pair[1]] = @(c);
        }
    }

    // 100% 以后停表：后面的涓流不计入「用时」和曲线，避免插一晚上显示 8 小时。
    if (p >= 99.5 && !reachedFull) {
        live[@"fullAt"] = now;
        BCChargeSave(YES);   // 立刻落一次，进程被杀也不会把停表时间丢掉
    }

    if (![live[@"fullAt"] isKindOfClass:[NSDate class]]) {
        NSMutableArray *pts = live[@"points"];
        if (![pts isKindOfClass:[NSMutableArray class]]) pts = [NSMutableArray array];
        [pts addObject:@{@"t": @(elapsed),
                         @"p": @(MAX(0, p)),
                         @"temp": @(hasTemp ? temp : -1),
                         @"hot": @(hotC),
                         @"w": @(batW),
                         @"m": @(MAX(0, mah))}];
        if (pts.count > BCChargeMemLimit) {
            [pts removeObjectsInRange:NSMakeRange(0, pts.count - BCChargeMemLimit)];
        }
        live[@"points"] = pts;
    }

    live[@"mah"] = @(MAX(0, mah));
    live[@"wh"] = @(MAX(0, wh));
    live[@"lastPercent"] = @(MAX(0, p));
    live[@"lastMah"] = @(cur);
    live[@"lastTemp"] = @(hasTemp ? temp : -1);
    live[@"lastW"] = @(batW);
    live[@"lastAmp"] = @(amp);
}

static void BCChargeFinish(NSDate *now, NSDictionary *bat, BOOL aborted) {
    NSMutableDictionary *live = BCChargeLive();
    if (!live) return;
    if (!gCharge) BCChargeLoad();

    NSDate *start = [live[@"start"] isKindOfClass:[NSDate class]] ? live[@"start"] : now;
    NSArray *pts = live[@"points"];
    double lastT = 0;
    if ([pts.lastObject isKindOfClass:[NSDictionary class]]) {
        lastT = [pts.lastObject[@"t"] doubleValue];
    }
    NSDate *end = nil;
    if ([live[@"fullAt"] isKindOfClass:[NSDate class]]) {
        end = live[@"fullAt"];
    } else {
        end = [start dateByAddingTimeInterval:MAX(0, lastT)];
        // 刚拔线：最后一点就在几秒前，用 now 更准；进程死过很久：尾点停在几天前，
        // 这时保留尾点时间，避免把停机时长算进充电用时。
        if ([now timeIntervalSinceDate:end] <= 60) end = now;
    }
    double seconds = MAX(0, [end timeIntervalSinceDate:start]);

    double p = [bat[@"percent"] doubleValue];
    if (p < 0) p = BCBatteryPercent();
    if (p < 0) p = [live[@"lastPercent"] doubleValue];
    double cur = [bat[@"currentMah"] doubleValue];
    double cap = [bat[@"maxMah"] doubleValue];
    double startMah = [live[@"startMah"] doubleValue];

    double mah = [live[@"mah"] doubleValue];
    if (cur > 0 && startMah > 0) {
        double rawDiff = cur - startMah;
        // 拔线时容量已经刷新到位，和积分对得上就用 raw（长期无漂移）；
        // 差太远说明这块电池的 raw 容量压根不随充电更新，仍以积分为准。
        if (rawDiff > 0 && (mah < 1 || (rawDiff > mah * 0.7 && rawDiff < mah * 1.3))) mah = rawDiff;
    }
    if (mah < 1 && cap > 100) {
        double sp = [live[@"startPercent"] doubleValue];
        if (p > sp) mah = (p - sp) / 100.0 * cap;
    }
    double wh = [live[@"wh"] doubleValue];
    if (wh < 0.01 && mah > 0) wh = mah / 1000.0 * 3.85;   // 无电流时按标称电压折算

    NSMutableDictionary *rec = [NSMutableDictionary dictionary];
    rec[@"start"] = start;
    rec[@"end"] = end;
    rec[@"startPercent"] = live[@"startPercent"] ?: @(MAX(0, p));
    rec[@"endPercent"] = @(MAX(0, p));
    rec[@"mah"] = @(MAX(0, mah));
    rec[@"wh"] = @(MAX(0, wh));
    rec[@"seconds"] = @(seconds);
    rec[@"avgW"] = seconds > 1 ? @(wh / (seconds / 3600.0)) : @0;
    rec[@"peakW"] = live[@"peakW"] ?: @0;
    rec[@"peakWT"] = live[@"peakWT"] ?: @0;
    rec[@"maxTemp"] = live[@"maxTemp"] ?: @(-1);
    rec[@"minTemp"] = live[@"minTemp"] ?: @(-1);
    rec[@"startTemp"] = live[@"startTemp"] ?: @(-1);
    rec[@"endTemp"] = live[@"endTemp"] ?: @(-1);
    rec[@"points"] = BCChargeThin(pts, BCChargePointLimit);
    rec[@"aborted"] = @(aborted);

    // 功率流与全机温度：旧记录没有这些键，读取方按键存在性判断。
    double inWh = [live[@"inWh"] doubleValue];
    double batWh = [live[@"batWh"] doubleValue];
    double avgInW = seconds > 1 ? inWh / (seconds / 3600.0) : 0;
    double avgBatW = seconds > 1 ? batWh / (seconds / 3600.0) : 0;
    rec[@"avgInW"] = @(MAX(0, avgInW));
    rec[@"avgBatW"] = @(MAX(0, avgBatW));
    rec[@"avgLossW"] = @((avgInW > 0.5 && avgInW >= avgBatW) ? avgInW - avgBatW : 0);
    rec[@"avgEff"] = @((avgInW > 0.5 && avgBatW > 0) ? MIN(avgBatW / avgInW, 1.0) * 100.0 : 0);
    rec[@"peakInW"] = live[@"peakInW"] ?: @0;
    rec[@"peakInWT"] = live[@"peakInWT"] ?: @0;
    double hot = [live[@"maxHotC"] doubleValue];
    rec[@"maxHotC"] = BCTempPlausible(hot) ? @(hot) : @(-1);
    rec[@"maxHotName"] = BCTempPlausible(hot) ? (live[@"maxHotName"] ?: @"") : @"";
    NSArray *zoneKeys = @[@"maxBatteryC", @"maxChargerC", @"maxSocC"];
    for (NSString *key in zoneKeys) {
        double c = [live[key] doubleValue];
        rec[key] = BCTempPlausible(c) ? @(c) : @(-1);
    }
    rec[@"lastRails"] = live[@"lastRails"] ?: @{};
    rec[@"adapter"] = live[@"adapter"] ?: @{};

    NSMutableArray *history = BCChargeHistory();
    [history insertObject:rec atIndex:0];
    if (history.count > 100) {
        [history removeObjectsInRange:NSMakeRange(100, history.count - 100)];
    }
    [gCharge removeObjectForKey:@"live"];
    BCChargeSave(YES);
}

// 每秒跑一次。插拔各确认三次（3 秒）才动作，避免读数抖一下断成两段。
static void BCChargePollWithBattery(NSDictionary *bat, NSDictionary *hid) {
    if (!gReady) return;
    if (!gCharge) BCChargeLoad();
    if (!bat) bat = BCChargeFallbackSnapshot();
    if (!bat) return;
    if ([bat[@"percent"] doubleValue] < 0) {
        NSInteger p = BCBatteryPercent();
        if (p >= 0) {
            NSMutableDictionary *m = [bat mutableCopy];
            m[@"percent"] = @(p);
            bat = m;
        }
    }

    BOOL plugged = [bat[@"external"] boolValue] || [bat[@"charging"] boolValue];
    NSDate *now = [NSDate date];

    if (!gCRKnown) {
        gCRKnown = YES;
        gCRPlugged = plugged;
        if (plugged) {
            if (!BCChargeLive()) BCChargeBegin(now, bat, hid);
        } else if (BCChargeLive()) {
            BCChargeFinish(now, bat, YES);   // 上次没走完的会话，现在收尾
        }
    } else if (plugged != gCRPlugged) {
        gCRPending++;
        if (gCRPending >= 3) {
            gCRPending = 0;
            gCRPlugged = plugged;
            if (plugged) BCChargeBegin(now, bat, hid);
            else BCChargeFinish(now, bat, NO);
        }
    } else {
        gCRPending = 0;
    }

    if (BCChargeLive()) {
        BCChargeSample(now, bat, hid);
        // 已充满就不再频繁落盘，等拔线时一次性收尾。
        NSMutableDictionary *live = BCChargeLive();
        if (live && ![live[@"fullAt"] isKindOfClass:[NSDate class]]) BCChargeSave(NO);
    }
}

// IOKit 的 IOServiceGetMatchingService 会遍历注册表，不放在 SpringBoard 主线程做；
// 后台串行队列读完，再回主线程更新状态和落盘。HID 的服务列表在 BCHIDSensors 里
// 缓存 8 秒，所以每秒读一次并不等于每秒枚举一次服务。
static void BCChargePoll(void) {
    static dispatch_queue_t queue = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.ytj.batterycycletime.charge", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(queue, ^{
        NSDictionary *bat = BCReadChargeBattery();
        // 只在插着电的时候读 HID：拔电后充电器传感器本来就没了，也省掉无谓的开销。
        NSDictionary *hid = nil;
        if ([bat[@"external"] boolValue] || [bat[@"charging"] boolValue]) {
            hid = BCReadHIDSensors();
        }
        dispatch_async(dispatch_get_main_queue(), ^{ BCChargePollWithBattery(bat, hid); });
    });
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
    gProcBase = [NSMutableDictionary dictionary];
    UIDevice.currentDevice.batteryMonitoringEnabled = YES;

    notify_register_check("com.apple.iokit.hid.displayStatus", &gDisplayCheckToken);
    notify_register_dispatch("com.apple.iokit.hid.displayStatus", &gDisplayDispatchToken,
                             dispatch_get_main_queue(), ^(int token) { BCOnDisplayStatusChanged(token); });

    UIDeviceBatteryState bootState = BCBatteryState();
    BOOL bootStateKnown = (bootState != UIDeviceBatteryStateUnknown);
    gCharging = BCIsCharging(bootState);
    gSawFull = BCFlag(@"sawFull") ||
               (gCharging && (BCBatteryPercent() >= 100 || bootState == UIDeviceBatteryStateFull));

    // 关键修复：以实时探测值为准初始化，不继承文件里可能已经错掉的屏幕标志。
    int probed = BCProbeScreenOn();
    gScreenOn = probed;
    if (probed >= 0) gState[@"lastTickScreenOn"] = @(probed == 1);

    NSDate *now = [NSDate date];
    if (BCFlag(@"active")) {
        // 注销 / 重启后继续本轮：只累加次数，不碰任何本轮数据。
        gState[@"resumeCount"] = @([gState[@"resumeCount"] integerValue] + 1);
        NSDate *last = BCDate(@"lastTick");
        if (gCharging) {
            BCFreezeCycle(now);
        } else if (last && [now timeIntervalSinceDate:last] <= BCRestartGap && gScreenOn >= 0) {
            BCAdvanceTo(now);                   // 仅补记很短的进程缺位
        } else {
            gState[@"lastTick"] = now;          // 长空档无法判断屏幕状态，直接丢弃
        }
    } else if (bootStateKnown && !gCharging && (gSawFull || BCFlag(@"waitingForUnplug"))) {
        // 只有明确读到「未充电」才开新一轮。以前这里不看状态是否有效，
        // 注销（尤其插着线注销）时会误判成已拔线，把刚冻结的一轮清零。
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

    // 充电记录：单独的 1 秒定时器。leeway 只给 0.1 秒，否则系统会把 1 秒的
    // 定时器合并成几秒一次，曲线就变成台阶了。
    BCChargeLoad();
    dispatch_source_t chargeTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                           dispatch_get_main_queue());
    dispatch_source_set_timer(chargeTimer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC),
                              (uint64_t)(BCChargeInterval * NSEC_PER_SEC),
                              (uint64_t)(0.1 * NSEC_PER_SEC));
    dispatch_source_set_event_handler(chargeTimer, ^{ BCChargePoll(); });
    gChargeTimer = chargeTimer;
    dispatch_resume(gChargeTimer);

    gLastSampleDate = [NSDate date];
    gLastAppSample = nil;          // 首次采样只建立 CPU 基线，不补记时间
    BCSample();
    BCSaveState(YES);
}

#pragma mark - 控制中心桥

// 控制中心模块（BatteryCycleTimeCC.bundle）和本 tweak 住在同一个 SpringBoard 进程里。
// 模块用 NSClassFromString 找到这个类，直接拿内存里的 gState：不用等 30 秒落盘，
// 也不会撞上正在写的文件。tweak 被 Choicy 之类挡掉时模块会退回去读 state.plist。
@interface BatteryCycleTimeBridge : NSObject
+ (NSDictionary *)summary;
@end

@implementation BatteryCycleTimeBridge

+ (NSDictionary *)summary {
    if (!gState) return nil;
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[@"on"] = @(BCNumber(@"screenOnSeconds"));
    info[@"off"] = @(BCNumber(@"screenOffSeconds"));
    info[@"active"] = @(BCFlag(@"active"));
    info[@"hasStarted"] = @(BCFlag(@"hasStarted"));
    info[@"screenOn"] = @(gScreenOn == 1);
    info[@"charging"] = @(gCharging);
    info[@"percent"] = @(BCBatteryPercent());
    // R8「拔电电量」：本轮拔线（开始放电）那一刻的电量，供 CC 卡片脚注显示
    // 「拔电 X% → 现 Y%」。BCStartCycle 写入 cycleStartPercent；读不到（-1 / 0）
    // 时用 BCSample 补写的 firstPercentAfterStart 兜底。脏值统一写成 0，
    // 卡片端据此显示占位 / 退化成只显示当前电量，绝不出现 -1%、0%。
    double startPct = BCNumber(@"cycleStartPercent");
    if (startPct <= 0) startPct = BCNumber(@"firstPercentAfterStart");
    info[@"startPercent"] = @(startPct > 0 ? startPct : 0);
    info[@"lastTickScreenOn"] = @(BCFlag(@"lastTickScreenOn"));
    if (BCDate(@"cycleStart")) info[@"start"] = BCDate(@"cycleStart");
    if (BCDate(@"cycleEnd")) info[@"end"] = BCDate(@"cycleEnd");
    if (BCDate(@"lastTick")) info[@"lastTick"] = BCDate(@"lastTick");
    if (BCDate(@"lastHeartbeat")) info[@"heartbeat"] = BCDate(@"lastHeartbeat");
    return info;
}

@end

#pragma mark - 控制中心长按 → 打开「电池周期」完整设置页

// 控制中心模块（BatteryCycleTimeCC.bundle）长按后发 Darwin 通知，最终落到这里。
// 前几版把「打开设置页」放在 CC 模块里，赌 prefs:root= 能被解析、赌 CC 进程有
// 启动 App 的权限 —— 两个都不成立，所以连续几版长按都没反应。
// 本 tweak 明确注入 com.apple.springboard，SpringBoard 自己拥有完整的
// launchapplications 权限，由它拉起 Preferences 最可靠。
// 仍然多候选 URL 逐级降级，全部失败再用 LSApplicationWorkspace 按 bundle id
// 硬拉起，保证至少能进「设置」，不会再停在控制中心只展开卡片。
static int gOpenSettingsToken = 0;

static void BCOpenPrefsURLChain(NSArray<NSString *> *urls, NSUInteger index);

static void BCSpringBoardLaunchPreferences(void) {
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    if (wsClass) {
        SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
        if ([wsClass respondsToSelector:defaultSel]) {
            id ws = ((id (*)(id, SEL))objc_msgSend)(wsClass, defaultSel);
            SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
            if (ws && [ws respondsToSelector:openSel]) {
                ((id (*)(id, SEL, id))objc_msgSend)(ws, openSel, @"com.apple.Preferences");
                return;
            }
        }
    }
    // 再退一步：prefs: 直接打开设置首页（SpringBoard 进程内权限足够）。
    UIApplication *app = [UIApplication sharedApplication];
    NSURL *home = [NSURL URLWithString:@"prefs:"];
    if (app && home) [app openURL:home options:@{} completionHandler:nil];
}

static void BCOpenPrefsURLChain(NSArray<NSString *> *urls, NSUInteger index) {
    if (index >= urls.count) {
        BCSpringBoardLaunchPreferences();
        return;
    }
    UIApplication *app = [UIApplication sharedApplication];
    NSURL *url = [NSURL URLWithString:urls[index]];
    if (!app || !url) {
        BCSpringBoardLaunchPreferences();
        return;
    }
    [app openURL:url options:@{} completionHandler:^(BOOL success) {
        if (success) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            BCOpenPrefsURLChain(urls, index + 1);
        });
    }];
}

static void BCOpenBatterySettingsFromSpringBoard(void) {
    static NSArray<NSString *> *urls = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        urls = @[
            // PreferenceLoader entry plist 名 / App-prefs 变体 / bundle id，按成功率排序
            @"prefs:root=BatteryCycleTimeSettings",
            @"App-prefs:root=BatteryCycleTimeSettings",
            @"prefs:root=com.netskao.batterycycletime.settings",
            @"App-prefs:root=com.netskao.batterycycletime.settings",
            // 兜底：插件列表 / 通用，用户能一眼找到「电池周期」
            @"prefs:root=Tweaks",
            @"prefs:root=General",
        ];
    });
    BCOpenPrefsURLChain(urls, 0);
}

%ctor {
    @autoreleasepool {
        // 控制中心模块长按 → 打开设置页。Darwin 通知同进程/跨进程都可靠。
        notify_register_dispatch("com.netskao.batterycycletime.openSettings",
                                 &gOpenSettingsToken,
                                 dispatch_get_main_queue(),
                                 ^(int token) { BCOpenBatterySettingsFromSpringBoard(); });
        dispatch_async(dispatch_get_main_queue(), ^{ BCStartTracker(); });
    }
}
