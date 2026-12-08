#import "BCVRowView.h"
#import "BCVStatusPill.h"
#import "BCVTheme.h"
#import <QuartzCore/QuartzCore.h>

@implementation BCVRowView {
    UIView *_accentBar;
    UIView *_iconWrap;
    UIImageView *_iconView;
    UIStackView *_textStack;
    UILabel *_titleLabel;
    UILabel *_subtitleLabel;
    UIStackView *_accessoryStack;
    BCVStatusPill *_connectedPill;
    UIImageView *_checkView;
    UIActivityIndicatorView *_spinner;

    UIColor *_baseColor;
    UIColor *_highlightColor;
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
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.cornerRadius = 13.0;
    self.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;

    _accentBar = [[UIView alloc] initWithFrame:CGRectZero];
    _accentBar.translatesAutoresizingMaskIntoConstraints = NO;
    _accentBar.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:_accentBar];

    _iconWrap = [[UIView alloc] initWithFrame:CGRectZero];
    _iconWrap.translatesAutoresizingMaskIntoConstraints = NO;
    _iconWrap.layer.cornerRadius = 10.0;
    _iconWrap.layer.cornerCurve = kCACornerCurveContinuous;
    _iconWrap.userInteractionEnabled = NO;
    [self addSubview:_iconWrap];

    _iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    [_iconWrap addSubview:_iconView];

    _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _titleLabel.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold];
    _titleLabel.textColor = BCVGlassTextColor();
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    _subtitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _subtitleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    _subtitleLabel.textColor = BCVGlassSecondaryTextColor();
    _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    _textStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _subtitleLabel]];
    _textStack.translatesAutoresizingMaskIntoConstraints = NO;
    _textStack.axis = UILayoutConstraintAxisVertical;
    _textStack.alignment = UIStackViewAlignmentLeading;
    _textStack.spacing = 2.0;
    _textStack.userInteractionEnabled = NO;
    [_textStack setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [self addSubview:_textStack];

    _connectedPill = [[BCVStatusPill alloc] initWithFrame:CGRectZero];
    _connectedPill.translatesAutoresizingMaskIntoConstraints = NO;
    [_connectedPill setState:BCVStatusPillStateOn text:@"已连接" animated:NO];

    _checkView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark.circle.fill"]];
    _checkView.translatesAutoresizingMaskIntoConstraints = NO;
    _checkView.tintColor = BCVGlassBlueTextColor();
    _checkView.contentMode = UIViewContentModeScaleAspectFit;

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.translatesAutoresizingMaskIntoConstraints = NO;
    _spinner.color = BCVGlassBlueTextColor();
    _spinner.hidesWhenStopped = YES;

    _accessoryStack = [[UIStackView alloc] initWithArrangedSubviews:@[_connectedPill, _checkView, _spinner]];
    _accessoryStack.translatesAutoresizingMaskIntoConstraints = NO;
    _accessoryStack.axis = UILayoutConstraintAxisHorizontal;
    _accessoryStack.alignment = UIStackViewAlignmentCenter;
    _accessoryStack.spacing = 6.0;
    _accessoryStack.userInteractionEnabled = NO;
    [self addSubview:_accessoryStack];

    [NSLayoutConstraint activateConstraints:@[
        [_accentBar.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:4.0],
        [_accentBar.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_accentBar.widthAnchor constraintEqualToConstant:2.5],
        [_accentBar.heightAnchor constraintEqualToConstant:22.0],

        [_iconWrap.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14.0],
        [_iconWrap.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_iconWrap.widthAnchor constraintEqualToConstant:34.0],
        [_iconWrap.heightAnchor constraintEqualToConstant:34.0],

        [_iconView.centerXAnchor constraintEqualToAnchor:_iconWrap.centerXAnchor],
        [_iconView.centerYAnchor constraintEqualToAnchor:_iconWrap.centerYAnchor],
        [_iconView.widthAnchor constraintEqualToConstant:17.0],
        [_iconView.heightAnchor constraintEqualToConstant:17.0],

        [_textStack.leadingAnchor constraintEqualToAnchor:_iconWrap.trailingAnchor constant:12.0],
        [_textStack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_textStack.trailingAnchor constraintLessThanOrEqualToAnchor:_accessoryStack.leadingAnchor constant:-10.0],

        [_accessoryStack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-13.0],
        [_accessoryStack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],

        [_checkView.widthAnchor constraintEqualToConstant:21.0],
        [_checkView.heightAnchor constraintEqualToConstant:21.0],
    ]];

}

