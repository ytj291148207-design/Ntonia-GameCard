#import "PGControlDeckView.h"
#import <MediaPlayer/MediaPlayer.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <math.h>

static id PGSharedInstance(NSString *className) {
    Class cls = NSClassFromString(className);
    if (!cls || ![cls respondsToSelector:@selector(sharedInstance)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
}

/// 私有 API 的参数类型在不同系统上可能是 float 也可能是 double，
/// 直接用错类型会传到错误的寄存器（表现为“拖了没反应”），所以按签名派发。
static BOOL PGCallNumberSetter(id target, SEL selector, double value) {
    if (!target || ![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments < 3) return NO;
    const char *type = [signature getArgumentTypeAtIndex:2];
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = target;
    invocation.selector = selector;
    if (type[0] == 'd') {
        [invocation setArgument:&value atIndex:2];
    } else {
        float single = (float)value;
        [invocation setArgument:&single atIndex:2];
    }
    [invocation invoke];
    return YES;
}

// 双参数 setter（值 + 标志/来源）：按 ObjC 类型编码写入，避免 float/double、
// BOOL/int 传错寄存器（私有方法在不同系统上签名不同）。
static BOOL PGCallNumberFlagSetter(id target, SEL selector, double value, double flag) {
    if (!target || ![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments < 4) return NO;
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = target;
    invocation.selector = selector;
    const char *valueType = [signature getArgumentTypeAtIndex:2];
    if (valueType[0] == 'd') {
        double v = value;
        [invocation setArgument:&v atIndex:2];
    } else {
        float v = (float)value;
        [invocation setArgument:&v atIndex:2];
    }
    const char *flagType = [signature getArgumentTypeAtIndex:3];
    switch (flagType[0]) {
        case 'B': case 'c': { BOOL v = flag > 0.5; [invocation setArgument:&v atIndex:3]; break; }
        case 'q': case 'Q': { long long v = (long long)flag; [invocation setArgument:&v atIndex:3]; break; }
        default: { int v = (int)flag; [invocation setArgument:&v atIndex:3]; break; }
    }
    [invocation invoke];
    return YES;
}

static id PGSharedInstanceWithSelector(NSString *className, SEL instanceSelector) {
    Class cls = NSClassFromString(className);
    if (!cls || ![cls respondsToSelector:instanceSelector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, instanceSelector);
}

static BOOL PGReadNumber(id target, SEL selector, double *outValue) {
    if (!target || ![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (!signature || signature.methodReturnLength <= 0) return NO;
    const char *type = signature.methodReturnType;
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = target;
    invocation.selector = selector;
    [invocation invoke];
    if (type[0] == 'd') {
        double value = 0.0;
        [invocation getReturnValue:&value];
        *outValue = value;
    } else if (type[0] == 'f') {
        float value = 0.0f;
        [invocation getReturnValue:&value];
        *outValue = value;
    } else {
        return NO;
    }
    return YES;
}

/// iOS 15/16 用 SBDisplayBrightnessController，旧系统才用 SBBacklightController。
static float PGBacklightLevel(void) {
    double level = 0.0;
    if (PGReadNumber(PGSharedInstance(@"SBDisplayBrightnessController"), NSSelectorFromString(@"brightnessLevel"), &level) &&
        isfinite(level) && level >= 0.0 && level <= 1.0) {
        return (float)level;
    }
    // SpringBoard 的 UIApplication.backlightLevel（UIKit 私有属性，背光真实值）。
    id application = PGSharedInstanceWithSelector(@"UIApplication", @selector(sharedApplication));
    if (PGReadNumber(application, NSSelectorFromString(@"backlightLevel"), &level) &&
        isfinite(level) && level >= 0.0 && level <= 1.0) {
        return (float)level;
    }
    if (PGReadNumber(PGSharedInstance(@"SBBacklightController"), NSSelectorFromString(@"backlightLevel"), &level) &&
        isfinite(level) && level >= 0.0 && level <= 1.0) {
        return (float)level;
    }
    return (float)UIScreen.mainScreen.brightness;
}

static void PGSetBacklightLevel(float level) {
    level = (float)MIN(1.0, MAX(0.0, isfinite(level) ? level : 0.5f));
    // 五条路径全部下发（签名均按实际类型派发），任意一条生效即可看到亮度变化：
    // 1) SpringBoard 的 UIApplication.backlightLevel —— 老牌可靠路径，直接驱动背光。
    id application = PGSharedInstanceWithSelector(@"UIApplication", @selector(sharedApplication));
    PGCallNumberSetter(application, NSSelectorFromString(@"setBacklightLevel:"), level);
    // 2) SBBrightnessController._setBrightnessLevel:showHUD: —— 系统亮度管线（不带 HUD）。
    id brightness = PGSharedInstanceWithSelector(@"SBBrightnessController", NSSelectorFromString(@"sharedBrightnessController"));
    PGCallNumberFlagSetter(brightness, NSSelectorFromString(@"_setBrightnessLevel:showHUD:"), level, 0.0);
    // 3) SBBacklightController.setBacklightLevel:source:（双参数），失败再试单参数版本。
    id backlight = PGSharedInstance(@"SBBacklightController");
    SEL withSource = NSSelectorFromString(@"setBacklightLevel:source:");
    if (backlight && [backlight respondsToSelector:withSource]) {
        PGCallNumberFlagSetter(backlight, withSource, level, 0.0);
    } else {
        PGCallNumberSetter(backlight, NSSelectorFromString(@"setBacklightLevel:"), level);
    }
    // 4) SBDisplayBrightnessController.setBrightnessLevel:（旧路径，保留）。
    PGCallNumberSetter(PGSharedInstance(@"SBDisplayBrightnessController"), NSSelectorFromString(@"setBrightnessLevel:"), level);
    // 5) UIScreen 兜底。
    @try { UIScreen.mainScreen.brightness = level; } @catch (__unused NSException *e) { }
}

@interface PGControlDeckView ()
@property (nonatomic, strong) UISlider *brightnessSlider;
@property (nonatomic, strong) UISlider *volumeSlider;
@property (nonatomic, strong) UIImageView *brightnessIcon;
@property (nonatomic, strong) UIImageView *volumeIcon;
@property (nonatomic, strong) UILabel *brightnessValue;
@property (nonatomic, strong) UILabel *volumeValue;
@property (nonatomic, strong) MPVolumeView *volumeHost;
@property (nonatomic, weak) UISlider *systemVolumeSlider;
@property (nonatomic, strong) UIColor *textColor;
@property (nonatomic, assign) CGFloat scaleFactor;
@property (nonatomic, assign) BOOL userDragging;
@end

@implementation PGControlDeckView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.textColor = UIColor.whiteColor;
    self.scaleFactor = 1.0;

    _brightnessIcon = [self iconViewWithName:@"sun.max.fill" fallback:@"☀"];
    _volumeIcon = [self iconViewWithName:@"speaker.wave.2.fill" fallback:@"🔊"];
    [self addSubview:_brightnessIcon];
    [self addSubview:_volumeIcon];

    _brightnessSlider = [self newSlider];
    _volumeSlider = [self newSlider];
    _brightnessSlider.minimumValue = 0.0f;
    _brightnessSlider.maximumValue = 1.0f;
    _volumeSlider.minimumValue = 0.0f;
    _volumeSlider.maximumValue = 1.0f;
    [_brightnessSlider addTarget:self action:@selector(brightnessChanged:) forControlEvents:UIControlEventValueChanged];
    [_brightnessSlider addTarget:self action:@selector(sliderTouchedDown:) forControlEvents:UIControlEventTouchDown];
    [_brightnessSlider addTarget:self action:@selector(sliderTouchEnded:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [_volumeSlider addTarget:self action:@selector(volumeChanged:) forControlEvents:UIControlEventValueChanged];
    [_volumeSlider addTarget:self action:@selector(sliderTouchedDown:) forControlEvents:UIControlEventTouchDown];
    [_volumeSlider addTarget:self action:@selector(sliderTouchEnded:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self addSubview:_brightnessSlider];
    [self addSubview:_volumeSlider];

    _brightnessValue = [self valueLabel];
    _volumeValue = [self valueLabel];
    [self addSubview:_brightnessValue];
    [self addSubview:_volumeValue];

    [self installVolumeHost];
    [self refreshValues];
    return self;
}

- (UIImageView *)iconViewWithName:(NSString *)name fallback:(NSString *)fallback {
    UIImageView *view = [UIImageView new];
    UIImage *image = [UIImage systemImageNamed:name];
    if (image) {
        view.image = image;
    } else {
        UILabel *label = [UILabel new];
        label.text = fallback;
        label.font = [UIFont systemFontOfSize:12.0];
        label.tag = 0x91;
        [view addSubview:label];
    }
    view.contentMode = UIViewContentModeScaleAspectFit;
    view.tintColor = [UIColor colorWithWhite:1.0 alpha:0.88];
    return view;
}

- (UISlider *)newSlider {
    UISlider *slider = [UISlider new];
    slider.minimumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.92];
    slider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    slider.thumbTintColor = UIColor.whiteColor;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(3.0, 3.0)];
    UIImage *thumb = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIColor colorWithWhite:1.0 alpha:0.98] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0.0, 0.0, 3.0, 3.0)] fill];
    }];
    (void)thumb;
    if (@available(iOS 13.0, *)) {
        UIGraphicsImageRenderer *thumbRenderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(12.0, 12.0)];
        UIImage *dot = [thumbRenderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [[UIColor.whiteColor colorWithAlphaComponent:0.98] setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(1.0, 1.0, 10.0, 10.0)] fill];
        }];
        [slider setThumbImage:dot forState:UIControlStateNormal];
        [slider setThumbImage:dot forState:UIControlStateHighlighted];
    }
    return slider;
}

