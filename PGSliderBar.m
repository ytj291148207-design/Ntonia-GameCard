#import "PGSliderBar.h"
#import <QuartzCore/QuartzCore.h>
#import <AudioToolbox/AudioToolbox.h>
#import <math.h>

static const CGFloat PGSliderTrackHeight = 4.0;
static const CGFloat PGSliderThumbDiameter = 24.0;

#pragma mark - 共用触觉反馈

/// 常驻一个 Light 反馈器：设置页和卡片用的是同一个对象、同一套时序，
/// 拖动时"每跨 1 个整数刻度震一下"，松手/按下前先 prepare，震感不会迟到。
static UIImpactFeedbackGenerator *PGSliderSharedHapticGenerator(void) {
    static UIImpactFeedbackGenerator *generator;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    });
    return generator;
}

void PGSliderPrepareHaptic(void) {
    if (![NSThread isMainThread]) return;
    [PGSliderSharedHapticGenerator() prepare];
}

/// 滑块音效开关：每 0.5 秒回读一次偏好，设置页里刚拨的开关立刻生效，
/// 又不会每跨一格都去碰一次 CFPreferences。
static BOOL PGSliderSoundEnabled(void) {
    static BOOL enabled = YES;
    static CFTimeInterval checkedAt = 0.0;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - checkedAt > 0.5) {
        checkedAt = now;
        CFPropertyListRef value = CFPreferencesCopyAppValue(CFSTR("SliderSoundEnabled"),
                                                           CFSTR("com.netskao.perfectgrabber"));
        NSNumber *number = CFBridgingRelease(value);
        enabled = number ? number.boolValue : YES;
    }
    return enabled;
}

/// 一声很轻的 "哒"：系统 Tock，和触觉同一拍触发。
/// 35ms 内只响一次 —— 快速拖动时几十格连发会糊成噪音，也会拖慢主线程。
static void PGSliderPlayTickSound(void) {
    static CFTimeInterval lastPlayedAt = 0.0;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - lastPlayedAt < 0.035) return;
    lastPlayedAt = now;
    if (!PGSliderSoundEnabled()) return;
    AudioServicesPlaySystemSound(1104);
}

void PGSliderImpactHaptic(void) {
    if (![NSThread isMainThread]) return;
    UIImpactFeedbackGenerator *generator = PGSliderSharedHapticGenerator();
    [generator impactOccurred];
    [generator prepare];
    PGSliderPlayTickSound();
}

/// 细轨道：4pt 高的圆头色条，横向可拉伸。
static UIImage *PGSliderTrackImage(UIColor *color) {
    CGSize size = CGSizeMake(10.0, PGSliderTrackHeight);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [color setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0.0, 0.0, size.width, size.height)
                                    cornerRadius:PGSliderTrackHeight * 0.5] fill];
    }];
    return [image resizableImageWithCapInsets:UIEdgeInsetsMake(0.0, 5.0, 0.0, 5.0)];
}

/// 大白圆点：带柔和投影，跟参考图一致。图片四周留出投影空间。
static UIImage *PGSliderThumbImage(BOOL highlighted) {
    const CGFloat shadowPadding = 5.0;
    CGFloat side = PGSliderThumbDiameter + shadowPadding * 2.0;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef ctx = context.CGContext;
        CGRect circle = CGRectMake(shadowPadding, shadowPadding, PGSliderThumbDiameter, PGSliderThumbDiameter);
        CGContextSaveGState(ctx);
        CGContextSetShadowWithColor(ctx, CGSizeMake(0.0, 1.5), 3.0,
                                    [UIColor colorWithWhite:0.0 alpha:0.32].CGColor);
        [[UIColor whiteColor] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:circle] fill];
        CGContextRestoreGState(ctx);
        if (highlighted) {
            [[UIColor colorWithWhite:0.94 alpha:1.0] setFill];
            [[UIBezierPath bezierPathWithOvalInRect:circle] fill];
        }
    }];
}

@interface PGSliderBar ()
@property (nonatomic, strong) UIView *capsuleView;
@property (nonatomic, strong) UIButton *minusButton;
@property (nonatomic, strong) UIButton *plusButton;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) UILabel *valueLabel;
@property (nonatomic, assign) BOOL didBuild;
@property (nonatomic, assign) NSInteger lastStepIndex;
@end

@implementation PGSliderBar

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _minimumValue = 0.0;
        _maximumValue = 1.0;
        _stepInterval = 1.0;
        _contentScale = 1.0;
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = YES;
        [self buildSubviews];
    }
    return self;
}

