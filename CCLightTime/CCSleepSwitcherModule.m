#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <ControlCenterUIKit/CCUIToggleModule.h>
#import <ControlCenterUIKit/CCUIContentModuleContentViewController-Protocol.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <limits.h>
#import <dlfcn.h>

static NSString * const kPrefsDomain = @"com.minis.sleeptimeswitcher";
static NSString * const kLastTimeoutKey = @"LastFiniteTimeout";
static const NSInteger kNeverTimeout = INT_MAX;
static const NSInteger kTimeouts[] = {30, 60, 120, 180, 240, 300, -1};
static NSString * const kTimeoutLabels[] = {@"30秒", @"1分钟", @"2分钟", @"3分钟", @"4分钟", @"5分钟", @"永不"};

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

static BOOL gSTLastWriteSucceeded = YES;
static BOOL gSTIsApplying = NO;

static void STSavePrivateValue(NSString *key, id value) {
    CFPreferencesSetValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value,
        (__bridge CFStringRef)kPrefsDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
}

static id STPrivateValue(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyValue((__bridge CFStringRef)key,
        (__bridge CFStringRef)kPrefsDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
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


static void STRememberCurrentFinite(void) {
    NSInteger timeout = STCurrentTimeout();
    if (timeout <= 0) timeout = 60;
    STSavePrivateValue(kLastTimeoutKey, @(timeout));
}

static void STSelectTimeout(NSInteger timeout, void (^completion)(BOOL)) {
    if (timeout < 0) {
        if (STCurrentTimeout() != -1) STRememberCurrentFinite();
        STApplyTimeout(-1, completion);
        return;
    }
    STSavePrivateValue(kLastTimeoutKey, @(timeout));
    STApplyTimeout(timeout, completion);
}

static NSString *STLongLabel(NSInteger timeout) {
    for (NSUInteger i = 0; i < 6; i++) {
        if (kTimeouts[i] == timeout) return kTimeoutLabels[i];
    }
    return timeout == -1 ? @"永不" : [NSString stringWithFormat:@"%ld秒", (long)timeout];
}

@interface CCUIContentModuleContext : NSObject
- (void)requestExpandModule;
@end

@interface CCUIToggleModule (STContext)
@property (nonatomic, retain) CCUIContentModuleContext *contentModuleContext;
@end

@interface CCUIToggleModule (STRefresh)
- (void)reconfigureView;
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
@property (nonatomic, assign) NSUInteger tapExpansionRequestID;
- (void)chooseTimeout:(NSInteger)timeout completion:(void (^)(BOOL success))completion;
@end

@implementation STTimeoutPickerController {
    UILabel *_currentLabel;
    NSMutableArray<UIButton *> *_optionButtons;
}

- (CGFloat)preferredExpandedContentHeight { return 218.0; }
- (CGFloat)preferredExpandedContentWidth { return 340.0; }
- (BOOL)providesOwnPlatter { return NO; }
// Only a normal tap may authorize the expand transition. The system's
// long-press path leaves this flag false, so it cannot open the picker.
- (BOOL)shouldBeginTransitionToExpandedContentModule { return self.module.tapRequestedExpansion; }
- (BOOL)shouldFinishTransitionToExpandedContentModule { return YES; }
- (BOOL)canDismissPresentedContent { return YES; }

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    if (didTransition && self.module.tapRequestedExpansion) self.module.tapRequestedExpansion = NO;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    _optionButtons = [NSMutableArray array];

    UILabel *title = [UILabel new];
    title.text = @"自动锁定cc模块";
    title.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    title.textColor = UIColor.labelColor;

    _currentLabel = [UILabel new];
    _currentLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    _currentLabel.textColor = UIColor.secondaryLabelColor;

    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[title, _currentLabel]];
    header.axis = UILayoutConstraintAxisVertical;
    header.spacing = 3;

    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    for (NSInteger index = 0; index < 7; index++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = index;
        [button setTitle:kTimeoutLabels[index] forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        button.layer.cornerRadius = 12;
        button.layer.masksToBounds = YES;
        [button addTarget:self action:@selector(optionTapped:) forControlEvents:UIControlEventTouchUpInside];
        [button.heightAnchor constraintEqualToConstant:44].active = YES;
        [_optionButtons addObject:button];
        [buttons addObject:button];
    }
    NSMutableArray<UIStackView *> *rows = [NSMutableArray array];
    for (NSInteger row = 0; row < 3; row++) {
        NSInteger start = row * 3;
        NSInteger count = MIN(3, (NSInteger)buttons.count - start);
        NSMutableArray *rowButtons = [NSMutableArray array];
        for (NSInteger col = 0; col < count; col++) [rowButtons addObject:buttons[start + col]];
        while (rowButtons.count < 3) [rowButtons addObject:[UIView new]];
        UIStackView *rowStack = [[UIStackView alloc] initWithArrangedSubviews:rowButtons];
        rowStack.axis = UILayoutConstraintAxisHorizontal;
        rowStack.distribution = UIStackViewDistributionFillEqually;
        rowStack.spacing = 8;
        [rows addObject:rowStack];
    }

    NSMutableArray *parts = [NSMutableArray arrayWithObject:header];
    [parts addObjectsFromArray:rows];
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
    [self refreshPicker];
}

- (void)optionTapped:(UIButton *)button {
    if (button.tag < 0 || button.tag >= 7) return;
    __weak typeof(self) weakSelf = self;
    [self.module chooseTimeout:kTimeouts[button.tag] completion:^(BOOL success) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self refreshPicker];
        if (!success) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"设置未生效"
                message:@"系统自动锁定服务未确认此档位。请确认设备没有 MDM/屏幕使用时间限制；若仍失败，请反馈当前提示。"
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
        }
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
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshPicker];
}
@end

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
    // CCUIToggleModule routes a short tile tap through setSelected:. Keep the
    // tile momentary (never toggle on/off) and expand the preset picker.
    if (!selected || gSTIsApplying || self.tapRequestedExpansion) return;
    CCUIContentModuleContext *context = self.contentModuleContext;
    BOOL contextValid = [context isKindOfClass:NSClassFromString(@"CCUIContentModuleContext")];
    SEL expandSelector = @selector(requestExpandModule);
    if (!context || !contextValid || ![context respondsToSelector:expandSelector]) {
        NSLog(@"[CCLightTime] Control Center module context/expansion API unavailable");
        return;
    }
    self.tapRequestedExpansion = YES;
    NSUInteger requestID = ++self.tapExpansionRequestID;
    // Let the module view controller finish the tap event before asking CC to
    // present its expanded controller, then clear the one-shot transition gate.
    dispatch_async(dispatch_get_main_queue(), ^{
        [context requestExpandModule];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.tapExpansionRequestID == requestID) self.tapRequestedExpansion = NO;
        });
    });
}

- (UIImage *)iconGlyph {
    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    NSString *path = [bundle pathForResource:@"icon@3x" ofType:@"png"];
    UIImage *icon = path ? [UIImage imageWithContentsOfFile:path] : nil;
    if (!icon) return nil;
    return [UIImage imageWithCGImage:icon.CGImage scale:3.0 orientation:UIImageOrientationUp];
}

- (UIImage *)selectedIconGlyph { return self.iconGlyph; }
- (UIColor *)selectedColor { return UIColor.systemBlueColor; }
- (NSString *)title { return @"自动锁定cc模块"; }

- (void)chooseTimeout:(NSInteger)timeout completion:(void (^)(BOOL))completion {
    STSelectTimeout(timeout, ^(BOOL success) {
        [self refreshState];
        [self reconfigureView];
        [_picker refreshPicker];
        if (completion) completion(success);
    });
}

@end
