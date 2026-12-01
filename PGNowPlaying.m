#import "PGNowPlaying.h"
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

/// 日志统一由插件入口提供。
extern void PGDebugLog(NSString *format, ...);

#pragma mark - MediaRemote 符号

static void (*PGMRRegister)(dispatch_queue_t);
static void (*PGMRGetInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
static void (*PGMRGetIsPlaying)(dispatch_queue_t, void (^)(Boolean));
static void (*PGMRGetClient)(dispatch_queue_t, void (^)(id));
static void (*PGMRGetPID)(dispatch_queue_t, void (^)(int));
static Boolean (*PGMRSendCommand)(int, CFDictionaryRef);
static void (*PGMRSetElapsedTime)(double);

static dispatch_once_t PGMRLoadOnce;
static BOOL PGMRRegistered = NO;

static void PGLoadMediaRemote(void) {
    dispatch_once(&PGMRLoadOnce, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
                              RTLD_LAZY);
        if (!handle) {
            PGDebugLog(@"MediaRemote: dlopen 失败 (%s)", dlerror() ?: "-");
            return;
        }
        PGMRRegister = (void (*)(dispatch_queue_t))dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications");
        PGMRGetInfo = (void (*)(dispatch_queue_t, void (^)(CFDictionaryRef)))dlsym(handle, "MRMediaRemoteGetNowPlayingInfo");
        PGMRGetIsPlaying = (void (*)(dispatch_queue_t, void (^)(Boolean)))dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        PGMRGetClient = (void (*)(dispatch_queue_t, void (^)(id)))dlsym(handle, "MRMediaRemoteGetNowPlayingClient");
        PGMRGetPID = (void (*)(dispatch_queue_t, void (^)(int)))dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationPID");
        PGMRSendCommand = (Boolean (*)(int, CFDictionaryRef))dlsym(handle, "MRMediaRemoteSendCommand");
        PGMRSetElapsedTime = (void (*)(double))dlsym(handle, "MRMediaRemoteSetElapsedTime");
        PGDebugLog(@"MediaRemote: 已加载 注册=%d 信息=%d 播放态=%d 命令=%d 客户端=%d",
                   PGMRRegister != NULL, PGMRGetInfo != NULL, PGMRGetIsPlaying != NULL,
                   PGMRSendCommand != NULL, PGMRGetClient != NULL);
    });
}

#pragma mark - 前台 App / pid → bundle id

