#import "BCVTileView.h"
#import "BCVTheme.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static const CGFloat kBCVOrbitRestAngle = -M_PI_2;
static const NSTimeInterval kBCVIdleOrbitDuration = 22.0;
static const NSTimeInterval kBCVBusyOrbitDuration = 0.95;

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
    CAGradientLayer *_surfaceGradient;
    CAGradientLayer *_glowLayer;
    UIView *_shakeHost;
    UIView *_pressView;
    UIView *_glyphView;

    CAShapeLayer *_orbitTrack;
    CAShapeLayer *_orbitArc;
    CALayer *_cometDot;
    CALayer *_cometCore;
    CAShapeLayer *_globeFill;
    CAShapeLayer *_globe;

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

    _surfaceGradient = [CAGradientLayer layer];
    _surfaceGradient.startPoint = CGPointMake(0.5, 0.0);
    _surfaceGradient.endPoint = CGPointMake(0.5, 1.0);
    _surfaceGradient.colors = @[(id)[UIColor whiteColor].CGColor,
                                (id)[BCVColor(0xF1F5FB, 1.0) CGColor]];
    [self.layer addSublayer:_surfaceGradient];

    _glowLayer = [CAGradientLayer layer];
    _glowLayer.type = kCAGradientLayerRadial;
    _glowLayer.startPoint = CGPointMake(0.5, 0.5);
    _glowLayer.endPoint = CGPointMake(1.05, 1.05);
    _glowLayer.colors = @[(id)[BCVAccentBrightColor() colorWithAlphaComponent:0.42].CGColor,
                          (id)[BCVAccentColor() colorWithAlphaComponent:0.10].CGColor,
                          (id)[BCVAccentColor() colorWithAlphaComponent:0.0].CGColor];
    _glowLayer.locations = @[@0.0, @0.5, @0.82];
    _glowLayer.opacity = 0.0;
    [self.layer addSublayer:_glowLayer];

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
    _orbitTrack.lineWidth = 1.1;
    _orbitTrack.lineCap = kCALineCapRound;
    [_glyphView.layer addSublayer:_orbitTrack];

    _globeFill = [CAShapeLayer layer];
    _globeFill.strokeColor = [UIColor clearColor].CGColor;
    [_glyphView.layer addSublayer:_globeFill];

    _globe = [CAShapeLayer layer];
    _globe.fillColor = [UIColor clearColor].CGColor;
    _globe.lineWidth = 1.65;
    _globe.lineCap = kCALineCapRound;
    _globe.lineJoin = kCALineJoinRound;
    [_glyphView.layer addSublayer:_globe];

    _orbitArc = [CAShapeLayer layer];
    _orbitArc.fillColor = [UIColor clearColor].CGColor;
    _orbitArc.lineWidth = 2.15;
    _orbitArc.lineCap = kCALineCapRound;
    _orbitArc.strokeStart = 0.02;
    _orbitArc.strokeEnd = 0.30;
    _orbitArc.shadowOpacity = 0.0;
    _orbitArc.shadowOffset = CGSizeZero;
    _orbitArc.shadowRadius = 3.0;
    _orbitArc.opacity = 0.0;
    [_glyphView.layer addSublayer:_orbitArc];

    _cometDot = [CALayer layer];
    _cometDot.cornerRadius = 1.7;
    _cometDot.shadowOffset = CGSizeZero;
    _cometDot.shadowRadius = 2.5;
    _cometDot.shadowOpacity = 0.55;
    [_orbitArc addSublayer:_cometDot];

    _cometCore = [CALayer layer];
    _cometCore.backgroundColor = [UIColor whiteColor].CGColor;
    _cometCore.cornerRadius = 0.6;
    [_orbitArc addSublayer:_cometCore];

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
    _surfaceGradient.frame = bounds;
    _glowLayer.frame = CGRectInset(bounds, -side * 0.42, -side * 0.42);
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

    CGFloat globeRadius = side * 0.228;
    CGFloat orbitRadius = side * 0.372;

    _globe.lineWidth = MAX(1.4, side * 0.038);
    _orbitTrack.lineWidth = MAX(0.9, side * 0.024);
    _orbitArc.lineWidth = MAX(1.8, side * 0.050);

    CGRect globeRect = CGRectMake(center.x - globeRadius, center.y - globeRadius,
                                  globeRadius * 2.0, globeRadius * 2.0);
    UIBezierPath *globePath = [UIBezierPath bezierPathWithOvalInRect:globeRect];
    CGRect meridianRect = CGRectMake(center.x - globeRadius * 0.46, center.y - globeRadius,
                                     globeRadius * 0.92, globeRadius * 2.0);
    [globePath appendPath:[UIBezierPath bezierPathWithOvalInRect:meridianRect]];
    CGRect equatorRect = CGRectMake(center.x - globeRadius, center.y - globeRadius * 0.40,
                                    globeRadius * 2.0, globeRadius * 0.80);
    [globePath appendPath:[UIBezierPath bezierPathWithOvalInRect:equatorRect]];

    _globe.path = globePath.CGPath;
    _globeFill.path = [UIBezierPath bezierPathWithOvalInRect:globeRect].CGPath;

    CGRect orbitRect = CGRectMake(center.x - orbitRadius, center.y - orbitRadius,
                                  orbitRadius * 2.0, orbitRadius * 2.0);
    CGPathRef orbitPath = [UIBezierPath bezierPathWithOvalInRect:orbitRect].CGPath;
    _orbitTrack.path = orbitPath;
    _orbitArc.path = orbitPath;

    CGFloat dotRadius = MAX(1.6, side * 0.040);
    CGFloat angle = _orbitArc.strokeEnd * M_PI * 2.0;
    CGPoint dotCenter = CGPointMake(center.x + orbitRadius * cos(angle),
                                    center.y + orbitRadius * sin(angle));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _cometDot.bounds = CGRectMake(0, 0, dotRadius * 2.0, dotRadius * 2.0);
    _cometDot.position = dotCenter;
    _cometDot.cornerRadius = dotRadius;
    _cometCore.bounds = CGRectMake(0, 0, dotRadius * 0.8, dotRadius * 0.8);
    _cometCore.position = dotCenter;
    _cometCore.cornerRadius = dotRadius * 0.4;
    _orbitArc.transform = CATransform3DMakeRotation(kBCVOrbitRestAngle, 0, 0, 1);
    [CATransaction commit];

    if (!self.busy && self.connected && self.motionEnabled) [self bcv_startIdleOrbit];
}

