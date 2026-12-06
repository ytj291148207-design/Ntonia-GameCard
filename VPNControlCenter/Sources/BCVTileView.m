#import "BCVTileView.h"
#import "BCVTheme.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

// 彗星头部停在右上角（-48°），尾巴从左上方向头部收拢。
static const CGFloat kBCVRestAngle = -0.84;
static const CGFloat kBCVTailSpan = 2.20;          // ≈ 126°
static const NSTimeInterval kBCVIdleOrbitDuration = 18.0;
static const NSTimeInterval kBCVBusyOrbitDuration = 1.05;

static id BCVCGColor(CGColorRef color) {
    return (__bridge id)color;
}

static void BCVSetLayerValue(CALayer *layer, NSString *keyPath, id value,
                             BOOL animated, CFTimeInterval duration) {
    id oldValue = nil;
    @try { oldValue = [layer valueForKeyPath:keyPath]; } @catch (NSException *exception) {}
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try { [layer setValue:value forKeyPath:keyPath]; } @catch (NSException *exception) {}
    [CATransaction commit];

    if (!animated || !oldValue || !BCVAnimationsAllowed()) return;
    CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:keyPath];
    animation.fromValue = oldValue;
    animation.toValue = value;
    animation.duration = duration;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [layer addAnimation:animation forKey:keyPath];
}

@interface BCVTileView ()
@property (nonatomic, assign, readwrite) BOOL connected;
@property (nonatomic, assign, readwrite) BOOL busy;
@property (nonatomic, assign) BOOL targetOn;
@property (nonatomic, assign) BOOL motionEnabled;
@end

@implementation BCVTileView {
    UIVisualEffectView *_glassView;
    UIView *_tintView;
    CAGradientLayer *_surfaceGradient;
    UIView *_shakeHost;
    UIView *_pressView;
    UIView *_glyphView;
    UIImageView *_globeImageView;

    CAShapeLayer *_orbitTrack;
    CAShapeLayer *_pulseRing;
    CAShapeLayer *_globeFill;
    CAShapeLayer *_globe;

    // 彗星：整个 layer 绕中心旋转，内部包含拖尾渐变、头部柔光、亮点。
    CALayer *_cometLayer;
    CAGradientLayer *_tailGradient;
    CAShapeLayer *_tailMask;
    CAGradientLayer *_headHalo;
    CALayer *_headDot;
    CALayer *_headCore;

    CGSize _lastGlyphSize;
    NSUInteger _animationToken;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) [self bcv_commonInit];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) [self bcv_commonInit];
    return self;
}

