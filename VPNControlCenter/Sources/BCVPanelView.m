#import "BCVPanelView.h"
#import "BCVTheme.h"

// 展开面板不再自绘任何玻璃底色。
// providesOwnPlatter = NO 时，ControlCenterUIKit 会在下面画一层
// 随壁纸明暗/颜色自动变化的原生 platter。这里只做圆角裁剪，让内容
// 被裁成系统展开模块的圆角形状，背景完全透出系统那层毛玻璃。
@implementation BCVPanelView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.layer.masksToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;
    }
    return self;
}

- (void)setCornerRadius:(CGFloat)cornerRadius {
    _cornerRadius = cornerRadius;
    self.layer.cornerRadius = cornerRadius;
    [self setNeedsLayout];
}

@end