static NSString *PGStringFromObject(id object, NSString *selectorName) {
    if (!object || selectorName.length == 0) return nil;
    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) return nil;
    @try {
        id value = ((id (*)(id, SEL))objc_msgSend)(object, selector);
        return [value isKindOfClass:NSString.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

/// 曾经在这里用过 SpringBoardServices 的 SBFrontmostApplicationDisplayIdentifier，
/// 想拿到比 LSApplicationWorkspace 更准的前台 App。结果它在这个系统上会把一个
/// 根本不是地址的值（0x10000003）当指针返回，ARC 一 retain 就 EXC_BAD_ACCESS，
/// SpringBoard 直接进安全模式。收益只是判定更准一点，风险是整台机器进安全模式，
/// 所以这个接口永久弃用 —— 前台 App 一律走 LSApplicationWorkspace。
static NSString *PGFrontmostBundleIdentifier(void) {
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!workspaceClass) return nil;
    @try {
        id workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, @selector(defaultWorkspace));
        if (!workspace) return nil;
        SEL selector = @selector(frontmostApplication);
        if (![workspace respondsToSelector:selector]) return nil;
        id application = ((id (*)(id, SEL))objc_msgSend)(workspace, selector);
        return PGStringFromObject(application, @"bundleIdentifier");
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSString *PGBundleIdentifierForPID(int pid) {
    if (pid <= 0) return nil;
    Class controllerClass = NSClassFromString(@"SBApplicationController");
    if (!controllerClass) return nil;
    @try {
        id controller = ((id (*)(id, SEL))objc_msgSend)(controllerClass, @selector(sharedInstance));
        if (!controller) return nil;
        // 不同系统版本这两个选择子有的有一个没有，挨个试，取到就算。
        for (NSString *name in @[@"applicationWithPid:", @"applicationWithProcessIdentifier:"]) {
            SEL selector = NSSelectorFromString(name);
            if (![controller respondsToSelector:selector]) continue;
            id application = ((id (*)(id, SEL, int))objc_msgSend)(controller, selector, pid);
            NSString *bundle = PGStringFromObject(application, @"bundleIdentifier");
            if (bundle.length) return bundle;
        }
        return nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

#pragma mark - 时间轴常量

/// 手动播放/暂停后，MediaRemote 的推送往往滞后一拍。这段时间内以用户的操作为准。
static const NSTimeInterval PGCommandGrace = 2.5;
/// 拖动进度条后，等 MediaRemote 追上目标位置的保护窗口。
static const NSTimeInterval PGSeekGuard = 3.0;
/// 超过这个差值就当作跳转（拖动 / 换歌 / 长时间没采样），直接重锚。
static const double PGClockJump = 2.5;
/// 单次校准最多修正这么多秒（平滑追赶用）。差得更多就分几拍追上去，
/// 这样秒数永远不会一次跳好几格，只会"某一秒稍微长一点"，肉眼看不出来。
static const double PGClockCatchUp = 0.30;

#pragma mark -

@interface PGNowPlaying ()
@property (nonatomic, assign) BOOL monitoring;
@property (nonatomic, assign, getter=isPlaying) BOOL playing;
@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic, copy, nullable) NSString *artist;
@property (nonatomic, copy, nullable) NSString *album;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *frontmostBundleIdentifier;
@property (nonatomic, assign) double duration;
@property (nonatomic, copy, nullable) NSData *artworkData;
@property (nonatomic, copy) NSString *signature;
@property (nonatomic, strong, nullable) NSTimer *pollTimer;
@property (nonatomic, strong, nullable) dispatch_queue_t queue;

/**
 * 读秒时钟 —— 整个播放进度的唯一权威。
 *
 *   当前秒数 = clockBase + (CACurrentMediaTime() - clockStamp) * clockRate
 *
 * 只做两件事：播放时按倍速往前走、暂停时停住。任何 MediaRemote 采样都只是
 * "校准"这个钟，绝不让它往回跳。以前把一堆启发式塞进 elapsed getter 里，
 * 结果暂停后恢复、切歌、拖动互相打架，秒数就时走时停。
 */
@property (nonatomic, assign) double clockBase;
@property (nonatomic, assign) NSTimeInterval clockStamp;
@property (nonatomic, assign) double clockRate;
@property (nonatomic, assign) BOOL clockValid;

/// 上一次采样的原始秒数 / 换算后的秒数 / 采样时刻。
@property (nonatomic, assign) double lastReportedElapsed;
@property (nonatomic, assign) double lastSampleElapsed;
@property (nonatomic, assign) NSTimeInterval lastSampleStamp;
@property (nonatomic, assign) BOOL hasSample;
/// 最近一次确认"播放进度确实在前进"的时刻。
@property (nonatomic, assign) NSTimeInterval lastMovementStamp;
/// 实测倍速：用"报上来的秒数变化 / 经过时间"反推，比字典里的 PlaybackRate 可靠。
@property (nonatomic, assign) double measuredRate;
@property (nonatomic, assign) NSTimeInterval measuredRateStamp;
/// 上一次"不同的"原始秒数与它的到货时刻，用来算实测倍速。
@property (nonatomic, assign) double lastDistinctElapsed;
@property (nonatomic, assign) NSTimeInterval lastDistinctStamp;
/// 回退采样确认用：连续两次落在同一点才认为是外部跳转。
@property (nonatomic, assign) double rewindCandidate;

@property (nonatomic, copy) NSString *elapsedTrackKey;
/// 上一次采样用的推送时间戳，用来判断这份字典是不是"新推的"。
@property (nonatomic, strong) NSDate *lastInfoTimestamp;
@property (nonatomic, assign) BOOL mrIsPlaying;
@property (nonatomic, assign) BOOL hasPlaybackRate;
@property (nonatomic, assign) double lastRate;
@property (nonatomic, assign) BOOL elapsedAdvancing;   // 仅用于日志

/// 拖动进度条后的保护窗口。
@property (nonatomic, assign) double seekTarget;
@property (nonatomic, assign) NSTimeInterval seekGuardStamp;

/// 手动播放/暂停命令的宽限窗口。
@property (nonatomic, assign) BOOL hasCommand;
@property (nonatomic, assign) BOOL commandPlaying;
@property (nonatomic, assign) NSTimeInterval commandStamp;

@property (nonatomic, assign) NSUInteger infoRequestSerial;
@property (nonatomic, assign) NSUInteger lastAppliedInfoSerial;
@property (nonatomic, assign) NSUInteger playingRequestSerial;
@property (nonatomic, assign) NSUInteger lastAppliedPlayingSerial;
@property (nonatomic, assign) BOOL loggedMissingTitleKeys;
@property (nonatomic, assign) BOOL loggedMissingTimestamp;
@property (nonatomic, assign) NSTimeInterval lastTimelineLog;
@end

@implementation PGNowPlaying

+ (instancetype)sharedInstance {
    static PGNowPlaying *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _signature = @"";
        _queue = dispatch_queue_create("com.netskao.perfectgrabber.nowplaying", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

#pragma mark - 时钟

/// 秒数 = 锚点 + 走过的时间 × 倍速。暂停（rate = 0）时自然冻结。
- (double)elapsed {
    if (!self.clockValid) return 0.0;
    NSTimeInterval now = CACurrentMediaTime();
    double value = self.clockBase + MAX(0.0, now - self.clockStamp) * self.clockRate;
    if (self.duration > 0.0) value = MIN(self.duration, value);
    return MAX(0.0, value);
}

/// "在播"完全由时钟决定：时钟在走就是播放中，停住就是暂停。
- (BOOL)isPlaying {
    if (self.hasCommand && CACurrentMediaTime() - self.commandStamp < PGCommandGrace) {
        return self.commandPlaying;
    }
    return self.clockRate > 0.01;
}

- (BOOL)pgCommandActiveAt:(NSTimeInterval)now {
    return self.hasCommand && (now - self.commandStamp) < PGCommandGrace;
}

/// 把时钟重设到某个位置。换歌、从头开始、清空时用。
- (void)pgResetTimelineTo:(double)seconds rate:(double)rate {
    NSTimeInterval now = CACurrentMediaTime();
    self.clockBase = MAX(0.0, isfinite(seconds) ? seconds : 0.0);
    self.clockStamp = now;
    self.clockRate = MAX(0.0, isfinite(rate) ? rate : 0.0);
    self.clockValid = YES;
    self.hasSample = NO;
    self.lastReportedElapsed = self.clockBase;
    self.lastSampleElapsed = self.clockBase;
    self.lastSampleStamp = now;
    self.rewindCandidate = 0.0;
    self.seekGuardStamp = 0.0;
    self.lastMovementStamp = 0.0;
    self.lastDistinctElapsed = self.clockBase;
    self.lastDistinctStamp = now;
}

/// 换挡：先把当前秒数定格，再改倍速，避免时间被重复计算或倒算。
- (void)pgSetRate:(double)rate at:(NSTimeInterval)now {
    if (!self.clockValid) {
        self.clockValid = YES;
        self.clockBase = 0.0;
        self.clockStamp = now;
        self.clockRate = rate;
        return;
    }
    if (fabs(rate - self.clockRate) <= 0.0001) return;
    double current = self.clockBase + MAX(0.0, now - self.clockStamp) * self.clockRate;
    self.clockBase = current;
    self.clockStamp = now;
    self.clockRate = rate;
}

- (void)pgLogTimeline:(NSString *)reason from:(double)predicted to:(double)sample {
    NSTimeInterval now = CACurrentMediaTime();
    if (now - self.lastTimelineLog < 0.8) return;
    self.lastTimelineLog = now;
    PGDebugLog(@"读秒: %@ 本地%.2f → 采样%.2f (差%.2f) 速率%.2f",
               reason, predicted, sample, sample - predicted, self.clockRate);
}

#pragma mark - 生命周期

- (void)startMonitoring {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self startMonitoring];
        });
        return;
    }
    if (self.monitoring) return;

    PGLoadMediaRemote();
    if (!PGMRRegister) {
        PGDebugLog(@"MediaRemote: 注册函数缺失，音乐功能不可用");
        return;
    }

    self.monitoring = YES;
    if (!PGMRRegistered) {
        PGMRRegistered = YES;
        // 注册到主队列：通知回调直接落在主线程，读取状态和刷新 UI 都不用再跨线程。
        PGMRRegister(dispatch_get_main_queue());
    }
    // 观察者跟着"这一次监听"走：关卡片时会被移除，重新打开必须重新挂上，
    // 否则只有 1 秒轮询兜底，暂停/继续要等一秒才反应，看着就像"读秒坏了"。
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center removeObserver:self];
    for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
        [center addObserver:self selector:@selector(handleMediaNotification:) name:name object:nil];
    }

    // 兜底轮询：0.25 秒拉一次进度。App 的推送间隔常常是 1~5 秒，采样越密，
    // 「时间戳补偿」要补的年龄就越短，读秒误差也越小（这是读秒准不准的关键）。
    // 播放态 / 客户端查询较重，每 4 拍（约 1 秒）查一次。
    [self.pollTimer invalidate];
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.25
                                             target:self
                                           selector:@selector(handlePollTimer)
                                           userInfo:nil
                                            repeats:YES];
    timer.tolerance = 0.05;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    self.pollTimer = timer;

    [self refresh];
}

