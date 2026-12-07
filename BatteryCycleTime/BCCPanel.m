//
//  BCCPanel.m
//  BatteryCycleTime 控制中心模块
//
//  数据来源有两个，优先级从高到低：
//    1. 同进程的 BatteryCycleTimeBridge（tweak 注入在 SpringBoard 里，拿的是内存里的
//       gState，5 秒采样一次，永远是最新的）；
//    2. state.plist（tweak 被 Choicy 之类挡掉时的兜底，最多落后 30 秒）。
//
//  收起态是 1×1 的一格：只有一个 logo。
//  单击整格（不是长按）就让 CC 把 platter 撑开，展开后是三列（图标 / 时长 / 百分比）
//  + 一条通栏双色条。
//
//  展开卡自己铺一块固定深色底：控制中心的系统 platter 会跟着深浅色变，浅色模式下
//  是灰白毛玻璃，白字压上去就是「蒙蒙的」。自己铺深色板以后，两种模式下都是
//  深底白字，对比度恒定，也和设置页那条深色卡片视觉统一。
//

#import "BCCPanel.h"
#import <objc/message.h>

static NSString * const BCCStateFile = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static const CGFloat BCCExpandedHeight = 174.0;

#pragma mark - 颜色

// 展开卡固定铺一块深色底，所以文字一律纯白，不再跟随深浅模式。
// 之前用动态色（浅色转近黑）是错的：这块卡片在两种模式下观感不一致，
// 而且浅色毛玻璃 + 白字就是用户说的「蒙蒙的」。
static UIColor *BCCPrimaryText(void)   { return [UIColor colorWithWhite:1.00 alpha:1.00]; }
static UIColor *BCCSecondaryText(void) { return [UIColor colorWithWhite:1.00 alpha:0.93]; }
static UIColor *BCCTertiaryText(void)  { return [UIColor colorWithWhite:1.00 alpha:0.78]; }
static UIColor *BCCTrackColor(void)    { return [UIColor colorWithWhite:1.00 alpha:0.16]; }
static UIColor *BCCOrange(void) {
    return [UIColor colorWithRed:1.00 green:0.66 blue:0.13 alpha:1.0];
}
static UIColor *BCCBlue(void) {
    return [UIColor colorWithRed:0.32 green:0.53 blue:1.00 alpha:1.0];
}
static UIColor *BCCGreen(void) {
    return [UIColor colorWithRed:0.20 green:0.80 blue:0.36 alpha:1.0];
}


// 文字统一纯白，靠下面那层「暗化」把底板压深，白字才有对比度。
// 不用描边：白字加黑边在浅色底上会变成空心字，比发灰更难看。
static void BCCApplyText(UILabel *label) {
    if (label.attributedText.length) label.text = label.attributedText.string;
}