#pragma mark - 状态

- (void)setConnected:(BOOL)connected animated:(BOOL)animated {
    if (_connected == connected) {
        [self bcv_updateAccessibility];
        return;
    }
    _connected = connected;
    if (_busy) return;
    [self bcv_applyPaletteAnimated:animated];
    if (connected) {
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
        [_orbitArc removeAnimationForKey:@"orbit.settle"];
        [self bcv_applyPaletteAnimated:YES];
        if (self.motionEnabled) [self bcv_startSpinWithDuration:kBCVBusyOrbitDuration];
        [self bcv_setGlowLevel:(targetOn ? 0.55 : 0.25) animated:YES];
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
        if (connected && self.motionEnabled) [self bcv_startIdleOrbit];
        [self bcv_updateAccessibility];
        return;
    }

    [self bcv_applyPaletteAnimated:YES];
    if (connected) {
        [self bcv_playPop];
        [self bcv_settleOrbitWithCompletion:^{
            if (token != self->_animationToken) return;
            if (self.connected && self.motionEnabled) [self bcv_startIdleOrbit];
        }];
    } else {
        [self bcv_stopOrbitAnimations];
        [self bcv_playPopSmall];
    }
    [self bcv_updateAccessibility];
}

- (void)playFailure {
    NSUInteger token = ++_animationToken;
    UIColor *danger = BCVDangerColor();
    // 连接失败时可能刚从 busy 配色回到 opacity 0，这里让红弧短暂可见。
    _orbitArc.opacity = 1.0;
    BCVSetLayerValue(_orbitArc, @"strokeColor", BCVCGColor(danger.CGColor), YES, 0.12);
    BCVSetLayerValue(_cometDot, @"backgroundColor", BCVCGColor(danger.CGColor), YES, 0.12);
    BCVSetLayerValue(self.layer, @"borderColor",
                     BCVCGColor([danger colorWithAlphaComponent:0.35].CGColor), YES, 0.12);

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
    UIColor *ink = BCVInkColor();
    UIColor *accent = BCVAccentColor();
    UIColor *arcColor = on || _busy ? BCVAccentBrightColor() : [ink colorWithAlphaComponent:0.22];

    UIColor *borderColor = on
        ? [accent colorWithAlphaComponent:_busy ? 0.26 : 0.18]
        : [ink colorWithAlphaComponent:_busy ? 0.12 : 0.06];
    BCVSetLayerValue(self.layer, @"borderColor", BCVCGColor(borderColor.CGColor), animated, 0.32);

    BCVSetLayerValue(_globe, @"strokeColor",
                     BCVCGColor((on ? accent : [ink colorWithAlphaComponent:0.82]).CGColor), animated, 0.32);
    BCVSetLayerValue(_globeFill, @"fillColor",
                     BCVCGColor((on ? [accent colorWithAlphaComponent:0.10] : [UIColor clearColor]).CGColor),
                     animated, 0.32);
    BCVSetLayerValue(_orbitTrack, @"strokeColor",
                     BCVCGColor((on ? [accent colorWithAlphaComponent:0.18]
                                   : [ink colorWithAlphaComponent:0.10]).CGColor),
                     animated, 0.32);
    BCVSetLayerValue(_orbitArc, @"strokeColor", BCVCGColor(arcColor.CGColor), animated, 0.32);
    BCVSetLayerValue(_cometDot, @"backgroundColor", BCVCGColor(arcColor.CGColor), animated, 0.32);
    BCVSetLayerValue(_orbitArc, @"opacity", @((on || _busy) ? 1.0 : 0.0), animated, 0.30);

    _orbitArc.shadowColor = accent.CGColor;
    _orbitArc.shadowOpacity = (on || _busy) ? 0.55 : 0.0;
    _cometDot.shadowColor = accent.CGColor;

    NSArray *surfaceColors = on
        ? @[(id)[UIColor whiteColor].CGColor, (id)[BCVColor(0xEAF3FF, 1.0) CGColor]]
        : @[(id)[UIColor whiteColor].CGColor, (id)[BCVColor(0xF1F5FB, 1.0) CGColor]];
    BCVSetLayerValue(_surfaceGradient, @"colors", surfaceColors, animated, 0.32);

    if (!on) [self bcv_setGlowLevel:0.0 animated:animated];
}