- (void)stopMonitoring {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self stopMonitoring];
        });
        return;
    }
    [self.pollTimer invalidate];
    self.pollTimer = nil;
    if (self.monitoring) {
        [NSNotificationCenter.defaultCenter removeObserver:self];
    }
    self.monitoring = NO;
    // 下次打开卡片时重新从 MediaRemote 起锚，别拿几分钟前的旧时钟接着跑。
    self.clockValid = NO;
    self.clockRate = 0.0;
    self.hasSample = NO;
    self.hasCommand = NO;
}

- (void)handleMediaNotification:(NSNotification *)notification {
    // 通知里直接带着播放态，比再发一次查询快一拍，先用上。
    id value = notification.userInfo[@"kMRMediaRemoteNowPlayingApplicationIsPlayingUserInfoKey"];
    if ([value respondsToSelector:@selector(boolValue)]) {
        self.mrIsPlaying = [value boolValue];
        [self recomputePlaying];
    }
    [self refresh];
}

- (void)handlePollTimer {
    static NSUInteger tick = 0;
    tick += 1;
    if (!self.monitoring) return;
    // 拍拍只拉进度（轻量）；播放态、客户端、前台 App 每秒对齐一次。
    [self fetchInfo];
    if (tick % 4 == 0) {
        [self fetchIsPlaying];
        [self fetchClient];
        self.frontmostBundleIdentifier = PGFrontmostBundleIdentifier();
    }
    // 每 5 秒一行状态，方便下次直接看出读秒卡在哪一步（正常播放时位置应稳步增长）。
    if (tick % 20 == 0) {
        PGDebugLog(@"读秒诊断: 位置%.2f/%.0f 速率%.2f 时钟%d 在播%d 原始%.2f 距上次采样%.1fs 推送=%@",
                   self.elapsed, self.duration, self.clockRate, self.clockValid,
                   self.isPlaying, self.lastReportedElapsed,
                   self.hasSample ? CACurrentMediaTime() - self.lastSampleStamp : -1.0,
                   self.lastInfoTimestamp ? @"有" : @"无");
    }
}

