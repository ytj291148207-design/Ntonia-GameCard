#import "PerfectGrabberSettingsController.h"
#import <Preferences/PSSpecifier.h>
#import <math.h>
#import <spawn.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/runtime.h>
#import "PGSliderCell.h"
#import "PGSpecifierKeys.h"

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
@end

/// 设置页崩溃自诊断：把异常原因写到 /var/mobile/Media，装不上/闪退时可以直接发日志定位。
static void PGAppendSettingsLog(NSString *text) {
    if (!text.length) return;
    static NSString *const path = @"/var/mobile/Media/PerfectGrabber-settings.log";
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], text];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) {
        [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        return;
    }
    @try {
        [handle seekToEndOfFile];
        [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [handle closeFile];
    } @catch (__unused NSException *exception) { }
}

static void PGHandleSettingsException(NSException *exception) {
    PGAppendSettingsLog([NSString stringWithFormat:@"异常 %@：%@\n调用栈：%@",
                         exception.name, exception.reason,
                         [exception.callStackSymbols componentsJoinedByString:@"\n"]]);
}

static const void *PGGroupBoldKey = &PGGroupBoldKey;

@implementation PerfectGrabberSettingsController {
    NSMutableArray *_pgCachedSpecifiers;
}

+ (void)load {
    NSSetUncaughtExceptionHandler(&PGHandleSettingsException);
}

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
    [specifier setProperty:key forKey:PGPSKeyNameKey];
    [specifier setProperty:PGDomain forKey:PGPSDefaultsKey];
    [specifier setProperty:defaultValue forKey:PGPSDefaultValueKey];
    [specifier setProperty:(__bridge NSString *)PGChanged forKey:PGPSValueChangedNotificationKey];
    return specifier;
}

- (PSSpecifier *)buttonNamed:(NSString *)name action:(SEL)action {
    PSSpecifier *specifier = [PSSpecifier preferenceSpecifierNamed:name target:self set:NULL get:NULL
                                                            detail:Nil cell:PSButtonCell edit:Nil];
    specifier.buttonAction = action;
    return specifier;
}

/// 标准扩展点：PSListController 首次取 specifiers 时会调用这里，并把返回值
/// 缓存进它自己的 ivar。之前直接重写 specifiers getter 是错的——父类内部
/// （tableView 数据源等）走的是 ivar，不经过 getter，所以列表是空的（设置页空白）。
- (NSMutableArray *)loadSpecifiersFromPlistName:(NSString *)name target:(PSListController *)target {
    return [self pgBuildSpecifiers];
}

- (NSMutableArray *)specifiers {
    // 三层保障之一：直接重写 getter（历史上这条最可靠），但**通过父类的
    // setSpecifiers: 回写**，不自己碰 _specifiers ivar 符号——那个符号在
    // 某些系统的 Preferences 里找不到，dyld 会在加载 bundle 时直接崩。
    if (_pgCachedSpecifiers) return _pgCachedSpecifiers;
    _pgCachedSpecifiers = [self pgBuildSpecifiers];
    @try { [super setSpecifiers:_pgCachedSpecifiers]; } @catch (__unused NSException *exception) { }
    return _pgCachedSpecifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // 兜底：某些系统上 plist 名对不上时父类不会走上面的加载方法，这里再塞一次。
    NSUInteger count = [self specifiers].count;
    if (count == 0) {
        [self setSpecifiers:[self pgBuildSpecifiers]];
        [self reloadSpecifiers];
        count = [self specifiers].count;
    }
    PGAppendSettingsLog([NSString stringWithFormat:@"viewDidLoad：specifier 数量 %lu", (unsigned long)count]);
}

