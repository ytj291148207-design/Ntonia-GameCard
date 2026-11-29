#import "PerfectGrabberSettingsController.h"
#import <Preferences/PSSpecifier.h>
#import <math.h>
#import <spawn.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/runtime.h>

extern char **environ;

static NSString *const PGDomain = @"com.netskao.perfectgrabber";
static CFStringRef const PGChanged = CFSTR("com.netskao.perfectgrabber.settingschanged");
static id PGReadValue(NSString *key, id fallback) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        (__bridge CFStringRef)PGDomain);
    return CFBridgingRelease(value) ?: fallback;
}
static void PGPostChanged(void) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), PGChanged,
                                         NULL, NULL, YES);
}
static void PGWriteValue(NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFPropertyListRef)value,
                             (__bridge CFStringRef)PGDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)PGDomain);
    // 滑块打开 continuous 之后每秒会写几十次，通知合并到 100ms 一次，
    // 否则 SpringBoard 会跟着每秒重排几十次卡片，反而卡。
    static CFTimeInterval lastPost = 0.0;
    static BOOL postScheduled = NO;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - lastPost >= 0.10) { lastPost = now; PGPostChanged(); return; }
    if (postScheduled) return;
    postScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        postScheduled = NO;
        lastPost = CACurrentMediaTime();
        PGPostChanged();
    });
}

@interface PerfectGrabberSettingsController () <UIColorPickerViewControllerDelegate>
@property (nonatomic, copy) NSString *activeColorKey;
@property (nonatomic, strong) UISelectionFeedbackGenerator *sliderHaptics;
@end

static const void *PGGroupBoldKey = &PGGroupBoldKey;

@implementation PerfectGrabberSettingsController

/// group 标题打标记，willDisplayCell 时把标题字号加大加粗。
- (PSSpecifier *)boldGroupNamed:(NSString *)name {
    PSSpecifier *specifier = [PSSpecifier groupSpecifierWithName:name];
    objc_setAssociatedObject(specifier, PGGroupBoldKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return specifier;
}


- (PSSpecifier *)preferenceNamed:(NSString *)name key:(NSString *)key defaultValue:(id)defaultValue cell:(PSCellType)cell {
    PSSpecifier *specifier = [PSSpecifier preferenceSpecifierNamed:name
                                                            target:self
                                                               set:@selector(setPreferenceValue:specifier:)
                                                               get:@selector(readPreferenceValue:)
                                                            detail:Nil
                                                              cell:cell
                                                              edit:Nil];
    [specifier setProperty:key forKey:PSKeyNameKey];
    [specifier setProperty:PGDomain forKey:PSDefaultsKey];
    [specifier setProperty:defaultValue forKey:PSDefaultValueKey];
    [specifier setProperty:(__bridge NSString *)PGChanged forKey:PSValueChangedNotificationKey];
    return specifier;
}

- (PSSpecifier *)buttonNamed:(NSString *)name action:(SEL)action {
    PSSpecifier *specifier = [PSSpecifier preferenceSpecifierNamed:name target:self set:NULL get:NULL
                                                            detail:Nil cell:PSButtonCell edit:Nil];
    specifier.buttonAction = action;
    return specifier;
}

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    NSMutableArray *items = [NSMutableArray array];

    PSSpecifier *main = [self boldGroupNamed:@"Ntonia-游戏卡片"];
    [main setProperty:@"下拉呼出。下拉卡片展开播放控制，上滑回收卡片，长按在媒体卡与控制卡（亮度/音量）之间切换。"
               forKey:PSFooterTextGroupKey];
    [items addObject:main];
    [items addObject:[self preferenceNamed:@"启动插件" key:@"EnabledPerfectGrabber" defaultValue:@NO cell:PSSwitchCell]];

    NSArray<NSDictionary *> *sliderOptions = @[
        @{@"title":@"卡片宽度", @"key":@"CardWidth", @"value":@460.0, @"min":@240.0, @"max":@900.0},
        @{@"title":@"卡片高度", @"key":@"CardHeightScale", @"value":@1.0, @"min":@0.6, @"max":@2.2},
        @{@"title":@"文字大小", @"key":@"FontSize", @"value":@15.0, @"min":@9.0, @"max":@50.0},
        @{@"title":@"文字粗细", @"key":@"FontWeight", @"value":@0.6, @"min":@0.0, @"max":@1.0},
        @{@"title":@"透明度", @"key":@"CardOpacity", @"value":@0.32, @"min":@0.05, @"max":@1.0},
        @{@"title":@"模糊度", @"key":@"CardBlur", @"value":@0.82, @"min":@0.0, @"max":@1.0},
        @{@"title":@"卡片圆角", @"key":@"CardCornerRadius", @"value":@34.0, @"min":@0.0, @"max":@80.0}
    ];
    for (NSDictionary *option in sliderOptions) {
        // 标题用 group header，稳定显示在每个滑块左上角（PSSliderCell 自带 label 在部分系统上不渲染）。
        [items addObject:[self boldGroupNamed:option[@"title"]]];
        [items addObject:[self sliderSpecifierWithTitle:option[@"title"]
                                                    key:option[@"key"]
                                                default:option[@"value"]
                                                    min:option[@"min"]
                                                    max:option[@"max"]]];
    }
    [items addObject:[self buttonNamed:[self cornerStyleButtonTitle] action:@selector(cycleCornerStyle)]];
    [items addObject:[self buttonNamed:[self backgroundButtonTitle] action:@selector(chooseBackgroundColor)]];
    [items addObject:[self buttonNamed:[self backgroundModeButtonTitle] action:@selector(cycleBackgroundMode)]];

    [items addObject:[self boldGroupNamed:@"操作"]];
    [items addObject:[self buttonNamed:@"恢复默认设置" action:@selector(onResetSettings)]];
    [items addObject:[self buttonNamed:@"注销桌面" action:@selector(onRespring)]];
    PSSpecifier *footer = [PSSpecifier emptyGroupSpecifier];
    [footer setProperty:@"Ntonia-游戏卡片 · 顶部单卡播放器" forKey:PSFooterTextGroupKey];
    [items addObject:footer];
    _specifiers = items;
    return _specifiers;
}