- (void)buildSubviews {
    if (self.didBuild) return;
    self.didBuild = YES;

    _capsuleView = [UIView new];
    _capsuleView.userInteractionEnabled = NO;
    _capsuleView.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:_capsuleView];

    _minusButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_minusButton setImage:[UIImage systemImageNamed:@"minus"] forState:UIControlStateNormal];
    [_minusButton addTarget:self action:@selector(stepDown) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_minusButton];

    _plusButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_plusButton setImage:[UIImage systemImageNamed:@"plus"] forState:UIControlStateNormal];
    [_plusButton addTarget:self action:@selector(stepUp) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_plusButton];

    _slider = [UISlider new];
    _slider.continuous = YES;
    _slider.minimumValue = (float)self.minimumValue;
    _slider.maximumValue = (float)self.maximumValue;
    [_slider setMinimumTrackImage:PGSliderTrackImage([UIColor colorWithRed:0.0 green:0.48 blue:1.0 alpha:1.0])
                         forState:UIControlStateNormal];
    [_slider setMaximumTrackImage:PGSliderTrackImage([UIColor colorWithWhite:0.78 alpha:1.0])
                         forState:UIControlStateNormal];
    [_slider setThumbImage:PGSliderThumbImage(NO) forState:UIControlStateNormal];
    [_slider setThumbImage:PGSliderThumbImage(YES) forState:UIControlStateHighlighted];
    [_slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self action:@selector(sliderTouchDown:) forControlEvents:UIControlEventTouchDown];
    [_slider addTarget:self action:@selector(sliderTouchUp:)
      forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self addSubview:_slider];

    _valueLabel = [UILabel new];
    _valueLabel.textAlignment = NSTextAlignmentRight;
    _valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
    _valueLabel.text = @"0";
    [self addSubview:_valueLabel];

    [self applyStyle];
}

- (void)applyStyle {
    CGFloat scale = self.contentScale;
    if (self.darkStyle) {
        self.capsuleView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.13];
        self.capsuleView.layer.borderWidth = 1.0 / MAX(UIScreen.mainScreen.scale, 1.0);
        self.capsuleView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
        self.valueLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
        self.minusButton.tintColor = [UIColor colorWithWhite:1.0 alpha:0.80];
        self.plusButton.tintColor = [UIColor colorWithWhite:1.0 alpha:0.80];
        [_slider setMinimumTrackImage:PGSliderTrackImage([UIColor colorWithWhite:1.0 alpha:0.95]) forState:UIControlStateNormal];
        [_slider setMaximumTrackImage:PGSliderTrackImage([UIColor colorWithWhite:1.0 alpha:0.24]) forState:UIControlStateNormal];
    } else {
        UIColor *fill = [UIColor colorWithWhite:0.94 alpha:1.0];
        UIColor *border = [UIColor colorWithWhite:0.86 alpha:1.0];
        if (@available(iOS 13.0, *)) {
            fill = UIColor.systemGray6Color;
            border = UIColor.separatorColor;
        }
        self.capsuleView.backgroundColor = fill;
        self.capsuleView.layer.borderWidth = 1.0 / MAX(UIScreen.mainScreen.scale, 1.0);
        self.capsuleView.layer.borderColor = border.CGColor;
        self.valueLabel.textColor = UIColor.labelColor;
        self.minusButton.tintColor = [UIColor.secondaryLabelColor colorWithAlphaComponent:0.9];
        self.plusButton.tintColor = [UIColor.secondaryLabelColor colorWithAlphaComponent:0.9];
        [_slider setMinimumTrackImage:PGSliderTrackImage([UIColor colorWithRed:0.0 green:0.48 blue:1.0 alpha:1.0]) forState:UIControlStateNormal];
        [_slider setMaximumTrackImage:PGSliderTrackImage([[UIColor systemGrayColor] colorWithAlphaComponent:0.35]) forState:UIControlStateNormal];
    }
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:12.0 * scale
                                                                                       weight:UIImageSymbolWeightBold];
    [self.minusButton setPreferredSymbolConfiguration:config forImageInState:UIControlStateNormal];
    [self.plusButton setPreferredSymbolConfiguration:config forImageInState:UIControlStateNormal];
    self.valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 * scale weight:UIFontWeightSemibold];
    [self setNeedsLayout];
}

- (void)setContentScale:(CGFloat)contentScale {
    _contentScale = MAX(0.75, MIN(1.6, contentScale));
    [self applyStyle];
}

- (void)setDarkStyle:(BOOL)darkStyle {
    _darkStyle = darkStyle;
    [self applyStyle];
}

- (void)setCompact:(BOOL)compact {
    _compact = compact;
    self.minusButton.hidden = compact;
    self.plusButton.hidden = compact;
    [self setNeedsLayout];
}

- (void)setMinimumValue:(double)minimumValue {
    _minimumValue = minimumValue;
    if (_maximumValue < minimumValue) _maximumValue = minimumValue;
    if (self.showsPercent) self.stepInterval = (_maximumValue <= 2.0) ? 0.01 : 1.0;
    self.slider.maximumValue = (float)_maximumValue;
    self.slider.minimumValue = (float)_minimumValue;
    [self setValue:(double)self.slider.value];
}

- (void)setMaximumValue:(double)maximumValue {
    _maximumValue = maximumValue;
    if (_minimumValue > maximumValue) _minimumValue = maximumValue;
    if (self.showsPercent) self.stepInterval = (_maximumValue <= 2.0) ? 0.01 : 1.0;
    self.slider.minimumValue = (float)_minimumValue;
    self.slider.maximumValue = (float)_maximumValue;
    [self setValue:(double)self.slider.value];
}