static void BCCSetText(UILabel *label, NSString *text) {
    label.text = text;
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
// 单击整格时回调控制器，由它去请求 CC 展开/收起。
@property (nonatomic, copy) void (^tapHandler)(void);
- (void)refresh;
@end

@implementation BCCPanelView {
    // 展开态的「暗化层」：铺在系统毛玻璃上，只压深亮度、不盖掉模糊，
    // 为的是把白字的对比度从 1.5:1 拉到 4:1 以上。收起态不显示。
    UIView *_dimmer;

    // 收起态（1×1）：只有一枚 logo，没有时间、没有进度条。
    UIImageView *_compactIcon;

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

    // 上一次给 SF Symbol 出图的尺寸；变了才重建，避免每帧新建 image。
    CGFloat _iconPointSize;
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

// 格子里显示的是 Logo.png：透明底，只有太阳和月牙，不带那块深色圆角板。
// 取不到就退回列表用的 Icon.png，至少不会空着。
- (UIImage *)moduleLogo {
    static UIImage *logo = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *bundle = [NSBundle bundleForClass:[BCCPanelView class]];
        logo = [UIImage imageNamed:@"Logo" inBundle:bundle compatibleWithTraitCollection:nil];
        if (!logo) logo = [self moduleIcon];
    });
    return logo;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return self;
    self.backgroundColor = [UIColor clearColor];
    // 整格自己接单击：不同系统版本把 tap 手势挂在 platter / 容器上的位置不一样，
    // 靠「不吃触摸、让给底板」并不可靠。这里由自己调 requestExpandModule 展开。
    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    tap.cancelsTouchesInView = NO;
    [self addGestureRecognizer:tap];

    // ---- 暗化层（只展开态可见）----
    // 系统 platter 在浅色模式是灰白毛玻璃，白字压上去只有 1.5:1。
    // 这里叠 45% 黑：模糊、透色、圆角都还是系统那层，只是整体沉一档。
    _dimmer = [UIView new];
    _dimmer.userInteractionEnabled = NO;
    _dimmer.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.52];
    _dimmer.layer.masksToBounds = YES;
    _dimmer.layer.cornerCurve = kCACornerCurveContinuous;
    _dimmer.hidden = YES;
    [self addSubview:_dimmer];

    // ---- 收起态（1×1）----
    _compactIcon = [[UIImageView alloc] initWithImage:[self moduleLogo]];
    _compactIcon.contentMode = UIViewContentModeScaleAspectFit;
    _compactIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_compactIcon];
    [NSLayoutConstraint activateConstraints:@[
        [_compactIcon.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_compactIcon.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_compactIcon.widthAnchor constraintEqualToConstant:36],
        [_compactIcon.heightAnchor constraintEqualToConstant:36],
    ]];

    // ---- 展开态 ----
    _headerLabel = [self makeLabel:@"本轮续航" size:13.5 weight:UIFontWeightSemibold mono:NO];
    _headerLabel.textColor = BCCPrimaryText();
    _headerLabel.textAlignment = NSTextAlignmentLeft;
    [self addSubview:_headerLabel];

    _stateDot = [UIView new];
    _stateDot.layer.cornerRadius = 3.5;
    _stateDot.backgroundColor = BCCGreen();
    [self addSubview:_stateDot];

    _stateLabel = [self makeLabel:@"进行中" size:11.5 weight:UIFontWeightMedium mono:NO];
    _stateLabel.textColor = BCCSecondaryText();
    _stateLabel.textAlignment = NSTextAlignmentRight;
    [self addSubview:_stateLabel];

    _statBoxes = [NSMutableArray array];
    _statIcons = [NSMutableArray array];
    _statValues = [NSMutableArray array];
    _statPercents = [NSMutableArray array];
    // 三列的标题不再写字，直接用太阳 / 月牙 / 时钟三个符号。
    NSArray *symbols = @[@"sun.max.fill", @"moon.fill", @"clock.fill"];
    NSArray *tints = @[BCCOrange(), BCCBlue(), BCCSecondaryText()];
    for (NSUInteger index = 0; index < symbols.count; index++) {
        UIView *box = [UIView new];
        (void)box;
        // 图标比上一版大一圈：13pt 在 1×1 展开的卡上几乎看不见。
        // 图标按 26pt 出图，layout 时再按实际可用高度重建一次，避免放大糊掉。
        UIImageView *icon = [self makeSymbol:symbols[index] tint:tints[index] size:26];
        // 白色时钟压在浅色毛玻璃上几乎没有轮廓，补一层很淡的暗影当描边。
        icon.layer.shadowColor = [UIColor blackColor].CGColor;
        icon.layer.shadowOpacity = 0.55;
        icon.layer.shadowRadius = 1.6;
        icon.layer.shadowOffset = CGSizeZero;
        UILabel *val = [self makeLabel:@"0:00:00" size:20 weight:UIFontWeightSemibold mono:YES];
        val.textColor = BCCPrimaryText();
        // 第三列会写「电量 68%」，带中文，不能用等宽西文字体。
        UILabel *pct = [self makeLabel:@"—" size:11.5 weight:UIFontWeightMedium mono:(index < 2)];
        pct.textColor = BCCSecondaryText();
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

    _footerLabel = [self makeLabel:@"" size:10.5 weight:UIFontWeightRegular mono:NO];
    _footerLabel.textColor = BCCTertiaryText();
    _footerLabel.textAlignment = NSTextAlignmentLeft;
    [self addSubview:_footerLabel];

    for (UILabel *label in @[_headerLabel, _stateLabel, _footerLabel,
                             _statValues[0], _statValues[1], _statValues[2],
                             _statPercents[0], _statPercents[1], _statPercents[2]]) {
        BCCApplyText(label);
    }

    [self setExpanded:NO];
    return self;
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    if (self.tapHandler) self.tapHandler();
}

