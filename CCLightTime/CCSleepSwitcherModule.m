#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <ControlCenterUIKit/CCUIContentModule-Protocol.h>
#import <ControlCenterUIKit/CCUIContentModuleContext.h>
#import <ControlCenterUIKit/CCUIContentModuleContentViewController-Protocol.h>
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <limits.h>
#import <stdlib.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>

// ---------------------------------------------------------------------------
// 版本 0.1.27（iOS 16.0–17.3.1，无根 / 隐根）
// 1. 图标改为方案 E「浅雾灰」：白→浅蓝灰实底 + 深蓝线稿，并去掉全部圆角，
//    输出正四边形（直角）母图；Sileo 与控制中心模块列表共用同一套直角图。
// 2. 磁贴改用指定半透明线稿 CCModuleGlyph@3x.png（105×105，字节级原图）。
// 3. 显式 -fixup_chains，保证 iOS 16/17 SpringBoard 能加载 arm64e bundle。
//
// 版本 0.1.24
// 1. SettingsIcon / Icon 改成圆形实底：控制中心"包含的控制"列表用圆形遮罩，
//    圆角方形在那里会被削掉四个角。
// 2. 控制中心磁贴线稿按墨迹框裁切后再放大，不再比系统图标小一圈。
// 3. 商店图标换新文件名，Sileo 的图标缓存会重新拉取。
// 4. 版本 0.1.23：图标线条统一加粗约 45%（距离场膨胀，曲线保持圆润）。
// 5. 版本 0.1.22：图标改为浅雾灰实底（白→浅蓝灰渐变）+ 深蓝线稿 + 细描边。
// 6. 版本 0.1.21：SettingsIcon / Icon 改为不透明实底。旧版是透明底白线，
//    设置列表给透明图标垫了一层深色，看起来就是个黑圆。
// 7. 版本 0.1.20："自定义…" 填进 4×2 网格右下角，面板高度 440 → 340。
// 8. 版本 0.1.19：写入自动锁定后重建 SpringBoard idle timer，修复自动锁定前
//    屏幕变暗后触摸不能恢复亮度的问题。
// 9. 版本 0.1.12 起：细线时钟加锁图标、方形 glyph 加柔和阴影、展开面板
//    实体底色与描边、高对比文字。
// ---------------------------------------------------------------------------


static const NSInteger kNeverTimeout = INT_MAX;
static const NSInteger kTimeouts[] = {30, 60, 120, 180, 240, 300, -1};
static NSString * const kTimeoutLabels[] = {@"30秒", @"1分钟", @"2分钟", @"3分钟", @"4分钟", @"5分钟", @"永不"};
static const NSUInteger kPresetCount = 7;


static BOOL gSTLastWriteSucceeded = YES;
static BOOL gSTIsApplying = NO;

// ---------------------------------------------------------------------------
// MARK: - 自动锁定时间（ManagedConfiguration）
// ---------------------------------------------------------------------------

static id STMCConnection(void) {
    static void *framework = NULL;
    if (!framework) {
        framework = dlopen("/System/Library/PrivateFrameworks/ManagedConfiguration.framework/ManagedConfiguration", RTLD_LAZY);
    }
    Class cls = objc_getClass("MCProfileConnection");
    if (!cls || ![cls respondsToSelector:@selector(sharedConnection)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedConnection));
}

static NSString *STAutoLockFeature(void) {
    static NSString *feature = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *framework = dlopen("/System/Library/PrivateFrameworks/ManagedConfiguration.framework/ManagedConfiguration", RTLD_LAZY);
        void *symbol = framework ? dlsym(framework, "MCFeatureAutoLockTime") : NULL;
        if (symbol) feature = *(__unsafe_unretained NSString **)symbol;
        if (![feature isKindOfClass:[NSString class]] || ![feature isEqualToString:@"maxInactivity"]) {
            feature = @"maxInactivity";
        }
    });
    return feature;
}

