//
//  BCCPanel.m
//  BatteryCycleTime 控制中心模块
//
//  数据来源有两个，优先级从高到低：
//    1. 同进程的 BatteryCycleTimeBridge（tweak 注入在 SpringBoard 里，拿的是内存里的
//       gState，5 秒采样一次，永远是最新的）；
//    2. state.plist（tweak 被 Choicy 之类挡掉时的兜底，最多落后 30 秒）。
//
//  收起态是 1×1 的一格：模块图标 + 亮屏时长 + 一条极细的双色条。
//  点一下platter 就展开，展开后是三列（图标 / 时长 / 百分比）+ 一条通栏双色条。
//

#import "BCCPanel.h"
#import <objc/message.h>

static NSString * const BCCStateFile = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static const CGFloat BCCExpandedHeight = 190.0;

#pragma mark - 颜色

// 浅色模式下系统的 secondaryLabel 压在毛玻璃底板上会发灰、看不清，
// 这里统一改成自己算的实色：浅色底用深灰，深色底用浅灰。
static UIColor *BCCSecondaryText(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleLight) {
            return [UIColor colorWithWhite:0.28 alpha:1.0];
        }
        return [UIColor colorWithWhite:0.82 alpha:1.0];
    }];
}
static UIColor *BCCTertiaryText(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleLight) {
            return [UIColor colorWithWhite:0.40 alpha:1.0];
        }
        return [UIColor colorWithWhite:0.64 alpha:1.0];
    }];
}
static UIColor *BCCTrackColor(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleLight) {
            return [UIColor colorWithWhite:0.55 alpha:0.26];
        }
        return [UIColor colorWithWhite:1.00 alpha:0.18];
    }];
}
static UIColor *BCCOrange(void) {
    // 浅色底上 1.0/0.69 的橙太淡，压深一档；深色底保持原来的暖黄。
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleLight) {
            return [UIColor colorWithRed:0.87 green:0.56 blue:0.04 alpha:1.0];
        }
        return [UIColor colorWithRed:1.00 green:0.69 blue:0.24 alpha:1.0];
    }];
}
static UIColor *BCCBlue(void) {
    // 夜里那一半用偏靛的蓝，和亮屏的暖黄拉开，深色/浅色底上都站得住。
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleLight) {
            return [UIColor colorWithRed:0.17 green:0.31 blue:0.86 alpha:1.0];
        }
        return [UIColor colorWithRed:0.36 green:0.51 blue:0.98 alpha:1.0];
    }];
}

#pragma mark - 数据

// 与设置页同一个口径：只在心跳新鲜、屏幕亮着、距上次采样不到 6 秒时补最近这一小段，
// 让面板上的秒数真的在走，而不是每 5 秒跳一格。
@interface BCCSnapshot : NSObject
@property (nonatomic) double on;
@property (nonatomic) double off;
@property (nonatomic) BOOL active;
@property (nonatomic) BOOL hasStarted;
@property (nonatomic) BOOL screenOn;
@property (nonatomic) BOOL charging;
@property (nonatomic) BOOL lastTickScreenOn;
@property (nonatomic) NSInteger percent;
@property (nonatomic, strong) NSDate *start;
@property (nonatomic, strong) NSDate *end;
@property (nonatomic, strong) NSDate *lastTick;
@property (nonatomic, strong) NSDate *heartbeat;
+ (instancetype)current;
- (double)liveDelta;
@end

static double BCCDouble(id value) {
    return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0;
}
static BOOL BCCBool(id value) {
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : NO;
}
static NSDate *BCCDate(id value) {
    return [value isKindOfClass:[NSDate class]] ? value : nil;
}

@implementation BCCSnapshot