- (void)bcv_setGlowLevel:(CGFloat)level animated:(BOOL)animated {
    if (animated && BCVAnimationsAllowed()) {
        CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"opacity"];
        animation.fromValue = @(_glowLayer.opacity);
        animation.toValue = @(level);
        animation.duration = 0.45;
        animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [_glowLayer addAnimation:animation forKey:@"glow.level"];
    }
    _glowLayer.opacity = (float)level;
}

- (void)bcv_updateAccessibility {
    if (_busy) {
        self.accessibilityValue = _targetOn ? @"正在连接" : @"正在断开";
    } else {
        self.accessibilityValue = _connected ? @"已连接" : @"未连接";
    }
}

#pragma mark - 轨道动画

- (CGFloat)bcv_currentOrbitAngle {
    CALayer *layer = _orbitArc.presentationLayer ?: _orbitArc;
    CATransform3D transform = layer.transform;
    return atan2(transform.m12, transform.m11);
}

- (void)bcv_startSpinWithDuration:(NSTimeInterval)duration {
    if (!self.motionEnabled || !BCVAnimationsAllowed()) return;
    CGFloat angle = [self bcv_currentOrbitAngle];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _orbitArc.transform = CATransform3DMakeRotation(angle, 0, 0, 1);
    [CATransaction commit];
    [_orbitArc removeAnimationForKey:@"orbit.spin"];

    CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    spin.byValue = @(M_PI * 2.0);
    spin.duration = duration;
    spin.repeatCount = HUGE_VALF;
    spin.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [_orbitArc addAnimation:spin forKey:@"orbit.spin"];
}

