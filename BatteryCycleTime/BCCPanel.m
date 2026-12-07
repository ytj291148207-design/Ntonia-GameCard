//
//  BCCPanel.m
//  BatteryCycleTime 控制中心模块
//
//  数据来源有两个，优先级从高到低：
//    1. 同进程的 BatteryCycleTimeBridge（tweak 注入在 SpringBoard 里，拿的是内存里的
//       gState，5 秒采样一次，永远是最新的）；
//    2. state.plist（tweak 被 Choicy 之类挡掉时的兜底，最多落后 30 秒）。
//
//  收起态是 1×1 的一格：一枚太阳（经典亮度太阳，8 条三角射线）+ 月牙，太阳单独
//  顺时针缓慢旋转（速度在「设置 → 控制中心 → 电池周期」里可调）。单击整格（不是
//  长按）就让 CC 把 platter 撑开，展开后是三列（图标 / 时长 / 名称）
//  + 一条「☀ 23% ▰▰▰▰ 77% ☾」通栏渐变条。
//
//  ==== 3.4 三项并版 ====
//  A) 长按进完整页（前几版一直失败，这次换层重做）：
//    - 手势 UILongPressGestureRecognizer 挂在面板上，cancelsTouchesInView=NO，
//      delegate 允许与系统长按「同时识别」，不再和系统手势互斥竞争落败；
//    - 系统接管产生的 TouchCancel 不再是「清零放弃」，而是「长按成立」的确认信号
//      （按够 0.30s 即触发），另配 token 化硬计时兜底，三条路径去重触发一次；
//    - 打开动作不再赌 prefs:root= 自定义标识（PreferenceLoader 根本不解析它），
//      改为多候选 URL 降级 + 发 Darwin 通知由 SpringBoard 主 tweak 硬拉起 Preferences。
//  B) R7 修「展开卡片后点卡片冻屏」：整格 _tileButton + 长按识别器只在【收起态】
//     生效；展开态两者全关，改由 _expandedTapButton 接一个纯 TouchUpInside 轻点 →
//     进「电池周期」完整页（Q2 用户选定），不收起卡片、不碰模块容器、不带任何
//     长按 / 硬计时 / 手势协商。收起态：单击展开 / 长按进设置页 / 快滑不误触不变。
//  C) R8「拔电电量」：脚注一行显示「拔电 87% → 现 54%」，数据来自本轮
//     BCStartCycle 写入的 cycleStartPercent（桥接短键 startPercent），
//     无数据时退化成「电量 X%」或占位，绝不出现 -1% / 0%。
//  展开改由容器的 setExpanded:animated: 同步触发，抬手就进转场动画，不再等
//  requestExpandModule 的异步派发；内容用 alpha 淡入淡出跟着 platter 形变走。
//
//  4.24.8 起不再自己铺任何底色：底板完全交给系统那层 platter 毛玻璃，
//  它会跟着壁纸 / 背景取样，深浅和偏色都是系统在算，模糊透过来的颜色每处都不一样。
//  真机实测这块 platter 连浅色模式下也是深灰玻璃，所以文字固定纯白，
//  不跟系统外观走——动态色在浅色模式下会把字写成近黑，压在深玻璃上直接看不见。
//

#import "BCCPanel.h"
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import <notify.h>
#import <math.h>

static NSString * const BCCStateFile = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static const CGFloat BCCExpandedHeight = 174.0;

// 太阳旋转偏好：与 BCCModuleSettingsController 共用同一个偏好域。
static NSString * const BCCSpinDefaultsDomain = @"com.netskao.batterycycletime.cc";
static NSString * const BCCSpinEnabledKey = @"CCSunSpinEnabled";
static NSString * const BCCSpinSecondsKey = @"CCSunSpinSeconds";
static const NSInteger BCCSpinDefaultSeconds = 12;
static const NSInteger BCCSpinMinSeconds = 0;
static const NSInteger BCCSpinMaxSeconds = 20;

// 读取旋转速度：0 表示不转，正数表示「秒/圈」。默认 12，钳到 0–20。
static NSInteger BCCSpinSecondsValue(void) {
    CFStringRef domain = (__bridge CFStringRef)BCCSpinDefaultsDomain;
    CFPropertyListRef enabledRef = CFPreferencesCopyAppValue((__bridge CFStringRef)BCCSpinEnabledKey, domain);
    if (enabledRef) {
        BOOL enabled = (CFGetTypeID(enabledRef) == CFBooleanGetTypeID()) ? CFBooleanGetValue(enabledRef) : YES;
        CFRelease(enabledRef);
        if (!enabled) return 0;
    }
    NSInteger seconds = BCCSpinDefaultSeconds;
    CFPropertyListRef secondsRef = CFPreferencesCopyAppValue((__bridge CFStringRef)BCCSpinSecondsKey, domain);
    if (secondsRef) {
        if (CFGetTypeID(secondsRef) == CFNumberGetTypeID()) {
            double value = 0;
            CFNumberGetValue(secondsRef, kCFNumberDoubleType, &value);
            seconds = (NSInteger)llround(value);
        }
        CFRelease(secondsRef);
    }
    if (seconds < BCCSpinMinSeconds) seconds = BCCSpinMinSeconds;
    if (seconds > BCCSpinMaxSeconds) seconds = BCCSpinMaxSeconds;
    return seconds;
}

// 长按磁贴 → 打开设置 App 的「电池周期」完整页。
//
// 前几版一直失败的真正原因（查过 PreferenceLoader / CCSupport 源码后确认）：
//   1. prefs:root=<自定义标识> 不是系统 Settings.app 认识的 root。PreferenceLoader
//      只 hook 了「设置首页 PrefsListController -specifiers」注入入口，根本没有解析
//      prefs: URL 的代码；iOS 10 起第三方进程调用 prefs: 还被额外限制。所以
//      prefs:root=BatteryCycleTimeSettings 最多开到设置首页，甚至毫无反应。
//   2. 控制中心模块的 openURL 上下文不一定有启动 App 的权限。
//
// 这次换成「降级链 + 换进程」两招，不再依赖任何单一假设：
//   - 依次尝试多个候选 URL，靠 openURL 的 completion 判断成功与否，失败就换下一个；
//   - 同时发 Darwin 通知，交给明确注入 com.apple.springboard 的主 tweak，
//     由 SpringBoard 进程用 LSApplicationWorkspace 硬拉起 Preferences 兜底；
//   - 最坏情况也至少能打开「设置」App，不会再停在控制中心只展开卡片。
static NSString * const BCCOpenSettingsNote = @"com.netskao.batterycycletime.openSettings";

static NSArray<NSString *> *BCCPrefsURLCandidates(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        list = @[
            // PreferenceLoader entry plist 名 / App-prefs 变体 / bundle id，按成功率排序
            @"prefs:root=BatteryCycleTimeSettings",
            @"App-prefs:root=BatteryCycleTimeSettings",
            @"prefs:root=com.netskao.batterycycletime.settings",
            @"App-prefs:root=com.netskao.batterycycletime.settings",
            // 兜底：至少落到插件列表 / 设置首页，用户能一眼找到「电池周期」
            @"prefs:root=Tweaks",
            @"prefs:root=General",
            @"prefs:",
        ];
    });
    return list;
}

// 最终兜底：用 LSApplicationWorkspace 直接按 bundle id 拉起设置 App。
// 全部走运行时动态解析，不硬链接任何私有框架，避免编译 / 加载失败。
static void BCCLaunchPreferencesFallback(void) {
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!wsClass) return;
    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    if (![wsClass respondsToSelector:defaultSel]) return;
    id ws = ((id (*)(id, SEL))objc_msgSend)(wsClass, defaultSel);
    if (!ws) return;
    SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if ([ws respondsToSelector:openSel]) {
        ((id (*)(id, SEL, id))objc_msgSend)(ws, openSel, @"com.apple.Preferences");
        return;
    }
    SEL openURLSel = NSSelectorFromString(@"openURL:");
    if ([ws respondsToSelector:openURLSel]) {
        ((id (*)(id, SEL, id))objc_msgSend)(ws, openURLSel,
                                            [NSURL URLWithString:@"prefs:"]);
    }
}