+ (instancetype)current {
    NSDictionary *raw = nil;

    Class bridge = NSClassFromString(@"BatteryCycleTimeBridge");
    if (bridge && [bridge respondsToSelector:@selector(summary)]) {
        id summary = ((id (*)(id, SEL))objc_msgSend)(bridge, @selector(summary));
        if ([summary isKindOfClass:[NSDictionary class]]) raw = summary;
    }
    if (!raw) {
        NSData *data = [NSData dataWithContentsOfFile:BCCStateFile];
        if (data) {
            id plist = [NSPropertyListSerialization propertyListWithData:data
                                                                options:NSPropertyListImmutable
                                                                 format:NULL
                                                                  error:NULL];
            if ([plist isKindOfClass:[NSDictionary class]]) raw = plist;
        }
    }

    BCCSnapshot *s = [BCCSnapshot new];
    if (!raw) return s;

    // tweak 侧的桥用短键，state.plist 用长键，两边都认。
    s.on       = BCCDouble(raw[@"on"] ?: raw[@"screenOnSeconds"]);
    s.off      = BCCDouble(raw[@"off"] ?: raw[@"screenOffSeconds"]);
    s.active   = BCCBool(raw[@"active"]);
    s.hasStarted = BCCBool(raw[@"hasStarted"]);
    s.screenOn = BCCBool(raw[@"screenOn"] ?: raw[@"screenOnNow"]);
    s.charging = BCCBool(raw[@"charging"]);
    s.lastTickScreenOn = BCCBool(raw[@"lastTickScreenOn"]);
    s.percent  = (NSInteger)BCCDouble(raw[@"percent"] ?: raw[@"lastBatteryPercent"]);
    s.start    = BCCDate(raw[@"start"] ?: raw[@"cycleStart"]);
    s.end      = BCCDate(raw[@"end"] ?: raw[@"cycleEnd"]);
    s.lastTick = BCCDate(raw[@"lastTick"]);
    s.heartbeat = BCCDate(raw[@"heartbeat"] ?: raw[@"lastHeartbeat"]);
    return s;
}

- (double)liveDelta {
    if (!self.active || !self.lastTick || !self.heartbeat) return 0;
    NSTimeInterval age = [[NSDate date] timeIntervalSinceDate:self.heartbeat];
    if (age < 0 || age >= 120) return 0;
    NSTimeInterval delta = [[NSDate date] timeIntervalSinceDate:self.lastTick];
    if (delta <= 0 || delta >= 6.0) return 0;
    if (!self.lastTickScreenOn) return 0;
    return delta;
}

@end

#pragma mark - 排版小工具

static NSString *BCCTimeLong(double value) {
    NSInteger seconds = MAX(0, (NSInteger)value);
    return [NSString stringWithFormat:@"%ld:%02ld:%02ld",
            (long)(seconds / 3600), (long)((seconds % 3600) / 60), (long)(seconds % 60)];
}

// 一寸宽的地方放不下「时:分:秒」，超过一小时只留时和分。
static NSString *BCCTimeShort(double value) {
    NSInteger seconds = MAX(0, (NSInteger)value);
    if (seconds >= 3600) {
        return [NSString stringWithFormat:@"%ld:%02ld", (long)(seconds / 3600), (long)((seconds % 3600) / 60)];
    }
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(seconds / 60), (long)(seconds % 60)];
}

static NSString *BCCPercentText(double part, double total) {
    if (total <= 0) return @"—";
    return [NSString stringWithFormat:@"%.0f%%", part / total * 100.0];
}

#pragma mark - 面板

@interface BCCPanelView : UIView
@property (nonatomic, strong) BCCSnapshot *snapshot;
@property (nonatomic) BOOL expanded;
// 进/出窗口时回调，控制器据此开关秒表（CC 容器不一定会走 viewWillAppear）。
@property (nonatomic, copy) void (^windowChanged)(BOOL inWindow);
- (void)refresh;
@end

@implementation BCCPanelView {
    // 收起态（1×1）：图标 + 时长 + 细条。
    UIStackView *_compactStack;
    UIImageView *_compactIcon;
    UILabel *_compactValue;
    UIView *_compactBarHolder;
    UIView *_compactTrack;
    UIView *_compactOnBar;
    UIView *_compactOffBar;

    // 展开态：标题行 + 三列（图标 / 时长 / 百分比）+ 通栏双色条 + 脚注。
    UILabel *_headerLabel;
    UILabel *_stateLabel;
    UIView *_stateDot;
    NSMutableArray<UIView *> *_statBoxes;
    NSMutableArray<UIImageView *> *_statIcons;
    NSMutableArray<UILabel *> *_statValues;
    NSMutableArray<UILabel *> *_statPercents;
    UIView *_barTrack;
    UIView *_barOn;
    UIView *_barOff;
    UILabel *_footerLabel;

    // refresh 算好比例先存着，等 layoutSubviews 拿到真实宽度再画条。
    double _pendingOn, _pendingOff, _pendingTotal;
}

