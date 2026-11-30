#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <ControlCenterUIKit/CCUIToggleModule.h>
#import <ControlCenterUIKit/CCUIContentModuleContentViewController-Protocol.h>
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <limits.h>
#import <dlfcn.h>
#import <sys/stat.h>

// ---------------------------------------------------------------------------
// 版本 0.1.10
// 1. 磁贴及“设置 → 控制中心”列表共用新上传的透明钟表加锁图。
// 2. 单击 tile 请求原生 Control Center 展开；长按不触发展开。
// 3. 选择器使用双列大卡片布局；不再呈现模态弹窗兜底。
// ---------------------------------------------------------------------------

static const NSInteger kNeverTimeout = INT_MAX;
static const NSInteger kTimeouts[] = {30, 60, 120, 180, 240, 300, -1};
static NSString * const kTimeoutLabels[] = {@"30秒", @"1分钟", @"2分钟", @"3分钟", @"4分钟", @"5分钟", @"永不"};
static const NSUInteger kPresetCount = 7;

// 图标文件名固定为 icon@3x.png，尺寸 120x120。
static NSString * const kIconFileName = @"icon@3x.png";
// 用户自定义图标路径（推荐）：任何越狱环境都可直接写入，升级插件也不会被覆盖。
//   /var/mobile/Library/CCLightTime/icon@3x.png
static NSString * const kUserIconDirectory = @"/var/mobile/Library/CCLightTime";
// 兜底路径：直接替换已安装 bundle 内的图标。
static NSString * const kBundleInstallPathRootless = @"/var/jb/Library/ControlCenter/Bundles/CCLightTimeModule.bundle";
static NSString * const kBundleInstallPathRootful = @"/Library/ControlCenter/Bundles/CCLightTimeModule.bundle";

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

static NSString *STBundleIconPath(NSBundle *bundle) {
    if (!bundle) return nil;
    NSString *path = [bundle pathForResource:@"icon@3x" ofType:@"png"];
    if (path) return path;
    NSString *bundlePath = bundle.bundlePath;
    if (!bundlePath.length) return nil;
    return [bundlePath stringByAppendingPathComponent:kIconFileName];
}