- (void)bcv_commonInit {
    self.backgroundColor = [UIColor clearColor];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.accessibilityLabel = @"VPN 切换";
    self.accessibilityHint = @"轻点开关 VPN，长按选择 VPN";
    self.layer.masksToBounds = YES;
    self.layer.borderWidth = 0.8 / UIScreen.mainScreen.scale;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.motionEnabled = YES;

    // 系统模块那种玻璃底：深色 chrome 材质 + 轻微暗色叠层。
    _glassView = [[UIVisualEffectView alloc] initWithEffect:
                   [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    _glassView.userInteractionEnabled = NO;
    _glassView.layer.cornerCurve = kCACornerCurveContinuous;
    _glassView.layer.masksToBounds = YES;
    [self addSubview:_glassView];

    // 已连接时叠一层蓝色玻璃，未连接时完全透明。
    _tintView = [[UIView alloc] initWithFrame:self.bounds];
    _tintView.userInteractionEnabled = NO;
    _tintView.backgroundColor = [UIColor clearColor];
    [self addSubview:_tintView];

    _surfaceGradient = [CAGradientLayer layer];
    _surfaceGradient.startPoint = CGPointMake(0.5, 0.0);
    _surfaceGradient.endPoint = CGPointMake(0.5, 1.0);
    _surfaceGradient.colors = @[(id)[BCVColor(0x2F7BFF, 0.46) CGColor],
                                (id)[BCVColor(0x0A6CFF, 0.30) CGColor]];
    _surfaceGradient.opacity = 0.0;
    [_tintView.layer addSublayer:_surfaceGradient];

    _shakeHost = [[UIView alloc] initWithFrame:self.bounds];
    _shakeHost.userInteractionEnabled = NO;
    [self addSubview:_shakeHost];

    _pressView = [[UIView alloc] initWithFrame:self.bounds];
    _pressView.userInteractionEnabled = NO;
    [_shakeHost addSubview:_pressView];

    _glyphView = [[UIView alloc] initWithFrame:CGRectZero];
    _glyphView.userInteractionEnabled = NO;
    [_pressView addSubview:_glyphView];

    _orbitTrack = [CAShapeLayer layer];
    _orbitTrack.fillColor = [UIColor clearColor].CGColor;
    _orbitTrack.lineWidth = 1.0;
    _orbitTrack.lineCap = kCALineCapRound;
    [_glyphView.layer addSublayer:_orbitTrack];

    _pulseRing = [CAShapeLayer layer];
    _pulseRing.fillColor = [UIColor clearColor].CGColor;
    _pulseRing.strokeColor = BCVAccentBrightColor().CGColor;
    _pulseRing.lineWidth = 1.1;
    _pulseRing.opacity = 0.0;
    [_glyphView.layer addSublayer:_pulseRing];

    _globeFill = [CAShapeLayer layer];
    _globeFill.strokeColor = [UIColor clearColor].CGColor;
    [_glyphView.layer addSublayer:_globeFill];

    _globe = [CAShapeLayer layer];
    _globe.fillColor = [UIColor clearColor].CGColor;
    _globe.lineWidth = 1.65;
    _globe.lineCap = kCALineCapRound;
    _globe.lineJoin = kCALineJoinRound;
    _globe.hidden = YES;
    _globeFill.hidden = YES;
    [_glyphView.layer addSublayer:_globe];

    // 地球 logo 改用线稿图片（图三的地球，去掉箭头/轨道）。
    _globeImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _globeImageView.contentMode = UIViewContentModeScaleAspectFit;
    _globeImageView.userInteractionEnabled = NO;
    NSBundle *bundle = [NSBundle bundleForClass:self.class];
    NSString *globePath = [bundle pathForResource:@"GlobeGlyph@3x" ofType:@"png"];
    UIImage *globe = globePath ? [UIImage imageWithContentsOfFile:globePath] : nil;
    if (!globe) {
        globe = [UIImage imageNamed:@"GlobeGlyph" inBundle:bundle compatibleWithTraitCollection:nil];
    }
    if (!globe) globe = [UIImage systemImageNamed:@"globe.americas"];
    _globeImageView.image = [globe imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    _globeImageView.tintColor = [UIColor whiteColor];
    [_glyphView addSubview:_globeImageView];

    _cometLayer = [CALayer layer];
    _cometLayer.anchorPoint = CGPointMake(0.5, 0.5);
    _cometLayer.transform = CATransform3DMakeRotation(kBCVRestAngle, 0, 0, 1);
    _cometLayer.opacity = 0.0;
    [_glyphView.layer addSublayer:_cometLayer];

    _tailGradient = [CAGradientLayer layer];
    _tailGradient.startPoint = CGPointMake(0.30, 0.20);
    _tailGradient.endPoint = CGPointMake(0.95, 0.50);
    _tailGradient.colors = @[(id)[BCVAccentColor() colorWithAlphaComponent:0.0].CGColor,
                             (id)[BCVAccentColor() colorWithAlphaComponent:0.10].CGColor,
                             (id)[BCVAccentColor() colorWithAlphaComponent:0.55].CGColor,
                             (id)[BCVAccentBrightColor() colorWithAlphaComponent:1.0].CGColor];
    _tailGradient.locations = @[@0.0, @0.18, @0.62, @1.0];
    [_cometLayer addSublayer:_tailGradient];

    _tailMask = [CAShapeLayer layer];
    _tailMask.fillColor = [UIColor whiteColor].CGColor;
    _tailMask.strokeColor = [UIColor clearColor].CGColor;
    _tailGradient.mask = _tailMask;

    _headHalo = [CAGradientLayer layer];
    _headHalo.type = kCAGradientLayerRadial;
    _headHalo.startPoint = CGPointMake(0.5, 0.5);
    _headHalo.endPoint = CGPointMake(1.0, 1.0);
    _headHalo.colors = @[(id)[BCVAccentBrightColor() colorWithAlphaComponent:0.62].CGColor,
                         (id)[BCVAccentColor() colorWithAlphaComponent:0.20].CGColor,
                         (id)[BCVAccentColor() colorWithAlphaComponent:0.0].CGColor];
    _headHalo.locations = @[@0.0, @0.42, @1.0];
    _headHalo.opacity = 0.0;
    [_cometLayer addSublayer:_headHalo];

    _headDot = [CALayer layer];
    _headDot.backgroundColor = BCVAccentBrightColor().CGColor;
    _headDot.cornerRadius = 1.75;
    [_cometLayer addSublayer:_headDot];

    _headCore = [CALayer layer];
    _headCore.backgroundColor = [UIColor whiteColor].CGColor;
    _headCore.cornerRadius = 0.75;
    [_cometLayer addSublayer:_headCore];

    [self bcv_applyPaletteAnimated:NO];
    [self setNeedsLayout];
}

#pragma mark - 布局

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGFloat side = MIN(CGRectGetWidth(bounds), CGRectGetHeight(bounds));
    if (side <= 0.0) return;

    CGFloat radius = MIN(18.0, MAX(13.0, side * 0.265));
    self.layer.cornerRadius = radius;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _glassView.frame = bounds;
    _glassView.layer.cornerRadius = radius;
    _tintView.frame = bounds;
    _surfaceGradient.frame = _tintView.bounds;
    [CATransaction commit];

    _shakeHost.frame = bounds;
    _pressView.frame = _shakeHost.bounds;

    CGFloat glyphSide = round(side * 0.72);
    _glyphView.bounds = CGRectMake(0, 0, glyphSide, glyphSide);
    _glyphView.center = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));

    if (!CGSizeEqualToSize(_lastGlyphSize, _glyphView.bounds.size)) {
        _lastGlyphSize = _glyphView.bounds.size;
        [self bcv_rebuildPaths];
    }
}