- (NSMutableArray *)pgBuildSpecifiers {
    if (_pgCachedSpecifiers) return _pgCachedSpecifiers;
    NSMutableArray *items = [NSMutableArray array];

    PSSpecifier *main = [self boldGroupNamed:@"Ntonia-游戏卡片"];
    [main setProperty:@"下拉呼出。下拉卡片展开播放控制，上滑回收卡片，长按在媒体卡与控制卡（亮度/音量）之间切换。"
               forKey:PGPSFooterTextGroupKey];
    [items addObject:main];
    [items addObject:[self preferenceNamed:@"启动插件" key:@"EnabledPerfectGrabber" defaultValue:@NO cell:PSSwitchCell]];

    NSArray<NSDictionary *> *sliderOptions = @[
        @{@"title":@"卡片宽度", @"key":@"CardWidth", @"value":@460.0, @"min":@240.0, @"max":@900.0},
        @{@"title":@"卡片高度", @"key":@"CardHeightScale", @"value":@1.0, @"min":@0.2, @"max":@2.0},
        @{@"title":@"文字大小", @"key":@"FontSize", @"value":@15.0, @"min":@9.0, @"max":@50.0},
        @{@"title":@"文字粗细", @"key":@"FontWeight", @"value":@0.6, @"min":@0.0, @"max":@1.0},
        @{@"title":@"透明度", @"key":@"CardOpacity", @"value":@0.32, @"min":@0.05, @"max":@1.0},
        @{@"title":@"模糊度", @"key":@"CardBlur", @"value":@0.82, @"min":@0.0, @"max":@1.0},
        @{@"title":@"卡片圆角", @"key":@"CardCornerRadius", @"value":@34.0, @"min":@0.0, @"max":@160.0}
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
    [items addObject:[self buttonNamed:[self progressColorButtonTitle] action:@selector(chooseProgressColor)]];
    [items addObject:[self buttonNamed:[self backgroundModeButtonTitle] action:@selector(cycleBackgroundMode)]];
    [items addObject:[self buttonNamed:[self edgeSnapButtonTitle] action:@selector(toggleEdgeSnap)]];

    [items addObject:[self boldGroupNamed:@"操作"]];
    [items addObject:[self buttonNamed:@"恢复默认设置" action:@selector(onResetSettings)]];
    [items addObject:[self buttonNamed:@"注销桌面" action:@selector(onRespring)]];
    PSSpecifier *footer = [PSSpecifier emptyGroupSpecifier];
    [footer setProperty:@"Ntonia-游戏卡片 · 顶部单卡播放器" forKey:PGPSFooterTextGroupKey];
    [items addObject:footer];
    _pgCachedSpecifiers = items;
    return _pgCachedSpecifiers;
}

- (PSSpecifier *)sliderSpecifierWithTitle:(NSString *)title key:(NSString *)key
                                 default:(id)value min:(id)minimum max:(id)maximum {
    // 标题只放在 group header 上，cell 内只画胶囊滑块（和卡片里的快速调节面板同一套外观）。
    (void)title;
    PSSpecifier *slider = [self preferenceNamed:@"" key:key defaultValue:value cell:PSSliderCell];
    [slider setProperty:minimum forKey:PGPSControlMinimumKey];
    [slider setProperty:maximum forKey:PGPSControlMaximumKey];
    [slider setProperty:@"PGSliderCell" forKey:PGPSCellClassKey];
    [slider setProperty:@66 forKey:PGPSTableCellHeightKey];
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
    _pgCachedSpecifiers = nil;
    [self setSpecifiers:nil];
    [self reloadSpecifiers];
}

/// 卡片质感：0 = 默认，1 = 毛玻璃，2 = 高斯模糊。
- (NSString *)backgroundModeButtonTitle {
    NSInteger mode = [PGReadValue(@"BackgroundMode", @1) integerValue];
    NSString *name = mode == 0 ? @"默认" : (mode == 1 ? @"毛玻璃" : @"高斯模糊");
    return [NSString stringWithFormat:@"卡片质感 · %@（点击切换）", name];
}

/// 卡片位置：贴边（按呼出位置贴左/贴右屏幕边缘）或居中显示。
- (NSString *)edgeSnapButtonTitle {
    BOOL snap = [PGReadValue(@"EdgeSnapV2", @NO) boolValue];
    return [NSString stringWithFormat:@"卡片位置 · %@（点击切换）", snap ? @"贴边显示" : @"居中显示"];
}

- (NSString *)progressColorButtonTitle {
    NSString *hex = PGReadValue(@"ProgressColor", @"#0D6BF2");
    if (![hex isKindOfClass:NSString.class] || hex.length == 0) hex = @"#0D6BF2";
    hex = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (hex.length == 8) hex = [hex substringFromIndex:2];
    return [NSString stringWithFormat:@"进度条颜色 · #%@（点击选择）", hex.uppercaseString];
}

- (void)toggleEdgeSnap {
    BOOL snap = [PGReadValue(@"EdgeSnapV2", @NO) boolValue];
    PGWriteValue(@"EdgeSnapV2", @(!snap));
    _pgCachedSpecifiers = nil;
    [self setSpecifiers:nil];
    [self reloadSpecifiers];
}

- (void)cycleBackgroundMode {
    NSInteger mode = [PGReadValue(@"BackgroundMode", @1) integerValue];
    NSInteger next = (mode + 1) % 3;
    PGWriteValue(@"BackgroundMode", @(next));
    _pgCachedSpecifiers = nil;
    [self setSpecifiers:nil];
    [self reloadSpecifiers];
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:PGPSKeyNameKey];
    return PGReadValue(key, [specifier propertyForKey:PGPSDefaultValueKey]);
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    PGWriteValue([specifier propertyForKey:PGPSKeyNameKey], value);
}

- (BOOL)vibrationEnabled {
    return [PGReadValue(@"VibrationFeedback", @YES) boolValue];
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    // 不用 KVC 取 specifier（valueForKey: 有抛异常的可能），直接走 PSTableCell 的属性。
    PSSpecifier *cellSpecifier = nil;
    if ([cell isKindOfClass:PSTableCell.class]) cellSpecifier = ((PSTableCell *)cell).specifier;
    if (![cellSpecifier isKindOfClass:PSSpecifier.class]) return;

    // group 标题（粗大版）：把 cell 里的 UILabel 全部放大加粗，兼容 PSTableCell 的各种实现。
    if (objc_getAssociatedObject(cellSpecifier, PGGroupBoldKey) != nil) {
        UIFont *headerFont = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
        if (cell.textLabel) cell.textLabel.font = headerFont;
        NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:cell];
        while (pending.count) {
            UIView *view = pending.lastObject;
            [pending removeLastObject];
            if ([view isKindOfClass:UILabel.class]) ((UILabel *)view).font = headerFont;
            [pending addObjectsFromArray:view.subviews];
        }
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

- (void)chooseProgressColor {
    UIColor *fallback = [self colorForHex:@"#0D6BF2"
                                 fallback:[UIColor colorWithRed:0.05 green:0.42 blue:0.95 alpha:1.0]];
    [self showColorPickerForKey:@"ProgressColor" fallback:fallback];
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
    _pgCachedSpecifiers = nil;
    [self setSpecifiers:nil];
    [self reloadSpecifiers];
}

- (void)onResetSettings {
    NSArray *keys = @[@"EnabledPerfectGrabber", @"VibrationFeedback",
                      @"LyricsLookupEnabled", @"FontSize", @"FontWeight", @"TextColor", @"CardWidth", @"CardScale",
                      @"CardHeightScale",
                      @"CardBlur", @"CardOpacity", @"CardCornerRadius", @"CardBackgroundColor",
                      @"ProgressColor", @"CornerStyle", @"BackgroundMode", @"EdgeSnap", @"EdgeSnapV2"];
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
