#import "PGSliderCell.h"
#import "PGSpecifierKeys.h"
#import "PGSliderBar.h"
#import <math.h>

@implementation PGSliderCell {
    PGSliderBar *_bar;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier {
    // 不同系统上 PSTableCell 的指定初始化器不完全一样：有 specifier 版本就用它，
    // 没有就退回两参数版本再 setSpecifier:，避免 unrecognized selector 闪退。
    if ([PSTableCell instancesRespondToSelector:@selector(initWithStyle:reuseIdentifier:specifier:)]) {
        self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    } else {
        self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
        if (self && specifier && [self respondsToSelector:@selector(setSpecifier:)]) {
            [self setSpecifier:specifier];
        }
    }
    if (self) [self pgPrepareAppearance];
    return self;
}

/// PSTableCell 的两种创建路径（指定初始化器 / setSpecifier:）都会走到这里，
/// 所以把胶囊滑块建在这里，保证设置页打开一定有东西显示。
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    @try {
        [super refreshCellContentsWithSpecifier:specifier];
    } @catch (__unused NSException *exception) { }
    [self pgPrepareAppearance];
    if (!_bar) return;

    NSString *key = [specifier propertyForKey:PGPSKeyNameKey];
    double minimum = [[specifier propertyForKey:PGPSControlMinimumKey] doubleValue];
    double maximum = [[specifier propertyForKey:PGPSControlMaximumKey] doubleValue];
    if (maximum <= minimum) { minimum = 0.0; maximum = 1.0; }
    _bar.showsPercent = !([key isEqualToString:@"CardWidth"] ||
                          [key isEqualToString:@"FontSize"] ||
                          [key isEqualToString:@"CardCornerRadius"]);
    _bar.minimumValue = minimum;
    _bar.maximumValue = maximum;
    id stored = nil;
    @try { stored = [specifier performGetter]; } @catch (__unused NSException *exception) { stored = nil; }
    double value = [stored respondsToSelector:@selector(doubleValue)] ? [stored doubleValue] : minimum;
    if (!isfinite(value)) value = minimum;
    [_bar setValue:value animated:NO];
    [self setNeedsLayout];
}

- (void)pgPrepareAppearance {
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.backgroundColor = UIColor.clearColor;
    self.contentView.backgroundColor = UIColor.clearColor;
    self.titleLabel.hidden = YES;
    if (_bar) return;
    _bar = [PGSliderBar new];
    _bar.darkStyle = NO;
    __weak typeof(self) weak = self;
    _bar.onValueChanged = ^(double value) {
        [weak commitValue:value];
    };
    [self.contentView addSubview:_bar];
}

- (void)commitValue:(double)value {
    @try {
        [self.specifier performSetterWithValue:@(value)];
    } @catch (__unused NSException *exception) { }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.contentView.bounds;
    CGFloat insetX = 16.0;
    CGFloat insetY = 9.0;
    _bar.frame = CGRectMake(insetX, insetY,
                            MAX(0.0, CGRectGetWidth(bounds) - insetX * 2.0),
                            MAX(0.0, CGRectGetHeight(bounds) - insetY * 2.0));
}

@end