- (void)bcv_rebuildPaths {
    CGSize size = _glyphView.bounds.size;
    CGFloat side = MIN(size.width, size.height);
    if (side <= 0.0) return;
    CGPoint center = CGPointMake(size.width / 2.0, size.height / 2.0);

    CGFloat globeRadius = side * 0.205;
    CGFloat orbitRadius = side * 0.470;

    _globe.lineWidth = MAX(1.4, side * 0.036);
    _orbitTrack.lineWidth = MAX(0.9, side * 0.022);
    _pulseRing.lineWidth = MAX(0.9, side * 0.026);

    CGRect globeRect = CGRectMake(center.x - globeRadius, center.y - globeRadius,
                                  globeRadius * 2.0, globeRadius * 2.0);
    UIBezierPath *globePath = [UIBezierPath bezierPathWithOvalInRect:globeRect];
    CGRect meridianRect = CGRectMake(center.x - globeRadius * 0.43, center.y - globeRadius,
                                     globeRadius * 0.86, globeRadius * 2.0);
    [globePath appendPath:[UIBezierPath bezierPathWithOvalInRect:meridianRect]];
    CGRect equatorRect = CGRectMake(center.x - globeRadius, center.y - globeRadius * 0.38,
                                    globeRadius * 2.0, globeRadius * 0.76);
    [globePath appendPath:[UIBezierPath bezierPathWithOvalInRect:equatorRect]];

    _globe.path = globePath.CGPath;
    _globeFill.path = [UIBezierPath bezierPathWithOvalInRect:globeRect].CGPath;

    CGFloat globeSide = side * 0.700;
    _globeImageView.bounds = CGRectMake(0, 0, globeSide, globeSide);
    _globeImageView.center = center;

    CGPathRef orbitPath = [UIBezierPath bezierPathWithOvalInRect:
        CGRectMake(center.x - orbitRadius, center.y - orbitRadius,
                   orbitRadius * 2.0, orbitRadius * 2.0)].CGPath;
    _orbitTrack.path = orbitPath;

    // 涟漪从地球外沿扩散出去：路径以地球圆心为中心，
    // 同时必须给 layer 一个覆盖整个 glyph 的 bounds，
    // 否则 transform.scale 会绕 (0,0) 放大，光波会整体往右下漂。
    CGFloat rippleRadius = side * 0.365;
    UIBezierPath *ripplePath = [UIBezierPath bezierPathWithOvalInRect:
        CGRectMake(center.x - rippleRadius, center.y - rippleRadius,
                   rippleRadius * 2.0, rippleRadius * 2.0)];
    _pulseRing.bounds = CGRectMake(0, 0, size.width, size.height);
    _pulseRing.position = center;
    _pulseRing.path = ripplePath.CGPath;

    // 尾巴：从 -tailSpan 到 0（头部在 3 点钟方向），由 cometLayer 整体旋转。
    // 做一个“头粗尾尖”的水滴形，而不是等宽圆弧——等宽弧看起来像进度环。
    CGFloat tailThickness = MAX(1.9, side * 0.060);
    UIBezierPath *tailPath = [UIBezierPath bezierPath];
    const NSInteger tailSteps = 64;
    for (NSInteger i = 0; i <= tailSteps; i++) {
        CGFloat f = (CGFloat)i / (CGFloat)tailSteps;
        CGFloat angle = -kBCVTailSpan + kBCVTailSpan * f;
        CGFloat thickness = tailThickness * pow(f, 0.95);
        CGFloat radius = orbitRadius + thickness * 0.5;
        CGPoint point = CGPointMake(center.x + radius * cos(angle),
                                    center.y + radius * sin(angle));
        if (i == 0) [tailPath moveToPoint:point];
        else [tailPath addLineToPoint:point];
    }
    for (NSInteger i = tailSteps; i >= 0; i--) {
        CGFloat f = (CGFloat)i / (CGFloat)tailSteps;
        CGFloat angle = -kBCVTailSpan + kBCVTailSpan * f;
        CGFloat thickness = tailThickness * pow(f, 0.95);
        CGFloat radius = orbitRadius - thickness * 0.5;
        CGPoint point = CGPointMake(center.x + radius * cos(angle),
                                    center.y + radius * sin(angle));
        [tailPath addLineToPoint:point];
    }
    [tailPath closePath];
    _tailMask.frame = CGRectMake(0, 0, size.width, size.height);
    _tailMask.path = tailPath.CGPath;

    _tailGradient.frame = CGRectMake(0, 0, size.width, size.height);
    CGFloat tailAngle = -kBCVTailSpan;
    _tailGradient.startPoint = CGPointMake((center.x + orbitRadius * cos(tailAngle)) / size.width,
                                           (center.y + orbitRadius * sin(tailAngle)) / size.height);
    _tailGradient.endPoint = CGPointMake((center.x + orbitRadius) / size.width,
                                         center.y / size.height);

    CGPoint head = CGPointMake(center.x + orbitRadius, center.y);
    CGFloat haloSize = side * 0.235;
    _headHalo.bounds = CGRectMake(0, 0, haloSize, haloSize);
    _headHalo.position = head;

    CGFloat dotDiameter = MAX(3.2, side * 0.078);
    _headDot.bounds = CGRectMake(0, 0, dotDiameter, dotDiameter);
    _headDot.position = head;
    _headDot.cornerRadius = dotDiameter / 2.0;

    CGFloat coreDiameter = dotDiameter * 0.44;
    _headCore.bounds = CGRectMake(0, 0, coreDiameter, coreDiameter);
    _headCore.position = head;
    _headCore.cornerRadius = coreDiameter / 2.0;

    _cometLayer.bounds = CGRectMake(0, 0, size.width, size.height);
    _cometLayer.position = center;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _cometLayer.transform = CATransform3DMakeRotation(kBCVRestAngle, 0, 0, 1);
    [CATransaction commit];

    if (self.connected && !self.busy && self.motionEnabled) [self bcv_startIdleOrbit];
}