- (UILabel *)valueLabel {
    UILabel *label = [UILabel new];
    label.textColor = [UIColor colorWithWhite:1.0 alpha:0.90];
    label.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightMedium];
    label.textAlignment = NSTextAlignmentRight;
    label.text = @"50%";
    return label;
}

- (void)installVolumeHost {
    MPVolumeView *host = [[MPVolumeView alloc] initWithFrame:CGRectMake(0.0, 0.0, 20.0, 20.0)];
    // 走 KVC 避免 iOS 13+ 的 deprecation 警告（CI 开了 -Werror）。
    @try { [host setValue:@NO forKey:@"showsRouteButton"]; } @catch (__unused NSException *e) {}
    host.showsVolumeSlider = YES;
    host.alpha = 0.02;
    host.userInteractionEnabled = NO;
    [self addSubview:host];
    [host layoutIfNeeded];
    self.volumeHost = host;
    for (UIView *view in host.subviews) {
        if ([view isKindOfClass:UISlider.class]) { self.systemVolumeSlider = (UISlider *)view; break; }
    }
}

- (UISlider *)currentVolumeSlider {
    if (self.systemVolumeSlider) return self.systemVolumeSlider;
    for (UIView *view in self.volumeHost.subviews) {
        if ([view isKindOfClass:UISlider.class]) { self.systemVolumeSlider = (UISlider *)view; return (UISlider *)view; }
    }
    return nil;
}