static BOOL STSpringBoardNeverLockEnabled(void) {
    id value = CFBridgingRelease(CFPreferencesCopyValue(CFSTR("SBDontLockEver"), CFSTR("com.apple.springboard"),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    return [value respondsToSelector:@selector(boolValue)] && [value boolValue];
}

static BOOL STSetSpringBoardNeverLock(BOOL enabled) {
    CFPreferencesSetValue(CFSTR("SBDontLockEver"), enabled ? kCFBooleanTrue : NULL, CFSTR("com.apple.springboard"),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!CFPreferencesAppSynchronize(CFSTR("com.apple.springboard"))) return NO;
    id value = CFBridgingRelease(CFPreferencesCopyValue(CFSTR("SBDontLockEver"), CFSTR("com.apple.springboard"),
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    return enabled ? ([value respondsToSelector:@selector(boolValue)] && [value boolValue]) : !value;
}

static NSInteger STCurrentTimeout(void) {
    if (STSpringBoardNeverLockEnabled()) return -1;
    id connection = STMCConnection();
    NSString *feature = STAutoLockFeature();
    if (!connection || !feature) return NSIntegerMin;
    id value = nil;
    if ([connection respondsToSelector:@selector(effectiveValueForSetting:)]) {
        value = ((id (*)(id, SEL, id))objc_msgSend)(connection, @selector(effectiveValueForSetting:), feature);
    }
    if (!value && [connection respondsToSelector:@selector(userValueForSetting:)]) {
        value = ((id (*)(id, SEL, id))objc_msgSend)(connection, @selector(userValueForSetting:), feature);
    }
    if (!value && [connection respondsToSelector:@selector(defaultValueForSetting:)]) {
        value = ((id (*)(id, SEL, id))objc_msgSend)(connection, @selector(defaultValueForSetting:), feature);
    }
    if (!value) return NSIntegerMin;
    NSInteger seconds = [value integerValue];
    return seconds >= kNeverTimeout ? -1 : seconds;
}

static BOOL STTimeoutMatches(id value, NSInteger timeout) {
    if (!value) return NO;
    NSInteger actual = [value integerValue];
    return timeout < 0 ? actual >= kNeverTimeout : actual == timeout;
}

static BOOL STNeverFallbackAllowed(id connection, NSString *feature) {
    SEL lockedSelector = @selector(isValueSettingLockedDownByRestrictions:);
    if ([connection respondsToSelector:lockedSelector] &&
        ((BOOL (*)(id, SEL, id))objc_msgSend)(connection, lockedSelector, feature)) return NO;
    if ([connection respondsToSelector:@selector(userValueForSetting:)]) {
        id userValue = ((id (*)(id, SEL, id))objc_msgSend)(connection, @selector(userValueForSetting:), feature);
        id effective = ((id (*)(id, SEL, id))objc_msgSend)(connection, @selector(effectiveValueForSetting:), feature);
        if (STTimeoutMatches(userValue, -1) && !STTimeoutMatches(effective, -1)) return NO;
    }
    return YES;
}

static void STVerifyTimeout(id connection, NSString *feature, NSInteger timeout,
                            NSUInteger attempt, void (^completion)(BOOL)) {
    id effective = ((id (*)(id, SEL, id))objc_msgSend)(connection, @selector(effectiveValueForSetting:), feature);
    id userValue = ((id (*)(id, SEL, id))objc_msgSend)(connection, @selector(userValueForSetting:), feature);
    if (STTimeoutMatches(userValue, timeout) && STTimeoutMatches(effective, timeout)) {
        gSTIsApplying = NO;
        gSTLastWriteSucceeded = YES;
        if (completion) completion(YES);
        return;
    }
    if (attempt >= 15) {
        if (timeout < 0) {
            BOOL allowed = STNeverFallbackAllowed(connection, feature);
            BOOL fallback = allowed && STSetSpringBoardNeverLock(YES);
            BOOL verifiedFallback = fallback && STSpringBoardNeverLockEnabled();
            NSLog(@"[CCLightTime] ManagedConfiguration Never timed out; SBDontLockEver fallback %@", verifiedFallback ? @"succeeded" : @"failed");
            gSTIsApplying = NO;
            gSTLastWriteSucceeded = verifiedFallback;
            if (completion) completion(verifiedFallback);
            return;
        }
        NSLog(@"[CCLightTime] Auto-Lock set failed; requested=%ld effective=%@", (long)timeout, effective);
        gSTIsApplying = NO;
        gSTLastWriteSucceeded = NO;
        if (completion) completion(NO);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        STVerifyTimeout(connection, feature, timeout, attempt + 1, completion);
    });
}

static void STApplyTimeout(NSInteger timeout, void (^completion)(BOOL)) {
    id connection = STMCConnection();
    NSString *feature = STAutoLockFeature();
    SEL setter = @selector(setValue:forSetting:passcode:completion:);
    if (!connection || !feature || ![connection respondsToSelector:setter] ||
        ![connection respondsToSelector:@selector(effectiveValueForSetting:)]) {
        NSLog(@"[CCLightTime] MCProfileConnection Auto-Lock API unavailable (connection=%@ feature=%@)", connection, feature);
        gSTIsApplying = NO;
        gSTLastWriteSucceeded = NO;
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
        return;
    }
    // Remove an explicit Never override before switching to a finite timeout.
    if (timeout >= 0 && STSpringBoardNeverLockEnabled() && !STSetSpringBoardNeverLock(NO)) {
        NSLog(@"[CCLightTime] Could not clear SBDontLockEver before finite timeout");
        gSTIsApplying = NO;
        gSTLastWriteSucceeded = NO;
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
        return;
    }
    // This is the exact setter called by DBSSettingsController. It stores the
    // user value through profiled and SpringBoard observes the effective value.
    NSInteger storedValue = timeout < 0 ? kNeverTimeout : timeout;
    NSNumber *value = @(storedValue);
    gSTIsApplying = YES;
    gSTLastWriteSucceeded = YES;
    void (^finished)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            STVerifyTimeout(connection, feature, timeout, 0, completion);
        });
    };
    ((void (*)(id, SEL, id, id, id, id))objc_msgSend)(connection, setter, value, feature, nil, finished);
}