static void BCCTryOpenPrefsChain(NSArray<NSString *> *urls, NSUInteger index) {
    if (index >= urls.count) {
        BCCLaunchPreferencesFallback();
        return;
    }
    UIApplication *app = [UIApplication sharedApplication];
    NSURL *url = [NSURL URLWithString:urls[index]];
    if (!app || !url) {
        BCCLaunchPreferencesFallback();
        return;
    }
    [app openURL:url options:@{} completionHandler:^(BOOL success) {
        if (success) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            BCCTryOpenPrefsChain(urls, index + 1);
        });
    }];
}

static void BCCRequestOpenBatterySettings(void) {
    // 主路径：通知 SpringBoard 主 tweak（它无条件硬拉起设置 + 尽力直达完整页）。
    notify_post(BCCOpenSettingsNote.UTF8String);
    // 本地也按降级链尽力直达「电池周期」完整页；链走到底会掉进
    // BCCLaunchPreferencesFallback 把设置 App 拉起。
    BCCTryOpenPrefsChain(BCCPrefsURLCandidates(), 0);
    // prefs: 常返回 success=YES 却没有真正导航（假阳性），所以额外兜底一次，
    // 保证长按绝不会停在控制中心只展开卡片。
    // 必须「延迟」：若立即用不带 root 的 openApplicationWithBundleID: 拉起，
    // 会把上面带 prefs:root= 的 URL 直达覆盖成设置首页。延迟到 URL 转场结束后
    // 再执行，此时设置已在前台，重复激活幂等、不会重置页面栈。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.50 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ BCCLaunchPreferencesFallback(); });
}

#pragma mark - 颜色

// 控制中心的 platter 不分深浅模式都是一块深灰玻璃（浅色模式实测也是），
// 所以文字一律纯白，靠透明度分层级，浅色模式下也不会变成黑字消失。
static UIColor *BCCPrimaryText(void)   { return [UIColor colorWithWhite:1.00 alpha:1.00]; }
static UIColor *BCCSecondaryText(void) { return [UIColor colorWithWhite:1.00 alpha:0.88]; }
static UIColor *BCCTertiaryText(void)  { return [UIColor colorWithWhite:1.00 alpha:0.70]; }
static UIColor *BCCTrackColor(void)    { return [UIColor colorWithWhite:1.0 alpha:0.18]; }

// 图标与渐变的色标固定在「亮黄→橙」「亮蓝→靛蓝」这一段，
// 两段一暖一冷，在浅色和深色毛玻璃上都分得开。
static UIColor *BCCSunTint(void) {
    return [UIColor colorWithRed:1.00 green:0.72 blue:0.10 alpha:1.0];
}
static UIColor *BCCMoonTint(void) {
    return [UIColor colorWithRed:0.30 green:0.50 blue:1.00 alpha:1.0];
}
static UIColor *BCCOrange(void) { return BCCSunTint(); }
static UIColor *BCCBlue(void)   { return BCCMoonTint(); }
static UIColor *BCCGreen(void) {
    return [UIColor colorWithRed:0.20 green:0.80 blue:0.36 alpha:1.0];
}

// 渐变条的四个端点。CGColor 不会跟着 traitCollection 走，深浅切换时要手动重设。
static void BCCApplyRingColors(CAGradientLayer *sun, CAGradientLayer *night,
                               UITraitCollection *traits) {
    BOOL dark = (traits.userInterfaceStyle == UIUserInterfaceStyleDark);
    UIColor *sunA = dark ? [UIColor colorWithRed:1.00 green:0.84 blue:0.36 alpha:1]
                         : [UIColor colorWithRed:1.00 green:0.80 blue:0.27 alpha:1];
    UIColor *sunB = dark ? [UIColor colorWithRed:1.00 green:0.64 blue:0.10 alpha:1]
                         : [UIColor colorWithRed:0.98 green:0.58 blue:0.02 alpha:1];
    UIColor *nightA = dark ? [UIColor colorWithRed:0.52 green:0.68 blue:1.00 alpha:1]
                           : [UIColor colorWithRed:0.42 green:0.60 blue:1.00 alpha:1];
    UIColor *nightB = dark ? [UIColor colorWithRed:0.24 green:0.42 blue:0.96 alpha:1]
                           : [UIColor colorWithRed:0.15 green:0.30 blue:0.85 alpha:1];
    sun.colors   = @[(id)sunA.CGColor, (id)sunB.CGColor];
    night.colors = @[(id)nightA.CGColor, (id)nightB.CGColor];
}

static void BCCSetText(UILabel *label, NSString *text) {
    if (![label.text isEqualToString:text]) label.text = text;
}

#pragma mark - 数据

// 与设置页同一个口径：只在心跳新鲜、屏幕亮着、距上次采样不到 6 秒时补最近这一小段，
// 让面板上的秒数真的在走，而不是每 5 秒跳一格。
@interface BCCSnapshot : NSObject
@property (nonatomic) double on;
@property (nonatomic) double off;
@property (nonatomic) BOOL active;
@property (nonatomic) BOOL hasStarted;
@property (nonatomic) BOOL screenOn;
@property (nonatomic) BOOL charging;
@property (nonatomic) BOOL lastTickScreenOn;
@property (nonatomic) NSInteger percent;
// R8：本轮拔线（开始放电）那一刻的电量。0 = 无有效数据。
@property (nonatomic) NSInteger startPercent;
@property (nonatomic, strong) NSDate *start;
@property (nonatomic, strong) NSDate *end;
@property (nonatomic, strong) NSDate *lastTick;
@property (nonatomic, strong) NSDate *heartbeat;
+ (instancetype)current;
- (double)liveDelta;
@end

static double BCCDouble(id value) {
    return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0;
}
static BOOL BCCBool(id value) {
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : NO;
}
static NSDate *BCCDate(id value) {
    return [value isKindOfClass:[NSDate class]] ? value : nil;
}

@implementation BCCSnapshot

+ (instancetype)current {
    NSDictionary *raw = nil;

    Class bridge = NSClassFromString(@"BatteryCycleTimeBridge");
    if (bridge && [bridge respondsToSelector:@selector(summary)]) {
        id summary = ((id (*)(id, SEL))objc_msgSend)(bridge, @selector(summary));
        if ([summary isKindOfClass:[NSDictionary class]]) raw = summary;
    }
    if (!raw) {
        NSData *data = [NSData dataWithContentsOfFile:BCCStateFile];
        if (data) {
            id plist = [NSPropertyListSerialization propertyListWithData:data
                                                                options:NSPropertyListImmutable
                                                                 format:NULL
                                                                  error:NULL];
            if ([plist isKindOfClass:[NSDictionary class]]) raw = plist;
        }
    }

    BCCSnapshot *s = [BCCSnapshot new];
    if (!raw) return s;

    // tweak 侧的桥用短键，state.plist 用长键，两边都认。
    s.on       = BCCDouble(raw[@"on"] ?: raw[@"screenOnSeconds"]);
    s.off      = BCCDouble(raw[@"off"] ?: raw[@"screenOffSeconds"]);
    s.active   = BCCBool(raw[@"active"]);
    s.hasStarted = BCCBool(raw[@"hasStarted"]);
    s.screenOn = BCCBool(raw[@"screenOn"] ?: raw[@"screenOnNow"]);
    s.charging = BCCBool(raw[@"charging"]);
    s.lastTickScreenOn = BCCBool(raw[@"lastTickScreenOn"]);
    s.percent  = (NSInteger)BCCDouble(raw[@"percent"] ?: raw[@"lastBatteryPercent"]);
    // R8：tweak 桥用短键 startPercent，state.plist 用长键 cycleStartPercent；
    // -1 / 0 / 越界都是脏值，一律归 0（卡片显示占位，不出现 -1%、0%）。
    NSInteger startPct = (NSInteger)BCCDouble(raw[@"startPercent"] ?: raw[@"cycleStartPercent"]);
    s.startPercent = (startPct > 0 && startPct <= 100) ? startPct : 0;
    s.start    = BCCDate(raw[@"start"] ?: raw[@"cycleStart"]);
    s.end      = BCCDate(raw[@"end"] ?: raw[@"cycleEnd"]);
    s.lastTick = BCCDate(raw[@"lastTick"]);
    s.heartbeat = BCCDate(raw[@"heartbeat"] ?: raw[@"lastHeartbeat"]);
    return s;
}