#pragma mark - 查询

- (void)refresh {
    if (!self.monitoring) return;
    [self fetchInfo];
    [self fetchIsPlaying];
    [self fetchClient];
    self.frontmostBundleIdentifier = PGFrontmostBundleIdentifier();
}

- (void)fetchInfo {
    if (!PGMRGetInfo) return;
    NSUInteger requestSerial = ++self.infoRequestSerial;
    __weak typeof(self) weakSelf = self;
    PGMRGetInfo(self.queue, ^(CFDictionaryRef information) {
        NSDictionary *dictionary = information ? [(__bridge NSDictionary *)information copy] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            PGNowPlaying *strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.monitoring || requestSerial < strongSelf.lastAppliedInfoSerial) return;
            strongSelf.lastAppliedInfoSerial = requestSerial;
            [strongSelf applyInformation:dictionary];
        });
    });
}

- (void)fetchIsPlaying {
    if (!PGMRGetIsPlaying) return;
    NSUInteger requestSerial = ++self.playingRequestSerial;
    __weak typeof(self) weakSelf = self;
    PGMRGetIsPlaying(self.queue, ^(Boolean isPlaying) {
        dispatch_async(dispatch_get_main_queue(), ^{
            PGNowPlaying *strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.monitoring || requestSerial < strongSelf.lastAppliedPlayingSerial) return;
            strongSelf.lastAppliedPlayingSerial = requestSerial;
            strongSelf.mrIsPlaying = isPlaying ? YES : NO;
            [strongSelf recomputePlaying];
        });
    });
}

- (void)fetchClient {
    __weak typeof(self) weakSelf = self;
    if (PGMRGetClient) {
        PGMRGetClient(self.queue, ^(id client) {
            NSString *bundle = PGStringFromObject(client, @"bundleIdentifier");
            int pid = 0;
            if (bundle.length == 0) {
                SEL selector = @selector(pid);
                if ([client respondsToSelector:selector]) {
                    @try {
                        pid = ((int (*)(id, SEL))objc_msgSend)(client, selector);
                    } @catch (__unused NSException *exception) {
                        pid = 0;
                    }
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf applyBundleIdentifier:bundle pid:pid];
            });
        });
        return;
    }
    if (PGMRGetPID) {
        PGMRGetPID(self.queue, ^(int pid) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf applyBundleIdentifier:nil pid:pid];
            });
        });
    }
}

#pragma mark - 采样 → 校准时钟

/**
 * 一次 MediaRemote 采样就调一次。
 *
 * 处理顺序：
 *  1. 先用 kMRMediaRemoteNowPlayingInfoTimestamp 把"采样时刻的秒数"补到"此刻的秒数"；
 *  2. 判断这一步时间轴有没有真的在走（决定暂停还是播放）；
 *  3. 用采样值校准本地钟 —— 只允许向前修正、或确认过的跳转，绝不无声倒退。
 */