- (UILabel *)makeLabel:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight mono:(BOOL)mono {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = mono ? [UIFont monospacedDigitSystemFontOfSize:size weight:weight]
                      : [UIFont systemFontOfSize:size weight:weight];
    label.textAlignment = NSTextAlignmentCenter;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.55;
    label.lineBreakMode = NSLineBreakByClipping;
    return label;
}

- (UIImageView *)makeSymbol:(NSString *)name tint:(UIColor *)tint size:(CGFloat)size {
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightSemibold];
    UIImage *image = [UIImage systemImageNamed:name withConfiguration:config];
    UIImageView *view = [[UIImageView alloc] initWithImage:image];
    view.tintColor = tint;
    view.contentMode = UIViewContentModeScaleAspectFit;
    return view;
}

// 模块图标用的是 bundle 里的 Icon.png（和「添加控件」列表里显示的是同一张）。
// 文件名按大小写精确匹配：iOS 的 APFS 区分大小写，写 "icon" 找不到 "Icon.png"。
- (UIImage *)moduleIcon {
    static UIImage *icon = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *bundle = [NSBundle bundleForClass:[BCCPanelView class]];
        icon = [UIImage imageNamed:@"Icon" inBundle:bundle compatibleWithTraitCollection:nil];
        if (!icon) {
            NSString *path = [bundle pathForResource:@"Icon" ofType:@"png"];
            if (path) icon = [UIImage imageWithContentsOfFile:path];
        }
    });
    return icon;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return self;
    self.backgroundColor = [UIColor clearColor];
    // 面板自己不吃触摸：单击要穿透到 CC 的 platter 上，才会立刻展开，
    // 而不是等长按（面板铺满整格时 tap 会被它吞掉）。
    self.userInteractionEnabled = NO;

    // ---- 收起态（1×1）----
    _compactIcon = [[UIImageView alloc] initWithImage:[self moduleIcon]];
    _compactIcon.contentMode = UIViewContentModeScaleAspectFit;
    [_compactIcon.widthAnchor constraintEqualToConstant:28].active = YES;
    [_compactIcon.heightAnchor constraintEqualToConstant:28].active = YES;

    _compactValue = [self makeLabel:@"0:00" size:15 weight:UIFontWeightSemibold mono:YES];
    _compactValue.textColor = [UIColor labelColor];

    _compactBarHolder = [UIView new];
    [_compactBarHolder.heightAnchor constraintEqualToConstant:4].active = YES;
    [_compactBarHolder.widthAnchor constraintEqualToConstant:48].active = YES;
    _compactTrack = [UIView new];
    _compactTrack.backgroundColor = BCCTrackColor();
    _compactTrack.layer.cornerRadius = 2;
    _compactTrack.layer.masksToBounds = YES;
    _compactOnBar = [UIView new];
    _compactOnBar.backgroundColor = BCCOrange();
    _compactOffBar = [UIView new];
    _compactOffBar.backgroundColor = BCCBlue();
    [_compactTrack addSubview:_compactOnBar];
    [_compactTrack addSubview:_compactOffBar];
    [_compactBarHolder addSubview:_compactTrack];

    _compactStack = [[UIStackView alloc] initWithArrangedSubviews:@[_compactIcon, _compactValue, _compactBarHolder]];
    _compactStack.axis = UILayoutConstraintAxisVertical;
    _compactStack.alignment = UIStackViewAlignmentCenter;
    _compactStack.spacing = 3;
    [_compactStack setCustomSpacing:5 afterView:_compactValue];
    _compactStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_compactStack];
    [NSLayoutConstraint activateConstraints:@[
        [_compactStack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_compactStack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_compactStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:6],
        [_compactStack.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-6],
    ]];

    _compactTrack.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _compactTrack.frame = _compactBarHolder.bounds;

    // ---- 展开态 ----
    _headerLabel = [self makeLabel:@"本轮续航" size:13 weight:UIFontWeightSemibold mono:NO];
    _headerLabel.textColor = [UIColor labelColor];
    _headerLabel.textAlignment = NSTextAlignmentLeft;
    [self addSubview:_headerLabel];

    _stateDot = [UIView new];
    _stateDot.layer.cornerRadius = 3;
    _stateDot.backgroundColor = [UIColor systemGreenColor];
    [self addSubview:_stateDot];

    _stateLabel = [self makeLabel:@"进行中" size:11 weight:UIFontWeightMedium mono:NO];
    _stateLabel.textColor = BCCSecondaryText();
    _stateLabel.textAlignment = NSTextAlignmentRight;
    [self addSubview:_stateLabel];

    _statBoxes = [NSMutableArray array];
    _statIcons = [NSMutableArray array];
    _statValues = [NSMutableArray array];
    _statPercents = [NSMutableArray array];
    // 三列的标题不再写字，直接用太阳 / 月牙 / 时钟三个符号。
    NSArray *symbols = @[@"sun.max.fill", @"moon.fill", @"clock.fill"];
    NSArray *tints = @[BCCOrange(), BCCBlue(), BCCTertiaryText()];
    for (NSUInteger index = 0; index < symbols.count; index++) {
        UIView *box = [UIView new];
        UIImageView *icon = [self makeSymbol:symbols[index] tint:tints[index] size:13];
        UILabel *val = [self makeLabel:@"0:00:00" size:20 weight:UIFontWeightSemibold mono:YES];
        val.textColor = [UIColor labelColor];
        // 第三列会写「电量 68%」，带中文，不能用等宽西文字体。
        UILabel *pct = [self makeLabel:@"—" size:10.5 weight:UIFontWeightMedium mono:(index < 2)];
        pct.textColor = BCCTertiaryText();
        [box addSubview:icon];
        [box addSubview:val];
        [box addSubview:pct];
        [self addSubview:box];
        [_statBoxes addObject:box];
        [_statIcons addObject:icon];
        [_statValues addObject:val];
        [_statPercents addObject:pct];
    }

    // 通栏双色条：轨道透明，两段各自带圆角，中间留一道缝——和设置页那条一致。
    _barTrack = [UIView new];
    _barTrack.backgroundColor = [UIColor clearColor];
    _barOn = [UIView new];
    _barOn.backgroundColor = BCCOrange();
    _barOff = [UIView new];
    _barOff.backgroundColor = BCCBlue();
    [_barTrack addSubview:_barOn];
    [_barTrack addSubview:_barOff];
    [self addSubview:_barTrack];

    _footerLabel = [self makeLabel:@"" size:10 weight:UIFontWeightRegular mono:NO];
    _footerLabel.textColor = BCCTertiaryText();
    _footerLabel.textAlignment = NSTextAlignmentLeft;
    [self addSubview:_footerLabel];

    [self setExpanded:NO];
    return self;
}

