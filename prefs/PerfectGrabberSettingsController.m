#import "PerfectGrabberSettingsController.h"
#import <Preferences/PSSpecifier.h>
#import <math.h>
#import <spawn.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import "PGSliderCell.h"
#import "PGSliderBar.h"
#import "PGSpecifierKeys.h"

extern char **environ;

static NSString *const PGDomain = @"com.netskao.perfectgrabber";
static CFStringRef const PGChanged = CFSTR("com.netskao.perfectgrabber.settingschanged");
static BOOL PGSliderUsesPercentUnits(NSString *key) {
    return [@[@"CardHeightScale", @"FontWeight", @"CardOpacity", @"CardBlur"] containsObject:key];
}
static const void *PGSliderSpecifierKey = &PGSliderSpecifierKey;
static const void *PGSliderLastStepKey = &PGSliderLastStepKey;
static const void *PGSliderConfiguredKey = &PGSliderConfiguredKey;
static const void *PGSliderValueLabelKey = &PGSliderValueLabelKey;
static const void *PGSliderCellKey = &PGSliderCellKey;
static const void *PGSliderThemedKey = &PGSliderThemedKey;
static const void *PGSliderStepKey = &PGSliderStepKey;
/// PSButtonCell 右侧的当前值（圆角模式/颜色/质感），存成 specifier 属性，cell 复用时随时可取。
static NSString *const PGButtonValueProp = @"pgDisplayValue";

#pragma mark - 深浅色自适应主题

/// 同一个颜色 getter 按当前外观返回深浅两套值：系统切换深/浅色时会自动重绘，
/// 不需要监听通知手动刷一遍。iOS 12 及以下只返回深色那套。
static UIColor *PGAdaptiveColor(UIColor *darkColor, UIColor *lightColor) {
    if (@available(iOS 13.0, *)) {
        return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            return traits.userInterfaceStyle == UIUserInterfaceStyleLight ? lightColor : darkColor;
        }];
    }
    return darkColor;
}

static UIColor *PGNeonBackground(void) {
    // 深色沿用原来的 #080B10；浅色用极浅的灰白，和白色 cell 卡片拉开层次。
    return PGAdaptiveColor([UIColor colorWithRed:0.031f green:0.043f blue:0.063f alpha:1.0f],
                           [UIColor colorWithRed:0.953f green:0.961f blue:0.976f alpha:1.0f]);  // #F3F5F9
}
static UIColor *PGNeonTitle(void) {
    return PGAdaptiveColor([UIColor colorWithRed:0.863f green:0.894f blue:0.941f alpha:1.0f],
                           [UIColor colorWithRed:0.067f green:0.075f blue:0.094f alpha:1.0f]);  // #111318
}
static UIColor *PGNeonAccent(void) {
    return PGAdaptiveColor([UIColor colorWithRed:0.310f green:0.659f blue:1.000f alpha:1.0f],
                           [UIColor colorWithRed:0.020f green:0.396f blue:0.949f alpha:1.0f]);  // #0565F2
}
static UIColor *PGNeonSection(void) {
    return PGAdaptiveColor([UIColor colorWithRed:0.224f green:0.839f blue:1.000f alpha:1.0f],
                           [UIColor colorWithRed:0.043f green:0.475f blue:0.678f alpha:1.0f]);  // #0B79AD
}
static UIColor *PGNeonFaint(void) {
    return PGAdaptiveColor([UIColor colorWithRed:0.424f green:0.486f blue:0.569f alpha:1.0f],
                           [UIColor colorWithRed:0.478f green:0.522f blue:0.596f alpha:1.0f]);  // #7A8598
}
static UIColor *PGNeonTrackBlue(void) {
    return PGAdaptiveColor([UIColor colorWithRed:0.043f green:0.357f blue:1.000f alpha:1.0f],
                           [UIColor colorWithRed:0.039f green:0.373f blue:0.949f alpha:1.0f]);
}
static UIColor *PGNeonTrackCyan(void) {
    return PGAdaptiveColor([UIColor colorWithRed:0.125f green:0.839f blue:0.910f alpha:1.0f],
                           [UIColor colorWithRed:0.059f green:0.706f blue:0.788f alpha:1.0f]);
}

static const CGFloat PGNeonTrackHeight = 12.0;

/// 自绘轨道。为什么不用 UISlider 的轨道图：系统会把 min track 图**平铺**，
/// 一条轨道上会重复出现两三段渐变，接缝处像被切了一刀（真机截图里就是
/// 「一半浅青、突然变成深蓝」的台阶）；而且 cell 里给滑块加过纵向 transform，
/// 图片轨道会跟着被压扁，加粗也看不出来。
/// 自己画就没有这些副作用：宽度按把手位置实时算，渐变铺满整段，粗细也是真的。
@interface PGNeonTrackView : UIView
@property (nonatomic, weak) UISlider *slider;
@end

@implementation PGNeonTrackView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.userInteractionEnabled = NO;
        self.contentMode = UIViewContentModeRedraw;
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    UISlider *slider = self.slider;
    if (!slider) return;
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (width < 8.0 || height < 8.0) return;

    // 轨道两端严格对齐"把手圆心能走到的位置"，而不是 UISlider 的 trackRect：
    // 真机上 trackRect 常常就是整个 bounds（没有给把手留半径），把手圆心到两头还差
    // 半个把手，于是拉满时填充停在把手圆心、右边永远留一截没填的灰轨——这就是
    // 「滑块拉满了胶囊却没填充完」。按把手上下限画轨道后，填充末端 = 把手圆心 =
    // 轨道末端，拉满即填满，中间任何位置填充也和把手严丝合缝。
    CGRect sliderTrack = [slider trackRectForBounds:slider.bounds];
    CGRect trackHere = [self convertRect:sliderTrack fromView:slider];
    CGFloat trackMidY = CGRectGetMidY(trackHere);
    CGFloat trackHeight = MAX(6.0, MIN(PGNeonTrackHeight, CGRectGetHeight(trackHere) - 6.0));

    CGRect thumbMin = [slider thumbRectForBounds:slider.bounds
                                       trackRect:sliderTrack
                                           value:slider.minimumValue];
    CGRect thumbMax = [slider thumbRectForBounds:slider.bounds
                                       trackRect:sliderTrack
                                           value:slider.maximumValue];
    CGFloat railLeft = CGRectGetMidX([self convertRect:thumbMin fromView:slider]);
    CGFloat railRight = CGRectGetMidX([self convertRect:thumbMax fromView:slider]);
    if (!isfinite(railLeft) || !isfinite(railRight) || railRight - railLeft < trackHeight * 2.0) {
        railLeft = CGRectGetMinX(trackHere);
        railRight = CGRectGetMaxX(trackHere);
    }
    CGRect track = CGRectMake(railLeft, trackMidY - trackHeight * 0.5,
                              railRight - railLeft, trackHeight);
    CGFloat radius = trackHeight * 0.5;
    UIBezierPath *channel = [UIBezierPath bezierPathWithRoundedRect:track cornerRadius:radius];

    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();

    // 1) 未播放段：白 13% 底 + 纵向玻璃渐变 + 0.5pt 淡边。
    //    之前是 5.5% 白，卡片背景被设成 #000000 时这条轨道在纯黑上等于隐形，
    //    整根滑块看着像"断成两截"——这就是"怪怪的"的主因。
    CGContextSaveGState(ctx);
    [[UIColor colorWithWhite:1.0 alpha:0.13] setFill];
    [channel fill];
    CGContextRestoreGState(ctx);

    CGContextSaveGState(ctx);
    [channel addClip];
    NSArray *glass = @[(id)[UIColor colorWithWhite:1.0 alpha:0.18].CGColor,
                       (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                       (id)[UIColor colorWithWhite:0.0 alpha:0.12].CGColor];
    CGFloat glassLocs[3] = {0.0, 0.46, 1.0};
    CGGradientRef glassGradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)glass, glassLocs);
    CGContextDrawLinearGradient(ctx, glassGradient,
                                CGPointMake(0.0, CGRectGetMinY(track)),
                                CGPointMake(0.0, CGRectGetMaxY(track)), 0);
    CGGradientRelease(glassGradient);
    CGContextRestoreGState(ctx);

    [[UIColor colorWithWhite:1.0 alpha:0.20] setStroke];
    channel.lineWidth = 0.5;
    [channel stroke];

    // 2) 已播放段：渐变一次铺满，末端严格停在把手的真实圆心上。
    //    UISlider 的 thumb 圆心受 trackRect 内缩影响，自己按 (width - 26) 比例算会偏，
    //    真机上就表现为"蓝色填充越过把手还多出一截"。
    CGRect trackRect = [slider trackRectForBounds:slider.bounds];
    CGRect thumbRect = [slider thumbRectForBounds:slider.bounds trackRect:trackRect value:slider.value];
    CGRect thumbHere = [self convertRect:thumbRect fromView:slider];
    CGFloat endX = MAX(CGRectGetMinX(track), MIN(CGRectGetMaxX(track), CGRectGetMidX(thumbHere)));
    if (endX - CGRectGetMinX(track) > trackHeight * 0.5) {
        CGRect fillRect = CGRectMake(CGRectGetMinX(track), CGRectGetMinY(track),
                                     endX - CGRectGetMinX(track), trackHeight);
        UIBezierPath *fillPath = [UIBezierPath bezierPathWithRoundedRect:fillRect cornerRadius:radius];

        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeZero, 4.0,
                                    [PGNeonTrackCyan() colorWithAlphaComponent:0.38f].CGColor);
        [PGNeonTrackBlue() setFill];
        [fillPath fill];
        CGContextRestoreGState(ctx);

        CGContextSaveGState(ctx);
        [fillPath addClip];
        // 末端压到冰蓝（不再接近纯白，之前整条发白、像被闪光灯打过）。
        NSArray *hues = @[(id)[UIColor colorWithRed:0.043f green:0.275f blue:1.0f alpha:1.0f].CGColor,
                          (id)[UIColor colorWithRed:0.078f green:0.471f blue:1.0f alpha:1.0f].CGColor,
                          (id)[UIColor colorWithRed:0.133f green:0.776f blue:0.933f alpha:1.0f].CGColor,
                          (id)[UIColor colorWithRed:0.498f green:0.914f blue:1.0f alpha:1.0f].CGColor];
        CGFloat hueLocs[4] = {0.0, 0.52, 0.90, 1.0};
        CGGradientRef hueGradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)hues, hueLocs);
        CGContextDrawLinearGradient(ctx, hueGradient, CGPointMake(CGRectGetMinX(track), 0.0), CGPointMake(endX, 0.0), 0);
        CGGradientRelease(hueGradient);

        // 玻璃高光：上亮下暗，让填充段和未播放段看起来是同一根管子里的东西。
        NSArray *sheen = @[(id)[UIColor colorWithWhite:1.0 alpha:0.26].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                           (id)[UIColor colorWithWhite:0.0 alpha:0.16].CGColor];
        CGFloat sheenLocs[3] = {0.0, 0.50, 1.0};
        CGGradientRef sheenGradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)sheen, sheenLocs);
        CGContextDrawLinearGradient(ctx, sheenGradient,
                                    CGPointMake(0.0, CGRectGetMinY(track)),
                                    CGPointMake(0.0, CGRectGetMaxY(track)), 0);
        CGGradientRelease(sheenGradient);
        CGContextRestoreGState(ctx);

        // 内描边留在 clip 外面画，否则一半会被裁掉、显得毛糙。
        [[UIColor colorWithWhite:1.0 alpha:0.24] setStroke];
        fillPath.lineWidth = 0.7;
        [fillPath stroke];
    }
    CGColorSpaceRelease(space);
}