#pragma mark - 状态

- (void)setConnected:(BOOL)connected animated:(BOOL)animated {
    if (_connected == connected) {
        [self bcv_updateAccessibility];
        if (connected && !_busy && self.motionEnabled) [self bcv_startIdleOrbit];
        return;
    }
    _connected = connected;
    if (_busy) return;

    [self bcv_applyPaletteAnimated:animated];
    if (connected) {
        [self bcv_setCometAngle:kBCVRestAngle immediately:YES];
        if (self.motionEnabled) [self bcv_startIdleOrbit];
    } else {
        [self bcv_stopOrbitAnimations];
    }
    [self bcv_updateAccessibility];
}

- (void)setBusy:(BOOL)busy targetingOn:(BOOL)targetOn {
    if (busy) {
        _busy = YES;
        _targetOn = targetOn;
        [self bcv_stopSettle];
        [self bcv_applyPaletteAnimated:YES];
        [self bcv_animateCometOpacity:1.0];
        if (self.motionEnabled) [self bcv_startSpinWithDuration:kBCVBusyOrbitDuration];
    } else if (_busy) {
        _busy = NO;
        [self bcv_stopOrbitAnimations];
        [self bcv_applyPaletteAnimated:YES];
    }
    [self bcv_updateAccessibility];
}

