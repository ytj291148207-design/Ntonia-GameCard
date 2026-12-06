#import "BCVPanelView.h"
#import "BCVTheme.h"
#import <QuartzCore/QuartzCore.h>

@implementation BCVPanelView {
    UIVisualEffectView *_glassView;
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
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.masksToBounds = NO;
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOpacity = 0.20;
    self.layer.shadowRadius = 26.0;
    self.layer.shadowOffset = CGSizeMake(0, 14);

    // 系统原生白色半透玻璃：SystemMaterialLight 本身就是浅色材质，
    // 深色控制中心里也保持白色玻璃，不再是自定义的深墨蓝面板。
    _glassView = [[UIVisualEffectView alloc] initWithEffect:
                  [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialLight]];
    _glassView.userInteractionEnabled = NO;
    _glassView.layer.cornerCurve = kCACornerCurveContinuous;
    _glassView.layer.masksToBounds = YES;
    [self addSubview:_glassView];

    // 仅保留系统原生浅色半透玻璃，不额外叠加自制白色染色层或高光边线。
    self.cornerRadius = 30.0;
}

- (void)setCornerRadius:(CGFloat)cornerRadius {
    _cornerRadius = cornerRadius;
    _glassView.layer.cornerRadius = cornerRadius;
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds
                                                       cornerRadius:cornerRadius].CGPath;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    _glassView.frame = bounds;
    _glassView.layer.cornerRadius = self.cornerRadius;
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:bounds
                                                       cornerRadius:self.cornerRadius].CGPath;
}

@end