@end

#pragma mark - 顶部品牌区

/// 页头（图标 + 名称 + 版本/作者）。
/// 以前是在 pgHeaderView 里用 `self.view.bounds.width` 一次性算好 frame 再塞进
/// tableHeaderView：设置页第一次布局时 view 还是默认的 320pt 宽，等 table 把它撑到
/// 真机宽度后，子视图的 frame 不会跟着变，整块内容就整体偏左了（图标比标题还偏）。
/// 现在所有子视图都按自身 bounds 在 layoutSubviews 里重新居中，父视图宽度怎么变都对得上。
@interface PGHeaderView : UIView
@property (nonatomic, strong) CAGradientLayer *glowLayer;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@end

@implementation PGHeaderView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;

    _glowLayer = [CAGradientLayer layer];
    _glowLayer.type = kCAGradientLayerRadial;
    _glowLayer.colors = @[(id)[UIColor colorWithRed:0.04f green:0.47f blue:1.0f alpha:0.34f].CGColor,
                          (id)[UIColor colorWithRed:0.04f green:0.47f blue:1.0f alpha:0.0f].CGColor];
    _glowLayer.startPoint = CGPointMake(0.5, 0.5);
    _glowLayer.endPoint = CGPointMake(1.0, 1.0);
    [self.layer addSublayer:_glowLayer];

    _iconView = [UIImageView new];
    _iconView.layer.cornerRadius = 11.0;
    _iconView.layer.cornerCurve = kCACornerCurveContinuous;
    _iconView.layer.masksToBounds = YES;
    _iconView.contentMode = UIViewContentModeScaleAspectFill;
    [self addSubview:_iconView];

    _titleLabel = [UILabel new];
    _titleLabel.font = [UIFont systemFontOfSize:16.5 weight:UIFontWeightBold];
    _titleLabel.textColor = PGNeonTitle();
    _titleLabel.textAlignment = NSTextAlignmentCenter;
    _titleLabel.adjustsFontSizeToFitWidth = YES;
    _titleLabel.minimumScaleFactor = 0.8;
    [self addSubview:_titleLabel];

    _subtitleLabel = [UILabel new];
    _subtitleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    _subtitleLabel.textColor = PGNeonFaint();
    _subtitleLabel.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_subtitleLabel];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    if (width < 40.0) return;

    // 图标：水平中轴居中（对齐到整数像素，避免半像素发虚）。
    CGFloat iconSize = 46.0;
    CGFloat iconX = floor((width - iconSize) * 0.5);
    self.iconView.frame = CGRectMake(iconX, 12.0, iconSize, iconSize);
    // 文字：整行铺满再居中，父视图多宽都落在正中。
    self.titleLabel.frame = CGRectMake(0.0, 62.0, width, 22.0);
    self.subtitleLabel.frame = CGRectMake(0.0, 84.0, width, 16.0);

    self.glowLayer.frame = CGRectMake(-80.0, -140.0, width + 160.0, 320.0);
}

@end

/// 白色发光圆点把手（略微带冷色内渐变，和玻璃轨道配套）。
static UIImage *PGNeonThumbImage(void) {
    CGFloat size = 26.0;
    CGFloat diameter = 16.0;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    format.scale = 3.0;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size, size)
                                                                             format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef ctx = context.CGContext;
        CGRect dot = CGRectMake((size - diameter) * 0.5, (size - diameter) * 0.5, diameter, diameter);
        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeZero, 4.0,
                                    [PGNeonTrackCyan() colorWithAlphaComponent:0.75f].CGColor);
        [[UIColor whiteColor] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:dot] fill];
        CGContextRestoreGState(ctx);

        // 内层冷色渐变 + 细描边，避免大白点显得"贴纸"
        CGContextSaveGState(ctx);
        UIBezierPath *clip = [UIBezierPath bezierPathWithOvalInRect:dot];
        [clip addClip];
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        NSArray *colors = @[(id)[UIColor whiteColor].CGColor,
                            (id)[UIColor colorWithRed:0.86f green:0.95f blue:1.0f alpha:1.0f].CGColor];
        CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(ctx, gradient, CGPointMake(0.0, CGRectGetMinY(dot)),
                                    CGPointMake(0.0, CGRectGetMaxY(dot)), 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);
        CGContextRestoreGState(ctx);

        [[UIColor colorWithRed:0.47f green:0.86f blue:1.0f alpha:0.55f] setStroke];
        UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(dot, 0.4, 0.4)];
        ring.lineWidth = 0.8;
        [ring stroke];
    }];
}
static id PGReadValue(NSString *key, id fallback) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        (__bridge CFStringRef)PGDomain);
    return CFBridgingRelease(value) ?: fallback;
}

static id PGSliderReadValue(NSString *key, id fallback) {
    id value = PGReadValue(key, nil);
    // Specifier defaults/min/max are already expressed in the slider's integer UI units.
    if (!value) return fallback;
    if (PGSliderUsesPercentUnits(key) && [value respondsToSelector:@selector(doubleValue)]) {
        return @([value doubleValue] * 100.0);
    }
    return value;
}