- (void)setExpanded:(BOOL)expanded {
    _expanded = expanded;
    _dimmer.hidden = !expanded;
    _compactIcon.hidden = expanded;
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

    // ---- 展开态 ----
    BCCSetText(_statValues[0], hasData ? BCCTimeLong(on) : @"--:--");
    BCCSetText(_statValues[1], hasData ? BCCTimeLong(off) : @"--:--");
    BCCSetText(_statValues[2], hasData ? BCCTimeLong(total) : @"--:--");

    BCCSetText(_statPercents[0], hasData ? BCCPercentText(on, total) : @"—");
    BCCSetText(_statPercents[1], hasData ? BCCPercentText(off, total) : @"—");
    BCCSetText(_statPercents[2], s.percent > 0 ? [NSString stringWithFormat:@"电量 %ld%%", (long)s.percent] : @"");

    if (s.active) {
        _stateDot.backgroundColor = BCCGreen();
        BCCSetText(_stateLabel, @"进行中");
    } else if (s.hasStarted) {
        _stateDot.backgroundColor = BCCTertiaryText();
        BCCSetText(_stateLabel, @"已结束");
    } else {
        _stateDot.backgroundColor = BCCTertiaryText();
        BCCSetText(_stateLabel, @"未开始");
    }

    static NSDateFormatter *formatter = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        formatter.dateFormat = @"M月d日 HH:mm";
    });
    if (s.start && s.active) {
        BCCSetText(_footerLabel, [NSString stringWithFormat:@"本轮开始于 %@", [formatter stringFromDate:s.start]]);
    } else if (s.start && s.end) {
        BCCSetText(_footerLabel, [NSString stringWithFormat:@"%@ – %@",
                                  [formatter stringFromDate:s.start], [formatter stringFromDate:s.end]]);
    } else if (s.hasStarted) {
        BCCSetText(_footerLabel, @"本轮已结束");
    } else {
        BCCSetText(_footerLabel, @"充满拔线后开始记录");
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

// 展开态：通栏条，两段胶囊之间留 3pt 缝，缝隙露出底板（就是截图里那条）。
- (void)layoutExpandedBar {
    CGSize size = _barTrack.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;

    CGFloat radius = size.height / 2.0;
    _barOn.layer.cornerRadius = radius;
    _barOff.layer.cornerRadius = radius;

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

// 外面那层 platter 的圆角，探测不到就给 26（CC 模块常见值）。
- (CGFloat)platterCornerRadius {
    UIView *view = self.superview;
    for (NSInteger depth = 0; view && depth < 8; depth++, view = view.superview) {
        if (view.layer.cornerRadius > 1.0) return view.layer.cornerRadius;
    }
    return 26.0;
}

- (void)layoutSubviews {
    [super layoutSubviews];

    CGFloat width = self.bounds.size.width;
    CGFloat height = self.bounds.size.height;
    if (width <= 1 || height <= 1) return;

    _dimmer.frame = self.bounds;
    _dimmer.layer.cornerRadius = [self platterCornerRadius];

    if (!self.expanded) {
        // 收起态只有一枚 logo，位置交给约束，这里不用管。
        return;
    }

    // 展开高度由 CC 给，可能比 preferredExpandedContentHeight 小（实测约 163pt）。
    // 所以全部按 bounds 的实际高度排：底部先定，三列在中间剩余空间里居中，
    // 再也不写死 y 坐标，避免「百分比压住进度条、脚注被条盖住」。
    BOOL narrow = width < 300.0;
    CGFloat pad = narrow ? 12.0 : 15.0;

    // 底部：脚注 + 通栏条
    CGFloat footerHeight = 12.0;
    CGFloat footerBottom = 12.0;
    CGFloat footerY = height - footerBottom - footerHeight;
    _footerLabel.frame = CGRectMake(pad, footerY, width - pad * 2, footerHeight);

    CGFloat barHeight = narrow ? 10.0 : 12.0;
    CGFloat barY = footerY - 10.0 - barHeight;
    _barTrack.frame = CGRectMake(pad, barY, width - pad * 2, barHeight);

    // 顶部：标题行
    CGFloat titleY = narrow ? 11.0 : 13.0;
    CGFloat titleHeight = 17.0;
    _headerLabel.frame = CGRectMake(pad, titleY, width - pad * 2 - 72, titleHeight);
    _stateLabel.frame = CGRectMake(width - pad - 60, titleY, 60, titleHeight);
    _stateDot.frame = CGRectMake(CGRectGetMinX(_stateLabel.frame) - 11,
                                 titleY + (titleHeight - 6.0) / 2.0, 6.0, 6.0);

    // 中间三列：在标题和条之间居中；空间不够就先压图标，文字不缩。
    CGFloat regionTop = titleY + titleHeight + 6.0;
    CGFloat regionBottom = barY - 6.0;
    CGFloat regionHeight = MAX(regionBottom - regionTop, 40.0);

    CGFloat gap = narrow ? 4.0 : 8.0;
    CGFloat columnWidth = (width - pad * 2 - gap * 2) / 3.0;

    // 字号固定在 init 里：改成 attributedText 之后 layout 里再改 font 不会生效，
    // 窄屏交给 adjustsFontSizeToFitWidth 自动缩。
    CGFloat valueSize = 20.0;
    CGFloat percentSize = 11.5;
    CGFloat valueHeight = valueSize + 7.0;
    CGFloat percentHeight = percentSize + 5.0;

    CGFloat iconMax = narrow ? 19.0 : 26.0;
    CGFloat iconSide = MAX(12.0, MIN(iconMax, regionHeight - valueHeight - percentHeight - 3.0));
    CGFloat stackHeight = iconSide + 3.0 + valueHeight + percentHeight;
    CGFloat stackY = regionTop + MAX((regionHeight - stackHeight) / 2.0, 0.0);

    // 图标尺寸稳定时不要反复重建 symbol（每次 layout 都建图会掉帧）。
    if (fabs(_iconPointSize - iconSide) > 0.5) {
        _iconPointSize = iconSide;
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration configurationWithPointSize:iconSide
                                                           weight:UIImageSymbolWeightSemibold];
        for (UIImageView *icon in _statIcons) icon.preferredSymbolConfiguration = config;
    }

    for (NSUInteger index = 0; index < _statBoxes.count; index++) {
        UIView *box = _statBoxes[index];
        box.frame = CGRectMake(pad + index * (columnWidth + gap), stackY, columnWidth, stackHeight);

        UIImageView *icon = _statIcons[index];
        UILabel *value = _statValues[index];
        UILabel *percent = _statPercents[index];

        icon.frame = CGRectMake((columnWidth - iconSide) / 2.0, 0, iconSide, iconSide);
        value.frame = CGRectMake(0, iconSide + 3.0, columnWidth, valueHeight);
        percent.frame = CGRectMake(0, iconSide + 3.0 + valueHeight, columnWidth, percentHeight);
    }

    [self layoutExpandedBar];
}

@end

#pragma mark - 控制器

@interface BCCPanelViewController ()
@property (nonatomic, strong) BCCPanelView *panel;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) BOOL expanded;
- (void)toggleExpansion;
- (void)expandOnce;
- (void)collapseOnce;
- (BOOL)commandContainerExpanded:(BOOL)want;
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
    // 单击整格 = 展开；已经是展开态就收起。长按仍然交给系统（编辑控制中心）。
    self.panel.tapHandler = ^{
        [weakSelf toggleExpansion];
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

- (CGFloat)preferredExpandedContentWidth {
    // 让展开卡左右各留 22pt，不贴边；窄屏最少 320。
    CGFloat screenWidth = CGRectGetWidth([UIScreen mainScreen].bounds);
    return MIN(MAX(320.0, screenWidth - 44.0), 430.0);
}

- (BOOL)providesOwnPlatter {
    // 用系统底板：圆角、毛玻璃、深浅色都跟着控制中心走，比自己画稳。
    return NO;
}

- (BOOL)shouldBeginTransitionToExpandedContentModule {
    return YES;
}

#pragma mark 单击展开

// 轻点就要展开，但 CC 原生只把「长按」当展开，第三方模块的轻点默认不做事。
// 所以自己把这条链路走通：先问 CCUIContentModuleContext，不灵就直接命令模块容器。
- (void)toggleExpansion {
    if (self.expanded) {
        [self collapseOnce];
    } else {
        [self expandOnce];
    }
}

- (void)expandOnce {
    id context = self.moduleContext;
    BOOL asked = NO;
    if (context && [context respondsToSelector:@selector(requestExpandModule)]) {
        ((void (*)(id, SEL))objc_msgSend)(context, @selector(requestExpandModule));
        asked = YES;
    }
    if (!asked) [self commandContainerExpanded:YES];

    // context 那条路是异步的：0.3 秒还没收到 willTransition 回调，就绕过它直接下命令，
    // 别让用户点第二下。
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf && !strongSelf.expanded) [strongSelf commandContainerExpanded:YES];
    });
}