- (void)setStepInterval:(double)stepInterval {
    _stepInterval = isfinite(stepInterval) && stepInterval > 0.0 ? stepInterval : 1.0;
    [self setValue:(double)self.slider.value];
}

- (NSInteger)stepIndexForValue:(double)value {
    if (self.stepInterval <= 0.0) return 0;
    return (NSInteger)llround((value - self.minimumValue) / self.stepInterval);
}

- (double)quantizedValue:(double)value {
    double upper = MAX(self.minimumValue, self.maximumValue);
    double clamped = MIN(upper, MAX(self.minimumValue, isfinite(value) ? value : self.minimumValue));
    if (self.stepInterval > 0.0) {
        clamped = self.minimumValue + (double)[self stepIndexForValue:clamped] * self.stepInterval;
    }
    return MIN(upper, MAX(self.minimumValue, clamped));
}

- (void)setShowsPercent:(BOOL)showsPercent {
    _showsPercent = showsPercent;
    self.stepInterval = (showsPercent && self.maximumValue <= 1.0) ? 0.01 : 1.0;
    [self updateValueText];
}

- (double)value { return (double)self.slider.value; }

- (void)setValue:(double)value { [self setValue:value animated:NO]; }

- (void)setValue:(double)value animated:(BOOL)animated {
    double quantized = [self quantizedValue:value];
    [self.slider setValue:(float)quantized animated:animated];
    self.lastStepIndex = [self stepIndexForValue:quantized];
    [self updateValueText];
}

- (NSString *)valueText {
    double value = [self value];
    if (self.showsPercent) {
        // 比例型快速调节控件范围为 0–1，设置页整数百分比范围则为 0–100。
        double percent = self.maximumValue > 2.0 ? value : value * 100.0;
        return [NSString stringWithFormat:@"%.0f%%", percent];
    }
    return [NSString stringWithFormat:@"%.0f", value];
}

- (void)updateValueText {
    self.valueLabel.text = [self valueText];
}

#pragma mark - Actions

- (void)sliderTouchDown:(UISlider *)slider {
    PGSliderPrepareHaptic();
    self.lastStepIndex = [self stepIndexForValue:slider.value];
    if (self.onEditingChanged) self.onEditingChanged(YES);
}

- (void)sliderTouchUp:(UISlider *)slider {
    if (self.onEditingChanged) self.onEditingChanged(NO);
}

- (void)sliderChanged:(UISlider *)slider {
    double value = [self quantizedValue:slider.value];
    [slider setValue:(float)value animated:NO];
    NSInteger step = [self stepIndexForValue:value];
    if (step != self.lastStepIndex) PGSliderImpactHaptic();
    self.lastStepIndex = step;
    [self updateValueText];
    if (self.onValueChanged) self.onValueChanged(value);
}

/// 每次按 ± 只走一个整数（百分比类按 1%），避免小数步进。
- (void)stepBy:(double)direction {
    double step = self.stepInterval > 0.0 ? self.stepInterval : 1.0;
    double current = [self quantizedValue:self.value];
    [self setValue:current + (direction < 0.0 ? -step : step)];
    PGSliderImpactHaptic();
    if (self.onValueChanged) self.onValueChanged([self value]);
}

- (void)stepDown { [self stepBy:-1.0]; }
- (void)stepUp { [self stepBy:1.0]; }

#pragma mark - Layout

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (width < 2.0 || height < 2.0) return;
    CGFloat scale = self.contentScale;

    self.capsuleView.frame = self.bounds;
    self.capsuleView.layer.cornerRadius = height * 0.5;

    CGFloat valueWidth = (self.compact ? 40.0 : 46.0) * scale;
    CGFloat sidePad = (self.compact ? 5.0 : 6.0) * scale;
    CGFloat buttonWidth = 24.0 * scale;
    CGFloat itemGap = 2.0 * scale;

    CGFloat sliderX;
    CGFloat sliderWidth;
    if (self.compact) {
        // 紧凑版：没有 ± 按钮，轨道从左边距一直铺到数值前面。
        sliderX = sidePad;
        sliderWidth = MAX(24.0, width - sidePad * 2.0 - valueWidth - 4.0 * scale);
        self.minusButton.frame = CGRectZero;
        self.plusButton.frame = CGRectZero;
    } else {
        sliderX = sidePad + buttonWidth + itemGap;
        CGFloat sliderRight = width - sidePad - valueWidth - buttonWidth - itemGap;
        sliderWidth = MAX(24.0, sliderRight - sliderX);
        CGFloat buttonY = (height - buttonWidth) * 0.5;
        self.minusButton.frame = CGRectMake(sidePad, buttonY, buttonWidth, buttonWidth);
        self.plusButton.frame = CGRectMake(sliderX + sliderWidth + itemGap, buttonY, buttonWidth, buttonWidth);
    }
    self.slider.frame = CGRectMake(sliderX, 0.0, sliderWidth, height);
    self.valueLabel.frame = CGRectMake(width - sidePad - valueWidth, 0.0, valueWidth, height);
}

@end