static id PGSliderStoredValue(NSString *key, id value) {
    if (PGSliderUsesPercentUnits(key) && [value respondsToSelector:@selector(doubleValue)]) {
        return @([value doubleValue] / 100.0);
    }
    return value;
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

@interface PerfectGrabberSettingsController () <UIColorPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate>
@property (nonatomic, copy) NSString *activeColorKey;
/// 当前是否有自定义背景图（pgApplyTheme 时更新，willDisplayCell 里据此决定单元格是否半透明）。
@property (nonatomic, assign) BOOL pgBackgroundActive;
- (UISlider *)pgFindSliderInView:(UIView *)view;
- (UILabel *)pgFindNumericLabelInView:(UIView *)view excluding:(UILabel *)excluded;
- (void)pgUpdateSliderValueLabel:(UISlider *)slider;
- (void)pgConfigureSlider:(UISlider *)slider specifier:(PSSpecifier *)specifier;
- (void)pgSliderTouchDown:(UISlider *)slider;
- (void)pgSliderChanged:(UISlider *)slider;
- (void)pgDecorateSliderCell:(UITableViewCell *)cell specifier:(PSSpecifier *)specifier;
- (void)pgApplyTheme;
- (void)pgThemeSlider:(UISlider *)slider;
- (void)pgStyleSwitchesInView:(UIView *)view;
- (void)pgStyleGroupCell:(UITableViewCell *)cell;
- (void)pgDecorateButtonCell:(UITableViewCell *)cell value:(NSString *)value;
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
    BOOL _pgObservingForeground;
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

/// 界面结构全部放在 bundle 里的 Root.plist（标准 Preferences 格式），
/// 交给 PSListController 自己走原生加载路径：不重写 specifiers getter、
/// 不碰父类 ivar、不手动 setSpecifiers —— "符号找不到 / 数组被释放 /
/// 数据源为空"这几类导致空白的坑全部绕开。
- (void)viewDidLoad {
    [super viewDidLoad];
    // 1) 正常情况父类 viewDidLoad 已经读完 Root.plist。
    NSArray *loaded = [super specifiers];
    // 2) 某些系统上父类不会自动加载：这里显式走一次原生加载（仍然读 Root.plist，
    //    specifier 的 target / action / get / set 全部由 Preferences 自己配好）。
    if (loaded.count == 0) {
        NSMutableArray *fromPlist = [self loadSpecifiersFromPlistName:@"Root" target:self];
        if (fromPlist.count) {
            [self setSpecifiers:fromPlist];
            loaded = fromPlist;
            PGAppendSettingsLog(@"viewDidLoad 内显式加载 Root.plist 成功");
        }
    }
    // 3) 最后兜底：连 plist 都读不到时用代码构建，保证不是空白页。
    if (loaded.count == 0) {
        NSMutableArray *items = [self pgBuildSpecifiers];
        [self setSpecifiers:items];
        loaded = items;
        PGAppendSettingsLog(@"Root.plist 不可用，改用代码构建");
    }
    PGAppendSettingsLog([NSString stringWithFormat:@"viewDidLoad：specifier 数量 %lu",
                         (unsigned long)loaded.count]);
    // 从后台回前台时 viewWillAppear 不会再走一遍，部分系统会把表格内容丢掉，
    // 页面只剩页头、下面一片空白（退出重进才恢复）。这里补一个前台回调。
    if (!_pgObservingForeground) {
        _pgObservingForeground = YES;
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(pgApplicationDidBecomeActive:)
                                                   name:UIApplicationDidBecomeActiveNotification
                                                 object:nil];
    }
    [self pgWireButtonActions];
    [self pgRefreshDynamicTitles];
    [self pgApplyTheme];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    NSArray *loaded = [super specifiers];
    if (loaded.count == 0) {
        NSMutableArray *fromPlist = [self loadSpecifiersFromPlistName:@"Root" target:self];
        if (fromPlist.count) {
            [self setSpecifiers:fromPlist];
            PGAppendSettingsLog(@"viewWillAppear: Root.plist specifiers restored");
        } else {
            NSMutableArray *fallback = [self pgBuildSpecifiers];
            if (fallback.count) [self setSpecifiers:fallback];
        }
    }
    [self pgWireButtonActions];
    [self pgRefreshDynamicTitles];
    [self pgApplyTheme];
    dispatch_async(dispatch_get_main_queue(), ^{
        UITableView *table = self.table ?: self.tableView;
        if (self.view.window && table) [table reloadData];
    });
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

/// 后台回前台：系统不会重走 viewWillAppear，而 PSListController 的表格有时会
/// 只留下页头、设置行全白。这里按入场逻辑恢复一次数据 + 重绘，并把因内容高度
/// 变化而停在空白处的 contentOffset 拉回顶部。
- (void)pgApplicationDidBecomeActive:(NSNotification *)notification {
    (void)notification;
    if (!self.isViewLoaded || !self.view.window) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.isViewLoaded || !self.view.window) return;
        NSArray *loaded = [super specifiers];
        if (loaded.count == 0) {
            NSMutableArray *restored = [self loadSpecifiersFromPlistName:@"Root" target:self];
            if (restored.count == 0) restored = [self pgBuildSpecifiers];
            if (restored.count) [self setSpecifiers:restored];
        }
        // 标题、按钮 action、主题、页头宽度全部按入场时再对一遍。
        [self pgWireButtonActions];
        [self pgRefreshDynamicTitles];
        [self pgApplyTheme];
        UITableView *table = self.table ?: self.tableView;
        if (!table) return;
        [table reloadData];
        [table layoutIfNeeded];
        CGFloat minY = -table.contentInset.top;
        CGFloat maxY = MAX(minY, table.contentSize.height - CGRectGetHeight(table.bounds) + table.contentInset.bottom);
        CGFloat y = table.contentOffset.y;
        if (y < minY - 1.0 || y > maxY + 1.0) {
            [table setContentOffset:CGPointMake(0.0, minY) animated:NO];
        }
        PGAppendSettingsLog(@"回到前台：已恢复设置项并重绘");
    });
}

#pragma mark - 深色霓虹主题

/// 顶部品牌区：插件图标 + 名称 + 版本/作者，背后一团蓝色径向光。
/// 内容全部交给 PGHeaderView 自己在 layoutSubviews 里居中，这里只负责塞数据和图标。
- (UIView *)pgHeaderView {
    CGFloat width = MAX(320.0, CGRectGetWidth((self.table ?: self.tableView).bounds));
    if (width < 40.0) width = MAX(320.0, CGRectGetWidth(self.view.bounds));
    PGHeaderView *header = [[PGHeaderView alloc] initWithFrame:CGRectMake(0.0, 0.0, width, 108.0)];

    NSBundle *bundle = [NSBundle bundleForClass:self.class];
    // 页头用 46pt 的专用图；列表那套是 29pt（之前 46pt 的图被列表原尺寸显示，
    // 所以显示得比别的插件大一圈）。
    UIImage *icon = [UIImage imageNamed:@"NtoniaPGIconHeader" inBundle:bundle compatibleWithTraitCollection:nil];
    if (!icon) icon = [UIImage imageNamed:@"NtoniaPGIcon" inBundle:bundle compatibleWithTraitCollection:nil];
    header.iconView.image = icon;

    header.titleLabel.text = @"游戏便捷卡片";
    // 版本号从 bundle 的 Info.plist 读，改版本只改一处，不会再出现页头写着 113、
    // 实际装的是 114 的情况。
    NSString *version = [bundle objectForInfoDictionaryKey:@"PGVersion"];
    if (![version isKindOfClass:NSString.class] || version.length == 0) version = @"1.1-118";
    header.subtitleLabel.text = [NSString stringWithFormat:@"版本 %@ · 作者 Ntonia", version];
    [header setNeedsLayout];
    return header;
}

- (void)pgApplyTheme {
    UIImage *customBackground = [self pgCustomBackgroundImage];
    self.pgBackgroundActive = (customBackground != nil);
    BOOL forcedDark = self.pgBackgroundActive;
    if (@available(iOS 13.0, *)) {
        // 有自定义背景图时固定深色外观：文字统一走浅色，压在暗色遮罩上永远可读；
        // 没有自定义图时跟随系统，浅色白底深字、深色黑底浅字。
        self.overrideUserInterfaceStyle = forcedDark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleUnspecified;
    }
    UIColor *background = PGNeonBackground();
    self.view.backgroundColor = background;
    [self pgInstallBackgroundImageView:customBackground];

    UITableView *table = self.table ?: self.tableView;
    if (!table) return;
    table.backgroundColor = forcedDark ? [UIColor clearColor] : background;
    table.separatorColor = PGAdaptiveColor([UIColor colorWithRed:0.094f green:0.122f blue:0.153f alpha:1.0f],
                                           [UIColor colorWithRed:0.898f green:0.906f blue:0.922f alpha:1.0f]);
    if (table.backgroundView) {
        table.backgroundView.backgroundColor = forcedDark ? [UIColor clearColor] : background;
    }

    // 顶部品牌区（只在没有时插入一次，避免每次进场重置滚动位置）
    if (!table.tableHeaderView) {
        table.tableHeaderView = [self pgHeaderView];
    } else if (fabs(CGRectGetHeight(table.tableHeaderView.frame) - 108.0) > 0.5) {
        table.tableHeaderView = [self pgHeaderView];
    }
    [self pgSyncHeaderWidth];

    UINavigationBar *bar = self.navigationController.navigationBar;
    if (bar) {
        BOOL darkAppearance = forcedDark;
        if (@available(iOS 13.0, *)) {
            if (!darkAppearance) darkAppearance = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
        } else {
            darkAppearance = YES;
        }
        bar.barStyle = darkAppearance ? UIBarStyleBlack : UIBarStyleDefault;
        bar.tintColor = PGNeonAccent();
        bar.titleTextAttributes = @{NSForegroundColorAttributeName: PGNeonTitle()};
    }
}

#pragma mark - 设置页背景图

/// 自定义背景图固定放在 Preferences 目录，和插件的偏好 plist 同一层：
/// 卸载插件时会被一起清掉，也不会占用户相册的空间。
- (NSString *)pgCustomBackgroundPath {
    return @"/var/mobile/Library/Preferences/com.netskao.perfectgrabber.settingsbg.jpg";
}

- (UIImage *)pgCustomBackgroundImage {
    NSString *path = [self pgCustomBackgroundPath];
    if (path.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:path]) return nil;
    return [UIImage imageWithContentsOfFile:path];
}

