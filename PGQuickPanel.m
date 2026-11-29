#import "PGQuickPanel.h"
#import <QuartzCore/QuartzCore.h>

static NSString *const PGQuickDomain = @"com.netskao.perfectgrabber";
static CFStringRef const PGQuickChanged = CFSTR("com.netskao.perfectgrabber.settingschanged");

static double PGQuickRead(NSString *key, double fallback) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        (__bridge CFStringRef)PGQuickDomain);
    if (!value) return fallback;
    double number = [(__bridge id)value doubleValue];
    CFRelease(value);
    return number;
}

static void PGQuickWrite(NSString *key, double value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)@(value),
                             (__bridge CFStringRef)PGQuickDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)PGQuickDomain);
    // 拖动时每秒会写几十次，通知合并到 ~0.12s 一次，避免 SpringBoard 频繁重排卡片。
    static CFTimeInterval lastPost = 0.0;
    static BOOL scheduled = NO;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - lastPost >= 0.12) {
        lastPost = now;
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), PGQuickChanged, NULL, NULL, YES);
        return;
    }
    if (scheduled) return;
    scheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        scheduled = NO;
        lastPost = CACurrentMediaTime();
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), PGQuickChanged, NULL, NULL, YES);
    });
}

@interface PGQuickRow : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) double minimum;
@property (nonatomic, assign) double maximum;
@property (nonatomic, assign) double fallback;
@property (nonatomic, assign) BOOL percent;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *valueLabel;
@property (nonatomic, strong) UISlider *slider;
@end

@implementation PGQuickRow
@end

@interface PGQuickPanel () <UIScrollViewDelegate>
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *tintView;
@property (nonatomic, strong) UILabel *headerLabel;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) NSMutableArray<PGQuickRow *> *rows;
@property (nonatomic, assign) CGFloat contentScale;
@end

@implementation PGQuickPanel

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.layer.cornerRadius = 18.0;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.masksToBounds = YES;
    self.layer.borderWidth = 0.5;
    self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;

    _blurView = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    _blurView.userInteractionEnabled = NO;
    [self addSubview:_blurView];
    _tintView = [UIView new];
    _tintView.userInteractionEnabled = NO;
    _tintView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    [self addSubview:_tintView];

    _headerLabel = [UILabel new];
    _headerLabel.text = @"快速调节";
    _headerLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    _headerLabel.textColor = UIColor.whiteColor;
    [self addSubview:_headerLabel];

    _closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *closeImage = [UIImage systemImageNamed:@"xmark"];
    if (closeImage) [_closeButton setImage:closeImage forState:UIControlStateNormal];
    else [_closeButton setTitle:@"×" forState:UIControlStateNormal];
    _closeButton.tintColor = [UIColor colorWithWhite:1.0 alpha:0.85];
    [_closeButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_closeButton];

    _scrollView = [UIScrollView new];
    _scrollView.showsVerticalScrollIndicator = YES;
    _scrollView.alwaysBounceVertical = YES;
    _scrollView.backgroundColor = UIColor.clearColor;
    [self addSubview:_scrollView];

    _contentScale = 1.0;
    [self buildRows];
    [self reloadValues];
    return self;
}

- (void)buildRows {
    NSArray<NSDictionary *> *definitions = @[
        @{@"key":@"CardWidth", @"title":@"卡片宽度", @"min":@240.0, @"max":@900.0, @"fallback":@460.0, @"percent":@NO},
        @{@"key":@"CardHeightScale", @"title":@"卡片高度", @"min":@0.6, @"max":@2.2, @"fallback":@1.0, @"percent":@YES},
        @{@"key":@"FontSize", @"title":@"文字大小", @"min":@9.0, @"max":@50.0, @"fallback":@15.0, @"percent":@NO},
        @{@"key":@"FontWeight", @"title":@"文字粗细", @"min":@0.0, @"max":@1.0, @"fallback":@0.6, @"percent":@YES},
        @{@"key":@"CardOpacity", @"title":@"透明度", @"min":@0.05, @"max":@1.0, @"fallback":@0.32, @"percent":@YES},
        @{@"key":@"CardBlur", @"title":@"模糊度", @"min":@0.0, @"max":@1.0, @"fallback":@0.82, @"percent":@YES},
        @{@"key":@"CardCornerRadius", @"title":@"卡片圆角", @"min":@0.0, @"max":@80.0, @"fallback":@34.0, @"percent":@NO}
    ];
    self.rows = [NSMutableArray array];
    for (NSDictionary *definition in definitions) {
        PGQuickRow *row = [PGQuickRow new];
        row.key = definition[@"key"];
        row.title = definition[@"title"];
        row.minimum = [definition[@"min"] doubleValue];
        row.maximum = [definition[@"max"] doubleValue];
        row.fallback = [definition[@"fallback"] doubleValue];
        row.percent = [definition[@"percent"] boolValue];

        row.titleLabel = [UILabel new];
        row.titleLabel.text = row.title;
        row.titleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
        [self.scrollView addSubview:row.titleLabel];

        row.valueLabel = [UILabel new];
        row.valueLabel.textAlignment = NSTextAlignmentRight;
        row.valueLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.85];
        [self.scrollView addSubview:row.valueLabel];

        row.slider = [UISlider new];
        row.slider.minimumValue = (float)row.minimum;
        row.slider.maximumValue = (float)row.maximum;
        row.slider.minimumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.92];
        row.slider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.22];
        row.slider.thumbTintColor = UIColor.whiteColor;
        row.slider.continuous = YES;
        row.slider.tag = (NSInteger)self.rows.count;
        [row.slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
        [self.scrollView addSubview:row.slider];

        [self.rows addObject:row];
    }
}

