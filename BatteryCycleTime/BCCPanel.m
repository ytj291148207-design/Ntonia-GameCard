//
//  BCCPanel.m
//  BatteryCycleTime 控制中心模块
//
//  数据来源有两个，优先级从高到低：
//    1. 同进程的 BatteryCycleTimeBridge（tweak 注入在 SpringBoard 里，拿的是内存里的
//       gState，5 秒采样一次，永远是最新的）；
//    2. state.plist（tweak 被 Choicy 之类挡掉时的兜底，最多落后 30 秒）。
//
//  展开时机由系统控制：点一下 platter 就展开，再点空白处收起。这里只负责两件事——
//  告诉系统展开后多高（preferredExpandedContentHeight），以及在两种尺寸下把内容排好。
//

#import "BCCPanel.h"
#import <objc/message.h>

static NSString * const BCCStateFile = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static const CGFloat BCCExpandedHeight = 190.0;

#pragma mark - 颜色

static UIColor *BCCOrange(void) {
    // 浅色底上 1.0/0.69 的橙太淡，压深一档；深色底保持原来的暖黄。
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleLight) {
            return [UIColor colorWithRed:0.78 green:0.45 blue:0.02 alpha:1.0];
        }
        return [UIColor colorWithRed:1.00 green:0.69 blue:0.24 alpha:1.0];
    }];
}
static UIColor *BCCBlue(void) {
    // 夜里那一半用偏靛的蓝，和亮屏的暖黄拉开，深色/浅色底上都站得住。
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (traits.userInterfaceStyle == UIUserInterfaceStyleLight) {
            return [UIColor colorWithRed:0.24 green:0.33 blue:0.78 alpha:1.0];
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

// 收起态只有一格宽，小时位后面的秒省掉，读起来更快。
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
    // 收起态：一列，垂直居中。
    UIStackView *_compactStack;
    UILabel *_compactCaption;
    UILabel *_compactValue;
    UILabel *_compactFoot;
    UIView *_compactBarHolder;
    UIView *_compactTrack;
    UIView *_compactOnBar;
    UIView *_compactOffBar;

    // 展开态：标题行 + 三列 + 一条比例条 + 脚注。
    UILabel *_headerLabel;
    UILabel *_stateLabel;
    UIView *_stateDot;
    NSMutableArray<UIView *> *_statBoxes;
    NSMutableArray<UILabel *> *_statCaptions;
    NSMutableArray<UILabel *> *_statValues;
    NSMutableArray<UILabel *> *_statPercents;
    UIView *_dividerA;
    UIView *_dividerB;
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

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return self;
    self.backgroundColor = [UIColor clearColor];

    // ---- 收起态 ----
    _compactCaption = [self makeLabel:@"亮屏" size:10 weight:UIFontWeightMedium mono:NO];
    _compactCaption.textColor = [UIColor secondaryLabelColor];

    _compactValue = [self makeLabel:@"0:00" size:26 weight:UIFontWeightSemibold mono:YES];
    _compactValue.textColor = [UIColor labelColor];

    _compactBarHolder = [UIView new];
    [_compactBarHolder.heightAnchor constraintEqualToConstant:4].active = YES;
    _compactTrack = [UIView new];
    _compactTrack.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.18];
    _compactTrack.layer.cornerRadius = 2;
    _compactTrack.layer.masksToBounds = YES;
    _compactOnBar = [UIView new];
    _compactOnBar.backgroundColor = BCCOrange();
    _compactOffBar = [UIView new];
    _compactOffBar.backgroundColor = BCCBlue();
    [_compactTrack addSubview:_compactOnBar];
    [_compactTrack addSubview:_compactOffBar];
    [_compactBarHolder addSubview:_compactTrack];

    _compactFoot = [self makeLabel:@"息屏 0:00" size:9 weight:UIFontWeightRegular mono:NO];
    _compactFoot.textColor = [UIColor secondaryLabelColor];
    _compactFoot.adjustsFontSizeToFitWidth = YES;
    _compactFoot.minimumScaleFactor = 0.7;

    _compactStack = [[UIStackView alloc] initWithArrangedSubviews:@[_compactCaption, _compactValue,
                                                                  _compactBarHolder, _compactFoot]];
    _compactStack.axis = UILayoutConstraintAxisVertical;
    _compactStack.alignment = UIStackViewAlignmentFill;
    _compactStack.spacing = 1;
    [_compactStack setCustomSpacing:9 afterView:_compactValue];
    [_compactStack setCustomSpacing:7 afterView:_compactBarHolder];
    // 用约束而不是手算 frame：2×2 的格子在不同机型上宽高并不固定，
    // 让 stack 自己按内容定高、按左右边距定宽，居中由 centerY 保证。
    _compactStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_compactStack];
    [NSLayoutConstraint activateConstraints:@[
        [_compactStack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:15],
        [_compactStack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-15],
        [_compactStack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    ]];

    // 条跟着 holder 走，holder 的宽度由 stack 的 fill 对齐决定。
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
    _stateLabel.textColor = [UIColor secondaryLabelColor];
    _stateLabel.textAlignment = NSTextAlignmentRight;
    [self addSubview:_stateLabel];

    _statBoxes = [NSMutableArray array];
    _statCaptions = [NSMutableArray array];
    _statValues = [NSMutableArray array];
    _statPercents = [NSMutableArray array];
    NSArray *captions = @[@"亮屏", @"息屏", @"合计"];
    NSUInteger column = 0;
    for (NSString *caption in captions) {
        UIView *box = [UIView new];
        UILabel *cap = [self makeLabel:caption size:11 weight:UIFontWeightMedium mono:NO];
        cap.textColor = [UIColor secondaryLabelColor];
        UILabel *val = [self makeLabel:@"0:00:00" size:19 weight:UIFontWeightSemibold mono:YES];
        val.textColor = [UIColor labelColor];
        // 第三列会写「电量 68%」，带中文，不能用等宽西文字体。
        UILabel *pct = [self makeLabel:@"—" size:10.5 weight:UIFontWeightRegular mono:(column < 2)];
        pct.textColor = [UIColor tertiaryLabelColor];
        [box addSubview:cap];
        [box addSubview:val];
        [box addSubview:pct];
        [self addSubview:box];
        [_statBoxes addObject:box];
        [_statCaptions addObject:cap];
        [_statValues addObject:val];
        [_statPercents addObject:pct];
        column++;
    }
    _statCaptions[0].textColor = BCCOrange();
    _statCaptions[1].textColor = BCCBlue();

    _dividerA = [UIView new];
    _dividerB = [UIView new];
    for (UIView *divider in @[_dividerA, _dividerB]) {
        divider.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.13];
        [self addSubview:divider];
    }

    _barTrack = [UIView new];
    _barTrack.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.18];
    _barTrack.layer.cornerRadius = 3;
    _barTrack.layer.masksToBounds = YES;
    _barOn = [UIView new];
    _barOn.backgroundColor = BCCOrange();
    _barOff = [UIView new];
    _barOff.backgroundColor = BCCBlue();
    [_barTrack addSubview:_barOn];
    [_barTrack addSubview:_barOff];
    [self addSubview:_barTrack];

    _footerLabel = [self makeLabel:@"" size:10 weight:UIFontWeightRegular mono:NO];
    _footerLabel.textColor = [UIColor tertiaryLabelColor];
    _footerLabel.textAlignment = NSTextAlignmentLeft;
    [self addSubview:_footerLabel];

    [self setExpanded:NO];
    return self;
}