static NSString *STLongLabel(NSInteger timeout) {
    if (timeout < 0) return @"永不";
    if (timeout < 60) return [NSString stringWithFormat:@"%ld秒", (long)timeout];
    if (timeout % 60 == 0) return [NSString stringWithFormat:@"%ld分钟", (long)(timeout / 60)];
    return [NSString stringWithFormat:@"%ld分%ld秒", (long)(timeout / 60), (long)(timeout % 60)];
}

static BOOL STIsPresetTimeout(NSInteger timeout) {
    for (NSUInteger i = 0; i < kPresetCount; i++) {
        if (kTimeouts[i] == timeout) return YES;
    }
    return NO;
}

// ---------------------------------------------------------------------------
// MARK: - 图标
// ---------------------------------------------------------------------------

static CGFloat STPreferredScaleSuffix(NSString **suffix) {
    CGFloat scale = UIScreen.mainScreen.scale;
    *suffix = scale >= 2.5 ? @"@3x" : (scale >= 1.5 ? @"@2x" : @"");
    return scale;
}

static UIImage *STScaledBundleImage(NSBundle *bundle, NSString *baseName) {
    NSBundle *assetBundle = bundle ?: [NSBundle mainBundle];
    NSString *suffix = nil;
    CGFloat scale = STPreferredScaleSuffix(&suffix);
    NSString *name = [baseName stringByAppendingString:suffix];
    NSString *path = [assetBundle pathForResource:name ofType:@"png"];
    if (!path.length) {
        NSLog(@"[CCLightTime] missing %@.png in %@", name, assetBundle.bundlePath);
        return nil;
    }
    UIImage *raw = [UIImage imageWithContentsOfFile:path];
    if (!raw.CGImage) {
        NSLog(@"[CCLightTime] failed to decode %@", path);
        return nil;
    }
    UIImage *image = [UIImage imageWithCGImage:raw.CGImage scale:scale orientation:raw.imageOrientation];
    NSLog(@"[CCLightTime] loaded %@ size=%.1fx%.1f scale=%.1f", path, image.size.width, image.size.height, image.scale);
    return image;
}

static UIImage *STFallbackGlyph(void);

static UIImage *STModuleIcon(NSBundle *bundle) {
    UIImage *image = STScaledBundleImage(bundle, @"CCModuleGlyph");
    return image ? [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] : STFallbackGlyph();
}

static UIImage *STFallbackGlyph(void) {
    NSArray<NSString *> *names = @[@"lock.clock", @"clock.fill", @"clock", @"lock.fill"];
    for (NSString *name in names) {
        UIImage *image = [UIImage systemImageNamed:name];
        if (image) return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    return nil;
}

// ---------------------------------------------------------------------------
// MARK: - 私有接口
// ---------------------------------------------------------------------------

@interface NSObject (STMCProfileConnectionSettings)
- (id)effectiveValueForSetting:(id)setting;
- (id)userValueForSetting:(id)setting;
- (id)defaultValueForSetting:(id)setting;
- (BOOL)isValueSettingLockedDownByRestrictions:(id)setting;
@end

@class STTimeoutModule;

@interface STTimeoutPickerController : UIViewController <CCUIContentModuleContentViewController>
@property (nonatomic, weak) STTimeoutModule *module;
@property (nonatomic, assign, getter=isExpanded) BOOL expanded;
@property (nonatomic, assign) CFTimeInterval compactTouchDownAt;
- (void)refreshPicker;
- (void)requestPickerExpansion;
@end

@interface STTimeoutModule : NSObject <CCUIContentModule>
@property (nonatomic, strong) STTimeoutPickerController *contentViewController;
@property (nonatomic, strong) CCUIContentModuleContext *contentModuleContext;
@property (nonatomic, assign) BOOL tapRequestedExpansion;
- (void)chooseTimeout:(NSInteger)timeout completion:(void (^)(BOOL success))completion;
- (void)requestPickerExpansion;
@end

static void STHaptic(void) {
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [generator prepare];
    [generator impactOccurred];
}

// ---------------------------------------------------------------------------
// MARK: - SpringBoard idle timer 刷新
// ManagedConfiguration 的 maxInactivity 只负责"多久算不活跃"，SpringBoard
// 内部还有一套变暗计时器（约在锁定前 10 秒把背光压低）。系统设置界面改完
// 自动锁定会让 SpringBoard 整套重建，而第三方只写 MC 时对话框那套 timer
// 可能还挂在旧时长上：变暗先触发，触摸虽然重置了锁定计时，背光却没恢复。
// 写入成功后调一次这里的刷新，让 dim 与 lock 重新对齐。
// ---------------------------------------------------------------------------

static BOOL STCallIdleTimerReset(id coordinator) {
    // 只调用无参版本，避免方法签名不匹配时把指针当对象传进去。
    NSArray<NSString *> *names = @[@"resetIdleTimer", @"_resetIdleTimer"];
    BOOL called = NO;
    for (NSString *name in names) {
        SEL selector = NSSelectorFromString(name);
        if (![coordinator respondsToSelector:selector]) continue;
        ((void (*)(id, SEL))objc_msgSend)(coordinator, selector);
        NSLog(@"[CCLightTime] idle timer rebuilt via SBIdleTimerGlobalCoordinator -%@", name);
        called = YES;
    }
    return called;
}

static void STRefreshSpringBoardIdleTimer(void) {
    BOOL rebuilt = NO;
    Class coordinatorClass = objc_getClass("SBIdleTimerGlobalCoordinator");
    if (coordinatorClass && [coordinatorClass respondsToSelector:@selector(sharedInstance)]) {
        id coordinator = ((id (*)(id, SEL))objc_msgSend)(coordinatorClass, @selector(sharedInstance));
        if (coordinator) rebuilt = STCallIdleTimerReset(coordinator);
    }
    // 兜底：翻转 SpringBoard 自身 UIApplication 的 idleTimerDisabled。
    // 布尔值变化会强制 idle timer 聚合器重新评估，从而按新的 auto-lock 重排。
    dispatch_async(dispatch_get_main_queue(), ^{
        UIApplication *application = UIApplication.sharedApplication;
        if (!application) return;
        BOOL previous = application.idleTimerDisabled;
        application.idleTimerDisabled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            application.idleTimerDisabled = previous;
        });
    });
    NSLog(@"[CCLightTime] idle timer refresh issued (coordinator=%@)", rebuilt ? @"yes" : @"fallback");
}