- (double)liveDelta {
    if (!self.active || !self.lastTick || !self.heartbeat) return 0;
    NSTimeInterval age = [[NSDate date] timeIntervalSinceDate:self.heartbeat];
    if (age < 0 || age >= 120) return 0;
    NSTimeInterval delta = [[NSDate date] timeIntervalSinceDate:self.lastTick];
    if (delta <= 0 || delta >= 6.0) return 0;
    if (!self.lastTickScreenOn) return 0;
    return delta;
}

@end

#pragma mark - 排版小工具

static NSString *BCCTimeLong(double value) {
    NSInteger seconds = MAX(0, (NSInteger)value);
    return [NSString stringWithFormat:@"%ld:%02ld:%02ld",
            (long)(seconds / 3600), (long)((seconds % 3600) / 60), (long)(seconds % 60)];
}

static NSString *BCCPercentText(double part, double total) {
    if (total <= 0) return @"—";
    return [NSString stringWithFormat:@"%.0f%%", part / total * 100.0];
}

#pragma mark - 面板

@interface BCCPanelView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, strong) BCCSnapshot *snapshot;
@property (nonatomic) BOOL expanded;
// 进/出窗口时回调，控制器据此开关秒表（CC 容器不一定会走 viewWillAppear）。
@property (nonatomic, copy) void (^windowChanged)(BOOL inWindow);
// 单击整格时回调控制器，由它去请求 CC 展开/收起。
@property (nonatomic, copy) void (^tapHandler)(void);
// 长按整格时回调控制器，由它去打开设置 App 的「电池周期」页。
@property (nonatomic, copy) void (^longPressHandler)(void);
- (void)refresh;
- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated;
@end

@implementation BCCPanelView {
    // 展开态的所有内容都放在这一层里：布局按整卡尺寸算，最后整体缩到 90%。
    UIView *_contentView;

    // 收起态（1×1）：一个 38pt 容器里装太阳 + 月牙两个独立图层。
    // 太阳要单独顺时针旋转，所以不能再是一张合体 logo。
    UIView *_compactContainer;
    UIImageView *_sunView;
    UIImageView *_moonView;

    // 整格 UIButton（收起态专用）：用系统原生触摸跟踪区分单击/长按（长按被系统
    // 接管时走 TouchCancel，而不是 TouchUpInside），比手势 + 手工计时更跟手可靠。
    // R7：展开态把它 userInteractionEnabled 关掉，彻底让位给系统 platter。
    UIButton *_tileButton;
    // R7：展开态专用的安全轻点，只接 TouchUpInside，不带任何长按 / 硬计时 /
    // 手势协商。点一下 = 打开「电池周期」完整设置页，不碰模块容器、不收起卡片。
    UIButton *_expandedTapButton;
    // 长按识别器存成 ivar：展开态要 enabled=NO，杜绝与系统 platter 手势打架。
    UILongPressGestureRecognizer *_longPressRecognizer;

    // 展开态：标题行 + 三列（图标 / 时长 / 名称）+ 渐变比例条 + 脚注。
    UILabel *_headerLabel;
    UILabel *_stateLabel;
    UIView *_stateDot;
    NSMutableArray<UIView *> *_statBoxes;
    NSMutableArray<UIImageView *> *_statIcons;
    NSMutableArray<UILabel *> *_statValues;
    NSMutableArray<UILabel *> *_statCaptions;

    // 比例条两端：☀ 23% ▰▰▰▰▰ 77% ☾
    UIImageView *_sunIcon;
    UIImageView *_moonIcon;
    UILabel *_onPercentLabel;
    UILabel *_offPercentLabel;
    UIView *_barTrack;
    UIView *_barOn;
    UIView *_barOff;
    CAGradientLayer *_barOnGrad;
    CAGradientLayer *_barOffGrad;
    UILabel *_footerLabel;

    // refresh 算好比例先存着，等 layoutSubviews 拿到真实宽度再画条。
    double _pendingOn, _pendingOff, _pendingTotal;

    // 上一次给 SF Symbol 出图的尺寸；变了才重建，避免每帧新建 image。
    CGFloat _iconPointSize;

    // 按下时刻；每次 TouchDown 递增 _pressToken，让上一次挂起的硬计时自动作废。
    CFTimeInterval _touchDownTime;
    NSUInteger _pressToken;
    // 手指是否仍按在磁贴上（TouchDown 置 YES，抬手 / 被系统接管置 NO）。
    BOOL _fingerDown;
    // 本次按下是否已经触发过长按（跳设置页），用来去重、并吞掉之后的抬手。
    BOOL _longPressFired;
}

- (UILabel *)makeLabel:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight mono:(BOOL)mono {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = mono ? [UIFont monospacedDigitSystemFontOfSize:size weight:weight]
                      : [UIFont systemFontOfSize:size weight:weight];
    label.textAlignment = NSTextAlignmentCenter;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.55;
    label.lineBreakMode = NSLineBreakByClipping;
    return label;
}

- (UIImageView *)makeSymbol:(NSString *)name tint:(UIColor *)tint size:(CGFloat)size {
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightSemibold];
    UIImage *image = [UIImage systemImageNamed:name withConfiguration:config];
    UIImageView *view = [[UIImageView alloc] initWithImage:image];
    view.tintColor = tint;
    view.contentMode = UIViewContentModeScaleAspectFit;
    return view;
}

// 模块图标用的是 bundle 里的 Icon.png（和「添加控件」列表里显示的是同一张）。
// 文件名按大小写精确匹配：iOS 的 APFS 区分大小写，写 "icon" 找不到 "Icon.png"。
- (UIImage *)moduleIcon {
    static UIImage *icon = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *bundle = [NSBundle bundleForClass:[BCCPanelView class]];
        icon = [UIImage imageNamed:@"Icon" inBundle:bundle compatibleWithTraitCollection:nil];
        if (!icon) {
            NSString *path = [bundle pathForResource:@"Icon" ofType:@"png"];
            if (path) icon = [UIImage imageWithContentsOfFile:path];
        }
    });
    return icon;
}

#pragma mark 磁贴图标

// 4.5 起磁贴拆成两个独立图层：太阳（经典亮度太阳，8 条三角射线）+ 月牙。
// 太阳要单独旋转，所以各自裁成正方形、图形中心即正方形中心，
// rotate 绕 layer 中心（anchorPoint 0.5,0.5）转就是绕太阳中心转。
- (UIImage *)bundleImage:(NSString *)baseName {
    NSBundle *bundle = [NSBundle bundleForClass:[BCCPanelView class]];
    UIImage *image = [UIImage imageNamed:baseName inBundle:bundle compatibleWithTraitCollection:nil];
    if (!image) {
        NSString *path = [bundle pathForResource:baseName ofType:@"png"];
        if (path) image = [UIImage imageWithContentsOfFile:path];
    }
    return image;
}

- (UIImage *)tileSunImage {
    return [self bundleImage:@"TileSun"] ?: [self moduleIcon];
}