- (PSSpecifier *)sliderSpecifierWithTitle:(NSString *)title key:(NSString *)key
                                 default:(id)value min:(id)minimum max:(id)maximum {
    // 标题只放在 group header 上，避免部分系统在 cell 里再绘一遍造成重复。
    (void)title;
    PSSpecifier *slider = [self preferenceNamed:@"" key:key defaultValue:value cell:PSSliderCell];
    [slider setProperty:minimum forKey:PSControlMinimumKey];
    [slider setProperty:maximum forKey:PSControlMaximumKey];
    return slider;
}

- (NSString *)backgroundButtonTitle {
    NSString *hex = PGReadValue(@"CardBackgroundColor", @"#0A1420");
    if (![hex isKindOfClass:NSString.class] || hex.length == 0) hex = @"#0A1420";
    hex = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (hex.length == 8) hex = [hex substringFromIndex:2];   // 去掉 alpha，只显示 RRGGBB
    return [NSString stringWithFormat:@"卡片背景颜色 · #%@（点击选择）", hex.uppercaseString];
}

/// 圆角模式：0 = 全圆角（半径取半高），1 = 小圆角。
- (NSString *)cornerStyleButtonTitle {
    NSInteger style = [PGReadValue(@"CornerStyle", @0) integerValue];
    return [NSString stringWithFormat:@"圆角模式 · %@（点击切换）", style == 1 ? @"小圆角" : @"全圆角"];
}

- (void)cycleCornerStyle {
    NSInteger style = [PGReadValue(@"CornerStyle", @0) integerValue];
    PGWriteValue(@"CornerStyle", @(style == 1 ? 0 : 1));
    _specifiers = nil;
    [self reloadSpecifiers];
}

/// 卡片质感：0 = 默认，1 = 毛玻璃，2 = 高斯模糊。
- (NSString *)backgroundModeButtonTitle {
    NSInteger mode = [PGReadValue(@"BackgroundMode", @1) integerValue];
    NSString *name = mode == 0 ? @"默认" : (mode == 1 ? @"毛玻璃" : @"高斯模糊");
    return [NSString stringWithFormat:@"卡片质感 · %@（点击切换）", name];
}