// ---------------------------------------------------------------------------
// MARK: - 面板配色
// Control Center 的卡片是一层半透明模糊，systemFill 系列在上面几乎与背景同色。
// 这里显式给出带明暗两种取值的实色，保证未选中档位也有可见的底色与描边。
// ---------------------------------------------------------------------------

static UIColor *STOptionFill(BOOL selected, BOOL disabled) {
    if (selected) return UIColor.systemBlueColor;
    CGFloat alpha = disabled ? 0.34 : 0.62;
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleDark) {
            return [UIColor colorWithWhite:1.0 alpha:(disabled ? 0.10 : 0.18)];
        }
        return [UIColor colorWithWhite:1.0 alpha:alpha];
    }];
}

static UIColor *STOptionBorder(BOOL selected, BOOL disabled) {
    if (selected) return UIColor.clearColor;
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleDark) {
            return [UIColor colorWithWhite:1.0 alpha:(disabled ? 0.16 : 0.28)];
        }
        return [UIColor colorWithWhite:0.0 alpha:(disabled ? 0.08 : 0.14)];
    }];
}

static UIColor *STOptionTitle(BOOL selected, BOOL disabled) {
    if (selected) return UIColor.whiteColor;
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        BOOL dark = (traits.userInterfaceStyle == UIUserInterfaceStyleDark);
        if (dark) return [UIColor colorWithWhite:1.0 alpha:(disabled ? 0.55 : 0.96)];
        return [UIColor colorWithWhite:0.0 alpha:(disabled ? 0.42 : 0.88)];
    }];
}

static UIColor *STSecondaryText(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        BOOL dark = (traits.userInterfaceStyle == UIUserInterfaceStyleDark);
        return [UIColor colorWithWhite:(dark ? 1.0 : 0.0) alpha:(dark ? 0.78 : 0.68)];
    }];
}

// ---------------------------------------------------------------------------
// MARK: - 选择面板
// ---------------------------------------------------------------------------

@implementation STTimeoutPickerController {
    UILabel *_currentLabel;
    NSMutableArray<UIButton *> *_optionButtons;
    UIButton *_customButton;
}

- (CGFloat)preferredExpandedContentHeight { return 340.0; }
- (CGFloat)preferredExpandedContentWidth { return 360.0; }
- (BOOL)providesOwnPlatter { return NO; }

- (BOOL)shouldBeginTransitionToExpandedContentModule {
    BOOL requested = self.module.tapRequestedExpansion;
    NSLog(@"[CCLightTime] shouldBeginTransition expanded=%d", requested);
    return requested;
}
- (BOOL)shouldFinishTransitionToExpandedContentModule { return YES; }
- (BOOL)canDismissPresentedContent { return YES; }