- (UIImage *)tileMoonImage {
    return [self bundleImage:@"TileMoon"] ?: [self moduleIcon];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return self;
    self.backgroundColor = [UIColor clearColor];

    // 整格 UIButton 只承接「单击」。长按完全交给下面挂在面板上的
    // UILongPressGestureRecognizer，两者职责分开，不再互相抢判定。
    _tileButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _tileButton.backgroundColor = [UIColor clearColor];
    _tileButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_tileButton addTarget:self action:@selector(tileTouchDown)
          forControlEvents:UIControlEventTouchDown];
    [_tileButton addTarget:self action:@selector(tileTouchCancel)
          forControlEvents:UIControlEventTouchCancel];
    [_tileButton addTarget:self action:@selector(tileTouchUpOutside)
          forControlEvents:UIControlEventTouchUpOutside];
    [_tileButton addTarget:self action:@selector(tileTapped)
          forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_tileButton];
    [NSLayoutConstraint activateConstraints:@[
        [_tileButton.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_tileButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_tileButton.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_tileButton.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];

    // 长按 → 打开设置 App 的「电池周期」完整页。
    //
    // 4.5 的 UILongPressGestureRecognizer 没生效，是因为默认 cancelsTouchesInView=YES
    // 且没有声明「允许与系统手势同时识别」：控制中心容器自带的长按手势优先级更高，
    // 两个手势互斥竞争，我们的识别器被系统判为失败，长按就只剩「展开卡片」。
    // 这里两处关键设置：
    //   - cancelsTouchesInView = NO：不抢按钮的触摸跟踪，单击照常由 UIButton 处理；
    //   - delegate 的 shouldRecognizeSimultaneously 返回 YES：与系统长按「并存」而非
    //     「竞争」，系统手势识别与否都不影响我们收到 Began，从根上绕开竞争落败。
    // allowableMovement 让「下拉/滑动关闭控制中心」自动不构成长按，避免误触。
    _longPressRecognizer =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                    action:@selector(tileLongPressed:)];
    _longPressRecognizer.minimumPressDuration = 0.35;
    _longPressRecognizer.allowableMovement = 12.0;
    _longPressRecognizer.cancelsTouchesInView = NO;
    _longPressRecognizer.delegate = self;
    [self addGestureRecognizer:_longPressRecognizer];

    // R7 展开态轻点：铺满整卡，但默认关闭，只有 setExpanded:YES 才启用。
    // 只挂 TouchUpInside 一个事件，不接 TouchDown、不接长按识别器、不参与
    // shouldRecognizeSimultaneously，因此不会与系统 platter 的下拉/收起手势竞争，
    // 也不会在展开态误触发「长按 → 打开设置 App」把两个转场撞在一起（冻屏根因）。
    // 注意必须加在 _contentView 之上（后 addSubview），否则被内容层挡住收不到点击。
    _expandedTapButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _expandedTapButton.backgroundColor = [UIColor clearColor];
    _expandedTapButton.translatesAutoresizingMaskIntoConstraints = NO;
    _expandedTapButton.userInteractionEnabled = NO;   // 收起态禁用
    [_expandedTapButton addTarget:self action:@selector(expandedTapped)
                 forControlEvents:UIControlEventTouchUpInside];

    // ---- 暗化层已去掉 ----
    // 4.24.8：展开卡不再铺 52% 黑底。系统 platter 自己会按身后的壁纸做毛玻璃，
    // 颜色、模糊、圆角都由系统算，深浅模式下自动跟着变，不再需要自己压暗。

    // ---- 展开内容容器 ----
    // 卡片内容整体缩到 90%：容器尺寸仍按整卡算，transform 等比缩小，
    // 字号 / 图标 / 进度条一起变小，四周自然留出 5% 的边。
    _contentView = [UIView new];
    _contentView.backgroundColor = [UIColor clearColor];
    _contentView.userInteractionEnabled = NO;
    _contentView.clipsToBounds = NO;
    _contentView.transform = CGAffineTransformMakeScale(0.9, 0.9);
    [self addSubview:_contentView];

    // ---- 收起态（1×1）----
    // 38pt 容器居中，里面按原 Logo 构图放太阳（左上）+ 月牙（右下）。
    _compactContainer = [UIView new];
    _compactContainer.backgroundColor = [UIColor clearColor];
    _compactContainer.userInteractionEnabled = NO;
    _compactContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_compactContainer];
    [NSLayoutConstraint activateConstraints:@[
        [_compactContainer.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_compactContainer.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_compactContainer.widthAnchor constraintEqualToConstant:38],
        [_compactContainer.heightAnchor constraintEqualToConstant:38],
    ]];

    _sunView = [[UIImageView alloc] initWithImage:[self tileSunImage]];
    _sunView.contentMode = UIViewContentModeScaleAspectFit;
    [_compactContainer addSubview:_sunView];

    _moonView = [[UIImageView alloc] initWithImage:[self tileMoonImage]];
    _moonView.contentMode = UIViewContentModeScaleAspectFit;
    [_compactContainer addSubview:_moonView];

    // 太阳 / 月牙的显示位置与尺寸（38pt 空间内，按原 Logo 比例缩放）。
    // 太阳：中心 (13.11, 13.11)，边长 20.14；月牙：中心 (26.6, 26.98)，边长 13.3。
    _sunView.frame = CGRectMake(13.11 - 20.14 / 2.0, 13.11 - 20.14 / 2.0, 20.14, 20.14);
    _moonView.frame = CGRectMake(26.6 - 13.3 / 2.0, 26.98 - 13.3 / 2.0, 13.3, 13.3);

    // ---- 展开态 ----
    _headerLabel = [self makeLabel:@"本轮续航" size:13.5 weight:UIFontWeightSemibold mono:NO];
    _headerLabel.textColor = BCCPrimaryText();
    _headerLabel.textAlignment = NSTextAlignmentLeft;
    [_contentView addSubview:_headerLabel];

    _stateDot = [UIView new];
    _stateDot.layer.cornerRadius = 3.5;
    _stateDot.backgroundColor = BCCGreen();
    [_contentView addSubview:_stateDot];

    _stateLabel = [self makeLabel:@"进行中" size:11.5 weight:UIFontWeightMedium mono:NO];
    _stateLabel.textColor = BCCSecondaryText();
    _stateLabel.textAlignment = NSTextAlignmentRight;
    [_contentView addSubview:_stateLabel];

    _statBoxes = [NSMutableArray array];
    _statIcons = [NSMutableArray array];
    _statValues = [NSMutableArray array];
    _statCaptions = [NSMutableArray array];
    // 三列用太阳 / 月牙 / 时钟三个符号，下面各配一行中文名。
    NSArray *symbols = @[@"sun.max.fill", @"moon.fill", @"clock.fill"];
    NSArray *tints = @[BCCOrange(), BCCBlue(), BCCSecondaryText()];
    NSArray *captions = @[@"亮屏", @"息屏", @"合计"];
    for (NSUInteger index = 0; index < symbols.count; index++) {
        UIView *box = [UIView new];
        // 图标按 26pt 出图，layout 时再按实际可用高度重建一次，避免放大糊掉。
        UIImageView *icon = [self makeSymbol:symbols[index] tint:tints[index] size:26];
        UILabel *val = [self makeLabel:@"0:00:00" size:20 weight:UIFontWeightSemibold mono:YES];
        val.textColor = BCCPrimaryText();
        UILabel *cap = [self makeLabel:captions[index] size:10.5 weight:UIFontWeightMedium mono:NO];
        cap.textColor = BCCTertiaryText();
        [box addSubview:icon];
        [box addSubview:val];
        [box addSubview:cap];
        [_contentView addSubview:box];
        [_statBoxes addObject:box];
        [_statIcons addObject:icon];
        [_statValues addObject:val];
        [_statCaptions addObject:cap];
    }

    // 比例条：☀ 23% ▰▰▰▰▰ 77% ☾
    // 两段各自横向渐变（亮黄→琥珀、亮蓝→靛蓝），中间留 2pt 缝，
    // 图标与百分比贴在两端，和设置页顶部那条是同一套语言。
    _sunIcon = [self makeSymbol:@"sun.max.fill" tint:BCCSunTint() size:17];
    [_contentView addSubview:_sunIcon];

    _moonIcon = [self makeSymbol:@"moon.fill" tint:BCCMoonTint() size:17];
    [_contentView addSubview:_moonIcon];

    _onPercentLabel = [self makeLabel:@"—" size:12 weight:UIFontWeightSemibold mono:YES];
    _onPercentLabel.textColor = BCCSecondaryText();
    _onPercentLabel.textAlignment = NSTextAlignmentLeft;
    [_contentView addSubview:_onPercentLabel];

    _offPercentLabel = [self makeLabel:@"—" size:12 weight:UIFontWeightSemibold mono:YES];
    _offPercentLabel.textColor = BCCSecondaryText();
    _offPercentLabel.textAlignment = NSTextAlignmentRight;
    [_contentView addSubview:_offPercentLabel];

    _barTrack = [UIView new];
    _barTrack.backgroundColor = [UIColor clearColor];
    _barTrack.userInteractionEnabled = NO;

    _barOn = [UIView new];
    _barOn.backgroundColor = BCCOrange();
    _barOn.clipsToBounds = YES;
    _barOn.layer.cornerCurve = kCACornerCurveContinuous;
    _barOnGrad = [CAGradientLayer layer];
    _barOnGrad.startPoint = CGPointMake(0, 0.5);
    _barOnGrad.endPoint   = CGPointMake(1, 0.5);
    [_barOn.layer insertSublayer:_barOnGrad atIndex:0];

    _barOff = [UIView new];
    _barOff.backgroundColor = BCCBlue();
    _barOff.clipsToBounds = YES;
    _barOff.layer.cornerCurve = kCACornerCurveContinuous;
    _barOffGrad = [CAGradientLayer layer];
    _barOffGrad.startPoint = CGPointMake(0, 0.5);
    _barOffGrad.endPoint   = CGPointMake(1, 0.5);
    [_barOff.layer insertSublayer:_barOffGrad atIndex:0];

    [_barTrack addSubview:_barOn];
    [_barTrack addSubview:_barOff];
    [_contentView addSubview:_barTrack];

    BCCApplyRingColors(_barOnGrad, _barOffGrad, self.traitCollection);

    _footerLabel = [self makeLabel:@"" size:10.5 weight:UIFontWeightRegular mono:NO];
    _footerLabel.textColor = BCCTertiaryText();
    _footerLabel.textAlignment = NSTextAlignmentLeft;
    [_contentView addSubview:_footerLabel];

    // R7：展开态轻点按钮必须最后 addSubview，压在所有内容之上才能收到点击
    // （_contentView / _compactContainer 及所有 label 都是 userInteractionEnabled=NO）。
    // 铺满整卡：展开后点卡片任意位置都能进「电池周期」完整页。
    [self addSubview:_expandedTapButton];
    [NSLayoutConstraint activateConstraints:@[
        [_expandedTapButton.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_expandedTapButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_expandedTapButton.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_expandedTapButton.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];

    [self setExpanded:NO];
    return self;
}

// 深浅切换时 CGColor 不会自己跟着 UIColor 变，得手动重设一次渐变。
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    BCCApplyRingColors(_barOnGrad, _barOffGrad, self.traitCollection);
}

