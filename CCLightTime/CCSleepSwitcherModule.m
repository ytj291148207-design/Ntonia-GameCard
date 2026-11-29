#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <ControlCenterUIKit/CCUIToggleModule.h>
#import <ControlCenterUIKit/CCUIContentModuleContentViewController-Protocol.h>
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>

static NSString * const kSpringBoardDomain = @"com.apple.springboard";
static NSString * const kPrefsDomain = @"com.minis.sleeptimeswitcher";
static NSString * const kLockKey = @"SBAutoLockTime";
static NSString * const kDimKey = @"SBAutoDimTime";
static NSString * const kLastTimeoutKey = @"LastFiniteTimeout";
static NSString * const kLastDimKey = @"LastFiniteDim";
static NSString * const kLastDimPresentKey = @"LastFiniteDimPresent";
static const NSInteger kTimeouts[] = {30, 60, 120, 180, 240, 300, -1};
static NSString * const kTimeoutLabels[] = {@"30秒", @"1分钟", @"2分钟", @"3分钟", @"4分钟", @"5分钟", @"永不"};

static id STSystemValue(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyValue((__bridge CFStringRef)key,
        (__bridge CFStringRef)kSpringBoardDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
}

static NSInteger STCurrentTimeout(void) {
    id value = STSystemValue(kLockKey);
    return value ? [value integerValue] : 30;
}

static void STSavePrivateValue(NSString *key, id value) {
    CFPreferencesSetValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value,
        (__bridge CFStringRef)kPrefsDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPrefsDomain);
}

