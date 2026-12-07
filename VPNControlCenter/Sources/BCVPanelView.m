#import "BCVPanelView.h"
#import "BCVTheme.h"

// 展开面板背景：原生浅色毛玻璃（SystemMaterialLight）+ 白色提亮，
// 观感对齐“设置 / 方向旋转锁”那类系统浅色面板。
// ControlCenterUIKit 的展开 platter 在深色壁纸下是深色玻璃，
// 光靠它无法得到白色半透，所以这里只做一层白色玻璃，不改系统 platter。
@interface BCVPanelView ()
@property (nonatomic, strong) UIVisualEffectView *glassView;
@property (nonatomic, strong) UIView *tintView;
@property (nonatomic, strong) UIView *hairline;
@end

@implementation BCVPanelView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.layer.masksToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        _glassView = [[UIVisualEffectView alloc] initWithEffect:
                      [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialLight]];
        _glassView.userInteractionEnabled = NO;
        _glassView.layer.masksToBounds = YES;
        _glassView.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_glassView];

        // 白色提亮：在深色壁纸上把玻璃拉到接近系统浅色面板的白度
        _tintView = [[UIView alloc] initWithFrame:self.bounds];
        _tintView.userInteractionEnabled = NO;
        _tintView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.52];
        [self addSubview:_tintView];

        _hairline = [[UIView alloc] initWithFrame:CGRectZero];
        _hairline.userInteractionEnabled = NO;
        _hairline.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.06];
        [self addSubview:_hairline];
    }
    return self;
}

- (void)setCornerRadius:(CGFloat)cornerRadius {
    _cornerRadius = cornerRadius;
    self.layer.cornerRadius = cornerRadius;
    _glassView.layer.cornerRadius = cornerRadius;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat radius = self.cornerRadius;
    self.layer.cornerRadius = radius;
    _glassView.layer.cornerRadius = radius;
    _glassView.frame = self.bounds;
    _tintView.frame = self.bounds;
    _tintView.layer.cornerRadius = radius;
    _tintView.layer.cornerCurve = kCACornerCurveContinuous;
    _tintView.layer.masksToBounds = YES;

    CGFloat scale = UIScreen.mainScreen.scale;
    _hairline.frame = CGRectMake(0, 0, CGRectGetWidth(self.bounds), 1.0 / scale);
    [_hairline.superview bringSubviewToFront:_hairline];
}

@end
