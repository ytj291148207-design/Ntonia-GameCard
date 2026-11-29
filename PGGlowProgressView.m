#import "PGGlowProgressView.h"
#import <QuartzCore/QuartzCore.h>

static const CGFloat PGGlowTrackHeight = 5.0;
static const CGFloat PGGlowThumbSize = 13.0;

@implementation PGGlowProgressView {
    CAGradientLayer *_trackLayer;
    CAGradientLayer *_fillLayer;
    CALayer *_fillMask;
    CAGradientLayer *_sheenLayer;
    CAGradientLayer *_sparkLayer;
    CALayer *_sparkMask;
    CALayer *_thumbLayer;
    CALayer *_thumbHalo;
    CALayer *_trackContainer;
    BOOL _sheenRunning;
    BOOL _tracking;
    float _progress;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.userInteractionEnabled = YES;

    _trackContainer = [CALayer layer];
    _trackContainer.masksToBounds = YES;
    [self.layer addSublayer:_trackContainer];

    _trackLayer = [CAGradientLayer layer];
    _trackLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.16].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.26].CGColor];
    _trackLayer.startPoint = CGPointMake(0.0, 0.5);
    _trackLayer.endPoint = CGPointMake(1.0, 0.5);
    [_trackContainer addSublayer:_trackLayer];

    _fillLayer = [CAGradientLayer layer];
    _fillLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.92].CGColor,
                          (id)[UIColor colorWithRed:0.62 green:0.93 blue:1.0 alpha:1.0].CGColor,
                          (id)[UIColor colorWithWhite:1.0 alpha:0.96].CGColor];
    _fillLayer.locations = @[@0.0, @0.62, @1.0];
    _fillLayer.startPoint = CGPointMake(0.0, 0.5);
    _fillLayer.endPoint = CGPointMake(1.0, 0.5);
    _fillMask = [CALayer layer];
    _fillMask.backgroundColor = UIColor.whiteColor.CGColor;
    _fillLayer.mask = _fillMask;
    [_trackContainer addSublayer:_fillLayer];

    // 扫光带：比轨道高的柔光，横向循环平移，制造“流动”观感。
    _sheenLayer = [CAGradientLayer layer];
    _sheenLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.85].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
    _sheenLayer.locations = @[@0.0, @0.5, @1.0];
    _sheenLayer.startPoint = CGPointMake(0.0, 0.5);
    _sheenLayer.endPoint = CGPointMake(1.0, 0.5);
    _sheenLayer.compositingFilter = @"plusLighter";
    [_trackContainer addSublayer:_sheenLayer];

    // 高速火花：只在已播放段内移动的一条窄亮带，比宽扫光更快更“闪”。
    _sparkLayer = [CAGradientLayer layer];
    _sparkLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.95].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
    _sparkLayer.locations = @[@0.0, @0.5, @1.0];
    _sparkLayer.startPoint = CGPointMake(0.0, 0.5);
    _sparkLayer.endPoint = CGPointMake(1.0, 0.5);
    _sparkLayer.compositingFilter = @"plusLighter";
    _sparkMask = [CALayer layer];
    _sparkMask.backgroundColor = UIColor.whiteColor.CGColor;
    _sparkLayer.mask = _sparkMask;
    [_trackContainer addSublayer:_sparkLayer];

    _thumbHalo = [CALayer layer];
    _thumbHalo.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.30].CGColor;
    _thumbHalo.shadowColor = UIColor.whiteColor.CGColor;
    _thumbHalo.shadowOpacity = 0.85;
    _thumbHalo.shadowRadius = 5.0;
    _thumbHalo.shadowOffset = CGSizeZero;
    [self.layer addSublayer:_thumbHalo];

    _thumbLayer = [CALayer layer];
    _thumbLayer.backgroundColor = UIColor.whiteColor.CGColor;
    _thumbLayer.shadowColor = [UIColor colorWithRed:0.55 green:0.90 blue:1.0 alpha:1.0].CGColor;
    _thumbLayer.shadowOpacity = 0.9;
    _thumbLayer.shadowRadius = 4.0;
    _thumbLayer.shadowOffset = CGSizeZero;
    [self.layer addSublayer:_thumbLayer];

    [self setProgress:0.0 animated:NO];
    return self;
}