- (void)willTransitionToExpandedContentMode:(BOOL)expanded {
    self.expanded = expanded;
    self.module.tapRequestedExpansion = expanded;
    UIButton *tileButton = (UIButton *)[self.view viewWithTag:0xCC11];
    UIView *pickerPanel = [self.view viewWithTag:0xCC12];
    tileButton.hidden = expanded;
    pickerPanel.hidden = !expanded;
    NSLog(@"[CCLightTime] ControlCenter transition expanded=%d", expanded);
    if (expanded) [self refreshPicker];
}

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    self.expanded = didTransition;
    self.module.tapRequestedExpansion = didTransition;
    NSLog(@"[CCLightTime] ControlCenter didTransition=%d", didTransition);
    if (!didTransition) {
        // 控制中心收起时，SpringBoard 才释放它自己的 idle timer 断言。
        // 这里补一次重建，避免变暗计时器停在新时长之外。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            STRefreshSpringBoardIdleTimer();
        });
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    NSLog(@"[CCLightTime] content view appeared window=%@ identifier=%@",
          self.view.window, self.module.contentModuleContext.moduleIdentifier);
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    _optionButtons = [NSMutableArray array];

    UIButton *tileButton = [UIButton buttonWithType:UIButtonTypeCustom];
    tileButton.tag = 0xCC11;
    [tileButton addTarget:self action:@selector(compactTouchDown) forControlEvents:UIControlEventTouchDown];
    [tileButton addTarget:self action:@selector(compactTouchCancelled) forControlEvents:UIControlEventTouchCancel | UIControlEventTouchUpOutside];
    [tileButton addTarget:self action:@selector(compactTileTapped) forControlEvents:UIControlEventTouchUpInside];
    tileButton.accessibilityLabel = @"自动锁定时间";
    tileButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageView *tileGlyph = [[UIImageView alloc] initWithImage:STModuleIcon([NSBundle bundleForClass:self.class])];
    tileGlyph.contentMode = UIViewContentModeScaleAspectFit;
    tileGlyph.tintColor = UIColor.whiteColor;
    // 浅色卡片上白色图形容易和背景糊在一起，补一层淡淡的投影拉开对比。
    tileGlyph.layer.shadowColor = UIColor.blackColor.CGColor;
    tileGlyph.layer.shadowOpacity = 0.45;
    tileGlyph.layer.shadowRadius = 1.6;
    tileGlyph.layer.shadowOffset = CGSizeMake(0, 0.5);
    tileGlyph.userInteractionEnabled = NO;
    tileGlyph.translatesAutoresizingMaskIntoConstraints = NO;
    [tileButton addSubview:tileGlyph];
    [self.view addSubview:tileButton];
    [NSLayoutConstraint activateConstraints:@[
        [tileButton.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [tileButton.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [tileButton.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [tileButton.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [tileGlyph.centerXAnchor constraintEqualToAnchor:tileButton.centerXAnchor],
        [tileGlyph.centerYAnchor constraintEqualToAnchor:tileButton.centerYAnchor],
        [tileGlyph.widthAnchor constraintEqualToConstant:33],
        [tileGlyph.heightAnchor constraintEqualToConstant:33]
    ]];

    UIView *pickerPanel = [UIView new];
    pickerPanel.tag = 0xCC12;
    pickerPanel.hidden = YES;
    tileButton.hidden = self.expanded;
    pickerPanel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:pickerPanel];
    NSLayoutConstraint *panelWidth = [pickerPanel.widthAnchor constraintEqualToConstant:360];
    panelWidth.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [pickerPanel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [pickerPanel.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [pickerPanel.widthAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.widthAnchor constant:-24],
        panelWidth,
        [pickerPanel.heightAnchor constraintEqualToConstant:340]
    ]];

    UILabel *title = [UILabel new];
    title.text = @"自动锁定时间";
    title.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    title.textColor = UIColor.labelColor;

    _currentLabel = [UILabel new];
    _currentLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    _currentLabel.textColor = STSecondaryText();

    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[title, _currentLabel]];
    header.axis = UILayoutConstraintAxisVertical;
    header.spacing = 3;

    // 自定义按钮先建好，等会儿直接填进 4×2 网格右下角的空位。
    _customButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_customButton setTitle:@"自定义…" forState:UIControlStateNormal];
    _customButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    _customButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    _customButton.titleLabel.minimumScaleFactor = 0.8;
    _customButton.layer.cornerRadius = 12;
    _customButton.layer.masksToBounds = YES;
    _customButton.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    _customButton.backgroundColor = STOptionFill(NO, NO);
    _customButton.layer.borderColor = STOptionBorder(NO, NO).CGColor;
    [_customButton setTitleColor:STOptionTitle(NO, NO) forState:UIControlStateNormal];
    [_customButton addTarget:self action:@selector(customTapped) forControlEvents:UIControlEventTouchUpInside];

    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    for (NSUInteger index = 0; index < kPresetCount; index++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = (NSInteger)index;
        [button setTitle:kTimeoutLabels[index] forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        button.layer.cornerRadius = 12;
        button.layer.masksToBounds = YES;
        button.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
        button.backgroundColor = STOptionFill(NO, NO);
        button.layer.borderColor = STOptionBorder(NO, NO).CGColor;
        [button setTitleColor:STOptionTitle(NO, NO) forState:UIControlStateNormal];
        [button addTarget:self action:@selector(optionTapped:) forControlEvents:UIControlEventTouchUpInside];
        [_optionButtons addObject:button];
        [buttons addObject:button];
    }
    NSMutableArray<UIStackView *> *rows = [NSMutableArray array];
    for (NSInteger row = 0; row < 4; row++) {
        NSMutableArray *rowButtons = [NSMutableArray array];
        for (NSInteger col = 0; col < 2; col++) {
            NSInteger index = row * 2 + col;
            if (index < (NSInteger)buttons.count) {
                [rowButtons addObject:buttons[index]];
            } else if (index == (NSInteger)buttons.count) {
                [rowButtons addObject:_customButton];
            } else {
                [rowButtons addObject:(id)[UIView new]];
            }
        }
        UIStackView *rowStack = [[UIStackView alloc] initWithArrangedSubviews:rowButtons];
        rowStack.axis = UILayoutConstraintAxisHorizontal;
        rowStack.distribution = UIStackViewDistributionFillEqually;
        rowStack.spacing = 12;
        [rowStack.heightAnchor constraintEqualToConstant:52].active = YES;
        [rows addObject:rowStack];
    }

    NSMutableArray *parts = [NSMutableArray arrayWithObject:header];
    [parts addObjectsFromArray:rows];
    UIStackView *root = [[UIStackView alloc] initWithArrangedSubviews:parts];
    root.axis = UILayoutConstraintAxisVertical;
    root.spacing = 8;
    root.translatesAutoresizingMaskIntoConstraints = NO;
    root.tag = 0xCC13;
    [pickerPanel addSubview:root];
    [NSLayoutConstraint activateConstraints:@[
        [root.leadingAnchor constraintEqualToAnchor:pickerPanel.leadingAnchor constant:16],
        [root.trailingAnchor constraintEqualToAnchor:pickerPanel.trailingAnchor constant:-16],
        [root.topAnchor constraintEqualToAnchor:pickerPanel.topAnchor constant:12],
        [root.bottomAnchor constraintLessThanOrEqualToAnchor:pickerPanel.bottomAnchor constant:-12]
    ]];
    // Do not touch ManagedConfiguration when Control Center merely loads the
    // compact tile; the selected timeout is read after the card becomes visible.
    _currentLabel.text = @"展开后读取当前自动锁定时间";
}

- (void)compactTouchDown {
    self.compactTouchDownAt = CACurrentMediaTime();
    NSLog(@"[CCLightTime] compact tile UIButton touch down window=%@", self.view.window);
}

- (void)compactTouchCancelled {
    self.compactTouchDownAt = 0;
}

- (void)compactTileTapped {
    CFTimeInterval duration = self.compactTouchDownAt > 0 ? CACurrentMediaTime() - self.compactTouchDownAt : 0;
    [self compactTouchCancelled];
    NSLog(@"[CCLightTime] compact tile UIButton tapped duration=%.3f expanded=%d window=%@", duration, self.expanded, self.view.window);
    if (duration > 0.45 || self.expanded || !self.view.window) return;
    [self requestPickerExpansion];
}

- (void)requestPickerExpansion {
    NSLog(@"[CCLightTime] request picker expansion from compact controller; context=%@", self.module.contentModuleContext);
    [self.module requestPickerExpansion];
}


- (void)optionTapped:(UIButton *)button {
    if (gSTIsApplying) return;
    if (button.tag < 0 || button.tag >= (NSInteger)kPresetCount) return;
    STHaptic();
    [self applyTimeout:kTimeouts[button.tag]];
}

- (void)customTapped {
    if (gSTIsApplying) return;
    NSInteger current = STCurrentTimeout();
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"自定义自动锁定时间"
                                                                  message:@"输入 30–3600 秒（可在设置 → 显示与亮度里核对结果）。"
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.keyboardType = UIKeyboardTypeNumberPad;
        textField.placeholder = @"例如 90";
        if (current > 0) textField.text = [NSString stringWithFormat:@"%ld", (long)current];
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"应用" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSInteger seconds = alert.textFields.firstObject.text.integerValue;
        if (seconds < 30 || seconds > 3600) {
            UIAlertController *error = [UIAlertController alertControllerWithTitle:@"时间无效"
                                                                           message:@"请输入 30 到 3600 之间的整数秒。"
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [error addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:error animated:YES completion:nil];
            return;
        }
        STHaptic();
        [self applyTimeout:seconds];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)applyTimeout:(NSInteger)timeout {
    __weak typeof(self) weakSelf = self;
    [self.module chooseTimeout:timeout completion:^(BOOL success) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self refreshPicker];
        if (success) {
            // 成功后收起面板，回到控制中心。
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (!self) return;
                if (self.module.contentViewController.expanded) {
                    [self.module.contentModuleContext dismissModule];
                } else if (self.presentingViewController) {
                    [self dismissViewControllerAnimated:YES completion:nil];
                }
            });
            return;
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"设置未生效"
            message:@"系统自动锁定服务未确认此档位。请确认设备没有 MDM/屏幕使用时间限制；若仍失败，请反馈当前提示。"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }];
    [self refreshPicker];
}