- (void)pgIngestElapsed:(double)sampleElapsed
        reportedElapsed:(double)reportedElapsed
                   rate:(double)mrRate
               hasRate:(BOOL)hasRate
             mrPlaying:(BOOL)mrPlaying
             freshPush:(BOOL)freshPush
           hasPushTime:(BOOL)hasPushTime
                 atNow:(NSTimeInterval)now {
    BOOL hadSample = self.hasSample;
    NSTimeInterval gap = hadSample ? (now - self.lastSampleStamp) : 0.0;

    // ---- 0. 实测倍速 ----
    // 相当多 App（尤其游戏/流媒体）的 PlaybackRate 字段是空的，或者暂停后一直留着 0，
    // 但推上来的 ElapsedTime 是准的。用"秒数变化 ÷ 经过时间"反推倍速最可靠：
    // 只要时间轴真的在动，就一定能测到 1.0（或 1.25/1.5），完全不依赖字典字段。
    if (reportedElapsed > self.lastDistinctElapsed + 0.05) {
        NSTimeInterval span = now - self.lastDistinctStamp;
        if (self.lastDistinctStamp > 0.0 && span > 0.18 && span < 6.0) {
            double measured = (reportedElapsed - self.lastDistinctElapsed) / span;
            if (measured > 0.40 && measured < 2.10) {
                self.measuredRate = self.measuredRate > 0.0 ? (self.measuredRate * 0.6 + measured * 0.4) : measured;
                self.measuredRateStamp = now;
            }
        }
        self.lastDistinctElapsed = reportedElapsed;
        self.lastDistinctStamp = now;
    } else if (self.lastDistinctStamp <= 0.0) {
        self.lastDistinctElapsed = reportedElapsed;
        self.lastDistinctStamp = now;
    }

    BOOL advanced = hadSample && gap > 0.05 && (reportedElapsed - self.lastReportedElapsed) > 0.12;
    BOOL rewoundSample = hadSample && (reportedElapsed - self.lastReportedElapsed) < -0.40;
    self.elapsedAdvancing = advanced;
    if (advanced) self.lastMovementStamp = now;

    // ---- 1. 此刻该走还是该停 ----
    BOOL commanded = [self pgCommandActiveAt:now];
    BOOL pauseLocked = commanded && !self.commandPlaying;
    // 实测倍速只在"MR 说在播"或"刚刚确实看到进度在动"时才采信，
    // 否则暂停后会把 8 秒前的旧倍速继续用下去。
    BOOL measuredFresh = self.measuredRate > 0.0
        && (now - self.measuredRateStamp) < 8.0
        && (mrPlaying || (now - self.lastMovementStamp) < 2.5);

    double rate = 0.0;
    if (commanded) {
        rate = self.commandPlaying ? 1.0 : 0.0;
    } else if (measuredFresh) {
        // 有实测证据就照它走 —— 这是"秒数不走"最常见的根因：字典 rate=0，
        // 但进度其实一直在前进。
        rate = self.measuredRate;
    } else if (mrPlaying) {
        rate = (hasRate && mrRate > 0.01) ? MIN(mrRate, 2.0) : 1.0;
    } else if (hasRate && mrRate > 0.01 && (now - self.lastMovementStamp) < 3.0) {
        rate = mrRate;
    } else {
        rate = 0.0;
    }

    // ---- 2. 校准 ----
    if (!self.clockValid) {
        self.clockBase = sampleElapsed;
        self.clockStamp = now;
        self.clockRate = rate;
        self.clockValid = YES;
    } else {
        double predicted = self.clockBase + MAX(0.0, now - self.clockStamp) * self.clockRate;
        double diff = sampleElapsed - predicted;
        BOOL guarded = self.seekGuardStamp > 0.0 && (now - self.seekGuardStamp) < PGSeekGuard;
        // 只有"确实收到了 App 的新推送"才允许大幅跳转，否则同一份旧字典被反复读到会来回拉。
        BOOL trustJumps = !hasPushTime || freshPush;
        // 已经播到尾部又回到开头：循环/重播，直接认。
        BOOL naturalRestart = self.duration > 0.0 && predicted >= self.duration - 0.75 && sampleElapsed <= 1.5;

        if (pauseLocked) {
            self.rewindCandidate = 0.0;
        } else if (guarded) {
            if (fabs(sampleElapsed - self.seekTarget) <= 1.2) {
                self.seekGuardStamp = 0.0;
                self.clockBase = sampleElapsed;
                self.clockStamp = now;
            }
        } else if (naturalRestart) {
            self.clockBase = sampleElapsed;
            self.clockStamp = now;
            self.rewindCandidate = 0.0;
            [self pgLogTimeline:@"重锚(重播)" from:predicted to:sampleElapsed];
        } else if (diff > PGClockJump) {
            if (trustJumps) {
                self.clockBase = sampleElapsed;
                self.clockStamp = now;
                self.rewindCandidate = 0.0;
                [self pgLogTimeline:@"重锚(向前跳转)" from:predicted to:sampleElapsed];
            }
        } else if (diff > 0.06) {
            // 平滑追赶：单拍最多补 0.3s，差得更多分几拍追上。
            // 这样秒数不会一次跳好几格，最多是"某一秒稍微长 0.3 秒"，肉眼无感。
            self.clockBase = predicted + MIN(diff, PGClockCatchUp);
            self.clockStamp = now;
        } else if (diff < -PGClockJump) {
            // 往回退一大截：必须"有新推送 + 连续两次落在同一位置"才认，否则就是旧样本。
            if (trustJumps && fabs(sampleElapsed - self.rewindCandidate) < 0.40) {
                self.clockBase = sampleElapsed;
                self.clockStamp = now;
                self.rewindCandidate = 0.0;
                [self pgLogTimeline:@"重锚(确认回退)" from:predicted to:sampleElapsed];
            } else {
                self.rewindCandidate = sampleElapsed;
                if (rewoundSample) self.elapsedAdvancing = NO;
            }
        }
        // -2.5s < diff < 0.06s：本地单调钟比滞后样本更准，保持不动（永不倒退）。

        // ---- 3. 换挡时先把当前秒数定格，再改倍速 ----
        if (fabs(rate - self.clockRate) > 0.0001) {
            double current = self.clockBase + MAX(0.0, now - self.clockStamp) * self.clockRate;
            double oldRate = self.clockRate;
            self.clockBase = current;
            self.clockStamp = now;
            self.clockRate = rate;
            PGDebugLog(@"读秒: 速率 %.2f → %.2f (源=%@ 实测%.2f) 位置%.1f 样本%.1f",
                       oldRate, rate,
                       commanded ? @"按键" : (measuredFresh ? @"实测" : (hasRate ? @"字典" : @"播放态")),
                       self.measuredRate, current, sampleElapsed);
        }
    }

    self.lastReportedElapsed = reportedElapsed;
    self.lastSampleElapsed = sampleElapsed;
    self.lastSampleStamp = now;
    self.hasSample = YES;
    [self notifyIfChanged];
}