/// 背景图铺在表格最底层，上面压一层暗色遮罩。表格和单元格之间的缝隙、
/// 页头、屏幕左右边缘都能透出图片，同时文字始终压在足够暗的底上。
- (void)pgInstallBackgroundImageView:(UIImage *)image {
    UIView *host = self.view;
    UIImageView *bg = (UIImageView *)[host viewWithTag:0xB6B6];
    UIView *veil = (UIView *)[host viewWithTag:0xB6B7];
    if (!image) {
        bg.hidden = YES;
        veil.hidden = YES;
        return;
    }
    if (!bg) {
        bg = [[UIImageView alloc] initWithFrame:host.bounds];
        bg.tag = 0xB6B6;
        bg.contentMode = UIViewContentModeScaleAspectFill;
        bg.clipsToBounds = YES;
        bg.userInteractionEnabled = NO;
        bg.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [host insertSubview:bg atIndex:0];
    }
    if (!veil) {
        veil = [[UIView alloc] initWithFrame:bg.bounds];
        veil.tag = 0xB6B7;
        veil.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.58];
        veil.userInteractionEnabled = NO;
        veil.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [bg addSubview:veil];
    }
    bg.frame = host.bounds;
    veil.frame = bg.bounds;
    bg.image = image;
    bg.hidden = NO;
    veil.hidden = NO;
    [host sendSubviewToBack:bg];
}

/// 选图入口。设置页跑在系统的「设置」App 进程里，这个进程的 Info.plist 没有
/// `NSPhotoLibraryUsageDescription`，用 UIImagePickerController 直读相册会被系统拦掉，
/// 表现就是点了没反应或者弹出一片空白。PHPicker 是系统独立进程的选图器，
/// 图片由用户主动挑好再回传，既不需要相册权限，也不依赖宿主 App 的声明。
- (void)chooseSettingsBackground:(PSSpecifier *)specifier {
    (void)specifier;
    PGAppendSettingsLog(@"点击「选择背景图片」");
    if ([self pgPresentSystemPhotoPicker]) return;

    PGAppendSettingsLog(@"PHPicker 不可用，回退 UIImagePickerController");
    if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypePhotoLibrary]) {
        PGAppendSettingsLog(@"相册不可用：isSourceTypeAvailable 返回 NO");
        UINotificationFeedbackGenerator *feedback = [UINotificationFeedbackGenerator new];
        [feedback notificationOccurred:UINotificationFeedbackTypeError];
        return;
    }
    UIImagePickerController *picker = [UIImagePickerController new];
    picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
    picker.delegate = self;
    picker.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:picker animated:YES completion:nil];
}

/// 弹系统 PHPicker（PhotosUI）。类没加载时先手动 dlopen 一次框架，
/// 避免设置进程里 PhotosUI 尚未被其它模块带起来。
- (BOOL)pgPresentSystemPhotoPicker {
    Class pickerClass = NSClassFromString(@"PHPickerViewController");
    Class configClass = NSClassFromString(@"PHPickerConfiguration");
    if (!pickerClass || !configClass) {
        dlopen("/System/Library/Frameworks/PhotosUI.framework/PhotosUI", RTLD_LAZY);
        pickerClass = NSClassFromString(@"PHPickerViewController");
        configClass = NSClassFromString(@"PHPickerConfiguration");
    }
    if (!pickerClass || !configClass) {
        PGAppendSettingsLog(@"PhotosUI 加载失败：找不到 PHPickerViewController");
        return NO;
    }

    id config = ((id (*)(id, SEL))objc_msgSend)(((id (*)(id, SEL))objc_msgSend)(configClass, @selector(alloc)), @selector(init));
    if (!config) return NO;
    // 单选一张
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(config, @selector(setSelectionLimit:), 1);
    // 只要图片，视频不列出
    Class filterClass = NSClassFromString(@"PHPickerFilter");
    if (filterClass) {
        id filter = ((id (*)(id, SEL))objc_msgSend)(filterClass, @selector(imagesFilter));
        if (filter) ((void (*)(id, SEL, id))objc_msgSend)(config, @selector(setFilter:), filter);
    }

    id picker = ((id (*)(id, SEL))objc_msgSend)(pickerClass, @selector(alloc));
    picker = ((id (*)(id, SEL, id))objc_msgSend)(picker, @selector(initWithConfiguration:), config);
    if (!picker) return NO;
    ((void (*)(id, SEL, id))objc_msgSend)(picker, @selector(setDelegate:), self);

    UIViewController *pickerVC = (UIViewController *)picker;
    pickerVC.modalPresentationStyle = UIModalPresentationFullScreen;
    UIViewController *presenter = self.navigationController ?: self;
    if (!presenter.view.window) {
        PGAppendSettingsLog(@"PHPicker 未弹出：presenter 不在窗口层级里");
        return NO;
    }
    [presenter presentViewController:pickerVC animated:YES completion:^{
        PGAppendSettingsLog(@"PHPicker 已弹出");
    }];
    return YES;
}

- (void)clearSettingsBackground:(PSSpecifier *)specifier {
    (void)specifier;
    [[NSFileManager defaultManager] removeItemAtPath:[self pgCustomBackgroundPath] error:NULL];
    [self pgApplyTheme];
    [self pgReloadSpecifiers];
    UINotificationFeedbackGenerator *feedback = [UINotificationFeedbackGenerator new];
    [feedback notificationOccurred:UINotificationFeedbackTypeSuccess];
}

/// PHPicker 选完图后的回调（协议方法，头文件里没引 PhotosUI，用 id 接住）。
- (void)picker:(id)picker didFinishPicking:(NSArray *)results {
    [(UIViewController *)picker dismissViewControllerAnimated:YES completion:nil];
    id result = results.firstObject;
    if (!result) {
        PGAppendSettingsLog(@"PHPicker 返回空结果（用户取消）");
        return;
    }
    id provider = ((id (*)(id, SEL))objc_msgSend)(result, NSSelectorFromString(@"itemProvider"));
    if (!provider) {
        PGAppendSettingsLog(@"PHPicker 结果里没有 itemProvider");
        return;
    }
    SEL loadSelector = NSSelectorFromString(@"loadObjectOfClass:completionHandler:");
    if (![provider respondsToSelector:loadSelector]) {
        PGAppendSettingsLog(@"itemProvider 不支持 loadObjectOfClass:");
        return;
    }
    __weak typeof(self) weakSelf = self;
    void (^handler)(id, NSError *) = ^(id object, NSError *error) {
        UIImage *image = [object isKindOfClass:[UIImage class]] ? (UIImage *)object : nil;
        if (!image) {
            PGAppendSettingsLog([NSString stringWithFormat:@"读取所选图片失败：%@", error.localizedDescription ?: @"未知原因"]);
            dispatch_async(dispatch_get_main_queue(), ^{
                UINotificationFeedbackGenerator *feedback = [UINotificationFeedbackGenerator new];
                [feedback notificationOccurred:UINotificationFeedbackTypeError];
            });
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf pgStoreBackgroundImage:image];
        });
    };
    ((void (*)(id, SEL, Class, id))objc_msgSend)(provider, loadSelector, [UIImage class], handler);
}

/// 存图：长边压到 1600px 再写 JPEG。原图动辄几 MB，设置页每次进场都要解码，
/// 太大既拖慢滚动也浪费内存。
- (void)pgStoreBackgroundImage:(UIImage *)image {
    if (!image) return;
    CGFloat maxSide = 1600.0;
    CGSize size = image.size;
    CGFloat scale = MIN(1.0, maxSide / MAX(size.width, size.height));
    if (scale < 0.999 && size.width > 0.0 && size.height > 0.0) {
        CGSize target = CGSizeMake(floor(size.width * scale), floor(size.height * scale));
        UIGraphicsBeginImageContextWithOptions(target, NO, 1.0);
        [image drawInRect:CGRectMake(0.0, 0.0, target.width, target.height)];
        UIImage *resized = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        if (resized) image = resized;
    }
    NSData *data = UIImageJPEGRepresentation(image, 0.86);
    NSString *path = [self pgCustomBackgroundPath];
    BOOL ok = data.length > 0 && [data writeToFile:path atomically:YES];
    if (!ok) {
        PGAppendSettingsLog([NSString stringWithFormat:@"背景图写入失败：%@", path]);
        UINotificationFeedbackGenerator *feedback = [UINotificationFeedbackGenerator new];
        [feedback notificationOccurred:UINotificationFeedbackTypeError];
        return;
    }
    PGAppendSettingsLog([NSString stringWithFormat:@"背景图已保存：%@（%.0f×%.0f，%lu 字节）",
                         path, image.size.width, image.size.height, (unsigned long)data.length]);
    [self pgApplyTheme];
    [self pgReloadSpecifiers];
    UINotificationFeedbackGenerator *feedback = [UINotificationFeedbackGenerator new];
    [feedback notificationOccurred:UINotificationFeedbackTypeSuccess];
}

/// 老系统兜底路径（iOS 13 及以下才会走到，本插件最低支持 15，正常不会触发）。
- (void)imagePickerController:(UIImagePickerController *)picker
didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey,id> *)info {
    UIImage *image = info[UIImagePickerControllerOriginalImage];
    __weak typeof(self) weakSelf = self;
    [picker dismissViewControllerAnimated:YES completion:^{
        [weakSelf pgStoreBackgroundImage:image];
    }];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    [picker dismissViewControllerAnimated:YES completion:nil];
}

