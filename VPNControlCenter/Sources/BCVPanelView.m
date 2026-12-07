#import "BCVPanelView.h"
#import "BCVTheme.h"

// 展开背景现在完全由 ControlCenterUIKit 的原生 platter 提供
// （providesOwnPlatter = NO），这里只做一个透明的内容容器。
@implementation BCVPanelView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.layer.masksToBounds = NO;
    }
    return self;
}

- (void)setCornerRadius:(CGFloat)cornerRadius {
    _cornerRadius = cornerRadius;
}

@end
