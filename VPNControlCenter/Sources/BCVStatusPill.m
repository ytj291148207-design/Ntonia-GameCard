#import "BCVStatusPill.h"
#import "BCVTheme.h"

@implementation BCVStatusPill {
    UIView *_dot;
    UILabel *_label;
    NSString *_stateKey;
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
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.cornerRadius = 11.0;
    self.userInteractionEnabled = NO;

    _dot = [[UIView alloc] initWithFrame:CGRectZero];
    _dot.layer.cornerRadius = 3.0;
    [self addSubview:_dot];

    _label = [[UILabel alloc] initWithFrame:CGRectZero];
    _label.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    _label.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_label];

    [self setState:BCVStatusPillStateOff text:@"未连接" animated:NO];
}

- (void)setState:(BCVStatusPillState)state text:(NSString *)text animated:(BOOL)animated {
    NSString *stateKey = [NSString stringWithFormat:@"%ld|%@", (long)state, text ?: @""];
    if ([_stateKey isEqualToString:stateKey]) return;
    _stateKey = stateKey;

    UIColor *textColor;
    UIColor *dotColor;
    UIColor *background;

    switch (state) {
        case BCVStatusPillStateOn:
            textColor = BCVColor(0x5BE377, 1.0);
            dotColor = BCVSuccessColor();
            background = [BCVSuccessColor() colorWithAlphaComponent:0.13];
            break;
        case BCVStatusPillStateBusy:
            textColor = BCVColor(0x8CC0FF, 1.0);
            dotColor = BCVAccentBrightColor();
            background = [BCVAccentColor() colorWithAlphaComponent:0.16];
            break;
        default:
            textColor = BCVColor(0x9AAABF, 1.0);
            dotColor = BCVColor(0x5B6B85, 1.0);
            background = [UIColor colorWithWhite:1.0 alpha:0.06];
            break;
    }

    _label.text = text;
    if (animated) {
        [UIView transitionWithView:_label duration:0.18 options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
            self->_label.textColor = textColor;
        } completion:nil];
        [UIView animateWithDuration:0.22 animations:^{
            self.backgroundColor = background;
            self->_dot.backgroundColor = dotColor;
        }];
    } else {
        _label.textColor = textColor;
        _dot.backgroundColor = dotColor;
        self.backgroundColor = background;
    }
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (CGSize)intrinsicContentSize {
    CGSize textSize = [_label sizeThatFits:CGSizeMake(CGFLOAT_MAX, 16.0)];
    return CGSizeMake(ceil(textSize.width) + 9.0 + 5.0 + 6.0 + 9.0, 22.0);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat height = CGRectGetHeight(self.bounds);
    _dot.frame = CGRectMake(9.0, (height - 6.0) / 2.0, 6.0, 6.0);
    _label.frame = CGRectMake(CGRectGetMaxX(_dot.frame) + 5.0, 0,
                              CGRectGetWidth(self.bounds) - CGRectGetMaxX(_dot.frame) - 5.0 - 9.0,
                              height);
}

@end