- (float)currentVolume {
    UISlider *slider = [self currentVolumeSlider];
    if (slider) return slider.value;
    @try {
        Class cls = NSClassFromString(@"MPMusicPlayerController");
        id player = [cls respondsToSelector:@selector(applicationMusicPlayer)] ? ((id (*)(id, SEL))objc_msgSend)(cls, @selector(applicationMusicPlayer)) : nil;
        if (player && [player respondsToSelector:@selector(volume)]) return ((float (*)(id, SEL))objc_msgSend)(player, @selector(volume));
    } @catch (__unused NSException *exception) { }
    return 0.5f;
}

- (void)setVolume:(float)value {
    value = (float)MIN(1.0, MAX(0.0, value));
    UISlider *slider = [self currentVolumeSlider];
    if (slider) {
        [slider setValue:value animated:NO];
        [slider sendActionsForControlEvents:UIControlEventValueChanged];
        return;
    }
    @try {
        Class cls = NSClassFromString(@"MPMusicPlayerController");
        id player = [cls respondsToSelector:@selector(applicationMusicPlayer)] ? ((id (*)(id, SEL))objc_msgSend)(cls, @selector(applicationMusicPlayer)) : nil;
        if (player && [player respondsToSelector:@selector(setVolume:)]) {
            ((void (*)(id, SEL, float))objc_msgSend)(player, @selector(setVolume:), value);
        }
    } @catch (__unused NSException *exception) { }
}