- (void)tileTouchDown {
    // R7 双保险：展开态 _tileButton 已禁用，理论收不到；万一收到也直接忽略，
    // 绝不启动长按硬计时（展开态长按链 = 冻屏根因）。
    if (self.expanded) return;
    _touchDownTime = CACurrentMediaTime();
    _fingerDown = YES;
    _longPressFired = NO;
    NSUInteger token = ++_pressToken;
    [self scheduleLongPressCheck:token];
}

// 系统手势（长按展开 / 下拉关闭 / 编辑）接管时会取消按钮触摸。
// 4.5.2 在这里把 _touchDownTime 清零，结果硬计时块第一句就直接 return ——
// 长按判定被自己取消，这正是连续几版「只展开卡片、不进设置页」的根因。
// 现在反过来：系统接管 + 按够久 = 一次长按成立的可靠信号，直接触发；
// 接管但很快（下拉滑动、轻扫）才作废，避免误触打开设置。
- (void)tileTouchCancel {
    // R7 双保险：展开态绝不因系统 platter 手势接管而判定长按。
    if (self.expanded) {
        _fingerDown = NO;
        _touchDownTime = 0;
        _pressToken++;
        return;
    }
    _fingerDown = NO;
    CFTimeInterval held = _touchDownTime > 0 ? CACurrentMediaTime() - _touchDownTime : 0;
    if (held >= 0.30) {
        [self fireLongPress];
    } else {
        _touchDownTime = 0;
        _pressToken++;
    }
}

// 手指滑出按钮外抬手：明确不是长按，作废一切挂起判定。
- (void)tileTouchUpOutside {
    if (self.expanded) return;   // R7：展开态不参与收起态的触摸跟踪
    _fingerDown = NO;
    _touchDownTime = 0;
    _pressToken++;
}

- (void)tileTapped {
    // R7 双保险：展开态 _tileButton 已禁用，理论收不到；万一收到也绝不能走
    // toggleExpansion（那会重复命令模块容器，正是「点卡片冻屏」的另一 half）。
    // 展开态的点击一律交给 _expandedTapButton → expandedTapped。
    if (self.expanded) return;
    // 本次长按已触发（跳设置页）：吞掉这次抬手，不要又展开卡片。
    if (_longPressFired) {
        _longPressFired = NO;
        _fingerDown = NO;
        _touchDownTime = 0;
        _pressToken++;
        return;
    }
    CFTimeInterval downAt = _touchDownTime;
    _fingerDown = NO;
    _touchDownTime = 0;
    _pressToken++;                       // 作废硬计时兜底

    // 按住稍久但系统/手势还没判定就抬手，也不当作单击。
    if (downAt > 0 && CACurrentMediaTime() - downAt > 0.45) return;
    if (self.tapHandler) self.tapHandler();
}

// 识别器主路径：与系统长按「并存」，不受竞争落败影响。
- (void)tileLongPressed:(UILongPressGestureRecognizer *)gesture {
    if (self.expanded) return;   // R7 双保险：展开态识别器已 disabled，再挡一层
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    [self fireLongPress];
}

// R7 / Q2：点已展开的卡片 → 进入「电池周期」完整设置页（长按之外的第二入口）。
// 只由 _expandedTapButton 的 TouchUpInside 触发，一次抬手一次；不收起卡片、
// 不走 toggleExpansion、不命令模块容器，从根上避开连续几版「点卡片冻屏」。
- (void)expandedTapped {
    if (self.longPressHandler) self.longPressHandler();
}

// 关键：允许与控制中心容器自带的长按 / 平移手势同时识别。
// 4.5 的手势没实现这个，默认互斥竞争下被系统判为失败，长按永远只展开卡片。
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

// 三条路径（识别器 Began / TouchCancel 判定 / 硬计时兜底）统一在这里去重触发一次。
- (void)fireLongPress {
    if (self.expanded) return;   // R7 双保险：展开态长按链一律不成立
    if (_longPressFired) return;
    _longPressFired = YES;
    _pressToken++;
    if (self.longPressHandler) self.longPressHandler();
}

// 兜底：万一识别器在某些系统版本上仍被系统手势吃掉，仍按时间独立判定一次。
// token 让「已抬手 / 已触发 / 已作废」的按下自动失效；TouchCancel 不再清零计时。
- (void)scheduleLongPressCheck:(NSUInteger)token {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.40 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (s.expanded) return;   // R7 双保险：转场到展开态后硬计时直接作废
        if (token != s->_pressToken) return;
        if (s->_longPressFired) return;
        if (s->_touchDownTime <= 0) return;
        [s fireLongPress];
    });
}

- (void)setExpanded:(BOOL)expanded {
    [self setExpanded:expanded animated:NO];
}

// 内容切换用 alpha 渐变：hidden 不参与动画，转场一开始就把三列 / 进度条
// 整块「啪」地亮出来，和系统 platter 从 1×1 撑开的形变完全对不上，
// 这就是「过渡不自然」的来源。现在两类内容互相淡入淡出，跟着形变走。
- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated {
    _expanded = expanded;

    // R7 核心：按状态切换承接触摸的层，两者职责完全分开，杜绝冻屏。
    //   收起态：_tileButton 生效（单击展开 + 三重长按判定进设置页），
    //            _longPressRecognizer 生效，_expandedTapButton 关闭；
    //   展开态：_tileButton 关闭、_longPressRecognizer 关闭（不再与系统 platter
    //            手势竞争 / 不再误触发打开设置 App），只留 _expandedTapButton
    //            接一个安全轻点 → 进设置页，绝不碰模块容器、绝不收起卡片。
    _tileButton.userInteractionEnabled = !expanded;
    _longPressRecognizer.enabled = !expanded;
    _expandedTapButton.userInteractionEnabled = expanded;
    // 切到收起态时把展开态残留的按下状态清干净，避免跨转场误判。
    if (!expanded) {
        _fingerDown = NO;
        _touchDownTime = 0;
        _longPressFired = NO;
        _pressToken++;
    }

    _compactContainer.hidden = NO;
    _contentView.hidden = NO;

    CGFloat iconAlpha = expanded ? 0.0 : 1.0;
    CGFloat contentAlpha = expanded ? 1.0 : 0.0;

    if (animated) {
        [UIView animateWithDuration:0.34
                              delay:0.0
                            options:(UIViewAnimationOptionCurveEaseInOut |
                                     UIViewAnimationOptionBeginFromCurrentState |
                                     UIViewAnimationOptionAllowUserInteraction)
                         animations:^{
            self->_compactContainer.alpha = iconAlpha;
            self->_contentView.alpha = contentAlpha;
        } completion:nil];
    } else {
        _compactContainer.alpha = iconAlpha;
        _contentView.alpha = contentAlpha;
    }
    // 展开/收起不再动太阳旋转：太阳只在「控制中心整个关闭（离开窗口）」时才停，
    // 这样展开卡片再收回，太阳还在原位继续转，不会从头再来。
    [self setNeedsLayout];
}