- (void)setExpanded:(BOOL)expanded {
    _expanded = expanded;
    _compactStack.hidden = expanded;
    NSArray *expandedViews = @[_headerLabel, _stateLabel, _stateDot, _barTrack, _footerLabel,
                               _dividerA, _dividerB];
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
    _compactCaption.text = s.active ? @"亮屏" : (hasData ? @"亮屏 · 已结束" : @"亮屏");

    if (hasData) {
        _compactFoot.text = [NSString stringWithFormat:@"息屏 %@ · 合计 %@",
                             BCCTimeShort(off), BCCTimeShort(total)];
    } else {
        _compactFoot.text = @"等待拔线开始";
    }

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
        _stateDot.backgroundColor = [UIColor tertiaryLabelColor];
        _stateLabel.text = @"已结束";
    } else {
        _stateDot.backgroundColor = [UIColor tertiaryLabelColor];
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

    [self layoutBarsWithOn:on off:off total:total];

    // 无障碍：把整块面板读成一句话。
    self.accessibilityLabel = hasData
        ? [NSString stringWithFormat:@"本轮续航，亮屏 %@，息屏 %@，合计 %@",
           BCCTimeLong(on), BCCTimeLong(off), BCCTimeLong(total)]
        : @"本轮续航还没有记录";

    [self setNeedsLayout];
}