- (void)dealloc {
    [_sheenLayer removeAllAnimations];
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.alpha = enabled ? 1.0 : 0.55;
}

- (float)progress { return _progress; }

- (void)setProgress:(float)progress { [self setProgress:progress animated:NO]; }

- (void)setProgress:(float)progress animated:(BOOL)animated {
    progress = (float)MIN(1.0, MAX(0.0, isfinite(progress) ? progress : 0.0));
    if (fabsf(progress - _progress) < 0.0005f && !animated) { [self setNeedsLayout]; return; }
    _progress = progress;
    if (animated) {
        [CATransaction begin];
        [CATransaction setAnimationDuration:0.18];
        [self layoutLayers];
        [CATransaction commit];
    } else {
        [self layoutLayers];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self layoutLayers];
}

- (void)layoutLayers {
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (width <= 1.0 || height <= 1.0) return;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    CGFloat trackY = floor((height - PGGlowTrackHeight) * 0.5);
    _trackContainer.frame = CGRectMake(0.0, trackY, width, PGGlowTrackHeight);
    _trackContainer.cornerRadius = PGGlowTrackHeight * 0.5;

    _trackLayer.frame = _trackContainer.bounds;
    _trackLayer.cornerRadius = PGGlowTrackHeight * 0.5;

    _fillLayer.frame = _trackContainer.bounds;
    CGFloat filled = MAX(0.0, width * _progress);
    _fillMask.frame = CGRectMake(0.0, 0.0, filled, PGGlowTrackHeight);

    const CGFloat sheenWidth = MAX(44.0, width * 0.34);
    _sheenLayer.frame = CGRectMake(0.0, -2.0, sheenWidth, PGGlowTrackHeight + 4.0);

    const CGFloat sparkWidth = MAX(18.0, width * 0.10);
    _sparkLayer.frame = CGRectMake(0.0, 0.0, sparkWidth, PGGlowTrackHeight);
    _sparkMask.frame = CGRectMake(0.0, 0.0, filled, PGGlowTrackHeight);

    CGFloat thumbY = (height - PGGlowThumbSize) * 0.5;
    CGFloat thumbX = MIN(MAX(0.0, filled - PGGlowThumbSize * 0.5), width - PGGlowThumbSize);
    _thumbLayer.frame = CGRectMake(thumbX, thumbY, PGGlowThumbSize, PGGlowThumbSize);
    _thumbLayer.cornerRadius = PGGlowThumbSize * 0.5;
    CGFloat halo = PGGlowThumbSize * 1.85;
    _thumbHalo.frame = CGRectMake(thumbX + (PGGlowThumbSize - halo) * 0.5,
                                  thumbY + (PGGlowThumbSize - halo) * 0.5, halo, halo);
    _thumbHalo.cornerRadius = halo * 0.5;
    _thumbLayer.hidden = _progress <= 0.0001;
    _thumbHalo.hidden = _progress <= 0.0001;

    [CATransaction commit];

    [self updateSheenAnimationWithWidth:width sheenWidth:sheenWidth];
}