/// 把页头宽度对齐到表格真实宽度：tableHeaderView 的宽度不会随表格自动变，
/// 之前一直是创建时的宽度，内容自然就偏一侧了。
- (void)pgSyncHeaderWidth {
    UITableView *table = self.table ?: self.tableView;
    UIView *header = table.tableHeaderView;
    if (!table || !header) return;
    CGFloat width = CGRectGetWidth(table.bounds);
    if (width < 40.0) width = CGRectGetWidth(self.view.bounds);
    if (width < 40.0) return;
    if (fabs(CGRectGetWidth(header.frame) - width) < 0.5) return;
    CGRect frame = header.frame;
    frame.size.width = width;
    header.frame = frame;
    [header setNeedsLayout];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // 首屏、旋转、分屏、从二级页返回都会走到这里，页头永远跟着表格宽度重新居中。
    [self pgSyncHeaderWidth];
}

/// 滑块换成「蓝→青渐变 + 青色辉光」的轨道和发光圆点。
- (void)pgThemeSlider:(UISlider *)slider {
    if (!slider) return;
    if ([objc_getAssociatedObject(slider, PGSliderThemedKey) boolValue]) return;
    objc_setAssociatedObject(slider, PGSliderThemedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // 系统自带的轨道全部透明，轨道交给 PGNeonTrackView 自己画。
    slider.minimumTrackTintColor = [UIColor clearColor];
    slider.maximumTrackTintColor = [UIColor clearColor];
    slider.minimumValueImage = nil;
    slider.maximumValueImage = nil;
    UIImage *thumb = PGNeonThumbImage();
    [slider setThumbImage:thumb forState:UIControlStateNormal];
    [slider setThumbImage:thumb forState:UIControlStateHighlighted];
}

- (void)pgStyleSwitchesInView:(UIView *)view {
    if (!view) return;
    if ([view isKindOfClass:UISwitch.class]) {
        UISwitch *toggle = (UISwitch *)view;
        toggle.onTintColor = PGNeonTrackBlue();
        return;
    }
    for (UIView *subview in view.subviews) [self pgStyleSwitchesInView:subview];
}

/// 兜底：Root.plist 里按钮只写了 `action` 字符串，部分系统的 Preferences 不会把它
/// 转成 buttonAction（点了没反应／标题不变）。这里逐个补上 selector。
- (void)pgWireButtonActions {
    NSArray *all = [super specifiers];
    if (all.count == 0) all = [self specifiers];
    for (PSSpecifier *specifier in all) {
        if (![specifier isKindOfClass:PSSpecifier.class]) continue;
        if (specifier.buttonAction) continue;
        id raw = [specifier propertyForKey:@"action"];
        if (![raw isKindOfClass:NSString.class] || ![raw length]) continue;
        SEL selector = NSSelectorFromString(raw);
        if (selector && [self respondsToSelector:selector]) specifier.buttonAction = selector;
    }
}

/// 刷新会随状态变化的按钮标题（圆角模式 / 质感 / 位置 / 颜色）。
/// 只改已有 specifier 的 label，不重建数组，避免 table 拿到野 specifier。
- (void)pgRefreshDynamicTitles {
    NSArray *all = [super specifiers];
    if (all.count == 0) all = [self specifiers];
    for (PSSpecifier *specifier in all) {
        if (![specifier isKindOfClass:PSSpecifier.class]) continue;
        // Root.plist 里写的是 action 字符串，Preferences 加载后 buttonAction 不一定被填上，
        // 所以两条路都取（之前只读 buttonAction → nil → 点了切换标题却不变）。
        NSString *name = nil;
        SEL action = specifier.buttonAction;
        if (action) name = NSStringFromSelector(action);
        if (!name.length) {
            id raw = [specifier propertyForKey:@"action"];
            if ([raw isKindOfClass:NSString.class]) name = raw;
            else if ([raw isKindOfClass:NSValue.class]) name = NSStringFromSelector([raw pointerValue]);
        }
        if (!name.length) continue;
        (void)action;
        NSString *title = nil;
        NSString *value = nil;
        if ([name isEqualToString:@"cycleCornerStyle"]) {
            title = [self cornerStyleButtonTitle];
            value = [self cornerStyleValueText];
        } else if ([name isEqualToString:@"chooseBackgroundColor"]) {
            title = [self backgroundButtonTitle];
            value = [self backgroundValueText];
        } else if ([name isEqualToString:@"chooseProgressColor"]) {
            title = [self progressColorButtonTitle];
            value = [self progressColorValueText];
        } else if ([name isEqualToString:@"cycleBackgroundMode"]) {
            title = [self backgroundModeButtonTitle];
            value = [self backgroundModeValueText];
        } else if ([name isEqualToString:@"cycleProgressStyle"]) {
            title = [self progressStyleButtonTitle];
            value = [self progressStyleValueText];
        }
        if (title.length) {
            specifier.name = title;
            [specifier setProperty:title forKey:@"label"];
        }
        if (value.length) [specifier setProperty:value forKey:PGButtonValueProp];
    }
}

- (void)pgReloadSpecifiers {
    [self pgRefreshDynamicTitles];
    UITableView *table = self.table ?: self.tableView;
    if (!table) {
        dispatch_async(dispatch_get_main_queue(), ^{
            UITableView *later = self.table ?: self.tableView;
            if (self.view.window && later) [later reloadData];
        });
        return;
    }
    [table reloadData];
    // reloadData 之后再把可见的按钮 cell 文字直接压一遍：
    // 部分系统上 PSButtonCell 是复用的缓存 cell，刷新时不会重新读 specifier.name。
    for (UITableViewCell *cell in table.visibleCells) {
        if (![cell isKindOfClass:PSTableCell.class]) continue;
        PSSpecifier *specifier = ((PSTableCell *)cell).specifier;
        NSString *name = specifier.name;
        if (!name.length) continue;
        if (cell.textLabel) cell.textLabel.text = name;
        UILabel *titleLabel = nil;
        if ([cell isKindOfClass:PSTableCell.class]) {
            @try { titleLabel = ((PSTableCell *)cell).titleLabel; } @catch (__unused NSException *exception) { titleLabel = nil; }
        }
        if (titleLabel) titleLabel.text = name;
    }
}

- (NSMutableArray *)pgBuildSpecifiers {
    if (_pgCachedSpecifiers) return _pgCachedSpecifiers;
    NSMutableArray *items = [NSMutableArray array];

    PSSpecifier *main = [self boldGroupNamed:@"游戏便捷卡片"];
    [main setProperty:@"游戏界面下拉通知栏感受震动呼出卡片（再次下拉展开播放控制）\n1.长按进入亮度/音量调节\n2.双指长按展开滑块调节卡片\n3.上滑关闭卡片"
               forKey:PGPSFooterTextGroupKey];
    [items addObject:main];
    [items addObject:[self preferenceNamed:@"启动插件" key:@"EnabledPerfectGrabber" defaultValue:@NO cell:PSSwitchCell]];

    NSArray<NSDictionary *> *sliderOptions = @[
        @{@"title":@"卡片宽度", @"key":@"CardWidth", @"value":@460.0, @"min":@240.0, @"max":@900.0},
        // 卡片圆角紧跟卡片高度：两个都是"卡片外形"尺寸，放一起更好找。
        @{@"title":@"卡片高度", @"key":@"CardHeightScale", @"value":@100.0, @"min":@20.0, @"max":@100.0},
        @{@"title":@"卡片圆角", @"key":@"CardCornerRadius", @"value":@34.0, @"min":@0.0, @"max":@160.0},
        @{@"title":@"文字大小", @"key":@"FontSize", @"value":@15.0, @"min":@9.0, @"max":@50.0},
        @{@"title":@"文字粗细", @"key":@"FontWeight", @"value":@60.0, @"min":@0.0, @"max":@100.0},
        @{@"title":@"透明度", @"key":@"CardOpacity", @"value":@32.0, @"min":@5.0, @"max":@100.0},
        @{@"title":@"模糊度", @"key":@"CardBlur", @"value":@82.0, @"min":@0.0, @"max":@100.0}
    ];
    for (NSDictionary *option in sliderOptions) {
        [items addObject:[self sliderSpecifierWithTitle:option[@"title"]
                                                    key:option[@"key"]
                                                default:option[@"value"]
                                                    min:option[@"min"]
                                                    max:option[@"max"]]];
    }
    // 滑块下面先放「点一下就换」的开关型设置（圆角模式 / 卡片质感 / 进度条样式），
    // 颜色选择排在最后：它们要弹取色器，放在中间会把同类的切换项拆散。
    [items addObject:[self buttonNamed:[self cornerStyleButtonTitle] action:@selector(cycleCornerStyle)]];
    [items addObject:[self buttonNamed:[self backgroundModeButtonTitle] action:@selector(cycleBackgroundMode)]];
    [items addObject:[self buttonNamed:[self progressStyleButtonTitle] action:@selector(cycleProgressStyle)]];
    [items addObject:[self buttonNamed:[self backgroundButtonTitle] action:@selector(chooseBackgroundColor)]];
    [items addObject:[self buttonNamed:[self progressColorButtonTitle] action:@selector(chooseProgressColor)]];
    [items addObject:[self buttonNamed:@"选择背景图片" action:@selector(chooseSettingsBackground)]];
    [items addObject:[self buttonNamed:@"恢复默认背景" action:@selector(clearSettingsBackground)]];

    [items addObject:[self buttonNamed:@"恢复默认设置" action:@selector(onResetSettings)]];
    [items addObject:[self buttonNamed:@"注销桌面" action:@selector(onRespring)]];
    PSSpecifier *footer = [PSSpecifier emptyGroupSpecifier];
    [footer setProperty:@"游戏便捷卡片 · 顶部单卡播放器" forKey:PGPSFooterTextGroupKey];
    [items addObject:footer];
    _pgCachedSpecifiers = items;
    return _pgCachedSpecifiers;
}

- (PSSpecifier *)sliderSpecifierWithTitle:(NSString *)title key:(NSString *)key
                                 default:(id)value min:(id)minimum max:(id)maximum {
    // 用系统原生 PSSliderCell：自定义 cellClass 在部分系统上会走到
    // "cellClass 是自定义类、cellType 却是 PSSliderCell" 的混合路径，
    // PSListController 会向 cell 发它没实现的滑块方法 → unrecognized selector 闪退。
    // 设置页这里只求稳定，胶囊外观放在卡片里的快速调节面板。
    PSSpecifier *slider = [self preferenceNamed:title key:key defaultValue:value cell:PSSliderCell];
    [slider setProperty:minimum forKey:PGPSControlMinimumKey];
    [slider setProperty:maximum forKey:PGPSControlMaximumKey];
    return slider;
}

/// 以下四行的写法：左边只放名称，具体取值放到 cell 右侧（和滑块数值一样右对齐），
/// 这样「圆角模式 / 卡片背景颜色 / 进度条颜色 / 卡片质感」四行的文字起点和终点都是齐的，
/// 不会再出现「· 值（点击切换）」长短不一、中缝参差的情况。
- (NSString *)backgroundButtonTitle {
    return @"卡片背景颜色";
}

- (NSString *)backgroundValueText {
    NSString *hex = PGReadValue(@"CardBackgroundColor", @"#0A1420");
    if (![hex isKindOfClass:NSString.class] || hex.length == 0) hex = @"#0A1420";
    hex = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (hex.length == 8) hex = [hex substringFromIndex:2];   // 去掉 alpha，只显示 RRGGBB
    return [NSString stringWithFormat:@"#%@", hex.uppercaseString];
}

/// 圆角模式：0 = 全圆角（半径取半高），1 = 小圆角。
- (NSString *)cornerStyleButtonTitle {
    return @"圆角模式";
}

- (NSString *)cornerStyleValueText {
    NSInteger style = [PGReadValue(@"CornerStyle", @0) integerValue];
    return style == 1 ? @"小圆角" : @"全圆角";
}

- (void)cycleCornerStyle {
    NSInteger style = [PGReadValue(@"CornerStyle", @0) integerValue];
    PGWriteValue(@"CornerStyle", @(style == 1 ? 0 : 1));
    [self pgReloadSpecifiers];
}

/// 卡片质感：0 = 默认，1 = 毛玻璃，2 = 高斯模糊。
- (NSString *)backgroundModeButtonTitle {
    return @"卡片质感";
}

- (NSString *)backgroundModeValueText {
    NSInteger mode = [PGReadValue(@"BackgroundMode", @1) integerValue];
    return mode == 0 ? @"默认" : (mode == 1 ? @"毛玻璃" : @"高斯模糊");
}

- (NSString *)progressColorButtonTitle {
    return @"进度条颜色";
}

- (NSString *)progressColorValueText {
    NSString *hex = PGReadValue(@"ProgressColor", @"#0D6BF2");
    if (![hex isKindOfClass:NSString.class] || hex.length == 0) hex = @"#0D6BF2";
    hex = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (hex.length == 8) hex = [hex substringFromIndex:2];
    return [NSString stringWithFormat:@"#%@", hex.uppercaseString];
}

- (void)cycleBackgroundMode {
    NSInteger mode = [PGReadValue(@"BackgroundMode", @1) integerValue];
    NSInteger next = (mode + 1) % 3;
    PGWriteValue(@"BackgroundMode", @(next));
    [self pgReloadSpecifiers];
}

/// 进度条样式：0 流体光带 / 1 极简细线 / 2 霓虹灯管。
- (NSString *)progressStyleButtonTitle {
    return @"进度条样式";
}

- (NSString *)progressStyleValueText {
    NSInteger style = [PGReadValue(@"ProgressStyle", @0) integerValue];
    switch (style) {
        case 1: return @"极简细线";
        case 2: return @"霓虹灯管";
        default: return @"流体光带";
    }
}

- (void)cycleProgressStyle {
    NSInteger style = [PGReadValue(@"ProgressStyle", @0) integerValue];
    NSInteger next = (style + 1) % 3;
    PGWriteValue(@"ProgressStyle", @(next));
    [self pgReloadSpecifiers];
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:PGPSKeyNameKey];
    return PGSliderReadValue(key, [specifier propertyForKey:PGPSDefaultValueKey]);
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:PGPSKeyNameKey];
    PGWriteValue(key, PGSliderStoredValue(key, value));
}

