#import "PGQuickPanel.h"
#import "PGSliderBar.h"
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
@property (nonatomic, strong) PGSliderBar *bar;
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
    self.layer.cornerRadius = 16.0;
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
    _headerLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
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
    // 关键：不要让滚动视图抢滑块的触摸（默认 delaysContentTouches 会让滑块
    // 拖不动，canCancelContentTouches 会在拖动中把触摸取消掉）。
    _scrollView.delaysContentTouches = NO;
    _scrollView.canCancelContentTouches = NO;
    [self addSubview:_scrollView];

    _contentScale = 1.0;
    [self buildRows];
    [self reloadValues];
    return self;
}

- (void)buildRows {
    NSArray<NSDictionary *> *definitions = @[
        @{@"key":@"CardWidth", @"title":@"卡片宽度", @"min":@240.0, @"max":@900.0, @"fallback":@460.0, @"percent":@NO},
        @{@"key":@"CardHeightScale", @"title":@"卡片高度", @"min":@0.2, @"max":@2.0, @"fallback":@1.0, @"percent":@YES},
        @{@"key":@"FontSize", @"title":@"文字大小", @"min":@9.0, @"max":@50.0, @"fallback":@15.0, @"percent":@NO},
        @{@"key":@"FontWeight", @"title":@"文字粗细", @"min":@0.0, @"max":@1.0, @"fallback":@0.6, @"percent":@YES},
        @{@"key":@"CardOpacity", @"title":@"透明度", @"min":@0.05, @"max":@1.0, @"fallback":@0.32, @"percent":@YES},
        @{@"key":@"CardBlur", @"title":@"模糊度", @"min":@0.0, @"max":@1.0, @"fallback":@0.82, @"percent":@YES},
        @{@"key":@"CardCornerRadius", @"title":@"卡片圆角", @"min":@0.0, @"max":@160.0, @"fallback":@34.0, @"percent":@NO}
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
        row.titleLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.72];
        [self.scrollView addSubview:row.titleLabel];

        row.bar = [PGSliderBar new];
        row.bar.darkStyle = YES;
        row.bar.compact = YES;
        row.bar.showsPercent = row.percent;
        row.bar.minimumValue = row.minimum;
        row.bar.maximumValue = row.maximum;
        __block NSString *rowKey = [row.key copy];
        row.bar.onValueChanged = ^(double value) {
            PGQuickWrite(rowKey, value);
        };
        [self.scrollView addSubview:row.bar];

        [self.rows addObject:row];
    }
}

- (void)applyTextColor:(UIColor *)color scale:(CGFloat)scale {
    UIColor *textColor = color ?: UIColor.whiteColor;
    // 面板是"工具条"，不跟着卡片字号无上限放大：限制在 0.9–1.08，保持紧凑可读。
    self.contentScale = MAX(0.90, MIN(1.08, scale));
    CGFloat content = self.contentScale;
    self.headerLabel.font = [UIFont systemFontOfSize:11.0 * content weight:UIFontWeightSemibold];
    self.headerLabel.textColor = textColor;
    self.closeButton.tintColor = [textColor colorWithAlphaComponent:0.85];
    for (PGQuickRow *row in self.rows) {
        row.titleLabel.font = [UIFont systemFontOfSize:10.5 * content weight:UIFontWeightSemibold];
        row.titleLabel.textColor = [textColor colorWithAlphaComponent:0.72];
        row.bar.contentScale = content;
    }
    [self setNeedsLayout];
}

- (void)reloadValues {
    for (PGQuickRow *row in self.rows) {
        double value = PGQuickRead(row.key, row.fallback);
        value = MIN(row.maximum, MAX(row.minimum, value));
        [row.bar setValue:value animated:NO];
    }
}

- (void)closeTapped {
    if (self.onClose) self.onClose();
}

#pragma mark - 尺寸

/// 一排滑块的高度（标题与滑块同一行，省掉每行上面的标题行）。
- (CGFloat)pgRowHeight { return 33.0 * self.contentScale; }
- (CGFloat)pgRowGap { return 3.0 * self.contentScale; }
- (CGFloat)pgHeaderHeight { return 17.0 * self.contentScale; }
- (CGFloat)pgPadding { return 7.0 * self.contentScale; }
/// 宽度够的时候并成两列，能少一半高度，面板不会太长。
- (NSUInteger)pgColumnCountForWidth:(CGFloat)width {
    return (width >= 400.0 && self.rows.count > 4) ? 2 : 1;
}

- (CGFloat)preferredHeightForWidth:(CGFloat)width {
    NSUInteger columns = [self pgColumnCountForWidth:width];
    NSUInteger perColumn = (NSUInteger)ceil((double)self.rows.count / (double)columns);
    CGFloat rowH = [self pgRowHeight];
    CGFloat gap = [self pgRowGap];
    CGFloat content = perColumn * rowH + (perColumn > 0 ? (perColumn - 1) * gap : 0.0);
    return [self pgPadding] * 2.0 + [self pgHeaderHeight] + 2.0 * self.contentScale + content;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (width < 2.0 || height < 2.0) return;
    CGFloat scale = self.contentScale;
    self.blurView.frame = self.bounds;
    self.tintView.frame = self.bounds;

    CGFloat pad = [self pgPadding];
    CGFloat headerHeight = [self pgHeaderHeight];
    self.headerLabel.frame = CGRectMake(pad + 1.0, 0.0, MAX(0.0, width - pad * 2.0 - 26.0 * scale), headerHeight + pad);
    CGFloat closeSide = 24.0 * scale;
    self.closeButton.frame = CGRectMake(width - pad - closeSide, 0.0, closeSide, closeSide + 2.0);

    CGFloat scrollY = pad + headerHeight + 2.0 * scale;
    self.scrollView.frame = CGRectMake(0.0, scrollY, width, MAX(0.0, height - scrollY - pad * 0.5));

    NSUInteger columns = [self pgColumnCountForWidth:width];
    NSUInteger perColumn = (NSUInteger)ceil((double)self.rows.count / (double)columns);
    CGFloat columnGap = 8.0 * scale;
    CGFloat rowWidth = MAX(0.0, (width - pad * 2.0 - columnGap * (CGFloat)(columns - 1)) / (CGFloat)columns);
    CGFloat titleWidth = MIN(50.0 * scale, MAX(34.0 * scale, rowWidth * 0.24));
    CGFloat barGap = 6.0 * scale;
    CGFloat rowH = [self pgRowHeight];
    CGFloat gap = [self pgRowGap];

    for (NSUInteger index = 0; index < self.rows.count; index++) {
        PGQuickRow *row = self.rows[index];
        NSUInteger column = columns > 1 ? index / perColumn : 0;
        NSUInteger line = columns > 1 ? index % perColumn : index;
        CGFloat x = pad + (CGFloat)column * (rowWidth + columnGap);
        CGFloat y = 1.0 * scale + (CGFloat)line * (rowH + gap);
        row.titleLabel.frame = CGRectMake(x + 1.0, y, titleWidth, rowH);
        row.bar.frame = CGRectMake(x + titleWidth + barGap, y, MAX(40.0, rowWidth - titleWidth - barGap), rowH);
    }
    CGFloat contentHeight = 1.0 * scale + (CGFloat)perColumn * rowH + (CGFloat)(perColumn > 0 ? perColumn - 1 : 0) * gap;
    self.scrollView.contentSize = CGSizeMake(width, MAX(CGRectGetHeight(self.scrollView.bounds), contentHeight + 2.0 * scale));
}

@end