- (void)cycleBackgroundMode {
    NSInteger mode = [PGReadValue(@"BackgroundMode", @1) integerValue];
    NSInteger next = (mode + 1) % 3;
    PGWriteValue(@"BackgroundMode", @(next));
    _specifiers = nil;
    [self reloadSpecifiers];
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:PSKeyNameKey];
    return PGReadValue(key, [specifier propertyForKey:PSDefaultValueKey]);
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    PGWriteValue([specifier propertyForKey:PSKeyNameKey], value);
}

// PSSliderCell 默认只在松手时提交，拖动过程不发 valueChanged —— 这就是"松手才震"的根因。
// 这里把 slider 设成 continuous，并且按"格"触发 selection 触感：每跨一格响一次，
// 手感是逐格步进，而不是按时间节流（时间节流在慢速拖动时会漏格）。
static const void *PGSliderDetentsKey = &PGSliderDetentsKey;
static const void *PGSliderLastStepKey = &PGSliderLastStepKey;
static const void *PGSliderSpecifierKey = &PGSliderSpecifierKey;
static const NSInteger PGSliderValueLabelTag = 0x9E31;

/// 滑块右上角数值：宽度/字号/圆角用 pt，其余用百分比。
- (NSString *)valueTextForSlider:(UISlider *)slider {
    PSSpecifier *specifier = objc_getAssociatedObject(slider, PGSliderSpecifierKey);
    NSString *key = [specifier propertyForKey:PSKeyNameKey];
    CGFloat value = slider.value;
    if ([key isEqualToString:@"CardWidth"] || [key isEqualToString:@"FontSize"] || [key isEqualToString:@"CardCornerRadius"]) {
        return [NSString stringWithFormat:@"%.0f pt", value];
    }
    // 卡片高度是 0.6–2.2 的倍率，按百分比显示（60%–220%）。
    return [NSString stringWithFormat:@"%.0f%%", value * 100.0];
}

- (void)updateValueLabelForSlider:(UISlider *)slider {
    UIView *container = slider.superview;
    UILabel *label = nil;
    for (NSInteger depth = 0; depth < 3 && container && !label; depth++) {
        label = (UILabel *)[container viewWithTag:PGSliderValueLabelTag];
        container = container.superview;
    }
    if (label) label.text = [self valueTextForSlider:slider];
}

- (UISelectionFeedbackGenerator *)sliderHaptics {
    if (!_sliderHaptics) _sliderHaptics = [UISelectionFeedbackGenerator new];
    return _sliderHaptics;
}

- (BOOL)vibrationEnabled {
    return [PGReadValue(@"VibrationFeedback", @YES) boolValue];
}

- (void)settingsSliderBegan:(UISlider *)slider {
    objc_setAssociatedObject(slider, PGSliderLastStepKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self.sliderHaptics prepare];
}