- (void)updateWithEntry:(BCVVPNEntry *)entry {
    _entry = entry;
    if (!entry) {
        _stateKey = nil;
        _titleLabel.text = @"";
        _subtitleLabel.text = @"";
        return;
    }

    NSString *stateKey = [NSString stringWithFormat:@"%@|%d|%d|%d|%@",
                          entry.identifier ?: @"", entry.isConnected, entry.isSelected,
                          self.switching, entry.name ?: @""];
    if ([_stateKey isEqualToString:stateKey]) return;
    _stateKey = stateKey;

    BOOL connected = entry.isConnected;
    BOOL selected = entry.isSelected;
    NSString *kind = [entry kindTitle];

    _titleLabel.text = entry.name;
    NSString *subtitle = kind;
    if (connected) {
        subtitle = [NSString stringWithFormat:@"%@ · 已连接，轻点断开", kind];
    } else if (selected) {
        subtitle = [NSString stringWithFormat:@"%@ · 当前配置", kind];
    }
    _subtitleLabel.text = self.switching ? @"正在切换…" : subtitle;

    UIImage *icon = [UIImage systemImageNamed:(entry.grade == BCVVPNGradeApp ? @"app.fill" : @"lock.shield.fill")];
    _iconView.image = [icon imageWithConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIFontWeightSemibold]];

    UIColor *accent = connected ? BCVGlassGreenTextColor()
                                : (selected ? BCVGlassBlueTextColor() : BCVGlassGrayTextColor());
    _iconView.tintColor = accent;
    // 2.0.1-test1: 降低透明感，连接/当前配置的色调更清晰；不影响系统磁贴底色。
    _iconWrap.backgroundColor = [accent colorWithAlphaComponent:connected ? 0.20 : (selected ? 0.20 : 0.07)];
    _accentBar.backgroundColor = accent;
    _accentBar.hidden = !(connected || selected);

    // 已连接绿色 28%、当前配置蓝色 26%，比 2.0 的 13%/12% 更不透明。
    if (connected) {
        _baseColor = [BCVSuccessColor() colorWithAlphaComponent:0.28];
    } else if (selected) {
        _baseColor = [BCVAccentColor() colorWithAlphaComponent:0.26];
    } else {
        _baseColor = BCVGlassRowColor();
    }
    _highlightColor = connected ? [BCVSuccessColor() colorWithAlphaComponent:0.36]
                                : (selected ? [BCVAccentColor() colorWithAlphaComponent:0.34]
                                            : BCVGlassRowPressedColor());
    self.backgroundColor = _baseColor;

    UIColor *border = connected ? [BCVGlassGreenTextColor() colorWithAlphaComponent:0.85]
                                 : (selected ? [BCVGlassBlueTextColor() colorWithAlphaComponent:0.85]
                                             : BCVGlassBorderColor());
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.borderColor = border.CGColor;
    [CATransaction commit];

    _connectedPill.hidden = !connected;
    _checkView.hidden = !(selected && !connected);
    [_checkView setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    if (self.switching) {
        [_spinner startAnimating];
        _connectedPill.hidden = YES;
        _checkView.hidden = YES;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.layer.borderColor = [BCVAccentColor() colorWithAlphaComponent:0.50].CGColor;
        [CATransaction commit];
    } else {
        [_spinner stopAnimating];
    }

    self.accessibilityLabel = entry.name;
    self.accessibilityValue = connected ? @"已连接" : (selected ? @"当前配置" : @"未连接");
    self.accessibilityHint = @"轻触切换到此 VPN";
}

- (void)setSwitching:(BOOL)switching {
    if (_switching == switching) return;
    _switching = switching;
    [self updateWithEntry:_entry];
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.backgroundColor = highlighted ? self->_highlightColor : self->_baseColor;
    } completion:nil];
}

- (void)playErrorShake {
    CAKeyframeAnimation *shake = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
    shake.values = @[@0.0, @-5.0, @5.0, @-4.0, @4.0, @-1.0, @0.0];
    shake.duration = 0.38;
    [self.layer addAnimation:shake forKey:@"row.shake"];
    UIColor *oldColor = [UIColor colorWithCGColor:self.layer.borderColor];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.borderColor = [BCVDangerColor() colorWithAlphaComponent:0.55].CGColor;
    [CATransaction commit];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.layer.borderColor = oldColor.CGColor;
        [CATransaction commit];
    });
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _accentBar.layer.cornerRadius = 1.25;
    _iconWrap.layer.cornerRadius = 10.0;
}

@end