- (void)setExpanded:(BOOL)expanded {
    _expanded = expanded;
    _compactStack.hidden = expanded;
    NSArray *expandedViews = @[_headerLabel, _stateLabel, _stateDot, _barTrack, _footerLabel];
    for (UIView *view in expandedViews) view.hidden = !expanded;
    for (UIView *box in _statBoxes) box.hidden = !expanded;
    [self setNeedsLayout];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.windowChanged) self.windowChanged(self.window != nil);
}

#pragma mark 数据刷新

- (void)refresh {
    BCCSnapshot *s = [BCCSnapshot current];
    self.snapshot = s;

    double delta = [s liveDelta];
    double on = s.on + delta;
    double off = s.off;
    double total = on + off;
    BOOL hasData = s.hasStarted && total > 0.001;

    // ---- 收起态 ----
    _compactValue.text = hasData ? BCCTimeShort(on) : @"--:--";

    // ---- 展开态 ----
    [_statValues[0] setText:hasData ? BCCTimeLong(on) : @"--:--"];
    [_statValues[1] setText:hasData ? BCCTimeLong(off) : @"--:--"];
    [_statValues[2] setText:hasData ? BCCTimeLong(total) : @"--:--"];

    [_statPercents[0] setText:hasData ? BCCPercentText(on, total) : @"—"];
    [_statPercents[1] setText:hasData ? BCCPercentText(off, total) : @"—"];
    [_statPercents[2] setText:s.percent > 0 ? [NSString stringWithFormat:@"电量 %ld%%", (long)s.percent] : @""];

    if (s.active) {
        _stateDot.backgroundColor = [UIColor systemGreenColor];
        _stateLabel.text = @"进行中";
    } else if (s.hasStarted) {
        _stateDot.backgroundColor = BCCTertiaryText();
        _stateLabel.text = @"已结束";
    } else {
        _stateDot.backgroundColor = BCCTertiaryText();
        _stateLabel.text = @"未开始";
    }

    static NSDateFormatter *formatter = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        formatter.dateFormat = @"M月d日 HH:mm";
    });
    if (s.start && s.active) {
        _footerLabel.text = [NSString stringWithFormat:@"本轮开始于 %@", [formatter stringFromDate:s.start]];
    } else if (s.start && s.end) {
        _footerLabel.text = [NSString stringWithFormat:@"%@ – %@",
                             [formatter stringFromDate:s.start], [formatter stringFromDate:s.end]];
    } else if (s.hasStarted) {
        _footerLabel.text = @"本轮已结束";
    } else {
        _footerLabel.text = @"充满拔线后开始记录";
    }

    _pendingOn = on;
    _pendingOff = off;
    _pendingTotal = total;

    // 无障碍：把整块面板读成一句话。
    self.accessibilityLabel = hasData
        ? [NSString stringWithFormat:@"本轮续航，亮屏 %@，息屏 %@，合计 %@",
           BCCTimeLong(on), BCCTimeLong(off), BCCTimeLong(total)]
        : @"本轮续航还没有记录";

    [self setNeedsLayout];
}