// 图标加载顺序：bundle 内默认图 > 用户自定义 > 固定路径兜底。
// bundle 优先保证升级后使用随包更新的新图标，防止旧自定义图覆盖本次提交。
static NSArray<NSString *> *STIconCandidatePaths(NSBundle *bundle) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSString *ownPath = STBundleIconPath(bundle);
    if (ownPath.length) {
        [paths addObject:ownPath];
        [paths addObject:[ownPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Resources/icon@3x.png"]];
    }
    [paths addObject:[kUserIconDirectory stringByAppendingPathComponent:kIconFileName]];

    [paths addObject:[kBundleInstallPathRootless stringByAppendingPathComponent:kIconFileName]];
    [paths addObject:[kBundleInstallPathRootful stringByAppendingPathComponent:kIconFileName]];
    return paths;
}

static UIImage *gSTCachedIcon = nil;
static NSString *gSTCachedIconKey = nil;

static UIImage *STModuleIcon(NSBundle *bundle) {
    for (NSString *path in STIconCandidatePaths(bundle)) {
        struct stat st;
        if (stat(path.fileSystemRepresentation, &st) != 0 || st.st_size <= 0) continue;
        NSString *key = [NSString stringWithFormat:@"%@|%lld|%ld", path,
                         (long long)st.st_mtimespec.tv_sec, (long)st.st_mtimespec.tv_nsec];
        if (gSTCachedIcon && [gSTCachedIconKey isEqualToString:key]) return gSTCachedIcon;
        UIImage *image = [UIImage imageWithContentsOfFile:path];
        if (!image) continue;
        // 模板渲染：保留原图 alpha（半透明质感），颜色交给控制中心着色，
        // 保证浅色/深色背景下都清晰可见。
        gSTCachedIcon = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        gSTCachedIconKey = key;
        NSLog(@"[CCLightTime] icon loaded: %@ (%.0fx%.0f)", path, image.size.width, image.size.height);
        return gSTCachedIcon;
    }
    return nil;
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

@interface CCUIContentModuleContext : NSObject
- (void)requestExpandModule;
@end

@interface CCUIToggleModule (STContext)
@property (nonatomic, retain) CCUIContentModuleContext *contentModuleContext;
@end

@interface CCUIToggleModule (STRefresh)
- (void)reconfigureView;
- (void)refreshState;
@end

@interface NSObject (STMCProfileConnectionSettings)
- (id)effectiveValueForSetting:(id)setting;
- (id)userValueForSetting:(id)setting;
- (id)defaultValueForSetting:(id)setting;
- (BOOL)isValueSettingLockedDownByRestrictions:(id)setting;
@end

@class STTimeoutModule;

@interface STTimeoutPickerController : UIViewController <CCUIContentModuleContentViewController>
@property (nonatomic, weak) STTimeoutModule *module;
- (void)refreshPicker;
@end

@interface STTimeoutModule : CCUIToggleModule
@property (nonatomic, strong) STTimeoutPickerController *picker;
@property (nonatomic, assign) BOOL tapRequestedExpansion;
@property (nonatomic, assign) CFTimeInterval tapTimestamp;
@property (nonatomic, assign) NSUInteger tapExpansionRequestID;
- (void)chooseTimeout:(NSInteger)timeout completion:(void (^)(BOOL success))completion;
@end

static void STInvokeExpand(CCUIContentModuleContext *context) {
    SEL selector = @selector(requestExpandModule);
    if (context && [context respondsToSelector:selector]) {
        ((void (*)(id, SEL))objc_msgSend)(context, selector);
    }
}

static void STDismissExpanded(CCUIContentModuleContext *context) {
    for (NSString *name in @[@"dismissExpandedModule", @"dismissModule"]) {
        SEL selector = NSSelectorFromString(name);
        if (context && [context respondsToSelector:selector]) {
            ((void (*)(id, SEL))objc_msgSend)(context, selector);
            return;
        }
    }
}

static void STSafeReconfigure(CCUIToggleModule *module) {
    SEL selector = @selector(reconfigureView);
    if ([module respondsToSelector:selector]) ((void (*)(id, SEL))objc_msgSend)(module, selector);
    SEL stateSelector = @selector(refreshState);
    if ([module respondsToSelector:stateSelector]) ((void (*)(id, SEL))objc_msgSend)(module, stateSelector);
}

static void STHaptic(void) {
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [generator prepare];
    [generator impactOccurred];
}

// ---------------------------------------------------------------------------
// MARK: - 选择面板
// ---------------------------------------------------------------------------

@implementation STTimeoutPickerController {
    UILabel *_currentLabel;
    NSMutableArray<UIButton *> *_optionButtons;
    UIButton *_customButton;
}

- (CGFloat)preferredExpandedContentHeight { return 440.0; }
- (CGFloat)preferredExpandedContentWidth { return 360.0; }
- (BOOL)providesOwnPlatter { return NO; }

// 只有“单击”路径会置位 tapRequestedExpansion，因此长按无法进入展开态。
// 同时用时间窗口兜底，避免上一次点击的残留标记被长按复用。
- (BOOL)shouldBeginTransitionToExpandedContentModule {
    // The module sets a one-shot authorization immediately before requesting
    // native expansion. Do not reject the system transition on a fixed deadline:
    // Control Center animation latency varies with device load and orientation.
    return self.module.tapRequestedExpansion;
}
- (BOOL)shouldFinishTransitionToExpandedContentModule { return YES; }
- (BOOL)canDismissPresentedContent { return YES; }

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    if (didTransition) {
        self.module.tapRequestedExpansion = NO;
        // This is the first point at which the system Auto-Lock APIs are read.
        [self refreshPicker];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    _optionButtons = [NSMutableArray array];

    UILabel *title = [UILabel new];
    title.text = @"自动锁定时间";
    title.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    title.textColor = UIColor.labelColor;

    _currentLabel = [UILabel new];
    _currentLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    _currentLabel.textColor = UIColor.secondaryLabelColor;

    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[title, _currentLabel]];
    header.axis = UILayoutConstraintAxisVertical;
    header.spacing = 3;

    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    for (NSUInteger index = 0; index < kPresetCount; index++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = (NSInteger)index;
        [button setTitle:kTimeoutLabels[index] forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        button.layer.cornerRadius = 12;
        button.layer.masksToBounds = YES;
        [button addTarget:self action:@selector(optionTapped:) forControlEvents:UIControlEventTouchUpInside];
        [button.heightAnchor constraintEqualToConstant:52].active = YES;
        [_optionButtons addObject:button];
        [buttons addObject:button];
    }
    NSMutableArray<UIStackView *> *rows = [NSMutableArray array];
    for (NSInteger row = 0; row < 4; row++) {
        NSMutableArray *rowButtons = [NSMutableArray array];
        for (NSInteger col = 0; col < 2; col++) {
            NSInteger index = row * 2 + col;
            [rowButtons addObject:index < (NSInteger)buttons.count ? buttons[index] : (id)[UIView new]];
        }
        UIStackView *rowStack = [[UIStackView alloc] initWithArrangedSubviews:rowButtons];
        rowStack.axis = UILayoutConstraintAxisHorizontal;
        rowStack.distribution = UIStackViewDistributionFillEqually;
        rowStack.spacing = 12;
        [rows addObject:rowStack];
    }

    _customButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_customButton setTitle:@"自定义…" forState:UIControlStateNormal];
    _customButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    _customButton.layer.cornerRadius = 12;
    _customButton.layer.masksToBounds = YES;
    [_customButton addTarget:self action:@selector(customTapped) forControlEvents:UIControlEventTouchUpInside];
    [_customButton.heightAnchor constraintEqualToConstant:52].active = YES;

    NSMutableArray *parts = [NSMutableArray arrayWithObject:header];
    [parts addObjectsFromArray:rows];
    [parts addObject:_customButton];
    UIStackView *root = [[UIStackView alloc] initWithArrangedSubviews:parts];
    root.axis = UILayoutConstraintAxisVertical;
    root.spacing = 8;
    root.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:root];
    [NSLayoutConstraint activateConstraints:@[
        [root.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [root.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [root.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:12],
        [root.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.bottomAnchor constant:-12]
    ]];
    // Do not touch ManagedConfiguration when Control Center merely loads the
    // compact tile; the selected timeout is read after the card becomes visible.
    _currentLabel.text = @"展开后读取当前自动锁定时间";
}

- (void)optionTapped:(UIButton *)button {
    if (button.tag < 0 || button.tag >= (NSInteger)kPresetCount) return;
    STHaptic();
    [self applyTimeout:kTimeouts[button.tag]];
}

- (void)customTapped {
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
                if (self.module.picker == self) {
                    STDismissExpanded(self.module.contentModuleContext);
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
        button.enabled = !gSTIsApplying;
        BOOL selected = kTimeouts[i] == current;
        UIColor *fill = selected ? UIColor.systemBlueColor : [UIColor tertiarySystemFillColor];
        [button setTitleColor:selected ? UIColor.whiteColor : UIColor.labelColor forState:UIControlStateNormal];
        button.backgroundColor = fill;
    }

    BOOL customSelected = (current >= 0 && !STIsPresetTimeout(current) && !gSTIsApplying);
    [_customButton setTitle:customSelected ? [NSString stringWithFormat:@"自定义：%@", STLongLabel(current)] : @"自定义…"
                  forState:UIControlStateNormal];
    _customButton.backgroundColor = customSelected ? UIColor.systemBlueColor : [UIColor tertiarySystemFillColor];
    [_customButton setTitleColor:customSelected ? UIColor.whiteColor : UIColor.labelColor forState:UIControlStateNormal];
    _customButton.enabled = !gSTIsApplying;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.module.tapRequestedExpansion || self.view.window != nil) [self refreshPicker];
}
@end

// ---------------------------------------------------------------------------
// MARK: - 模块
// ---------------------------------------------------------------------------

@implementation STTimeoutModule

- (UIViewController<CCUIContentModuleContentViewController> *)contentViewController {
    if (!_picker) {
        _picker = [STTimeoutPickerController new];
        _picker.module = self;
    }
    return _picker;
}

- (BOOL)isSelected { return NO; }

- (void)setSelected:(BOOL)selected {
    // A short CC tile press arrives as selected=YES. Keep it momentary and let
    // Control Center itself expand this controller; never present a lookalike
    // modal sheet outside the native CC transition.
    if (!selected || gSTIsApplying || self.tapRequestedExpansion) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - self.tapTimestamp < 0.35) return;
    self.tapTimestamp = now;

    CCUIContentModuleContext *context = self.contentModuleContext;
    BOOL contextValid = [context isKindOfClass:NSClassFromString(@"CCUIContentModuleContext")];
    if (!context || !contextValid || ![context respondsToSelector:@selector(requestExpandModule)]) {
        NSLog(@"[CCLightTime] Native Control Center expansion context is unavailable");
        return;
    }

    self.tapRequestedExpansion = YES;
    NSUInteger requestID = ++self.tapExpansionRequestID;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self.tapExpansionRequestID != requestID) return;
        STInvokeExpand(context);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || self.tapExpansionRequestID != requestID) return;
            BOOL attached = self.picker.view.window != nil;
            self.tapRequestedExpansion = NO;
            if (!attached) NSLog(@"[CCLightTime] Native Control Center expansion did not attach the picker");
        });
    });
}

- (UIImage *)iconGlyph {
    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    UIImage *icon = STModuleIcon(bundle);
    if (icon) return icon;
    NSLog(@"[CCLightTime] icon@3x.png not found in bundle or user path, using SF Symbol fallback");
    return STFallbackGlyph();
}

- (UIImage *)selectedIconGlyph { return [self iconGlyph]; }
- (UIColor *)selectedColor { return UIColor.systemBlueColor; }
- (NSString *)title { return @"自动锁定cc模块"; }

- (void)chooseTimeout:(NSInteger)timeout completion:(void (^)(BOOL))completion {
    STApplyTimeout(timeout, ^(BOOL success) {
        STSafeReconfigure(self);
        [self.picker refreshPicker];
        if (completion) completion(success);
    });
}

@end