- (void)collapseOnce {
    id context = self.moduleContext;
    if (context && [context respondsToSelector:@selector(requestCollapseModule)]) {
        ((void (*)(id, SEL))objc_msgSend)(context, @selector(requestCollapseModule));
        return;
    }
    [self commandContainerExpanded:NO];
}

// 所有可能是「模块容器」的 VC：parent 链 + nextResponder 链（有些版本不设 parent）。
- (NSArray<UIViewController *> *)candidateContainers {
    NSMutableArray<UIViewController *> *list = [NSMutableArray array];
    for (UIViewController *vc = self.parentViewController; vc; vc = vc.parentViewController) {
        [list addObject:vc];
    }
    for (UIResponder *responder = self.view.nextResponder; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:[UIViewController class]] && ![list containsObject:(id)responder]) {
            [list addObject:(UIViewController *)responder];
        }
    }
    return list;
}

- (BOOL)commandContainerExpanded:(BOOL)want {
    NSArray<UIViewController *> *containers = [self candidateContainers];
    SEL single  = want ? NSSelectorFromString(@"expandModule") : NSSelectorFromString(@"collapseModule");
    SEL animated = NSSelectorFromString(@"setExpanded:animated:");
    SEL privateAnimated = NSSelectorFromString(@"_setExpanded:animated:");

    // 第一轮：类名明确是 CC 模块容器的，几个入口依次试。
    for (UIViewController *vc in containers) {
        NSString *name = NSStringFromClass([vc class]);
        if ([name rangeOfString:@"ModuleContainer"].location == NSNotFound) continue;

        if ([vc respondsToSelector:single]) {
            ((void (*)(id, SEL))objc_msgSend)(vc, single);
            return YES;
        }
        if ([vc respondsToSelector:animated]) {
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(vc, animated, want, YES);
            return YES;
        }
        if ([vc respondsToSelector:privateAnimated]) {
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(vc, privateAnimated, want, YES);
            return YES;
        }
        // 容器一定有 setExpanded:，但普通 VC 也可能有，所以放在最后。
        SEL plain = @selector(setExpanded:);
        if ([vc respondsToSelector:plain]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(vc, plain, want);
            return YES;
        }
    }

    // 第二轮：类名对不上，但只要会 expandModule / setExpanded:animated:，就是 CC 的容器。
    for (UIViewController *vc in containers) {
        if ([vc respondsToSelector:single]) {
            ((void (*)(id, SEL))objc_msgSend)(vc, single);
            return YES;
        }
        if ([vc respondsToSelector:animated]) {
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(vc, animated, want, YES);
            return YES;
        }
    }
    return NO;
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