// 收起态：细条有轨道，两段紧挨着填满。
- (void)layoutCompactBar {
    _compactTrack.layer.cornerRadius = 2;
    CGSize size = _compactTrack.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;

    if (_pendingTotal <= 0.001) {
        _compactOnBar.frame = CGRectMake(0, 0, size.width, size.height);
        _compactOnBar.backgroundColor = BCCTrackColor();
        _compactOffBar.frame = CGRectZero;
        return;
    }
    _compactOnBar.backgroundColor = BCCOrange();
    CGFloat onWidth = round(size.width * (_pendingOn / _pendingTotal));
    _compactOnBar.frame = CGRectMake(0, 0, onWidth, size.height);
    _compactOffBar.frame = CGRectMake(onWidth, 0, size.width - onWidth, size.height);
}

// 展开态：通栏条，两段胶囊之间留 3pt 缝，缝隙露出底板（就是截图里那条）。
- (void)layoutExpandedBar {
    CGSize size = _barTrack.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;

    CGFloat radius = size.height / 2.0;
    _barOn.layer.cornerRadius = radius;
    _barOff.layer.cornerRadius = radius;
    _barOn.layer.masksToBounds = YES;
    _barOff.layer.masksToBounds = YES;

    const CGFloat gap = 3.0;

    if (_pendingTotal <= 0.001) {
        // 没有数据就只画一条空轨道，别让两段色条凭空出现。
        _barTrack.backgroundColor = BCCTrackColor();
        _barTrack.layer.cornerRadius = radius;
        _barOn.frame = CGRectZero;
        _barOff.frame = CGRectZero;
        return;
    }
    _barTrack.backgroundColor = [UIColor clearColor];
    _barTrack.layer.cornerRadius = 0;

    CGFloat onWidth = size.width * (_pendingOn / _pendingTotal);
    CGFloat offWidth = size.width - onWidth;

    if (onWidth < 0.5) {
        _barOn.frame = CGRectZero;
        _barOff.frame = CGRectMake(0, 0, size.width, size.height);
    } else if (offWidth < 0.5) {
        _barOn.frame = CGRectMake(0, 0, size.width, size.height);
        _barOff.frame = CGRectZero;
    } else {
        _barOn.frame = CGRectMake(0, 0, MAX(0, onWidth - gap / 2.0), size.height);
        _barOff.frame = CGRectMake(onWidth + gap / 2.0, 0,
                                   MAX(0, size.width - onWidth - gap / 2.0), size.height);
    }
}

#pragma mark 布局