// 太阳旋转只在「在窗口内」时跑：离开窗口（控制中心整个关闭）才停。
// 展开 / 收起卡片都不停，也不重置角度。
- (void)updateSunSpin {
    [self setSunSpinning:(self.window != nil)];
}

- (void)setSunSpinning:(BOOL)spinning {
    BOOL animating = [_sunView.layer animationForKey:@"sunSpin"] != nil;

    if (!spinning) {
        if (animating) [_sunView.layer removeAnimationForKey:@"sunSpin"];
        return;
    }

    // 已经在转就保持原动画，不 remove 再 add——否则角度会从 0 重新开始，
    // 展开再收回时太阳会「跳」回起点。
    if (animating) return;

    NSInteger seconds = BCCSpinSecondsValue();
    if (seconds <= 0) return;

    CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    spin.fromValue = @0.0;
    spin.toValue = @(M_PI * 2.0);
    spin.duration = (CFTimeInterval)seconds;
    spin.repeatCount = HUGE_VALF;
    spin.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    spin.removedOnCompletion = NO;
    spin.fillMode = kCAFillModeForwards;
    [_sunView.layer addAnimation:spin forKey:@"sunSpin"];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self updateSunSpin];
    if (self.windowChanged) self.windowChanged(self.window != nil);
}

#pragma mark 数据刷新

- (void)refresh {
    BCCSnapshot *s = [BCCSnapshot current];
    self.snapshot = s;

    double delta = [s liveDelta];
    double on = s.on + delta;
    double off = s.off;
    double total = on + off;
    BOOL hasData = s.hasStarted && total > 0.001;

    // ---- 展开态 ----
    BCCSetText(_statValues[0], hasData ? BCCTimeLong(on) : @"--:--");
    BCCSetText(_statValues[1], hasData ? BCCTimeLong(off) : @"--:--");
    BCCSetText(_statValues[2], hasData ? BCCTimeLong(total) : @"--:--");

    BCCSetText(_onPercentLabel, hasData ? BCCPercentText(on, total) : @"—");
    BCCSetText(_offPercentLabel, hasData ? BCCPercentText(off, total) : @"—");

    if (s.active) {
        _stateDot.backgroundColor = BCCGreen();
        BCCSetText(_stateLabel, @"进行中");
    } else if (s.hasStarted) {
        _stateDot.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.45];
        BCCSetText(_stateLabel, @"已结束");
    } else {
        _stateDot.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.45];
        BCCSetText(_stateLabel, @"未开始");
    }

    static NSDateFormatter *formatter = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        formatter.dateFormat = @"M月d日 HH:mm";
    });
    // 脚注：电量并进这一行，给上面的三列腾出空间。
    NSString *period = nil;
    if (s.start && s.active) {
        period = [NSString stringWithFormat:@"开始于 %@", [formatter stringFromDate:s.start]];
    } else if (s.start && s.end) {
        period = [NSString stringWithFormat:@"%@ – %@",
                  [formatter stringFromDate:s.start], [formatter stringFromDate:s.end]];
    } else if (s.hasStarted) {
        period = @"本轮已结束";
    } else {
        period = @"充满拔线后开始记录";
    }
    // R8 方案 A：一行同时给出「拔电起始电量 → 当前电量」，不新增行、不挤布局。
    //   - 两者都有：拔电 87% → 现 54%
    //   - 只有起始：拔电 87%（当前电量尚未读到）
    //   - 只有当前：电量 54%（旧数据 / 本轮还没写起始）
    //   - 都没有：只留时间段，绝不出现 -1%、0% 之类脏值。
    NSString *battery = nil;
    if (s.startPercent > 0 && s.percent > 0) {
        battery = [NSString stringWithFormat:@"拔电 %ld%% → 现 %ld%%",
                   (long)s.startPercent, (long)s.percent];
    } else if (s.startPercent > 0) {
        battery = [NSString stringWithFormat:@"拔电 %ld%%", (long)s.startPercent];
    } else if (s.percent > 0) {
        battery = [NSString stringWithFormat:@"电量 %ld%%", (long)s.percent];
    }
    BCCSetText(_footerLabel, battery ? [NSString stringWithFormat:@"%@ · %@", battery, period] : period);

    _pendingOn = on;
    _pendingOff = off;
    _pendingTotal = total;

    // 无障碍：把整块面板读成一句话。
    self.accessibilityLabel = hasData
        ? [NSString stringWithFormat:@"本轮续航，亮屏 %@，息屏 %@，合计 %@",
           BCCTimeLong(on), BCCTimeLong(off), BCCTimeLong(total)]
        : @"本轮续航还没有记录";
    _tileButton.accessibilityLabel = self.accessibilityLabel;

    [self setNeedsLayout];
}

// 展开态：两段渐变胶囊，中间留 2pt 缝；渐变层跟着各自的 bounds 铺满。
- (void)layoutExpandedBar {
    CGSize size = _barTrack.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;

    CGFloat radius = size.height / 2.0;
    _barOn.layer.cornerRadius = radius;
    _barOff.layer.cornerRadius = radius;

    const CGFloat gap = 2.0;

    if (_pendingTotal <= 0.001) {
        // 没有数据就只画一条空轨道，别让两段色条凭空出现。
        _barTrack.backgroundColor = BCCTrackColor();
        _barTrack.layer.cornerRadius = radius;
        _barOn.frame = CGRectZero;
        _barOff.frame = CGRectZero;
    } else {
        _barTrack.backgroundColor = [UIColor clearColor];
        _barTrack.layer.cornerRadius = 0;

        CGFloat onWidth = size.width * (_pendingOn / _pendingTotal);
        CGFloat offWidth = size.width - onWidth;

        if (onWidth < 0.5) {
            _barOn.frame = CGRectZero;
            _barOff.frame = CGRectMake(0, 0, size.width, size.height);
        } else if (offWidth < 0.5) {
            _barOn.frame = CGRectMake(0, 0, size.width, size.height);
            _barOff.frame = CGRectZero;
        } else {
            _barOn.frame = CGRectMake(0, 0, MAX(0, onWidth - gap / 2.0), size.height);
            _barOff.frame = CGRectMake(onWidth + gap / 2.0, 0,
                                       MAX(0, size.width - onWidth - gap / 2.0), size.height);
        }
    }

    // 渐变层不会自动跟着父视图改尺寸；关掉隐式动画，逐帧刷新才不会抖。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _barOnGrad.frame = _barOn.bounds;
    _barOffGrad.frame = _barOff.bounds;
    [CATransaction commit];
}

#pragma mark 布局