/// 有自定义背景图时把单元格底色换成半透明，让底图从卡片里透出来；
/// 没有时恢复系统默认。只在状态变化时写一次，避免滚动时反复触发重排。
- (void)pgApplyCellTranslucency:(UITableViewCell *)cell {
    if (@available(iOS 14.0, *)) {
        BOOL desired = self.pgBackgroundActive;
        NSNumber *current = objc_getAssociatedObject(cell, @selector(pgApplyCellTranslucency:));
        if (current && current.boolValue == desired) return;
        UIBackgroundConfiguration *config = cell.backgroundConfiguration;
        if (!config) return;
        config.backgroundColor = desired ? [UIColor colorWithWhite:0.055 alpha:0.72] : nil;
        cell.backgroundConfiguration = config;
        objc_setAssociatedObject(cell, @selector(pgApplyCellTranslucency:), @(desired), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    [self pgApplyCellTranslucency:cell];
    // 不用 KVC 取 specifier（valueForKey: 有抛异常的可能），直接走 PSTableCell 的属性。
    PSSpecifier *cellSpecifier = nil;
    if ([cell isKindOfClass:PSTableCell.class]) cellSpecifier = ((PSTableCell *)cell).specifier;
    if (![cellSpecifier isKindOfClass:PSSpecifier.class]) {
        @try { cellSpecifier = [self specifierAtIndexPath:indexPath]; }
        @catch (__unused NSException *exception) { cellSpecifier = nil; }
    }
    if (![cellSpecifier isKindOfClass:PSSpecifier.class]) return;

    // 滑块：递归找 UISlider，不依赖 cell 类名 —— 不同系统上 PSSliderCell 的
    // 实际类名和视图层级都不一样，之前只看一层 subview，找到的是 nil，
    // 于是自绘的名称标签就正好压在轨道上（用户看到的重合）。
    UISlider *slider = [self pgFindSliderInView:cell.contentView];
    if (slider) {
        [self pgThemeSlider:slider];
        objc_setAssociatedObject(slider, PGSliderCellKey, cell, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self pgConfigureSlider:slider specifier:cellSpecifier];
        [self pgDecorateSliderCell:cell specifier:cellSpecifier];
        // 提前唤醒反馈器，第一次拖动就能立刻跟上（和卡片滑块同一套）。
        PGSliderPrepareHaptic();
        return;
    }

    // 分组标题 / 脚注：深色霓虹主题下用青色小标题 + 灰蓝脚注。
    if ([cell isKindOfClass:NSClassFromString(@"PSGroupCell")]) {
        [self pgStyleGroupCell:cell];
        return;
    }

    // 普通行：开关染成霓虹蓝，按钮文字用浅色。
    // 卡片底色交给系统深色主题（inset grouped 自带圆角卡片），不硬改 backgroundColor，
    // 否则会把圆角卡片刷成一块平铺的方块。
    cell.tintColor = PGNeonAccent();
    [self pgStyleSwitchesInView:cell.contentView];
    if (cell.textLabel && cell.textLabel.text.length) cell.textLabel.textColor = PGNeonTitle();
    if (cell.detailTextLabel && cell.detailTextLabel.text.length) cell.detailTextLabel.textColor = PGNeonFaint();

    // 四行「切换 / 选择」按钮：右侧补上与滑块数值同款的右对齐取值 + 一个 › 箭头。
    id rawValue = [cellSpecifier propertyForKey:PGButtonValueProp];
    if ([rawValue isKindOfClass:NSString.class] && [rawValue length]) {
        [self pgDecorateButtonCell:cell value:(NSString *)rawValue];
    } else {
        // cell 复用：别的行留下的取值/箭头要收掉，否则「恢复默认设置」右边会残留文字。
        [cell.contentView viewWithTag:0x9E73].hidden = YES;
        [cell.contentView viewWithTag:0x9E74].hidden = YES;
    }
}

/// 按钮行右侧的取值：右对齐、等宽数字、霓虹蓝，末尾跟一个灰色的 ›。
/// 位置全部按 contentView 宽度算，横竖屏都贴在右边缘，四行的右端严格对齐。
- (void)pgDecorateButtonCell:(UITableViewCell *)cell value:(NSString *)value {
    UIView *content = cell.contentView;
    if (!content || !value.length) return;
    CGFloat width = CGRectGetWidth(content.bounds);
    if (width < 80.0) return;
    CGFloat midY = CGRectGetMidY(content.bounds);

    UILabel *chevron = [content viewWithTag:0x9E74];
    if (!chevron) {
        chevron = [UILabel new];
        chevron.tag = 0x9E74;
        chevron.text = @"\u203A";   // ›
        chevron.textAlignment = NSTextAlignmentCenter;
        [content addSubview:chevron];
    }
    chevron.hidden = NO;
    chevron.font = [UIFont systemFontOfSize:19.0 weight:UIFontWeightSemibold];
    chevron.textColor = PGNeonFaint();
    chevron.frame = CGRectMake(width - 22.0, midY - 10.0, 12.0, 20.0);
    [content bringSubviewToFront:chevron];

    UILabel *valueLabel = [content viewWithTag:0x9E73];
    if (!valueLabel) {
        valueLabel = [UILabel new];
        valueLabel.tag = 0x9E73;
        valueLabel.numberOfLines = 1;
        valueLabel.textAlignment = NSTextAlignmentRight;
        valueLabel.adjustsFontSizeToFitWidth = YES;
        valueLabel.minimumScaleFactor = 0.8;
        [content addSubview:valueLabel];
    }
    valueLabel.hidden = NO;
    valueLabel.text = value;
    valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
    valueLabel.textColor = PGNeonAccent();
    CGSize fit = [valueLabel sizeThatFits:CGSizeMake(width * 0.62, 20.0)];
    CGFloat valueWidth = MIN(width * 0.55, MAX(40.0, ceil(fit.width) + 2.0));
    valueLabel.frame = CGRectMake(CGRectGetMinX(chevron.frame) - 6.0 - valueWidth,
                                  midY - 9.0, valueWidth, 18.0);
    [content bringSubviewToFront:valueLabel];
}

- (void)pgStyleGroupCell:(UITableViewCell *)cell {
    NSString *headerText = cell.textLabel.text;
    UIFont *headerFont = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
    UIFont *footerFont = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:cell];
    while (pending.count) {
        UIView *view = pending.lastObject;
        [pending removeLastObject];
        if ([view isKindOfClass:UILabel.class]) {
            UILabel *label = (UILabel *)view;
            NSString *text = label.text ?: @"";
            BOOL isHeader;
            if (headerText.length > 0) {
                isHeader = [text isEqualToString:headerText];
            } else {
                // 有些系统上 PSGroupCell 的标题不在 textLabel 里：用长度/标点做兜底判断，
                // 短句是分组标题，长句（含句号或换行）是脚注说明。
                // 标题「游戏便捷卡片」是 6 个字符，之前 14 的上限把长标题误判成脚注，
                // 结果分组小标题一直没居中——上限放宽到 30，脚注仍靠句号/换行排除。
                isHeader = text.length > 0 && text.length <= 30
                    && [text rangeOfString:@"。"].location == NSNotFound
                    && [text rangeOfString:@"\n"].location == NSNotFound
                    && [text rangeOfString:@"，" ].location == NSNotFound;
            }
            if (isHeader) {
                label.font = headerFont;
                label.textColor = PGNeonSection();
                label.textAlignment = NSTextAlignmentCenter;
                // 分组小标题居中对齐整张卡片。系统给 header 的 frame 左右各留了缩进，
                // 只改 textAlignment 时文字会在缩进框里居中、看着还是偏左，
                // 所以把 frame 也撑到整行；即使系统之后重排 frame，textAlignment 仍然生效。
                CGRect box = [cell convertRect:label.frame fromView:label.superview];
                box.origin.x = 0.0;
                box.size.width = CGRectGetWidth(cell.bounds);
                label.frame = [label.superview convertRect:box fromView:cell];
                if (label.text.length) {
                    label.attributedText = [[NSAttributedString alloc] initWithString:label.text attributes:@{
                        NSFontAttributeName: headerFont,
                        NSForegroundColorAttributeName: PGNeonSection(),
                        NSKernAttributeName: @(1.1)
                    }];
                }
                label.textAlignment = NSTextAlignmentCenter;
            } else {
                label.font = footerFont;
                label.textColor = PGNeonFaint();
            }
        }
        [pending addObjectsFromArray:view.subviews];
    }
}

/// 在视图树里递归找 UISlider（PSSliderCell 内部层级各系统都不一样）。
- (UISlider *)pgFindSliderInView:(UIView *)view {
    if (!view) return nil;
    if ([view isKindOfClass:UISlider.class]) return (UISlider *)view;
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:UISlider.class]) return (UISlider *)subview;
        UISlider *found = [self pgFindSliderInView:subview];
        if (found) return found;
    }
    return nil;
}