- (void)layoutSubviews {
    [super layoutSubviews];

    CGFloat width = self.bounds.size.width;
    CGFloat height = self.bounds.size.height;
    if (width <= 1 || height <= 1) return;

    CGFloat pad = 16.0;

    if (!self.expanded) {
        _compactTrack.frame = _compactBarHolder.bounds;
        [self layoutCompactBar];
        return;
    }

    // 展开后可能被压窄（1×1 模块在某些界面下给的是单格宽），
    // 用宽度反推可用字号，别让三列互相挤。
    BOOL narrow = width < 300.0;
    CGFloat headerY = 15.0;
    _headerLabel.frame = CGRectMake(pad, headerY, width - pad * 2 - 76, 18);
    _stateLabel.frame = CGRectMake(width - pad - 66, headerY + 1, 66, 16);
    _stateDot.frame = CGRectMake(CGRectGetMinX(_stateLabel.frame) - 12, headerY + 6, 6, 6);

    CGFloat gap = narrow ? 4.0 : 8.0;
    CGFloat columnWidth = (width - pad * 2 - gap * 2) / 3.0;
    CGFloat columnY = narrow ? 40.0 : 46.0;
    CGFloat columnHeight = narrow ? 66.0 : 76.0;
    for (NSUInteger index = 0; index < _statBoxes.count; index++) {
        UIView *box = _statBoxes[index];
        box.frame = CGRectMake(pad + index * (columnWidth + gap), columnY, columnWidth, columnHeight);

        UIImageView *icon = _statIcons[index];
        UILabel *value = _statValues[index];
        UILabel *percent = _statPercents[index];

        CGFloat iconSide = narrow ? 11.0 : 13.0;
        icon.frame = CGRectMake((columnWidth - iconSide) / 2.0, 0, iconSide, iconSide);
        CGFloat valueY = narrow ? 20.0 : 22.0;
        CGFloat valueH = narrow ? 26.0 : 32.0;
        value.frame = CGRectMake(0, valueY, columnWidth, valueH);
        value.font = [UIFont monospacedDigitSystemFontOfSize:(narrow ? 16.0 : 20.0)
                                                      weight:UIFontWeightSemibold];
        percent.frame = CGRectMake(0, valueY + valueH + 2, columnWidth, 13);
    }

    // 条和脚注贴着底部排，展开高度变了也不会飘。
    CGFloat barHeight = 8.0;
    CGFloat footerHeight = 13.0;
    CGFloat footerBottom = 15.0;
    CGFloat footerY = height - footerBottom - footerHeight;
    _footerLabel.frame = CGRectMake(pad, footerY, width - pad * 2, footerHeight);
    _barTrack.frame = CGRectMake(pad, footerY - 11 - barHeight, width - pad * 2, barHeight);

    [self layoutExpandedBar];
}

@end

#pragma mark - 控制器

@interface BCCPanelViewController ()
@property (nonatomic, strong) BCCPanelView *panel;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) BOOL expanded;
@end

@implementation BCCPanelViewController

- (void)loadView {
    self.panel = [[BCCPanelView alloc] initWithFrame:CGRectMake(0, 0, 160, 160)];
    __weak typeof(self) weakSelf = self;
    self.panel.windowChanged = ^(BOOL inWindow) {
        if (inWindow) {
            [weakSelf.panel refresh];
            [weakSelf startTimerIfNeeded];
        } else {
            [weakSelf stopTimer];
        }
    };
    self.view = self.panel;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    [self.panel refresh];
}

- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    self.panel.frame = self.view.bounds;
}

#pragma mark CCUIContentModuleContentViewController

- (CGFloat)preferredExpandedContentHeight {
    return BCCExpandedHeight;
}

- (BOOL)providesOwnPlatter {
    // 用系统底板：圆角、毛玻璃、深浅色都跟着控制中心走，比自己画稳。
    return NO;
}

- (BOOL)shouldBeginTransitionToExpandedContentModule {
    return YES;
}

- (void)willTransitionToExpandedContentMode:(BOOL)willTransition {
    self.expanded = willTransition;
    [self.panel setExpanded:willTransition];
    [self.panel refresh];
    [self startTimerIfNeeded];
}

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    [self.panel refresh];
    [self.panel setNeedsLayout];
}

#pragma mark 计时

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.panel refresh];
    [self startTimerIfNeeded];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self startTimerIfNeeded];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopTimer];
}

- (void)dealloc {
    [_timer invalidate];
}

- (void)startTimerIfNeeded {
    if (self.timer) return;
    __weak typeof(self) weakSelf = self;
    self.timer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        [weakSelf.panel refresh];
    }];
    // 控制中心上下滑动时 run loop 会切模式，common modes 才不会把刷新卡住。
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)stopTimer {
    [self.timer invalidate];
    self.timer = nil;
}

@end