- (void)layoutSubviews {
    [super layoutSubviews];

    CGFloat width = self.bounds.size.width;
    CGFloat height = self.bounds.size.height;
    if (width <= 1 || height <= 1) return;

    // 不再在收起态提前 return：收起转场里 platter 的 bounds 会一路缩回 1×1，
    // 如果这时冻结展开内容的布局，淡出的还是一张「大尺寸」的卡，和形变对不上。
    // 让布局始终跟着当前 bounds 走，收起态下 alpha 为 0，看不见但 frame 是对的。
    // 展开内容容器：bounds 仍按整卡尺寸，transform 负责缩到 90%。
    _contentView.bounds = CGRectMake(0, 0, width, height);
    _contentView.center = CGPointMake(width / 2.0, height / 2.0);

    // 展开高度由 CC 给，可能比 preferredExpandedContentHeight 小（实测约 163pt）。
    // 所以全部按 bounds 的实际高度排：底部先定，三列在中间剩余空间里居中。
    BOOL narrow = width < 300.0;
    CGFloat pad = narrow ? 12.0 : 15.0;

    // 底部：脚注
    CGFloat footerHeight = 12.0;
    CGFloat footerBottom = 11.0;
    CGFloat footerY = height - footerBottom - footerHeight;
    _footerLabel.frame = CGRectMake(pad, footerY, width - pad * 2, footerHeight);

    // 比例条整行：☀ 23% ▰▰▰▰ 77% ☾
    CGFloat ringHeight = 24.0;
    CGFloat ringY = footerY - 9.0 - ringHeight;
    CGFloat barHeight = narrow ? 10.0 : 12.0;
    CGFloat iconSide = narrow ? 15.0 : 17.0;
    CGFloat percentWidth = narrow ? 32.0 : 36.0;
    const CGFloat iconGap = 5.0;   // 图标 → 百分比
    const CGFloat barGap = 6.0;    // 百分比 → 条

    _sunIcon.frame = CGRectMake(pad, ringY + (ringHeight - iconSide) / 2.0, iconSide, iconSide);
    _moonIcon.frame = CGRectMake(width - pad - iconSide,
                                 ringY + (ringHeight - iconSide) / 2.0, iconSide, iconSide);

    _onPercentLabel.frame = CGRectMake(CGRectGetMaxX(_sunIcon.frame) + iconGap,
                                       ringY, percentWidth, ringHeight);
    _offPercentLabel.frame = CGRectMake(CGRectGetMinX(_moonIcon.frame) - iconGap - percentWidth,
                                        ringY, percentWidth, ringHeight);

    CGFloat barX = CGRectGetMaxX(_onPercentLabel.frame) + barGap;
    CGFloat barRight = CGRectGetMinX(_offPercentLabel.frame) - barGap;
    _barTrack.frame = CGRectMake(barX, ringY + (ringHeight - barHeight) / 2.0,
                                 MAX(0, barRight - barX), barHeight);

    // 顶部：标题行
    CGFloat titleY = narrow ? 10.0 : 12.0;
    CGFloat titleHeight = 17.0;
    _headerLabel.frame = CGRectMake(pad, titleY, width - pad * 2 - 72, titleHeight);
    _stateLabel.frame = CGRectMake(width - pad - 60, titleY, 60, titleHeight);
    _stateDot.frame = CGRectMake(CGRectGetMinX(_stateLabel.frame) - 11,
                                 titleY + (titleHeight - 6.0) / 2.0, 6.0, 6.0);

    // 中间三列：在标题和比例条之间居中；空间不够就先压图标，文字不缩。
    CGFloat regionTop = titleY + titleHeight + 4.0;
    CGFloat regionBottom = ringY - 5.0;
    CGFloat regionHeight = MAX(regionBottom - regionTop, 40.0);

    CGFloat columnGap = narrow ? 4.0 : 8.0;
    CGFloat columnWidth = (width - pad * 2 - columnGap * 2) / 3.0;

    // 字号固定在 init 里：改成 attributedText 之后 layout 里再改 font 不会生效，
    // 窄屏交给 adjustsFontSizeToFitWidth 自动缩。
    CGFloat valueSize = 20.0;
    CGFloat captionSize = 10.5;
    CGFloat valueHeight = valueSize + 7.0;
    CGFloat captionHeight = captionSize + 3.0;

    CGFloat iconMax = narrow ? 18.0 : 21.0;
    CGFloat iconSideValue = MAX(12.0, MIN(iconMax, regionHeight - valueHeight - captionHeight - 2.0));
    CGFloat stackHeight = iconSideValue + 2.0 + valueHeight + captionHeight;
    CGFloat stackY = regionTop + MAX((regionHeight - stackHeight) / 2.0, 0.0);

    // 图标尺寸稳定时不要反复重建 symbol（每次 layout 都建图会掉帧）。
    if (fabs(_iconPointSize - iconSideValue) > 0.5) {
        _iconPointSize = iconSideValue;
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration configurationWithPointSize:iconSideValue
                                                           weight:UIImageSymbolWeightSemibold];
        for (UIImageView *icon in _statIcons) icon.preferredSymbolConfiguration = config;
    }

    for (NSUInteger index = 0; index < _statBoxes.count; index++) {
        UIView *box = _statBoxes[index];
        box.frame = CGRectMake(pad + index * (columnWidth + columnGap), stackY,
                               columnWidth, stackHeight);

        UIImageView *icon = _statIcons[index];
        UILabel *value = _statValues[index];
        UILabel *caption = _statCaptions[index];

        icon.frame = CGRectMake((columnWidth - iconSideValue) / 2.0, 0, iconSideValue, iconSideValue);
        value.frame = CGRectMake(0, iconSideValue + 2.0, columnWidth, valueHeight);
        caption.frame = CGRectMake(0, iconSideValue + 2.0 + valueHeight, columnWidth, captionHeight);
    }

    [self layoutExpandedBar];
}

@end

#pragma mark - 控制器

@interface BCCPanelViewController ()
@property (nonatomic, strong) BCCPanelView *panel;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) BOOL expanded;
- (void)toggleExpansion;
- (void)expandOnce;
- (void)collapseOnce;
- (BOOL)commandContainerExpanded:(BOOL)want;
- (BOOL)containerAlreadyInState:(BOOL)want;
- (NSArray<UIViewController *> *)candidateContainers;
@end

@implementation BCCPanelViewController {
    // 展开 / 收起命令的状态机。
    // 这里只做两件事：0.12 秒内防连点、用 token 让过期的兜底块失效。
    // 上一版还有一个 0.9 秒的 in-flight 锁 + 0.5 秒节流，结果是「点一下没反应，
    // 再点一下被吃掉」，这正是用户说的「有时候展不开、不跟手」。
    NSTimeInterval _lastCommandTime;
    BOOL _pendingExpand;
    NSUInteger _commandToken;
}

- (void)loadView {
    self.panel = [[BCCPanelView alloc] initWithFrame:CGRectMake(0, 0, 160, 160)];
    __weak typeof(self) weakSelf = self;
    self.panel.windowChanged = ^(BOOL inWindow) {
        if (inWindow) {
            [weakSelf.panel refresh];
            // 收起态只显示一枚 logo，不需要秒表；只在展开时开定时器，
            // 免得 CC 停在编辑模式时后台还在每秒刷新布局。
            if (weakSelf.expanded) [weakSelf startTimerIfNeeded];
        } else {
            [weakSelf stopTimer];
        }
    };
    // 单击整格 = 展开；已经是展开态就收起。
    self.panel.tapHandler = ^{
        [weakSelf toggleExpansion];
    };
    // 长按整格 = 发通知让 SpringBoard 主 tweak 打开设置 App 的「电池周期」完整页。
    self.panel.longPressHandler = ^{
        BCCRequestOpenBatterySettings();
    };
    self.view = self.panel;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    [self.panel refresh];
}

- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    self.panel.frame = self.view.bounds;
}

#pragma mark CCUIContentModuleContentViewController

- (CGFloat)preferredExpandedContentHeight {
    return BCCExpandedHeight;
}

- (CGFloat)preferredExpandedContentWidth {
    // iOS 15–17.3.1：优先用当前窗口宽度（横屏 / 分屏时 UIScreen 不一定准），
    // 拿不到再退回 UIScreen。左右各留 22pt，窄屏最少 320，最宽 430。
    CGFloat width = CGRectGetWidth(self.view.window.bounds);
    if (width <= 0) width = CGRectGetWidth([UIScreen mainScreen].bounds);
    return MIN(MAX(320.0, width - 44.0), 430.0);
}

- (BOOL)providesOwnPlatter {
    // 用系统底板：圆角、毛玻璃、深浅色都跟着控制中心走，比自己画稳。
    return NO;
}

- (BOOL)shouldBeginTransitionToExpandedContentModule {
    return YES;
}