- (UILabel *)pgFindNumericLabelInView:(UIView *)view excluding:(UILabel *)excluded {
    if (!view) return nil;
    UILabel *best = nil;
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:UILabel.class] && subview != excluded && subview.tag != 0x9E72 && !subview.hidden) {
            UILabel *label = (UILabel *)subview;
            NSString *text = label.text ?: @"";
            BOOL numeric = text.length > 0;
            for (NSUInteger i = 0; i < text.length; i++) {
                unichar c = [text characterAtIndex:i];
                if (!((c >= '0' && c <= '9') || c == '.' || c == '%' || c == '-' || c == '+')) {
                    numeric = NO; break;
                }
            }
            if (numeric && (!best || CGRectGetMaxX([view convertRect:label.frame fromView:label.superview]) >
                                      CGRectGetMaxX([view convertRect:best.frame fromView:best.superview]))) best = label;
        }
        UILabel *nested = [self pgFindNumericLabelInView:subview excluding:excluded];
        if (nested && (!best || CGRectGetMaxX([view convertRect:nested.frame fromView:nested.superview]) >
                                 CGRectGetMaxX([view convertRect:best.frame fromView:best.superview]))) best = nested;
    }
    return best;
}

- (void)pgUpdateSliderValueLabel:(UISlider *)slider {
    UILabel *label = objc_getAssociatedObject(slider, PGSliderValueLabelKey);
    UITableViewCell *cell = objc_getAssociatedObject(slider, PGSliderCellKey);
    if (!label || !cell) return;
    label.text = [NSString stringWithFormat:@"%.0f", (double)slider.value];
    label.numberOfLines = 1;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.75;
    label.textAlignment = NSTextAlignmentRight;
    label.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightSemibold];
    label.textColor = PGNeonAccent();
    // 位置只由 pgDecorateSliderCell 的 layout 负责（标题行右端）。
    // 以前这里按滑块中心算 y 并回写 frame，拖动时就把数值重新推回轨道上，
    // 真机截图里「90」正好压在滑条尾部——这就是那个 bug 的来源。
}