- (void)finishBusyWithConnected:(BOOL)connected success:(BOOL)success {
    _busy = NO;
    _connected = connected;
    NSUInteger token = ++_animationToken;

    if (!success) {
        [self bcv_stopOrbitAnimations];
        [self bcv_applyPaletteAnimated:YES];
        [self playFailure];
        [self bcv_updateAccessibility];
        return;
    }

    if (connected) {
        [self bcv_applyPaletteAnimated:YES];
        [self bcv_settleToRestWithCompletion:^{
            if (token != self->_animationToken) return;
            if (self.connected && self.motionEnabled) [self bcv_startIdleOrbit];
        }];
        [self bcv_playSuccessPulse];
    } else {
        [self bcv_stopOrbitAnimations];
        [self bcv_applyPaletteAnimated:YES];
    }
    [self bcv_updateAccessibility];
}

- (void)playFailure {
    NSUInteger token = ++_animationToken;
    UIColor *danger = BCVDangerColor();
    [self bcv_stopOrbitAnimations];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _cometLayer.opacity = 1.0;
    [CATransaction commit];

    BCVSetLayerValue(_headDot, @"backgroundColor", BCVCGColor(danger.CGColor), YES, 0.12);
    BCVSetLayerValue(_headHalo, @"colors", @[
        (id)[danger colorWithAlphaComponent:0.55].CGColor,
        (id)[danger colorWithAlphaComponent:0.18].CGColor,
        (id)[danger colorWithAlphaComponent:0.0].CGColor,
    ], YES, 0.12);
    BCVSetLayerValue(_tailGradient, @"colors", @[
        (id)[danger colorWithAlphaComponent:0.0].CGColor,
        (id)[danger colorWithAlphaComponent:0.10].CGColor,
        (id)[danger colorWithAlphaComponent:0.70].CGColor,
        (id)danger.CGColor,
    ], YES, 0.12);
    BCVSetLayerValue(self.layer, @"borderColor",
                     BCVCGColor([danger colorWithAlphaComponent:0.32].CGColor), YES, 0.12);

    CAKeyframeAnimation *shake = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
    shake.values = @[@0.0, @-4.0, @4.0, @-3.0, @3.0, @-1.0, @0.0];
    shake.duration = 0.38;
    shake.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_shakeHost.layer addAnimation:shake forKey:@"tile.shake"];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (token != self->_animationToken) return;
        [self bcv_applyPaletteAnimated:YES];
        [self bcv_updateAccessibility];
    });
}

#pragma mark - 配色