- (void)settingsSliderChanged:(UISlider *)slider {
    [self updateValueLabelForSlider:slider];
    if (![self vibrationEnabled]) return;
    NSInteger detents = [objc_getAssociatedObject(slider, PGSliderDetentsKey) integerValue];
    if (detents < 2) detents = 30;
    CGFloat span = slider.maximumValue - slider.minimumValue;
    if (span <= 0.0) return;
    NSInteger step = (NSInteger)floor((slider.value - slider.minimumValue) / span * (CGFloat)detents);
    NSNumber *last = objc_getAssociatedObject(slider, PGSliderLastStepKey);
    if (last && last.integerValue == step) return;
    objc_setAssociatedObject(slider, PGSliderLastStepKey, @(step), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self.sliderHaptics selectionChanged];
    [self.sliderHaptics prepare];
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    id cellSpecifier = nil;
    @try { cellSpecifier = [cell valueForKey:@"specifier"]; } @catch (__unused NSException *e) { cellSpecifier = nil; }

    // group 标题（粗大版）：把 cell 里的 UILabel 全部放大加粗，兼容 PSTableCell 的各种实现。
    if ([cellSpecifier isKindOfClass:PSSpecifier.class] &&
        objc_getAssociatedObject(cellSpecifier, PGGroupBoldKey) != nil) {
        UIFont *headerFont = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
        if (cell.textLabel) cell.textLabel.font = headerFont;
        NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:cell];
        while (pending.count) {
            UIView *view = pending.lastObject;
            [pending removeLastObject];
            if ([view isKindOfClass:UILabel.class]) ((UILabel *)view).font = headerFont;
            [pending addObjectsFromArray:view.subviews];
        }
        return;
    }

    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:cell];
    while (pending.count) {
        UIView *view = pending.lastObject;
        [pending removeLastObject];
        if ([view isKindOfClass:UISlider.class]) {
            UISlider *slider = (UISlider *)view;
            // 关键：continuous = YES，拖动过程中才发 valueChanged。
            slider.continuous = YES;
            NSInteger detents = 30;
            if ([cellSpecifier isKindOfClass:PSSpecifier.class]) {
                CGFloat minimum = [[cellSpecifier propertyForKey:PSControlMinimumKey] doubleValue];
                CGFloat maximum = [[cellSpecifier propertyForKey:PSControlMaximumKey] doubleValue];
                if (maximum > minimum) detents = 40;
                objc_setAssociatedObject(slider, PGSliderSpecifierKey, cellSpecifier, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            objc_setAssociatedObject(slider, PGSliderDetentsKey, @(detents), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

            CGFloat containerWidth = CGRectGetWidth(cell.contentView.bounds);
            if (containerWidth <= 1.0) containerWidth = CGRectGetWidth(cell.bounds);
            CGFloat containerHeight = CGRectGetHeight(cell.contentView.bounds);
            if (containerHeight <= 1.0) containerHeight = CGRectGetHeight(cell.bounds);
            CGFloat centerY = containerHeight * 0.5;
            CGFloat labelWidth = 78.0;

            // 数值标签贴最右侧、垂直居中；滑块相应缩短，两者彻底错开不再重合。
            UILabel *valueLabel = (UILabel *)[cell.contentView viewWithTag:PGSliderValueLabelTag];
            if (!valueLabel) {
                valueLabel = [UILabel new];
                valueLabel.tag = PGSliderValueLabelTag;
                valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
                valueLabel.textAlignment = NSTextAlignmentRight;
                if (@available(iOS 13.0, *)) valueLabel.textColor = UIColor.secondaryLabelColor;
                else valueLabel.textColor = [UIColor grayColor];
                valueLabel.backgroundColor = UIColor.clearColor;
                [cell.contentView addSubview:valueLabel];
            }
            valueLabel.frame = CGRectMake(MAX(0.0, containerWidth - labelWidth - 6.0), centerY - 11.0, labelWidth, 22.0);
            valueLabel.text = [self valueTextForSlider:slider];

            CGRect sliderFrame = slider.frame;
            CGFloat sliderX = CGRectGetMinX(sliderFrame);
            sliderFrame.size.width = MAX(80.0, containerWidth - sliderX - labelWidth - 22.0);
            slider.frame = sliderFrame;

            [slider removeTarget:self action:@selector(settingsSliderChanged:) forControlEvents:UIControlEventValueChanged];
            [slider addTarget:self action:@selector(settingsSliderChanged:) forControlEvents:UIControlEventValueChanged];
            [slider removeTarget:self action:@selector(settingsSliderBegan:) forControlEvents:UIControlEventTouchDown];
            [slider addTarget:self action:@selector(settingsSliderBegan:) forControlEvents:UIControlEventTouchDown];
            continue;
        }
        [pending addObjectsFromArray:view.subviews];
    }
}

- (UIColor *)colorForHex:(NSString *)hex fallback:(UIColor *)fallback {
    NSString *clean = [[hex ?: @"" stringByReplacingOccurrencesOfString:@"#" withString:@""] uppercaseString];
    if (clean.length != 6 && clean.length != 8) return fallback;
    unsigned long long rgba = 0;
    NSScanner *scanner = [NSScanner scannerWithString:clean];
    if (![scanner scanHexLongLong:&rgba] || !scanner.isAtEnd) return fallback;
    CGFloat alpha = clean.length == 8 ? ((rgba >> 24) & 0xff) / 255.0 : 1.0;
    return [UIColor colorWithRed:((rgba >> 16) & 0xff) / 255.0
                           green:((rgba >> 8) & 0xff) / 255.0
                            blue:(rgba & 0xff) / 255.0 alpha:alpha];
}

- (NSString *)hexForColor:(UIColor *)color {
    CGFloat red = 0, green = 0, blue = 0, alpha = 0;
    if (![color getRed:&red green:&green blue:&blue alpha:&alpha]) return @"#FFFFFF";
    return [NSString stringWithFormat:@"#%02lX%02lX%02lX%02lX",
            lround(alpha * 255.0), lround(red * 255.0), lround(green * 255.0), lround(blue * 255.0)];
}

- (void)showColorPickerForKey:(NSString *)key fallback:(UIColor *)fallback {
    self.activeColorKey = key;
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        (__bridge CFStringRef)PGDomain);
    NSString *stored = CFBridgingRelease(value);
    UIColorPickerViewController *picker = [UIColorPickerViewController new];
    picker.delegate = self;
    picker.supportsAlpha = NO;
    picker.selectedColor = [self colorForHex:stored fallback:fallback];
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)chooseBackgroundColor {
    UIColor *fallback = [self colorForHex:@"#0A1420"
                                 fallback:[UIColor colorWithRed:0.039 green:0.078 blue:0.125 alpha:1.0]];
    [self showColorPickerForKey:@"CardBackgroundColor" fallback:fallback];
}

- (void)storeSelectedColor:(UIColor *)color {
    if (!self.activeColorKey.length) return;
    CFPreferencesSetAppValue((__bridge CFStringRef)self.activeColorKey,
                             (__bridge CFPropertyListRef)[self hexForColor:color],
                             (__bridge CFStringRef)PGDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)PGDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), PGChanged,
                                         NULL, NULL, YES);
}