- (void)pgConfigureSlider:(UISlider *)slider specifier:(PSSpecifier *)specifier {
    objc_setAssociatedObject(slider, PGSliderSpecifierKey, specifier, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSString *key = [specifier propertyForKey:PGPSKeyNameKey];
    objc_setAssociatedObject(slider, PGSliderStepKey, @(PGSliderSnapStep(key)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    slider.continuous = YES;
    double minimum = [[specifier propertyForKey:PGPSControlMinimumKey] doubleValue];
    double maximum = [[specifier propertyForKey:PGPSControlMaximumKey] doubleValue];
    if (maximum <= minimum) { minimum = 0.0; maximum = 1.0; }
    if (slider.minimumValue != (float)minimum || slider.maximumValue != (float)maximum) {
        slider.maximumValue = (float)maximum;
        slider.minimumValue = (float)minimum;
    }
    double value = [PGSliderReadValue(key, [specifier propertyForKey:PGPSDefaultValueKey]) doubleValue];
    value = PGSliderSnappedValue(slider, value);
    [slider setValue:(float)value animated:NO];
    [self pgUpdateSliderValueLabel:slider];
    if (![objc_getAssociatedObject(slider, PGSliderConfiguredKey) boolValue]) {
        [slider addTarget:self action:@selector(pgSliderTouchDown:) forControlEvents:UIControlEventTouchDown];
        [slider addTarget:self action:@selector(pgSliderChanged:) forControlEvents:UIControlEventValueChanged];
        objc_setAssociatedObject(slider, PGSliderConfiguredKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

/// 每一格对应的数值增量：拖动时吸附到这些刻度，跨一格震一下 + 一声轻响。
/// 取值按各自的量程来定，保证"全条拖完"是 40~100 格，不会密到震成一片、也不会稀到没手感。
static double PGSliderSnapStep(NSString *key) {
    if ([key isEqualToString:@"CardWidth"]) return 10.0;          // 240–900 → 66 格
    if ([key isEqualToString:@"CardHeightScale"]) return 1.0;     // 20–100  → 80 格
    if ([key isEqualToString:@"FontSize"]) return 1.0;            // 9–50    → 41 格
    if ([key isEqualToString:@"FontWeight"]) return 1.0;          // 0–100   → 100 格
    if ([key isEqualToString:@"CardOpacity"]) return 1.0;         // 5–100   → 95 格
    if ([key isEqualToString:@"CardBlur"]) return 1.0;            // 0–100   → 100 格
    if ([key isEqualToString:@"CardCornerRadius"]) return 2.0;    // 0–160   → 80 格
    return 1.0;
}

static NSInteger PGSliderStepIndex(UISlider *slider, double value) {
    double step = [objc_getAssociatedObject(slider, PGSliderStepKey) doubleValue];
    if (step <= 0.0001) return 0;
    return (NSInteger)llround(((double)value - (double)slider.minimumValue) / step);
}

static double PGSliderSnappedValue(UISlider *slider, double value) {
    double step = [objc_getAssociatedObject(slider, PGSliderStepKey) doubleValue];
    double lower = (double)slider.minimumValue;
    double upper = (double)slider.maximumValue;
    if (upper < lower) { double swap = lower; lower = upper; upper = swap; }
    if (!isfinite(value)) value = lower;
    if (step > 0.0001) value = lower + round((value - lower) / step) * step;
    return MIN(upper, MAX(lower, value));
}

- (void)pgSliderTouchDown:(UISlider *)slider {
    NSInteger index = PGSliderStepIndex(slider, slider.value);
    objc_setAssociatedObject(slider, PGSliderLastStepKey, @(index), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // 和双指长按卡片里的滑块走同一个反馈器、同一套"跨一格震一下"的时序。
    PGSliderPrepareHaptic();
}

- (void)pgSliderChanged:(UISlider *)slider {
    PSSpecifier *specifier = objc_getAssociatedObject(slider, PGSliderSpecifierKey);
    if (!specifier) return;
    NSString *key = [specifier propertyForKey:PGPSKeyNameKey];
    // 吸附到整格：手指停在哪一格，滑块就稳稳停在哪一格，震感/声音才对得上"一格一格"。
    double value = PGSliderSnappedValue(slider, slider.value);
    [slider setValue:(float)value animated:NO];
    double stored = PGSliderUsesPercentUnits(key) ? value / 100.0 : value;
    PGWriteValue(key, @(stored));
    [self pgUpdateSliderValueLabel:slider];

    NSInteger index = PGSliderStepIndex(slider, value);
    NSInteger previous = [objc_getAssociatedObject(slider, PGSliderLastStepKey) integerValue];
    if (index != previous) PGSliderImpactHaptic();
    objc_setAssociatedObject(slider, PGSliderLastStepKey, @(index), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // 自绘轨道跟着当前值重画（渐变的长度是按 value 实时算的）。
    UITableViewCell *cell = objc_getAssociatedObject(slider, PGSliderCellKey);
    [[cell.contentView viewWithTag:0x9E73] setNeedsDisplay];
}

/// 给幻灯片行改成两行式：**名称在上、滑块在下**。
/// 之前把名称塞在轨道左侧、再硬改 slider.frame，系统下一次 layoutSubviews 就把
/// frame 还原，文字正好压在轨道上当"重影"。改成上下两行后横竖都不冲突：
/// 名称固定在左上角，滑块（以及右侧数值）用 transform 整体下移 —— transform 不会
/// 被系统的 layoutSubviews 覆盖，所以位置稳定。
- (void)pgDecorateSliderCell:(UITableViewCell *)cell specifier:(PSSpecifier *)specifier {
    NSString *title = specifier.name;
    if (!title.length) return;

    // 系统自带的标题（如果有）隐藏掉，避免和我们自绘的重复。
    UILabel *systemTitle = nil;
    if ([cell isKindOfClass:PSTableCell.class]) {
        @try { systemTitle = ((PSTableCell *)cell).titleLabel; } @catch (__unused NSException *exception) { systemTitle = nil; }
    }
    if (!systemTitle) systemTitle = cell.textLabel;
    if (systemTitle) {
        systemTitle.text = title;
        systemTitle.hidden = YES;
    }

    UILabel *nameLabel = [cell.contentView viewWithTag:0x9E71];
    if (!nameLabel) {
        nameLabel = [UILabel new];
        nameLabel.tag = 0x9E71;
        nameLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        nameLabel.textColor = PGNeonTitle();
        nameLabel.numberOfLines = 1;
        [cell.contentView addSubview:nameLabel];
    }
    nameLabel.text = title;
    nameLabel.hidden = NO;
    [cell.contentView bringSubviewToFront:nameLabel];

    __weak UITableViewCell *weakCell = cell;
    void (^layout)(void) = ^{
        UITableViewCell *strongCell = weakCell;
        UILabel *label = [strongCell.contentView viewWithTag:0x9E71];
        if (!strongCell || !label) return;
        CGFloat rowHeight = CGRectGetHeight(strongCell.contentView.bounds);
        if (rowHeight < 20.0) rowHeight = CGRectGetHeight(strongCell.bounds);
        if (rowHeight < 20.0) rowHeight = 46.0;

        UILabel *systemValueLabel = [self pgFindNumericLabelInView:strongCell.contentView excluding:label];
        if (systemValueLabel) systemValueLabel.hidden = YES;
        UILabel *valueLabel = [strongCell.contentView viewWithTag:0x9E72];
        if (!valueLabel) {
            valueLabel = [UILabel new];
            valueLabel.tag = 0x9E72;
            valueLabel.numberOfLines = 1;
            [strongCell.contentView addSubview:valueLabel];
        }
        UISlider *numericSlider = [self pgFindSliderInView:strongCell.contentView];
        if (numericSlider) {
            objc_setAssociatedObject(numericSlider, PGSliderValueLabelKey, valueLabel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(numericSlider, PGSliderCellKey, strongCell, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        label.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        label.textColor = PGNeonTitle();
        CGFloat labelTop = 4.0;
        CGFloat labelHeight = 17.0;
        CGFloat width = CGRectGetWidth(strongCell.contentView.bounds);
        CGFloat valueWidth = 46.0;
        label.frame = CGRectMake(16.0, labelTop, MAX(40.0, width - valueWidth - 32.0), labelHeight);

        // 一行名称、一行滑杆；数值放在滑杆右端并与轨道中心对齐。
        CGFloat sliderCenter = rowHeight - 13.0;
        CGFloat translateY = sliderCenter - rowHeight * 0.5;
        // 以前这里还乘了 0.70 的纵向缩放，把手被压成椭圆、轨道也跟着变细，
        // 所以「加粗」怎么改都看不出来。现在只做平移，粗细和圆点都是 1:1。
        UIView *sliderContainer = nil;
        for (UIView *subview in strongCell.contentView.subviews) {
            if (subview.tag == 0x9E71 || subview.tag == 0x9E72) continue;
            if (subview.tag == 0x9E73) continue;
            subview.transform = CGAffineTransformIdentity;
            if (subview == numericSlider || [self pgFindSliderInView:subview] == numericSlider) {
                subview.transform = CGAffineTransformMakeTranslation(0.0, translateY);
                sliderContainer = subview;
            }
        }

        // 轨道自己画：放在滑块容器下面一层，跟着滑块的最终位置走。
        if (numericSlider && sliderContainer) {
            PGNeonTrackView *track = (PGNeonTrackView *)[strongCell.contentView viewWithTag:0x9E73];
            if (![track isKindOfClass:PGNeonTrackView.class]) track = nil;
            if (!track) {
                track = [[PGNeonTrackView alloc] initWithFrame:CGRectZero];
                track.tag = 0x9E73;
                track.userInteractionEnabled = NO;
            }
            track.slider = numericSlider;
            CGRect box = [numericSlider convertRect:numericSlider.bounds toView:strongCell.contentView];
            if (CGRectGetWidth(box) > 8.0) {
                // 必须待在滑块容器下面一层：在上面会盖住把手。
                NSArray *siblings = strongCell.contentView.subviews;
                NSUInteger trackIndex = [siblings indexOfObject:track];
                NSUInteger containerIndex = [siblings indexOfObject:sliderContainer];
                BOOL wrongOrder = (track.superview != strongCell.contentView) ||
                                  (trackIndex != NSNotFound && containerIndex != NSNotFound && trackIndex > containerIndex);
                if (wrongOrder) {
                    [strongCell.contentView insertSubview:track belowSubview:sliderContainer];
                }
                track.frame = CGRectMake(CGRectGetMinX(box), CGRectGetMidY(box) - 16.0,
                                         CGRectGetWidth(box), 32.0);
                [track setNeedsDisplay];
            }
        }
        if (valueLabel) {
            // 数值挪到标题行右端，和名称同一行；滑块那一行整行留给轨道。
            // 轨道铺满行宽，数值再没有机会压到滑条上（之前 y 跟着滑块中心走，
            // 「90」就正正压在轨道尾部）。
            if (numericSlider) valueLabel.text = [NSString stringWithFormat:@"%.0f", (double)numericSlider.value];
            valueLabel.frame = CGRectMake(width - valueWidth - 16.0, labelTop + 1.0, valueWidth, 16.0);
            valueLabel.textAlignment = NSTextAlignmentRight;
            valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightSemibold];
            valueLabel.textColor = PGNeonAccent();
            valueLabel.adjustsFontSizeToFitWidth = YES;
            valueLabel.minimumScaleFactor = 0.75;
            [strongCell.contentView bringSubviewToFront:valueLabel];
            objc_setAssociatedObject([self pgFindSliderInView:strongCell.contentView], PGSliderValueLabelKey, valueLabel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [self pgUpdateSliderValueLabel:numericSlider];
    };
    layout();
    dispatch_async(dispatch_get_main_queue(), layout);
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
    [self pgReloadSpecifiers];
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
    // 自定义背景图不在偏好里，单独删一次，重置后回到"跟随系统深浅色"。
    [[NSFileManager defaultManager] removeItemAtPath:[self pgCustomBackgroundPath] error:NULL];
    [self pgApplyTheme];
    [self pgReloadSpecifiers];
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