- (void)bcv_stopOrbitAnimations {
    [_orbitArc removeAnimationForKey:@"orbit.spin"];
    [_orbitArc removeAnimationForKey:@"orbit.settle"];
    [_glowLayer removeAnimationForKey:@"glow.breathe"];
    [_glowLayer removeAnimationForKey:@"glow.pop"];
}

- (void)bcv_startIdleOrbit {
    if (!self.connected || self.busy || !self.motionEnabled || !BCVAnimationsAllowed()) return;
    [self bcv_setGlowLevel:1.0 animated:YES];
    [self bcv_startSpinWithDuration:kBCVIdleOrbitDuration];

    CABasicAnimation *breathe = [CABasicAnimation animationWithKeyPath:@"opacity"];
    breathe.fromValue = @0.78;
    breathe.toValue = @1.0;
    breathe.duration = 2.8;
    breathe.autoreverses = YES;
    breathe.repeatCount = HUGE_VALF;
    breathe.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_glowLayer addAnimation:breathe forKey:@"glow.breathe"];
}

- (void)bcv_settleOrbitWithCompletion:(void (^)(void))completion {
    CGFloat current = [self bcv_currentOrbitAngle];
    [_orbitArc removeAnimationForKey:@"orbit.spin"];
    [_orbitArc removeAnimationForKey:@"orbit.settle"];
    [_glowLayer removeAnimationForKey:@"glow.breathe"];

    CGFloat target = kBCVOrbitRestAngle;
    while (target <= current + 0.2) target += M_PI * 2.0;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _orbitArc.transform = CATransform3DMakeRotation(target, 0, 0, 1);
    [CATransaction commit];

    CABasicAnimation *settle = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    settle.fromValue = @(current);
    settle.toValue = @(target);
    settle.duration = 0.72;
    settle.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self->_orbitArc.transform = CATransform3DMakeRotation(kBCVOrbitRestAngle, 0, 0, 1);
        [CATransaction commit];
        if (completion) completion();
    }];
    [_orbitArc addAnimation:settle forKey:@"orbit.settle"];
    [CATransaction commit];
}

- (void)bcv_stopOrbitAndFade {
    [self bcv_stopOrbitAnimations];
    [self bcv_settleOrbitWithCompletion:^{
        [self bcv_fadeOrbitOut];
    }];
}

- (void)bcv_fadeOrbitOut {
    BCVSetLayerValue(_orbitArc, @"opacity", @0.0, YES, 0.3);
    BCVSetLayerValue(_glowLayer, @"opacity", @0.0, YES, 0.3);
}

- (void)bcv_playPop {
    CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pop.values = @[@1.0, @1.10, @0.985, @1.0];
    pop.keyTimes = @[@0.0, @0.34, @0.72, @1.0];
    pop.duration = 0.52;
    pop.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_glyphView.layer addAnimation:pop forKey:@"glyph.pop"];

    _glowLayer.opacity = 1.0;
    CAKeyframeAnimation *bloom = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    bloom.values = @[@0.25, @1.0, @0.9];
    bloom.keyTimes = @[@0.0, @0.28, @1.0];
    bloom.duration = 0.8;
    [_glowLayer addAnimation:bloom forKey:@"glow.pop"];
}

- (void)bcv_playPopSmall {
    CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pop.values = @[@1.0, @0.96, @1.0];
    pop.keyTimes = @[@0.0, @0.5, @1.0];
    pop.duration = 0.34;
    [_glyphView.layer addAnimation:pop forKey:@"glyph.pop"];
}

#pragma mark - 持续动画开关

- (void)setMotionEnabled:(BOOL)enabled {
    if (_motionEnabled == enabled) return;
    _motionEnabled = enabled;
    if (!enabled) {
        [self bcv_stopOrbitAnimations];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _orbitArc.transform = CATransform3DMakeRotation(kBCVOrbitRestAngle, 0, 0, 1);
        [CATransaction commit];
    } else if (self.connected && !self.busy) {
        [self bcv_startIdleOrbit];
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