- (void)layoutBarsWithOn:(double)on off:(double)off total:(double)total {
    // 条宽依赖布局结果，等 layoutSubviews 排完再落，避免用上一次的宽度画错。
    _pendingOn = on;
    _pendingOff = off;
    _pendingTotal = total;
}

- (void)layoutBarTrack:(UIView *)track on:(UIView *)onBar off:(UIView *)offBar
                  size:(CGSize)size on:(double)on off:(double)off total:(double)total
                radius:(CGFloat)radius {
    track.layer.cornerRadius = radius;
    if (size.width <= 0 || size.height <= 0) return;
    if (total <= 0.001) {
        onBar.frame = CGRectMake(0, 0, size.width, size.height);
        onBar.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.22];
        offBar.frame = CGRectZero;
        return;
    }
    onBar.backgroundColor = BCCOrange();
    CGFloat onWidth = (CGFloat)(size.width * (on / total));
    onBar.frame = CGRectMake(0, 0, onWidth, size.height);
    offBar.frame = CGRectMake(onWidth, 0, size.width - onWidth, size.height);
}

#pragma mark 布局

- (void)layoutSubviews {
    [super layoutSubviews];

    CGFloat width = self.bounds.size.width;
    CGFloat height = self.bounds.size.height;
    if (width <= 1 || height <= 1) return;

    CGFloat pad = 15.0;

    if (!self.expanded) {
        // 父视图进 layoutSubviews 时 Auto Layout 已经解完，holder 的宽度就是最终宽度。
        _compactTrack.frame = _compactBarHolder.bounds;
        [self layoutBarTrack:_compactTrack on:_compactOnBar off:_compactOffBar
                        size:_compactTrack.bounds.size
                          on:_pendingOn off:_pendingOff total:_pendingTotal radius:2];
        return;
    }

    CGFloat headerY = 15.0;
    _headerLabel.frame = CGRectMake(pad, headerY, width - pad * 2 - 76, 18);
    _stateLabel.frame = CGRectMake(width - pad - 66, headerY + 1, 66, 16);
    _stateDot.frame = CGRectMake(CGRectGetMinX(_stateLabel.frame) - 12, headerY + 6, 6, 6);

    CGFloat gap = 8.0;
    CGFloat columnWidth = (width - pad * 2 - gap * 2) / 3.0;
    CGFloat columnY = 45.0;
    CGFloat columnHeight = 82.0;
    for (NSUInteger index = 0; index < _statBoxes.count; index++) {
        UIView *box = _statBoxes[index];
        box.frame = CGRectMake(pad + index * (columnWidth + gap), columnY, columnWidth, columnHeight);
        UILabel *caption = _statCaptions[index];
        UILabel *value = _statValues[index];
        UILabel *percent = _statPercents[index];
        caption.frame = CGRectMake(0, 0, columnWidth, 14);
        value.frame = CGRectMake(0, 18, columnWidth, 46);
        percent.frame = CGRectMake(0, 50, columnWidth, 13);
    }
    _dividerA.frame = CGRectMake(pad + columnWidth + gap / 2.0, columnY + 4, 1.0 / [UIScreen mainScreen].scale, columnHeight - 8);
    _dividerB.frame = CGRectMake(pad + columnWidth * 2 + gap * 1.5, columnY + 4, 1.0 / [UIScreen mainScreen].scale, columnHeight - 8);

    CGFloat barY = 138.0;
    _barTrack.frame = CGRectMake(pad, barY, width - pad * 2, 6);
    _footerLabel.frame = CGRectMake(pad, barY + 16, width - pad * 2, 13);

    [self layoutBarTrack:_barTrack on:_barOn off:_barOff
                    size:_barTrack.bounds.size
                      on:_pendingOn off:_pendingOff total:_pendingTotal radius:3];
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