static id STPrivateValue(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyValue((__bridge CFStringRef)key,
        (__bridge CFStringRef)kPrefsDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
}

static void STNotifySpringBoard(void) {
    static void *graphicsServices = NULL;
    static void (*sendChanged)(CFStringRef, CFStringRef) = NULL;
    if (!graphicsServices) {
        graphicsServices = dlopen("/System/Library/PrivateFrameworks/GraphicsServices.framework/GraphicsServices", RTLD_LAZY);
        if (graphicsServices) sendChanged = (void (*)(CFStringRef, CFStringRef))dlsym(graphicsServices, "GSSendAppPreferencesChanged");
    }
    if (sendChanged) {
        sendChanged(CFSTR("com.apple.springboard"), CFSTR("SBAutoLockTime"));
        sendChanged(CFSTR("com.apple.springboard"), CFSTR("SBAutoDimTime"));
    }
}

static void STApplyTimeout(NSInteger timeout, NSNumber *dimValue, BOOL dimPresent) {
    CFPreferencesSetValue((__bridge CFStringRef)kLockKey, (__bridge CFPropertyListRef)@(timeout),
        (__bridge CFStringRef)kSpringBoardDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSetValue((__bridge CFStringRef)kDimKey,
        dimPresent ? (__bridge CFPropertyListRef)dimValue : NULL,
        (__bridge CFStringRef)kSpringBoardDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kSpringBoardDomain);
    STNotifySpringBoard();
}

static void STRememberCurrentFinite(void) {
    NSInteger timeout = STCurrentTimeout();
    if (timeout <= 0) timeout = 60;
    id dim = STSystemValue(kDimKey);
    STSavePrivateValue(kLastTimeoutKey, @(timeout));
    STSavePrivateValue(kLastDimPresentKey, @(dim != nil));
    if (dim) STSavePrivateValue(kLastDimKey, dim);
}

static void STSelectTimeout(NSInteger timeout) {
    if (timeout == -1) {
        if (STCurrentTimeout() != -1) STRememberCurrentFinite();
        STApplyTimeout(-1, @(-1), YES);
        return;
    }
    id dim = STSystemValue(kDimKey);
    BOOL dimPresent = dim != nil;
    if (STCurrentTimeout() == -1) {
        id savedPresent = STPrivateValue(kLastDimPresentKey);
        id savedDim = STPrivateValue(kLastDimKey);
        if (savedPresent) dimPresent = [savedPresent boolValue];
        if (savedDim) dim = savedDim;
    }
    STSavePrivateValue(kLastTimeoutKey, @(timeout));
    STSavePrivateValue(kLastDimPresentKey, @(dimPresent));
    if (dim) STSavePrivateValue(kLastDimKey, dim);
    STApplyTimeout(timeout, dim, dimPresent);
}

static void STRestoreLastFinite(void) {
    id timeoutValue = STPrivateValue(kLastTimeoutKey);
    NSInteger timeout = timeoutValue ? [timeoutValue integerValue] : 60;
    id dimPresentValue = STPrivateValue(kLastDimPresentKey);
    BOOL dimPresent = dimPresentValue ? [dimPresentValue boolValue] : YES;
    NSNumber *dim = STPrivateValue(kLastDimKey);
    if (!dim) dim = @(MAX(0, timeout - 15));
    STApplyTimeout(timeout, dim, dimPresent);
}

static UIImage *STTextGlyph(NSString *text) {
    CGSize size = CGSizeMake(36, 36);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        UIFont *font = [UIFont systemFontOfSize:(text.length > 3 ? 10 : (text.length > 2 ? 12 : 16)) weight:UIFontWeightBold];
        NSDictionary *attrs = @{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.whiteColor};
        CGSize textSize = [text sizeWithAttributes:attrs];
        [text drawAtPoint:CGPointMake((size.width-textSize.width)/2, (size.height-textSize.height)/2) withAttributes:attrs];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

static NSString *STShortLabel(NSInteger timeout) {
    if (timeout == -1) return @"∞";
    if (timeout < 60) return [NSString stringWithFormat:@"%lds", (long)timeout];
    return [NSString stringWithFormat:@"%ldm", (long)(timeout / 60)];
}

static NSString *STLongLabel(NSInteger timeout) {
    for (NSUInteger i = 0; i < 6; i++) {
        if (kTimeouts[i] == timeout) return kTimeoutLabels[i];
    }
    return timeout == -1 ? @"永不" : [NSString stringWithFormat:@"%ld秒", (long)timeout];
}

@interface CCUIToggleModule (STRefresh)
- (void)reconfigureView;
@end

@class STTimeoutModule;

@interface STTimeoutPickerController : UIViewController <CCUIContentModuleContentViewController>
@property (nonatomic, weak) STTimeoutModule *module;
- (void)refreshPicker;
@end

@interface STTimeoutModule : CCUIToggleModule
@property (nonatomic, strong) STTimeoutPickerController *picker;
- (void)chooseTimeout:(NSInteger)timeout;
@end

@implementation STTimeoutPickerController {
    UILabel *_currentLabel;
    NSMutableArray<UIButton *> *_optionButtons;
}

- (CGFloat)preferredExpandedContentHeight { return 218.0; }
- (CGFloat)preferredExpandedContentWidth { return 340.0; }
- (BOOL)providesOwnPlatter { return NO; }
- (BOOL)shouldBeginTransitionToExpandedContentModule { return YES; }
- (BOOL)shouldFinishTransitionToExpandedContentModule { return YES; }
- (BOOL)canDismissPresentedContent { return YES; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    _optionButtons = [NSMutableArray array];

    UILabel *title = [UILabel new];
    title.text = @"亮屏时间";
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
    if (button.tag < 0 || button.tag >= 9) return;
    [self.module chooseTimeout:kTimeouts[button.tag]];
    [self refreshPicker];
}

- (void)refreshPicker {
    if (!self.isViewLoaded) return;
    NSInteger current = STCurrentTimeout();
    NSString *description = current == -1 ? @"永不自动锁定" : [NSString stringWithFormat:@"当前：%@", STLongLabel(current)];
    _currentLabel.text = description;
    for (NSUInteger i = 0; i < _optionButtons.count; i++) {
        UIButton *button = _optionButtons[i];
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

- (BOOL)isSelected { return STCurrentTimeout() == -1; }

- (void)setSelected:(BOOL)selected {
    BOOL currentlyNever = [self isSelected];
    if (selected != currentlyNever) {
        if (selected) {
            STRememberCurrentFinite();
            STApplyTimeout(-1, @(-1), YES);
        } else {
            STRestoreLastFinite();
        }
    }
    [self refreshState];
    [self reconfigureView];
    [_picker refreshPicker];
}

- (void)chooseTimeout:(NSInteger)timeout {
    STSelectTimeout(timeout);
    [self refreshState];
    [self reconfigureView];
}

- (UIImage *)iconGlyph { return STTextGlyph(STShortLabel(STCurrentTimeout())); }
- (UIImage *)selectedIconGlyph { return STTextGlyph(@"∞"); }
- (UIColor *)selectedColor { return UIColor.systemBlueColor; }

@end