- (void)colorPickerViewController:(UIColorPickerViewController *)viewController
                   didSelectColor:(UIColor *)color
                     continuously:(BOOL)continuously {
    [self storeSelectedColor:color];
}

- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)viewController {
    [self storeSelectedColor:viewController.selectedColor];
}

- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)viewController {
    [self storeSelectedColor:viewController.selectedColor];
    self.activeColorKey = nil;
    _specifiers = nil;
    [self reloadSpecifiers];
}

- (void)onResetSettings {
    NSArray *keys = @[@"EnabledPerfectGrabber", @"VibrationFeedback",
                      @"LyricsLookupEnabled", @"FontSize", @"FontWeight", @"TextColor", @"CardWidth", @"CardScale",
                      @"CardHeightScale",
                      @"CardBlur", @"CardOpacity", @"CardCornerRadius", @"CardBackgroundColor",
                      @"CornerStyle", @"BackgroundMode"];
    for (NSString *key in keys) {
        CFPreferencesSetAppValue((__bridge CFStringRef)key, NULL, (__bridge CFStringRef)PGDomain);
    }
    CFPreferencesAppSynchronize((__bridge CFStringRef)PGDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), PGChanged,
                                         NULL, NULL, YES);
    [self reloadSpecifiers];
}

- (NSString *)jailbreakRoot {
    NSString *executable = [NSBundle bundleForClass:self.class].executablePath;
    NSRange marker = [executable rangeOfString:@"/Library/PreferenceBundles/"];
    return marker.location == NSNotFound ? @"" : [executable substringToIndex:marker.location];
}

- (void)onRespring {
    NSString *root = [self jailbreakRoot];
    NSArray<NSString *> *candidates = @[
        [root stringByAppendingPathComponent:@"usr/bin/sbreload"],
        [root stringByAppendingPathComponent:@"usr/bin/killall"],
        @"/usr/bin/sbreload", @"/usr/bin/killall"
    ];
    for (NSString *path in candidates) {
        if (access(path.fileSystemRepresentation, X_OK) != 0) continue;
        pid_t pid = 0;
        BOOL killall = [path.lastPathComponent isEqualToString:@"killall"];
        char *const sbreloadArgs[] = {(char *)path.fileSystemRepresentation, NULL};
        char *const killallArgs[] = {(char *)path.fileSystemRepresentation, "-9", "SpringBoard", NULL};
        posix_spawn(&pid, path.fileSystemRepresentation, NULL, NULL,
                    killall ? killallArgs : sbreloadArgs, environ);
        return;
    }
}

@end