- (void)recomputePlaying {
    NSTimeInterval now = CACurrentMediaTime();
    if ([self pgCommandActiveAt:now]) {
        [self notifyIfChanged];
        return;
    }
    // 字典里带速率时，一切交给采样处理（速率 + 时间轴前进）。
    if (self.hasPlaybackRate) {
        [self notifyIfChanged];
        return;
    }
    BOOL moving = (now - self.lastMovementStamp) < 2.5;
    BOOL measuredFresh = self.measuredRate > 0.0 && (now - self.measuredRateStamp) < 8.0
        && (self.mrIsPlaying || moving);
    double rate = 0.0;
    if (measuredFresh) rate = self.measuredRate;
    else if (self.mrIsPlaying || moving) rate = 1.0;
    [self pgSetRate:rate at:now];
    [self notifyIfChanged];
}

- (void)applyInformation:(NSDictionary *)dictionary {
    if (!dictionary) {
        self.title = nil;
        self.artist = nil;
        self.album = nil;
        self.duration = 0.0;
        self.artworkData = nil;
        self.hasPlaybackRate = NO;
        self.lastRate = 0.0;
        self.mrIsPlaying = NO;
        self.elapsedAdvancing = NO;
        self.hasCommand = NO;
        [self pgResetTimelineTo:0.0 rate:0.0];
        [self notifyIfChanged];
        return;
    }

    // ---- 元数据 ----
    id title = dictionary[@"kMRMediaRemoteNowPlayingInfoTitle"];
    id artist = dictionary[@"kMRMediaRemoteNowPlayingInfoArtist"];
    id album = dictionary[@"kMRMediaRemoteNowPlayingInfoAlbum"];
    NSString *resolvedTitle = [title isKindOfClass:NSString.class] ? title : nil;
    self.artist = [artist isKindOfClass:NSString.class] ? artist : nil;
    self.album = [album isKindOfClass:NSString.class] ? album : nil;
    if (resolvedTitle.length == 0) {
        // 有的 App 只填专辑名；再不行就把字典里到底有哪些键打出来，下次一眼能看出差在哪。
        if ([album isKindOfClass:NSString.class] && [album length]) {
            resolvedTitle = album;
        } else if (dictionary.count > 0 && !self.loggedMissingTitleKeys) {
            self.loggedMissingTitleKeys = YES;
            PGDebugLog(@"NowPlaying: 信息里没有标题，键=%@", [dictionary.allKeys componentsJoinedByString:@","]);
        }
    }
    self.title = resolvedTitle;

    id durationObject = dictionary[@"kMRMediaRemoteNowPlayingInfoDuration"];
    double incomingDuration = [durationObject respondsToSelector:@selector(doubleValue)] ? [durationObject doubleValue] : 0.0;
    if (!isfinite(incomingDuration) || incomingDuration < 0.0) incomingDuration = 0.0;

    // ---- 播放速率 ----
    id rateObject = dictionary[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
    BOOL hasRate = [rateObject respondsToSelector:@selector(doubleValue)];
    double mrRate = hasRate ? [rateObject doubleValue] : 0.0;
    if (!isfinite(mrRate) || mrRate < 0.0) mrRate = 0.0;
    BOOL rateChanged = (hasRate != self.hasPlaybackRate) || (hasRate && fabs(mrRate - self.lastRate) > 0.01);
    self.hasPlaybackRate = hasRate;
    self.lastRate = mrRate;

    // ---- 原始进度 ----
    id elapsedObject = dictionary[@"kMRMediaRemoteNowPlayingInfoElapsedTime"];
    BOOL hasElapsed = [elapsedObject respondsToSelector:@selector(doubleValue)];
    double reportedElapsed = hasElapsed ? [elapsedObject doubleValue] : 0.0;
    if (!isfinite(reportedElapsed) || reportedElapsed < 0.0) reportedElapsed = 0.0;

    // ---- 换歌检测：标题 + 时长变了就当成新的一条时间轴 ----
    // 只看歌名：流媒体常常先把 Duration 报成 0、过一会儿才给真实时长，
    // 以前把时长也拼进 key，导致同一首歌被误判成"换歌"，秒数直接跳回 0。
    NSString *rawTitle = [title isKindOfClass:NSString.class] ? title : nil;
    BOOL trackChanged = NO;
    if (rawTitle.length) {
        if (self.elapsedTrackKey.length && ![self.elapsedTrackKey isEqualToString:rawTitle]) trackChanged = YES;
        self.elapsedTrackKey = rawTitle;
    }
    self.duration = incomingDuration;

    if (trackChanged) {
        self.hasCommand = NO;
        self.hasSample = NO;
        self.rewindCandidate = 0.0;
        self.seekGuardStamp = 0.0;
        self.lastMovementStamp = 0.0;
        self.measuredRate = 0.0;
        self.measuredRateStamp = 0.0;
        self.lastDistinctStamp = 0.0;
        self.clockValid = NO;
        PGDebugLog(@"读秒: 换歌 → %@", rawTitle ?: @"-");
    }

    // ---- 时间戳补偿 ----
    // MediaRemote 的 ElapsedTime 是"App 推送那一刻"的值，Timestamp 就是那一刻的 NSDate。
    // 直接拿它当"现在"会让秒数永远落后推送间隔；补上这段年龄才是真正准确的读秒。
    NSTimeInterval infoAge = 0.0;
    BOOL hasPushTime = NO;
    BOOL freshPush = NO;
    id timestampObject = dictionary[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    if ([timestampObject isKindOfClass:NSDate.class]) {
        hasPushTime = YES;
        infoAge = [NSDate.date timeIntervalSinceDate:timestampObject];
        if (!isfinite(infoAge) || infoAge < 0.0) infoAge = 0.0;
        // 夹住上限而不是清零：清零会让秒数在越过阈值时突然倒退一大截。
        if (infoAge > 4.0) infoAge = 4.0;
        NSDate *previous = self.lastInfoTimestamp;
        // 同一份推送被轮询反复读到，elapsed 不会变，不能被当成"跳转"。
        freshPush = (previous == nil) || fabs([timestampObject timeIntervalSinceDate:previous]) > 0.02;
        if (freshPush) self.lastInfoTimestamp = timestampObject;
    } else if (!self.loggedMissingTimestamp && hasElapsed) {
        self.loggedMissingTimestamp = YES;
        PGDebugLog(@"读秒: 字典里没有 Timestamp，按采样时刻起算");
    }

    if (!hasElapsed) {
        // 没有进度字段：只按速率/播放态决定钟走不走，位置保持不变。
        if (hasRate || self.mrIsPlaying) {
            BOOL commanded = [self pgCommandActiveAt:CACurrentMediaTime()];
            double rate = commanded ? (self.commandPlaying ? 1.0 : 0.0)
                                    : (hasRate ? (mrRate > 0.01 ? mrRate : 0.0) : (self.mrIsPlaying ? 1.0 : 0.0));
            [self pgSetRate:rate at:CACurrentMediaTime()];
        }
        [self notifyIfChanged];
        return;
    }

    // 时间戳补偿也要讲证据：字典里的 PlaybackRate 可能是上一状态留下的 1.0，
    // 真暂停时按它外推会把秒数一路推过头。只有"MR 说在播"或"进度确实在动"
    // 才认为这段时间是有效的播放时间。
    BOOL sampleMoving = self.hasSample && (reportedElapsed - self.lastReportedElapsed) > 0.12;
    double sampleElapsed = reportedElapsed;
    if (infoAge > 0.0) {
        double extrapolationRate = 0.0;
        if (self.mrIsPlaying) {
            extrapolationRate = hasRate ? MIN(mrRate, 1.5) : 1.0;
        } else if (hasRate && mrRate > 0.01 && sampleMoving) {
            extrapolationRate = MIN(mrRate, 1.5);
        }
        sampleElapsed += infoAge * extrapolationRate;
    }
    if (incomingDuration > 0.0) sampleElapsed = MIN(sampleElapsed, incomingDuration);
    sampleElapsed = MAX(0.0, sampleElapsed);

    [self pgIngestElapsed:sampleElapsed
          reportedElapsed:reportedElapsed
                     rate:mrRate
                 hasRate:hasRate
               mrPlaying:self.mrIsPlaying
               freshPush:freshPush
             hasPushTime:hasPushTime
                   atNow:CACurrentMediaTime()];

    // 进度条要用的封面。不进签名（否则每秒都在回调），面板自己按拍读。
    id artwork = dictionary[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    self.artworkData = [artwork isKindOfClass:NSData.class] ? artwork : nil;

    if (rateChanged && hasRate) {
        PGDebugLog(@"NowPlaying: 播放速率 %.2f 位置%.1f/%.0f", mrRate, sampleElapsed, incomingDuration);
    }
    [self notifyIfChanged];
}

- (void)applyBundleIdentifier:(NSString *)bundleIdentifier pid:(int)pid {
    NSString *resolved = bundleIdentifier.length ? bundleIdentifier : PGBundleIdentifierForPID(pid);
    self.bundleIdentifier = resolved;
    [self notifyIfChanged];
}

- (void)notifyIfChanged {
    NSString *signature = [NSString stringWithFormat:@"%d|%@|%@|%@|%@|%@",
                           self.playing,
                           self.title ?: @"", self.artist ?: @"", self.album ?: @"",
                           self.bundleIdentifier ?: @"",
                           self.frontmostBundleIdentifier ?: @""];
    if ([signature isEqualToString:self.signature]) return;
    BOOL firstTime = self.signature.length == 0;
    self.signature = signature;

    // 变化才打一行，别刷屏；这行是排查"为什么没认出在放歌"的唯一依据。
    PGDebugLog(@"NowPlaying: %@ playing=%d 标题=%@ 歌手=%@ 速率=%.2f MR播放态=%d 进度走=%d 位置=%.1f/%.0f app=%@ front=%@",
               firstTime ? @"首个状态" : @"状态变化",
               self.playing, self.title ?: @"-", self.artist ?: @"-",
               self.lastRate, self.mrIsPlaying, self.elapsedAdvancing,
               self.elapsed, self.duration,
               self.bundleIdentifier ?: @"-", self.frontmostBundleIdentifier ?: @"-");

    if (self.onChange) self.onChange(self);
}

#pragma mark - 控制

- (BOOL)canSeek {
    PGLoadMediaRemote();
    return PGMRSetElapsedTime != NULL && isfinite(self.duration) && self.duration > 0.0;
}

- (void)seekToElapsedTime:(double)seconds {
    PGLoadMediaRemote();
    // Seeking without a valid timeline or the private API would silently target an
    // arbitrary position. Keep the UI disabled and fail closed in the model too.
    if (!PGMRSetElapsedTime || !isfinite(seconds) || !isfinite(self.duration) || self.duration <= 0.0) return;
    double target = MAX(0.0, MIN(seconds, self.duration));
    NSTimeInterval now = CACurrentMediaTime();
    self.clockValid = YES;
    self.clockBase = target;
    self.clockStamp = now;
    self.lastReportedElapsed = target;
    self.lastSampleElapsed = target;
    self.lastSampleStamp = now;
    self.hasSample = YES;
    self.seekTarget = target;
    self.seekGuardStamp = now;
    self.rewindCandidate = 0.0;
    PGMRSetElapsedTime(target);
    PGDebugLog(@"读秒: 拖动到 %.1f/%.0f（保护窗口 %.0fs）", target, self.duration, PGSeekGuard);
    [self refresh];
}

/// 用户点了播放/暂停：立刻让时钟跟着走或停，不等 MediaRemote 那 1 秒的延迟。
- (void)applyManualPlaybackOverride:(BOOL)playing {
    NSTimeInterval now = CACurrentMediaTime();
    double current = self.elapsed;    // 必须在换挡之前取值
    self.clockValid = YES;
    self.clockBase = current;
    self.clockStamp = now;
    self.clockRate = playing ? 1.0 : 0.0;
    self.hasCommand = YES;
    self.commandPlaying = playing;
    self.commandStamp = now;
    self.lastReportedElapsed = current;
    self.lastSampleElapsed = current;
    self.lastSampleStamp = now;
    self.hasSample = YES;
    self.rewindCandidate = 0.0;
    self.seekGuardStamp = 0.0;
    PGDebugLog(@"读秒: 按键%@，定格在 %.1f", playing ? @"播放" : @"暂停", current);
    [self notifyIfChanged];
}

- (void)sendCommand:(PGMediaCommand)command {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self sendCommand:command]; });
        return;
    }
    if (command == PGMediaCommandPause) [self applyManualPlaybackOverride:NO];
    else if (command == PGMediaCommandPlay) [self applyManualPlaybackOverride:YES];
    PGLoadMediaRemote();
    if (!PGMRSendCommand) {
        PGDebugLog(@"MediaRemote: 无法发送命令 %ld（符号缺失）", (long)command);
        return;
    }
    @try {
        Boolean result = PGMRSendCommand((int)command, NULL);
        PGDebugLog(@"MediaRemote: 命令 %ld 发送 %@", (long)command, result ? @"成功" : @"失败");
    } @catch (__unused NSException *exception) {
        PGDebugLog(@"MediaRemote: 命令 %ld 抛出异常", (long)command);
    }
    // MediaRemote 的状态推送有延迟，300ms 后再对一次，让按钮立刻跟上。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self refresh];
    });
}

@end