- (void)refreshValues {
    // 正在拖时不回读，否则读数会把手指按住的值顶回去。
    if (!self.userDragging) {
        float brightness = PGBacklightLevel();
        [self.brightnessSlider setValue:brightness animated:NO];
        self.brightnessValue.text = [NSString stringWithFormat:@"%.0f%%", brightness * 100.0f];
    }

    float volume = [self currentVolume];
    [self.volumeSlider setValue:volume animated:NO];
    self.volumeValue.text = [NSString stringWithFormat:@"%.0f%%", volume * 100.0f];
}

- (void)applyTextColor:(UIColor *)color scale:(CGFloat)scale {
    self.textColor = color ?: UIColor.whiteColor;
    self.scaleFactor = MIN(1.6, MAX(0.7, scale));
    CGFloat fontSize = 11.0 * self.scaleFactor;
    self.brightnessValue.font = [UIFont monospacedDigitSystemFontOfSize:fontSize weight:UIFontWeightMedium];
    self.volumeValue.font = [UIFont monospacedDigitSystemFontOfSize:fontSize weight:UIFontWeightMedium];
    self.brightnessValue.textColor = [color colorWithAlphaComponent:0.90];
    self.volumeValue.textColor = [color colorWithAlphaComponent:0.90];
    self.brightnessIcon.tintColor = [color colorWithAlphaComponent:0.88];
    self.volumeIcon.tintColor = [color colorWithAlphaComponent:0.88];
    self.brightnessSlider.minimumTrackTintColor = [color colorWithAlphaComponent:0.92];
    self.volumeSlider.minimumTrackTintColor = [color colorWithAlphaComponent:0.92];
    self.brightnessSlider.maximumTrackTintColor = [color colorWithAlphaComponent:0.20];
    self.volumeSlider.maximumTrackTintColor = [color colorWithAlphaComponent:0.20];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (width <= 1.0 || height <= 1.0) return;

    CGFloat scale = self.scaleFactor;
    CGFloat rowHeight = height * 0.5;
    CGFloat iconWidth = 20.0 * scale;
    CGFloat valueWidth = 40.0 * scale;
    CGFloat gap = 8.0 * scale;

    for (NSUInteger index = 0; index < 2; index++) {
        CGFloat rowY = rowHeight * index;
        UIImageView *icon = index == 0 ? self.brightnessIcon : self.volumeIcon;
        UISlider *slider = index == 0 ? self.brightnessSlider : self.volumeSlider;
        UILabel *value = index == 0 ? self.brightnessValue : self.volumeValue;
        icon.frame = CGRectMake(0.0, rowY + (rowHeight - iconWidth) * 0.5, iconWidth, iconWidth);
        CGFloat sliderX = iconWidth + gap;
        slider.frame = CGRectMake(sliderX, rowY + (rowHeight - 26.0) * 0.5,
                                  MAX(20.0, width - sliderX - valueWidth - gap), 26.0);
        value.frame = CGRectMake(width - valueWidth, rowY + (rowHeight - 16.0) * 0.5, valueWidth, 16.0);
    }
}

- (void)sliderTouchedDown:(UISlider *)slider {
    self.userDragging = YES;
    if (self.onInteract) self.onInteract(YES);
}

- (void)sliderTouchEnded:(UISlider *)slider {
    self.userDragging = NO;
    if (self.onInteract) self.onInteract(NO);
}

- (void)brightnessChanged:(UISlider *)slider {
    PGSetBacklightLevel(slider.value);
    self.brightnessValue.text = [NSString stringWithFormat:@"%.0f%%", slider.value * 100.0f];
    if (self.onValueChanged) self.onValueChanged();
}

- (void)volumeChanged:(UISlider *)slider {
    [self setVolume:slider.value];
    self.volumeValue.text = [NSString stringWithFormat:@"%.0f%%", slider.value * 100.0f];
    if (self.onValueChanged) self.onValueChanged();
}

@end