- (void)refreshPicker {
    if (!self.isViewLoaded) return;
    NSInteger current = STCurrentTimeout();
    NSString *description;
    if (gSTIsApplying) {
        description = @"正在应用系统设置…";
    } else if (!gSTLastWriteSucceeded) {
        description = @"设置未生效";
    } else if (current == NSIntegerMin) {
        description = @"无法读取当前设置";
    } else if (current == -1) {
        description = @"永不自动锁定";
    } else {
        description = [NSString stringWithFormat:@"当前：%@", STLongLabel(current)];
    }
    _currentLabel.text = description;

    for (NSUInteger i = 0; i < _optionButtons.count; i++) {
        UIButton *button = _optionButtons[i];
        BOOL selected = kTimeouts[i] == current;
        BOOL disabled = gSTIsApplying;
        button.enabled = !disabled;
        button.backgroundColor = STOptionFill(selected, disabled);
        button.layer.borderColor = STOptionBorder(selected, disabled).CGColor;
        [button setTitleColor:STOptionTitle(selected, disabled) forState:UIControlStateNormal];
        [button setTitleColor:STOptionTitle(selected, YES) forState:UIControlStateDisabled];
    }

    BOOL customSelected = (current >= 0 && !STIsPresetTimeout(current) && !gSTIsApplying);
    [_customButton setTitle:customSelected ? [NSString stringWithFormat:@"自定义：%@", STLongLabel(current)] : @"自定义…"
                  forState:UIControlStateNormal];
    _customButton.backgroundColor = STOptionFill(customSelected, gSTIsApplying);
    _customButton.layer.borderColor = STOptionBorder(customSelected, gSTIsApplying).CGColor;
    [_customButton setTitleColor:STOptionTitle(customSelected, gSTIsApplying) forState:UIControlStateNormal];
    [_customButton setTitleColor:STOptionTitle(customSelected, YES) forState:UIControlStateDisabled];
    _customButton.enabled = !gSTIsApplying;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.expanded) [self refreshPicker];
}
@end