- (void)bcv_applyPaletteAnimated:(BOOL)animated {
    BOOL on = _connected;
    BOOL busy = _busy;
    // 未连接：系统模块同款深色玻璃 + 白色地球；
    // 已连接：白色底（原生白底）+ 黑色地球。只保留地球本身，不画轨道。
    UIColor *borderColor = on
        ? [UIColor colorWithWhite:0.0 alpha:0.07]
        : [UIColor colorWithWhite:1.0 alpha:0.10];
    BCVSetLayerValue(self.layer, @"borderColor", BCVCGColor(borderColor.CGColor), animated, 0.32);

    UIColor *globeTint = on ? BCVColor(0x11151C, 1.0) : [UIColor whiteColor];
    if (animated && ![_globeImageView.tintColor isEqual:globeTint]) {
        [UIView transitionWithView:_globeImageView duration:0.26
                           options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                        animations:^{
            self->_globeImageView.tintColor = globeTint;
        } completion:nil];
    } else {
        _globeImageView.tintColor = globeTint;
    }

    // 白色底：盖在深色玻璃上，形成原生白底。
    _surfaceGradient.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.97].CGColor,
                                (id)[BCVColor(0xF2F6FB, 0.97) CGColor]];
    BCVSetLayerValue(_surfaceGradient, @"opacity", @(on ? 1.0 : 0.0), animated, 0.30);

    // 轨道/彗星只在连接中出现；连上后只留地球。
    UIColor *accent = BCVAccentColor();
    UIColor *bright = [UIColor colorWithRed:0.38 green:0.70 blue:1.0 alpha:1.0];
    BCVSetLayerValue(_orbitTrack, @"strokeColor",
                     BCVCGColor([bright colorWithAlphaComponent:0.30].CGColor), animated, 0.20);
    BCVSetLayerValue(_orbitTrack, @"opacity", @(busy ? 1.0 : 0.0), animated, 0.20);

    BCVSetLayerValue(_tailGradient, @"colors", @[
        (id)[accent colorWithAlphaComponent:0.0].CGColor,
        (id)[bright colorWithAlphaComponent:0.34].CGColor,
        (id)[bright colorWithAlphaComponent:0.92].CGColor,
        (id)[UIColor whiteColor].CGColor,
    ], animated, 0.32);
    BCVSetLayerValue(_headHalo, @"colors", @[
        (id)[bright colorWithAlphaComponent:0.58].CGColor,
        (id)[accent colorWithAlphaComponent:0.22].CGColor,
        (id)[accent colorWithAlphaComponent:0.0].CGColor,
    ], animated, 0.32);
    BCVSetLayerValue(_headDot, @"backgroundColor", BCVCGColor(bright.CGColor), animated, 0.32);

    [self bcv_animateCometOpacity:busy ? 1.0 : 0.0];
    BCVSetLayerValue(_headHalo, @"opacity", @(busy ? 0.95 : 0.0), animated, 0.32);
}

- (void)bcv_animateCometOpacity:(CGFloat)opacity {
    if (!BCVAnimationsAllowed()) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _cometLayer.opacity = (float)opacity;
        [CATransaction commit];
        return;
    }
    CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"opacity"];
    animation.fromValue = @(_cometLayer.opacity);
    animation.toValue = @(opacity);
    animation.duration = 0.32;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_cometLayer addAnimation:animation forKey:@"comet.opacity"];
    _cometLayer.opacity = (float)opacity;
}

- (void)bcv_updateAccessibility {
    if (_busy) {
        self.accessibilityValue = _targetOn ? @"正在连接" : @"正在断开";
    } else {
        self.accessibilityValue = _connected ? @"已连接" : @"未连接";
    }
}

#pragma mark - 轨道动画

- (CGFloat)bcv_currentCometAngle {
    CALayer *layer = _cometLayer.presentationLayer ?: _cometLayer;
    CATransform3D transform = layer.transform;
    return atan2(transform.m12, transform.m11);
}

- (void)bcv_setCometAngle:(CGFloat)angle immediately:(BOOL)immediately {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _cometLayer.transform = CATransform3DMakeRotation(angle, 0, 0, 1);
    [CATransaction commit];
}

- (void)bcv_startSpinWithDuration:(NSTimeInterval)duration {
    if (!self.motionEnabled || !BCVAnimationsAllowed()) return;
    CGFloat angle = [self bcv_currentCometAngle];
    [self bcv_setCometAngle:angle immediately:YES];
    [_cometLayer removeAnimationForKey:@"comet.spin"];

    CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    spin.byValue = @(M_PI * 2.0);
    spin.duration = duration;
    spin.repeatCount = HUGE_VALF;
    spin.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [_cometLayer addAnimation:spin forKey:@"comet.spin"];
}

