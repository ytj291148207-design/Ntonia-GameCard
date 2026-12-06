#import "BCVPanelView.h"
#import "BCVTheme.h"
#import <QuartzCore/QuartzCore.h>

@implementation BCVPanelView {
    CAGradientLayer *_baseGradient;
    CAGradientLayer *_accentGlow;
    CAGradientLayer *_topEdge;
    CAGradientLayer *_bottomGlow;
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
    self.backgroundColor = BCVPanelTopColor();
    self.layer.masksToBounds = YES;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    self.layer.borderColor = [BCVColor(0x5A8CFF, 0.24) CGColor];
    self.cornerRadius = 27.0;

    _baseGradient = [CAGradientLayer layer];
    _baseGradient.startPoint = CGPointMake(0.5, 0.0);
    _baseGradient.endPoint = CGPointMake(0.5, 1.0);
    _baseGradient.colors = @[(id)[BCVPanelTopColor() CGColor],
                             (id)[BCVPanelBottomColor() CGColor]];
    [self.layer addSublayer:_baseGradient];

    _accentGlow = [CAGradientLayer layer];
    _accentGlow.type = kCAGradientLayerRadial;
    _accentGlow.startPoint = CGPointMake(0.18, 0.0);
    _accentGlow.endPoint = CGPointMake(1.05, 1.0);
    _accentGlow.colors = @[(id)[BCVColor(0x2F7BFF, 0.30) CGColor],
                           (id)[BCVColor(0x1E4FB8, 0.10) CGColor],
                           (id)[BCVColor(0x0A1020, 0.0) CGColor]];
    _accentGlow.locations = @[@0.0, @0.45, @0.78];
    [self.layer addSublayer:_accentGlow];

    _bottomGlow = [CAGradientLayer layer];
    _bottomGlow.type = kCAGradientLayerRadial;
    _bottomGlow.startPoint = CGPointMake(0.92, 1.0);
    _bottomGlow.endPoint = CGPointMake(0.0, 0.1);
    _bottomGlow.colors = @[(id)[BCVColor(0x1A4E9E, 0.16) CGColor],
                           (id)[BCVColor(0x0A1020, 0.0) CGColor]];
    [self.layer addSublayer:_bottomGlow];

    _topEdge = [CAGradientLayer layer];
    _topEdge.startPoint = CGPointMake(0.0, 0.5);
    _topEdge.endPoint = CGPointMake(1.0, 0.5);
    _topEdge.colors = @[(id)[BCVColor(0x4C9BFF, 0.0) CGColor],
                        (id)[BCVColor(0x7DBAFF, 0.85) CGColor],
                        (id)[BCVColor(0x4C9BFF, 0.0) CGColor]];
    _topEdge.locations = @[@0.0, @0.5, @1.0];
    [self.layer addSublayer:_topEdge];
}

- (void)setCornerRadius:(CGFloat)cornerRadius {
    _cornerRadius = cornerRadius;
    self.layer.cornerRadius = cornerRadius;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _baseGradient.frame = bounds;
    _accentGlow.frame = CGRectMake(-CGRectGetWidth(bounds) * 0.30,
                                   -CGRectGetHeight(bounds) * 0.55,
                                   CGRectGetWidth(bounds) * 1.15,
                                   CGRectGetHeight(bounds) * 1.10);
    _bottomGlow.frame = CGRectMake(CGRectGetWidth(bounds) * 0.25,
                                   CGRectGetHeight(bounds) * 0.35,
                                   CGRectGetWidth(bounds) * 0.95,
                                   CGRectGetHeight(bounds) * 0.85);
    _topEdge.frame = CGRectMake(0, 0, CGRectGetWidth(bounds), 1.0);
    [CATransaction commit];
}

@end