// ---------------------------------------------------------------------------
// MARK: - 素材目录路径上报
//
// 设置页跑在「设置」进程里：隐根（roothide）下那里没有 /var/jb 这个真实路径，
// 也未必注入得到 libroot，所以自己解析不出 /var/containers/Bundle/Application/
// .jbroot-XXXX/... 这种真实路径。SpringBoard 侧解析是可靠的（模块本身就是从那里
// 加载的），于是这里算好一份写到 mobile 可读的位置：
//     /var/mobile/Library/Preferences/com.ytj.cclighttime.materialpath.plist
// 设置页优先读它；读不到再回退到扫描 .jbroot-*。
// ---------------------------------------------------------------------------

static NSString * const kCCMaterialPathPlist = @"/var/mobile/Library/Preferences/com.ytj.cclighttime.materialpath.plist";
static NSString * const kCCMaterialRelativePath = @"/Library/ControlCenter/Bundles/CCLightTimeModule.bundle";

static NSString *CCLTRealPath(NSString *path) {
    if (path.length == 0) return nil;
    char buffer[PATH_MAX];
    if (realpath(path.fileSystemRepresentation, buffer) == NULL) return nil;
    return [NSString stringWithUTF8String:buffer];
}

static NSString *CCLTJBrootFromEnvironment(void) {
    const char *env = getenv("JBROOT");
    if (env == NULL || env[0] == '\0') return nil;
    return [NSString stringWithUTF8String:env];
}

// 已加载镜像（libroot.dylib 等）的路径里通常带着真实的 .jbroot-XXXX。
static NSString *CCLTJBrootFromLoadedImages(void) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name == NULL) continue;
        NSString *image = [NSString stringWithUTF8String:name];
        NSRange range = [image rangeOfString:@".jbroot-"];
        if (range.location == NSNotFound) continue;
        NSString *root = [image substringToIndex:range.location];
        if ([root hasSuffix:@"/"]) root = [root substringToIndex:root.length - 1];
        if (root.length > 0) return root;
    }
    return nil;
}

static NSString *CCLTJBrootFromScan(void) {
    NSArray<NSString *> *parents = @[@"/var/containers/Bundle/Application",
                                     @"/private/var/containers/Bundle/Application"];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *parent in parents) {
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:parent error:NULL];
        for (NSString *entry in entries) {
            if (![entry hasPrefix:@".jbroot-"]) continue;
            return [parent stringByAppendingPathComponent:entry];
        }
    }
    return nil;
}