- (void)bcv_startIdleOrbit {
    if (!self.connected || self.busy || !self.motionEnabled || !BCVAnimationsAllowed()) return;
    [self bcv_animateCometOpacity:1.0];
    BCVSetLayerValue(_headHalo, @"opacity", @0.95, YES, 0.25);
    [self bcv_startSpinWithDuration:kBCVIdleOrbitDuration];
}

- (void)bcv_stopSettle {
    [_cometLayer removeAnimationForKey:@"comet.settle"];
    [_pulseRing removeAnimationForKey:@"pulse"];
    [_headHalo removeAnimationForKey:@"head.pop"];
}

- (void)bcv_stopOrbitAnimations {
    [_cometLayer removeAnimationForKey:@"comet.spin"];
    [_cometLayer removeAnimationForKey:@"comet.settle"];
    [_pulseRing removeAnimationForKey:@"pulse"];
    [_headHalo removeAnimationForKey:@"head.pop"];
}

- (void)bcv_settleToRestWithCompletion:(void (^)(void))completion {
    CGFloat current = [self bcv_currentCometAngle];
    [_cometLayer removeAnimationForKey:@"comet.spin"];
    [_cometLayer removeAnimationForKey:@"comet.settle"];

    CGFloat rest = kBCVRestAngle;
    CGFloat delta = rest - current;
    while (delta < 0.15) delta += M_PI * 2.0;

    CGFloat target = current + delta;
    CGFloat progress = delta / (M_PI * 2.0);
    NSTimeInterval duration = 0.52 + 0.24 * MIN(1.0, progress);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _cometLayer.transform = CATransform3DMakeRotation(target, 0, 0, 1);
    [CATransaction commit];

    CABasicAnimation *settle = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    settle.fromValue = @(current);
    settle.toValue = @(target);
    settle.duration = duration;
    settle.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];

    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self->_cometLayer.transform = CATransform3DMakeRotation(kBCVRestAngle, 0, 0, 1);
        [CATransaction commit];
        if (completion) completion();
    }];
    [_cometLayer addAnimation:settle forKey:@"comet.settle"];
    [CATransaction commit];
}

- (void)bcv_playSuccessPulse {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _pulseRing.opacity = 0.0;
    _pulseRing.transform = CATransform3DIdentity;
    [CATransaction commit];

    CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scale.fromValue = @1.0;
    scale.toValue = @1.72;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0.52;
    fade.toValue = @0.0;
    CAAnimationGroup *pulse = [CAAnimationGroup animation];
    pulse.animations = @[scale, fade];
    pulse.duration = 0.62;
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_pulseRing addAnimation:pulse forKey:@"pulse"];

    // 头部只做一个很轻的亮点呼吸，不做整块背景泛光。
    CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pop.values = @[@1.0, @1.28, @1.0];
    pop.keyTimes = @[@0.0, @0.35, @1.0];
    pop.duration = 0.55;
    pop.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_headHalo addAnimation:pop forKey:@"head.pop"];
}

#pragma mark - 持续动画开关

- (void)setMotionEnabled:(BOOL)enabled {
    if (_motionEnabled == enabled) return;
    _motionEnabled = enabled;
    if (!enabled) {
        [self bcv_stopOrbitAnimations];
        [self bcv_setCometAngle:kBCVRestAngle immediately:YES];
    } else if (self.connected && !self.busy) {
        [self bcv_startIdleOrbit];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (self.traitCollection.userInterfaceStyle != previousTraitCollection.userInterfaceStyle) {
        [self bcv_applyPaletteAnimated:NO];
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        [self bcv_stopOrbitAnimations];
    } else if (self.connected && !self.busy && self.motionEnabled) {
        [self bcv_startIdleOrbit];
    }
}

#pragma mark - 按压反馈

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (!BCVAnimationsAllowed()) return;
    [UIView animateWithDuration:0.14 delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self->_pressView.transform = CGAffineTransformMakeScale(0.90, 0.90);
    } completion:nil];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    [self bcv_releasePress];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    [self bcv_releasePress];
}

- (void)bcv_releasePress {
    [UIView animateWithDuration:0.42 delay:0
         usingSpringWithDamping:0.62 initialSpringVelocity:0.5
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self->_pressView.transform = CGAffineTransformIdentity;
    } completion:nil];
}

@end