#pragma mark 单击展开

// 轻点就要展开，但 CC 原生只把「长按」当展开，第三方模块的轻点默认不做事。
// 所以自己把这条链路走通：直接命令模块容器做带动画的转场，官方 context 作兜底。
- (void)toggleExpansion {
    // 编辑态判断下沉到 commandContainerExpanded:（那里看的就是容器自己的 isEditing）。
    // 上一版在这里先拦一道，isEditing 一旦被系统多挂一会儿，所有单击都会被吞掉；
    // 短按本来就进不了编辑态，没必要在这层过滤。
    if (self.expanded) {
        [self collapseOnce];
    } else {
        [self expandOnce];
    }
}

- (void)expandOnce {
    if (self.expanded) return;

    // 0.12 秒只防连点双击，不做长时间节流。
    NSTimeInterval now = CACurrentMediaTime();
    if (now - _lastCommandTime < 0.12) return;
    _lastCommandTime = now;

    NSUInteger token = ++_commandToken;
    _pendingExpand = YES;

    // 4.4.3：先同步命令模块容器。CC 的 requestExpandModule 是异步派发的，
    // 等它转一圈再启动转场，抬手到动画之间总有一小段可感知的空窗；
    // 容器的 setExpanded:animated: 是同一个转场的同步入口，抬手就动，才跟手。
    BOOL sent = [self commandContainerExpanded:YES];
    if (!sent) {
        // 容器找不到（类名对不上 / 正在编辑）才退回官方入口。
        id context = self.moduleContext;
        if (context && [context respondsToSelector:@selector(requestExpandModule)]) {
            ((void (*)(id, SEL))objc_msgSend)(context, @selector(requestExpandModule));
        }
    }

    // 0.30 秒后如果转场始终没开始（容器那条链在这个版本上没生效），
    // 再用官方入口补一次。正常路径下 willTransition 会让 token 失效，
    // 所以这段延迟不会拖慢点击，也不会和已启动的动画撞车。
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_commandToken != token) return;
        if (!strongSelf->_pendingExpand) return;
        strongSelf->_pendingExpand = NO;
        if (strongSelf.expanded) return;
        id context = strongSelf.moduleContext;
        if (context && [context respondsToSelector:@selector(requestExpandModule)]) {
            ((void (*)(id, SEL))objc_msgSend)(context, @selector(requestExpandModule));
        } else {
            [strongSelf commandContainerExpanded:YES];
        }
    });
}

- (void)collapseOnce {
    if (!self.expanded) return;

    NSTimeInterval now = CACurrentMediaTime();
    if (now - _lastCommandTime < 0.10) return;
    _lastCommandTime = now;

    NSUInteger token = ++_commandToken;
    _pendingExpand = NO;

    BOOL sent = [self commandContainerExpanded:NO];
    if (!sent) {
        id context = self.moduleContext;
        if (context && [context respondsToSelector:@selector(requestCollapseModule)]) {
            ((void (*)(id, SEL))objc_msgSend)(context, @selector(requestCollapseModule));
        }
    }

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_commandToken != token) return;
        if (!strongSelf.expanded) return;
        id context = strongSelf.moduleContext;
        if (context && [context respondsToSelector:@selector(requestCollapseModule)]) {
            ((void (*)(id, SEL))objc_msgSend)(context, @selector(requestCollapseModule));
        } else {
            [strongSelf commandContainerExpanded:NO];
        }
    });
}

// 容器已经处在目标状态就直接算成功：兜底块和官方转场撞在一起时，
// 不会再发第二条命令，避免 4.4 之前那种「重复 expandModule 卡在半路」。
- (BOOL)containerAlreadyInState:(BOOL)want {
    for (UIViewController *vc in [self candidateContainers]) {
        if ([NSStringFromClass([vc class]) rangeOfString:@"ModuleContainer"].location == NSNotFound) continue;
        SEL sel = NSSelectorFromString(@"isExpanded");
        if (![vc respondsToSelector:sel]) continue;
        BOOL value = ((BOOL (*)(id, SEL))objc_msgSend)(vc, sel);
        if (value == want) return YES;
    }
    return NO;
}

// 所有可能是「模块容器」的 VC：parent 链 + nextResponder 链（有些版本不设 parent）。
- (NSArray<UIViewController *> *)candidateContainers {
    NSMutableArray<UIViewController *> *list = [NSMutableArray array];
    for (UIViewController *vc = self.parentViewController; vc; vc = vc.parentViewController) {
        [list addObject:vc];
    }
    for (UIResponder *responder = self.view.nextResponder; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:[UIViewController class]] && ![list containsObject:(id)responder]) {
            [list addObject:(UIViewController *)responder];
        }
    }
    return list;
}

- (BOOL)commandContainerExpanded:(BOOL)want {
    SEL single = want ? NSSelectorFromString(@"expandModule") : NSSelectorFromString(@"collapseModule");
    SEL animated = NSSelectorFromString(@"setExpanded:animated:");
    SEL privateAnimated = NSSelectorFromString(@"_setExpanded:animated:");
    SEL plain = NSSelectorFromString(@"setExpanded:");

    // 已经到位就别再发：重复命令是上一版卡屏的主因。
    if ([self containerAlreadyInState:want]) return YES;

    // 只认类名里带 ModuleContainer 的容器。
    // 4.4 之前的第二轮会沿 nextResponder 链把 setExpanded:animated: 发给任何
    // 「碰巧实现」这个选择器的 VC（控制中心主控制器也可能实现），一旦命中的对象
    // 不该展开，整个 CC 就卡在动画中间。找不到模块容器就老老实实放弃。
    for (UIViewController *vc in [self candidateContainers]) {
        if ([NSStringFromClass([vc class]) rangeOfString:@"ModuleContainer"].location == NSNotFound) continue;
        if (vc.isEditing) return NO;

        // 带 animated: 的入口排在最前。expandModule / collapseModule 只是
        // 「改状态」，不带动画参数，直接调会让 platter 瞬间跳到展开尺寸；
        // 4.4.2 把它排第一，正是「过渡不自然」的另一个来源。
        if ([vc respondsToSelector:animated]) {
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(vc, animated, want, YES);
            return YES;
        }
        if ([vc respondsToSelector:privateAnimated]) {
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(vc, privateAnimated, want, YES);
            return YES;
        }
        if ([vc respondsToSelector:single]) {
            ((void (*)(id, SEL))objc_msgSend)(vc, single);
            return YES;
        }
        // 兜底的兜底：不带动画也比什么都不做强。
        if ([vc respondsToSelector:plain]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(vc, plain, want);
            return YES;
        }
    }
    return NO;
}

- (void)willTransitionToExpandedContentMode:(BOOL)willTransition {
    // 转场一开始就作废还在路上的兜底块，免得它在 CC 已经展开后又补一条命令。
    _commandToken++;
    _pendingExpand = NO;

    self.expanded = willTransition;
    [self.panel setExpanded:willTransition animated:YES];
    [self.panel refresh];
    if (willTransition) [self startTimerIfNeeded]; else [self stopTimer];
}

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    [self.panel refresh];
    [self.panel setNeedsLayout];
    if (didTransition && self.expanded) [self startTimerIfNeeded];
}

#pragma mark 计时

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.panel refresh];
    if (self.expanded) [self startTimerIfNeeded];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.expanded) [self startTimerIfNeeded];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopTimer];
    // 离开屏幕就把状态复位：下次打开 CC 还记着「展开中」的话，
    // 第一次单击会先走收起，看起来像点了没反应。
    _commandToken++;
    _pendingExpand = NO;
    self.expanded = NO;
    [self.panel setExpanded:NO];
}

- (void)dealloc {
    [_timer invalidate];
}

- (void)startTimerIfNeeded {
    // 收起态没有秒表可看，不空转定时器。
    if (!self.expanded) return;
    if (self.timer) return;
    __weak typeof(self) weakSelf = self;
    self.timer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        [weakSelf.panel refresh];
    }];
    // 控制中心上下滑动时 run loop 会切模式，common modes 才不会把刷新卡住。
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)stopTimer {
    [self.timer invalidate];
    self.timer = nil;
}

@end