- (void)applyTextColor:(UIColor *)color scale:(CGFloat)scale {
    UIColor *textColor = color ?: UIColor.whiteColor;
    self.contentScale = MAX(0.85, MIN(1.6, scale));
    CGFloat titleSize = 11.0 * self.contentScale;
    CGFloat valueSize = 11.0 * self.contentScale;
    self.headerLabel.font = [UIFont systemFontOfSize:12.0 * self.contentScale weight:UIFontWeightSemibold];
    self.headerLabel.textColor = textColor;
    self.closeButton.tintColor = [textColor colorWithAlphaComponent:0.85];
    for (PGQuickRow *row in self.rows) {
        row.titleLabel.font = [UIFont systemFontOfSize:titleSize weight:UIFontWeightSemibold];
        row.titleLabel.textColor = [textColor colorWithAlphaComponent:0.92];
        row.valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:valueSize weight:UIFontWeightMedium];
        row.valueLabel.textColor = [textColor colorWithAlphaComponent:0.85];
        row.slider.minimumTrackTintColor = [textColor colorWithAlphaComponent:0.92];
        row.slider.maximumTrackTintColor = [textColor colorWithAlphaComponent:0.22];
    }
    [self setNeedsLayout];
}

- (void)reloadValues {
    for (PGQuickRow *row in self.rows) {
        double value = PGQuickRead(row.key, row.fallback);
        value = MIN(row.maximum, MAX(row.minimum, value));
        row.slider.value = (float)value;
        [self updateValueLabelForRow:row];
    }
}

- (NSString *)valueTextForRow:(PGQuickRow *)row {
    double value = row.slider.value;
    if (row.percent) return [NSString stringWithFormat:@"%.0f%%", value * 100.0];
    return [NSString stringWithFormat:@"%.0f pt", value];
}

- (void)updateValueLabelForRow:(PGQuickRow *)row {
    row.valueLabel.text = [self valueTextForRow:row];
}

- (void)sliderChanged:(UISlider *)slider {
    if (slider.tag < 0 || slider.tag >= (NSInteger)self.rows.count) return;
    PGQuickRow *row = self.rows[(NSUInteger)slider.tag];
    [self updateValueLabelForRow:row];
    PGQuickWrite(row.key, (double)slider.value);
}

- (void)closeTapped {
    if (self.onClose) self.onClose();
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (width < 2.0 || height < 2.0) return;
    CGFloat scale = self.contentScale;
    self.blurView.frame = self.bounds;
    self.tintView.frame = self.bounds;

    CGFloat pad = 12.0 * scale;
    CGFloat headerHeight = 26.0 * scale;
    self.headerLabel.frame = CGRectMake(pad, 6.0 * scale, MAX(0.0, width - pad * 2.0 - 30.0 * scale), headerHeight);
    self.closeButton.frame = CGRectMake(width - pad - 24.0 * scale, 6.0 * scale, 24.0 * scale, 24.0 * scale);

    CGFloat scrollY = 6.0 * scale + headerHeight + 4.0 * scale;
    self.scrollView.frame = CGRectMake(0.0, scrollY, width, MAX(0.0, height - scrollY - 6.0 * scale));

    CGFloat rowHeight = 48.0 * scale;
    CGFloat rowWidth = MAX(0.0, width - pad * 2.0);
    CGFloat y = 2.0 * scale;
    for (PGQuickRow *row in self.rows) {
        row.titleLabel.frame = CGRectMake(pad, y, rowWidth * 0.6, 16.0 * scale);
        row.valueLabel.frame = CGRectMake(pad + rowWidth * 0.6, y, rowWidth * 0.4, 16.0 * scale);
        row.slider.frame = CGRectMake(pad, y + 17.0 * scale, rowWidth, 26.0 * scale);
        y += rowHeight;
    }
    self.scrollView.contentSize = CGSizeMake(width, MAX(CGRectGetHeight(self.scrollView.bounds), y + 4.0 * scale));
}

@end