static BOOL CCLTDirectoryExists(NSString *path) {
    BOOL isDir = NO;
    return path.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDir] && isDir;
}

static void CCLTPublishMaterialPath(Class moduleClass) {
    NSString *bundlePath = nil;
    if (moduleClass != Nil) bundlePath = [NSBundle bundleForClass:moduleClass].bundlePath;
    if (bundlePath.length == 0) return;

    // 无根的 /var/jb 是真软链，保持这个稳定可读的写法；
    // 隐根要走真实路径，否则「设置」进程解析不到。
    BOOL varJBIsSymlink = [[NSFileManager defaultManager] destinationOfSymbolicLinkAtPath:@"/var/jb" error:NULL] != nil;
    NSString *resolved = nil;
    NSString *jbroot = nil;

    if (varJBIsSymlink && [bundlePath hasPrefix:@"/var/jb/"]) {
        resolved = bundlePath;
    } else {
        resolved = CCLTRealPath(bundlePath) ?: bundlePath;
        NSRange marker = [resolved rangeOfString:@".jbroot-"];
        if (marker.location != NSNotFound) {
            jbroot = [resolved substringToIndex:marker.location];
            if ([jbroot hasSuffix:@"/"]) jbroot = [jbroot substringToIndex:jbroot.length - 1];
        }
    }

    if (jbroot.length == 0) {
        NSString *candidateRoot = CCLTJBrootFromLoadedImages() ?: CCLTJBrootFromEnvironment() ?: CCLTJBrootFromScan();
        if (candidateRoot.length > 0) {
            jbroot = candidateRoot;
            NSString *candidate = [candidateRoot stringByAppendingString:kCCMaterialRelativePath];
            if (CCLTDirectoryExists(candidate)) resolved = candidate;
        }
    }

    if (resolved.length == 0) return;

    NSDictionary *payload = @{
        @"bundlePath": resolved,
        @"jbroot": jbroot.length > 0 ? jbroot : @"",
        @"roothide": @(jbroot.length > 0 && [jbroot rangeOfString:@".jbroot-"].location != NSNotFound),
        @"updatedAt": @([[NSDate date] timeIntervalSince1970]),
    };
    BOOL ok = [payload writeToFile:kCCMaterialPathPlist atomically:YES];
    if (ok) {
        [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @(0644)}
                                         ofItemAtPath:kCCMaterialPathPlist
                                                error:NULL];
    }
    NSLog(@"[CCLightTime] publish material path %@ (jbroot=%@) ok=%d", resolved, jbroot ?: @"-", ok);
}

// ---------------------------------------------------------------------------
// MARK: - 模块
// ---------------------------------------------------------------------------

@implementation STTimeoutModule

- (instancetype)init {
    self = [super init];
    if (self) {
        _contentViewController = [STTimeoutPickerController new];
        _contentViewController.module = self;
        NSLog(@"[CCLightTime] custom CCUIContentModule initialized controller=%@", _contentViewController);
        CCLTPublishMaterialPath([self class]);
    }
    return self;
}

- (void)setContentModuleContext:(CCUIContentModuleContext *)context {
    // CCSupport sets the context delegate to CCUIModuleInstanceManager before
    // calling this hook. Keep that delegate so requestExpandModule reaches CC.
    _contentModuleContext = context;
    NSLog(@"[CCLightTime] setContentModuleContext %@ id=%@ delegate=%@",
          context, context.moduleIdentifier, context.delegate);
    // 控制中心里加过模块之后路径一定存在，这里再上报一次，覆盖重装 bootstrap 换编号的情况。
    CCLTPublishMaterialPath([self class]);
}

- (UIViewController<CCUIContentModuleContentViewController> *)contentViewController {
    return _contentViewController;
}

- (UIViewController *)backgroundViewController { return nil; }

- (void)requestPickerExpansion {
    if (gSTIsApplying || self.tapRequestedExpansion) return;
    CCUIContentModuleContext *context = self.contentModuleContext;
    if (!context || ![context respondsToSelector:@selector(requestExpandModule)]) {
        NSLog(@"[CCLightTime] compact tap has no native context %@", context);
        return;
    }
    self.tapRequestedExpansion = YES;
    NSLog(@"[CCLightTime] requestExpandModule id=%@", context.moduleIdentifier);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.contentModuleContext == context && self.tapRequestedExpansion)
            [context requestExpandModule];
    });
}

- (void)chooseTimeout:(NSInteger)timeout completion:(void (^)(BOOL))completion {
    STApplyTimeout(timeout, ^(BOOL success) {
        if (success) STRefreshSpringBoardIdleTimer();
        [self.contentViewController refreshPicker];
        if (completion) completion(success);
    });
}

@end