- (void)updateSheenAnimationWithWidth:(CGFloat)width sheenWidth:(CGFloat)sheenWidth {
    if (_sheenRunning && [_sheenLayer animationForKey:@"pg.sheen"]) return;
    if (width <= 1.0) return;
    CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"position.x"];
    slide.fromValue = @(-sheenWidth * 0.5);
    slide.toValue = @(width + sheenWidth * 0.5);
    slide.duration = 2.6;
    slide.repeatCount = HUGE_VALF;
    slide.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [_sheenLayer addAnimation:slide forKey:@"pg.sheen"];

    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @0.55;
    pulse.toValue = @1.0;
    pulse.duration = 1.3;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_sheenLayer addAnimation:pulse forKey:@"pg.pulse"];

    // 火花沿轨道快速掠过（超出已播放段的部分被遮罩裁掉）。
    CABasicAnimation *spark = [CABasicAnimation animationWithKeyPath:@"position.x"];
    spark.fromValue = @(-sheenWidth * 0.3);
    spark.toValue = @(width + sheenWidth * 0.3);
    spark.duration = 1.55;
    spark.repeatCount = HUGE_VALF;
    spark.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_sparkLayer addAnimation:spark forKey:@"pg.spark"];

    // 光点呼吸：外圈光晕一胀一缩，静止时也有生命感。
    if (![_thumbHalo animationForKey:@"pg.haloScale"]) {
        CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        scale.fromValue = @0.86;
        scale.toValue = @1.18;
        scale.duration = 1.25;
        scale.autoreverses = YES;
        scale.repeatCount = HUGE_VALF;
        scale.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [_thumbHalo addAnimation:scale forKey:@"pg.haloScale"];
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @0.45;
        fade.toValue = @0.95;
        fade.duration = 1.25;
        fade.autoreverses = YES;
        fade.repeatCount = HUGE_VALF;
        fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [_thumbHalo addAnimation:fade forKey:@"pg.haloFade"];
    }

    // 填充渐变缓慢变色：白 → 冰蓝 → 淡紫 → 白。
    if (![_fillLayer animationForKey:@"pg.hueShift"]) {
        NSArray *paletteA = @[(id)[UIColor colorWithWhite:1.0 alpha:0.92].CGColor,
                              (id)[UIColor colorWithRed:0.62 green:0.93 blue:1.0 alpha:1.0].CGColor,
                              (id)[UIColor colorWithWhite:1.0 alpha:0.96].CGColor];
        NSArray *paletteB = @[(id)[UIColor colorWithRed:0.70 green:0.86 blue:1.0 alpha:0.95].CGColor,
                              (id)[UIColor colorWithRed:0.86 green:0.72 blue:1.0 alpha:1.0].CGColor,
                              (id)[UIColor colorWithRed:0.62 green:0.96 blue:0.95 alpha:0.98].CGColor];
        CAKeyframeAnimation *shift = [CAKeyframeAnimation animationWithKeyPath:@"colors"];
        shift.values = @[paletteA, paletteB, paletteA];
        shift.duration = 5.6;
        shift.repeatCount = HUGE_VALF;
        shift.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [_fillLayer addAnimation:shift forKey:@"pg.hueShift"];
    }
    _sheenRunning = YES;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        [_sheenLayer removeAllAnimations];
        [_sparkLayer removeAllAnimations];
        [_thumbHalo removeAllAnimations];
        [_fillLayer removeAllAnimations];
        _sheenRunning = NO;
    } else {
        [self setNeedsLayout];
    }
}

#pragma mark - Touches

- (float)progressForPoint:(CGPoint)point {
    CGFloat width = CGRectGetWidth(self.bounds);
    if (width <= 1.0) return 0.0f;
    return (float)MIN(1.0, MAX(0.0, point.x / width));
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!self.isEnabled) return;
    _tracking = YES;
    float value = [self progressForPoint:[touches.anyObject locationInView:self]];
    [self setProgress:value animated:NO];
    if (self.onSeekBegan) self.onSeekBegan(value);
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_tracking || !self.isEnabled) return;
    float value = [self progressForPoint:[touches.anyObject locationInView:self]];
    [self setProgress:value animated:NO];
    if (self.onSeekChanged) self.onSeekChanged(value);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_tracking) return;
    _tracking = NO;
    if (!self.isEnabled) return;
    float value = [self progressForPoint:[touches.anyObject locationInView:self]];
    [self setProgress:value animated:NO];
    if (self.onSeekEnded) self.onSeekEnded(value);
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_tracking) return;
    _tracking = NO;
    if (self.onSeekEnded) self.onSeekEnded(self.progress);
}

@end
