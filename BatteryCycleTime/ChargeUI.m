#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Preferences/PSViewController.h>
#import <math.h>
#import "BCTheme.h"

// 充电记录的全部界面。数据有两路：
//   1) charging.plist —— SpringBoard 每秒采样、每 15 秒落盘，负责「整段曲线」；
//   2) 本进程每秒读一次 IOKit/HID —— 负责页面上的实时数字，不受落盘间隔影响。
// 设置页自己也有电池权限，所以打开页面时看到的功率和温度是真的每秒在跳。

extern NSDictionary *BCReadChargeBattery(void);
extern NSDictionary *BCReadHIDSensors(void);
extern NSDictionary *BCHIDPowerRails(NSDictionary *hid, NSDictionary *bat);
extern NSDictionary *BCHIDThermalSummary(NSDictionary *hid);

static NSString * const BCChgFile =
    @"/var/mobile/Library/Preferences/BatteryCycleTime/charging.plist";
// 与 Tweak.xm 里的 BCChargeClearFlag 必须是同一个路径
static NSString * const BCChgClearFlag =
    @"/var/mobile/Library/Preferences/BatteryCycleTime/charging.clear";

#pragma mark - 颜色与格式化

// 颜色统一由 BCTheme 提供：浅色 / 深色两套，跟随系统外观自动切换。
// 卡片底色改由 BCGlassApply / BCThemeGlassDeep 处理，不再有单独的包装函数。
static UIColor *BCChgLabel(void)   { return BCThemeLabel(); }
static UIColor *BCChgLabel2(void)  { return BCThemeLabel2(); }
static UIColor *BCChgLabel3(void)  { return BCThemeLabel3(); }
static UIColor *BCChgSep(void)     { return BCThemeSep(); }
static UIColor *BCChgOrange(void)  { return BCThemeAccent(); }   // 主数据色（电量曲线 / 圆环）
static UIColor *BCChgBlue(void)    { return BCThemeCyan(); }     // 功率曲线
static UIColor *BCChgRed(void)     { return BCThemeRed(); }      // 温度曲线 / 危险
static UIColor *BCChgGreen(void)   { return BCThemeGreen(); }    // 正常 / 效率

static UIFont *BCChgNumberFont(CGFloat size, UIFontWeight weight) {
    return [UIFont monospacedDigitSystemFontOfSize:size weight:weight];
}

static BOOL BCChgTempOK(double t) { return (t > 1.0 && t < 110.0); }

static NSString *BCChgGrouped(double v) {
    static NSNumberFormatter *f = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSNumberFormatter new];
        f.numberStyle = NSNumberFormatterDecimalStyle;
        f.maximumFractionDigits = 0;
    });
    return [f stringFromNumber:@((double)llround(v))];
}

static NSString *BCChgDurationShort(double sec) {
    if (sec < 1) return @"—";
    if (sec < 60) return [NSString stringWithFormat:@"%.0fs", sec];
    NSInteger m = (NSInteger)llround(sec / 60.0);
    if (m < 60) return [NSString stringWithFormat:@"%ldm", (long)m];
    return [NSString stringWithFormat:@"%ldh%02ldm", (long)(m / 60), (long)(m % 60)];
}

// PD 只有 5/9/15/20V 四档。AdapterDetails 在部分机型恒报 5V 基础档，
// 这时用实测电压向上取到最近的档位，才能算出 9V×3A=27W 这样的真实上限；
// 直接拿 8.25V×3A 会得到 25W，和充电器标的 27W 对不上。
static double BCChgNearestPDVoltage(double v) {
    static const double levels[] = {5.0, 9.0, 15.0, 20.0};
    for (int i = 0; i < 4; i++) {
        if (v <= levels[i] + 0.01) return levels[i];
    }
    return v;
}

static NSDateFormatter *BCChgTimeFmt(BOOL withSeconds) {
    static NSDateFormatter *shortF = nil, *longF = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shortF = [NSDateFormatter new];
        shortF.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        shortF.dateFormat = @"HH:mm";
        longF = [NSDateFormatter new];
        longF.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        longF.dateFormat = @"HH:mm:ss";
    });
    return withSeconds ? longF : shortF;
}

static NSDateFormatter *BCChgDayFmt(void) {
    static NSDateFormatter *f = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        f.dateFormat = @"M月d日 HH:mm";
    });
    return f;
}

static NSString *BCChgWatts(double w) {
    if (w <= 0.05) return @"—";
    if (w < 10) return [NSString stringWithFormat:@"%.1f", w];
    return [NSString stringWithFormat:@"%.0f", w];
}

// 只关心电池温度。优先电池区域的峰值（2.6 起写 maxBatteryC），
// 老记录没有这个键，回退 maxTemp——那本来就是 IOKit 的电芯温度。
static double BCChgMaxHot(NSDictionary *rec) {
    NSNumber *n = [rec[@"maxBatteryC"] isKindOfClass:[NSNumber class]] ? rec[@"maxBatteryC"] : nil;
    if (n && BCChgTempOK(n.doubleValue)) return n.doubleValue;
    double t = [rec[@"maxTemp"] doubleValue];
    return BCChgTempOK(t) ? t : -1;
}

static double BCChgZoneMax(NSDictionary *rec, NSString *key) {
    NSNumber *n = [rec[key] isKindOfClass:[NSNumber class]] ? rec[key] : nil;
    return (n && BCChgTempOK(n.doubleValue)) ? n.doubleValue : -1;
}

static UIColor *BCChgTempColor(double c) {
    if (c >= 45) return BCThemeRed();
    if (c >= 40) return BCThemeOrange();
    if (c >= 35) return BCThemeYellow();
    return BCThemeGreen();
}

static NSDictionary *BCChgStore(void) {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:BCChgFile];
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
}
static NSArray *BCChgHistoryOf(NSDictionary *store) {
    NSArray *h = store[@"history"];
    return [h isKindOfClass:[NSArray class]] ? h : @[];
}
static NSDictionary *BCChgLiveOf(NSDictionary *store) {
    NSDictionary *l = store[@"live"];
    return ([l isKindOfClass:[NSDictionary class]] && l.count) ? l : nil;
}

#pragma mark - 圆环

@interface BCChgRing : UIView
@property (nonatomic) double progress;
@property (nonatomic, copy) NSString *text;
@end

@implementation BCChgRing

// 深浅色切换后 CGColor 不会自己变，得重画一遍。
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    [self setNeedsDisplay];
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
    }
    return self;
}
- (void)setProgress:(double)progress {
    _progress = MAX(0, MIN(1, progress));
    [self setNeedsDisplay];
}
- (void)setText:(NSString *)text {
    _text = [text copy];
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    CGFloat line = 7.0;
    CGRect r = CGRectInset(self.bounds, line / 2 + 1, line / 2 + 1);
    UIBezierPath *bg = [UIBezierPath bezierPathWithOvalInRect:r];
    bg.lineWidth = line;
    [BCChgSep() setStroke];
    [bg stroke];

    if (self.progress > 0.001) {
        UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r))
                                                          radius:r.size.width / 2
                                                      startAngle:-M_PI_2
                                                        endAngle:-M_PI_2 + M_PI * 2 * self.progress
                                                       clockwise:YES];
        arc.lineWidth = line;
        arc.lineCapStyle = kCGLineCapRound;
        [BCChgOrange() setStroke];
        [arc stroke];
    }

    NSString *text = self.text ?: @"";
    NSDictionary *attrs = @{NSFontAttributeName: BCChgNumberFont(17, UIFontWeightSemibold),
                            NSForegroundColorAttributeName: BCChgLabel()};
    CGSize size = [text sizeWithAttributes:attrs];
    [text drawAtPoint:CGPointMake((self.bounds.size.width - size.width) / 2,
                                  (self.bounds.size.height - size.height) / 2)
       withAttributes:attrs];
}
@end

#pragma mark - 卡片底座

@interface BCChgCard : UIView
@end
@implementation BCChgCard
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        BCGlassApply(self, BCRadiusCard);
        BCGlassBlurAdd(self);
        self.translatesAutoresizingMaskIntoConstraints = NO;
    }
    return self;
}
// 显式给 shadowPath，省掉 Core Animation 每帧推算阴影轮廓的离屏渲染。
- (void)layoutSubviews {
    [super layoutSubviews];
    BCGlassBlurLayout(self);
    BCGlassShadowPath(self);
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    BCGlassRefresh(self, BCRadiusCard);
}
@end

#pragma mark - 顶部：圆环 + 当前功率 + 状态

@interface BCChgHeroCard : BCChgCard
@property (nonatomic, strong) BCChgRing *ring;
@property (nonatomic, strong) UILabel *power;
@property (nonatomic, strong) UILabel *powerUnit;
@property (nonatomic, strong) UILabel *status;
@property (nonatomic, strong) UILabel *detail;
- (void)applyPercent:(double)percent power:(double)power
              status:(NSString *)status detail:(NSString *)detail;
@end

@implementation BCChgHeroCard
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _ring = [[BCChgRing alloc] initWithFrame:CGRectZero];
    _ring.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_ring];

    _power = [[UILabel alloc] init];
    _power.font = BCChgNumberFont(40, UIFontWeightMedium);
    _power.textColor = BCChgLabel();
    _power.translatesAutoresizingMaskIntoConstraints = NO;
    _power.adjustsFontSizeToFitWidth = YES;
    _power.minimumScaleFactor = 0.6;
    [self addSubview:_power];

    _powerUnit = [[UILabel alloc] init];
    _powerUnit.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    _powerUnit.textColor = BCChgLabel2();
    _powerUnit.text = @"W";
    _powerUnit.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_powerUnit];

    _status = [[UILabel alloc] init];
    _status.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    _status.textColor = BCChgLabel();
    _status.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_status];

    _detail = [[UILabel alloc] init];
    _detail.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    _detail.textColor = BCChgLabel2();
    _detail.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_detail];

    [NSLayoutConstraint activateConstraints:@[
        [_ring.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:18],
        [_ring.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_ring.widthAnchor constraintEqualToConstant:76],
        [_ring.heightAnchor constraintEqualToConstant:76],

        [_power.leadingAnchor constraintEqualToAnchor:_ring.trailingAnchor constant:16],
        [_power.topAnchor constraintEqualToAnchor:self.topAnchor constant:18],
        [_power.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-16],

        [_powerUnit.leadingAnchor constraintEqualToAnchor:_power.trailingAnchor constant:3],
        [_powerUnit.firstBaselineAnchor constraintEqualToAnchor:_power.firstBaselineAnchor],
        [_powerUnit.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-16],

        [_status.leadingAnchor constraintEqualToAnchor:_power.leadingAnchor],
        [_status.topAnchor constraintEqualToAnchor:_power.bottomAnchor constant:0],
        [_status.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-16],

        [_detail.leadingAnchor constraintEqualToAnchor:_power.leadingAnchor],
        [_detail.topAnchor constraintEqualToAnchor:_status.bottomAnchor constant:3],
        [_detail.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-16],
        [self.heightAnchor constraintEqualToConstant:106],
    ]];
    return self;
}

- (void)applyPercent:(double)percent power:(double)power
              status:(NSString *)status detail:(NSString *)detail {
    if (percent < 0 || percent > 100.5) {
        self.ring.progress = 0;
        self.ring.text = @"--";
    } else {
        self.ring.progress = percent / 100.0;
        self.ring.text = [NSString stringWithFormat:@"%.0f%%", percent];
    }
    if (power > 0.05) {
        self.power.text = BCChgWatts(power);
        self.powerUnit.hidden = NO;
    } else {
        self.power.text = @"—";
        self.powerUnit.hidden = YES;
    }
    self.status.text = status;
    self.detail.text = detail;
}
@end

#pragma mark - 曲线

@interface BCChgChart : UIView
@property (nonatomic, strong) NSArray *points;
@property (nonatomic) NSInteger mode;   // 0 电量 1 功率 2 温度
@property (nonatomic) double duration;
@property (nonatomic, strong) NSDate *startDate;
@property (nonatomic, strong) UIColor *tint;
@end

@implementation BCChgChart

// 深浅色切换后 CGColor 不会自己变，得重画一遍。
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    [self setNeedsDisplay];
}

- (void)setPoints:(NSArray *)points {
    _points = points;
    [self setNeedsDisplay];
}
- (void)setMode:(NSInteger)mode {
    _mode = mode;
    [self setNeedsDisplay];
}
- (void)setDuration:(double)duration {
    _duration = duration;
    [self setNeedsDisplay];
}
- (void)setStartDate:(NSDate *)startDate {
    _startDate = startDate;
    [self setNeedsDisplay];
}

- (double)valueOfPoint:(NSDictionary *)pt {
    if (self.mode == 0) return [pt[@"p"] doubleValue];
    if (self.mode == 1) return [pt[@"w"] doubleValue];
    // 温度曲线也只画电池温度，和卡片保持一致
    double temp = [pt[@"temp"] doubleValue];
    if (BCChgTempOK(temp)) return temp;
    double hot = [pt[@"hot"] doubleValue];
    return BCChgTempOK(hot) ? hot : -1;
}

- (void)drawRect:(CGRect)rect {
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height - 18;
    if (W < 10 || H < 10) return;

    NSArray *pts = self.points;
    if (![pts isKindOfClass:[NSArray class]] || pts.count < 2) {
        NSDictionary *attrs = @{NSFontAttributeName: [UIFont systemFontOfSize:12],
                                NSForegroundColorAttributeName: BCChgLabel3()};
        NSString *empty = @"还没有数据";
        CGSize s = [empty sizeWithAttributes:attrs];
        [empty drawAtPoint:CGPointMake((W - s.width) / 2, H / 2 - 8) withAttributes:attrs];
        return;
    }

    double duration = self.duration;
    if (duration <= 0) duration = [[pts.lastObject objectForKey:@"t"] doubleValue];
    if (duration <= 0) duration = 1;

    // y 轴范围跟着数据走：只充 3% 的时候固定 0~100 会画成一条直线
    double minV = 1e9, maxV = -1e9;
    for (NSDictionary *pt in pts) {
        double v = [self valueOfPoint:pt];
        if (v < -100 || !isfinite(v)) continue;
        if (v < minV) minV = v;
        if (v > maxV) maxV = v;
    }
    if (minV > maxV) {
        NSDictionary *attrs = @{NSFontAttributeName: [UIFont systemFontOfSize:12],
                                NSForegroundColorAttributeName: BCChgLabel3()};
        NSString *empty = @"没有有效的温度读数";
        CGSize s = [empty sizeWithAttributes:attrs];
        [empty drawAtPoint:CGPointMake((W - s.width) / 2, H / 2 - 8) withAttributes:attrs];
        return;
    }

    double lo = 0, hi = 1;
    if (self.mode == 0) {
        lo = MAX(0, minV - 1.5);
        hi = MIN(100, maxV + 1.5);
        if (hi - lo < 4) { double mid = (hi + lo) / 2; lo = MAX(0, mid - 2); hi = MIN(100, mid + 2); }
    } else if (self.mode == 1) {
        lo = 0;
        hi = MAX(5, maxV * 1.15);
    } else {
        lo = minV - 1.0;
        hi = maxV + 1.0;
        if (hi - lo < 3) { double mid = (hi + lo) / 2; lo = mid - 1.5; hi = mid + 1.5; }
    }
    if (hi <= lo) hi = lo + 1;

    // 三条横向网格线 + 右侧刻度
    NSDictionary *tickAttrs = @{NSFontAttributeName: BCChgNumberFont(9, UIFontWeightRegular),
                                NSForegroundColorAttributeName: BCChgLabel3()};
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [BCChgSep() colorWithAlphaComponent:0.6].CGColor);
    CGContextSetLineWidth(ctx, 0.5);
    for (int i = 0; i <= 2; i++) {
        double v = lo + (hi - lo) * i / 2.0;
        CGFloat y = H - (v - lo) / (hi - lo) * H;
        CGContextMoveToPoint(ctx, 0, y);
        CGContextAddLineToPoint(ctx, W - 34, y);
        CGContextStrokePath(ctx);
        NSString *label = (self.mode == 0)
            ? [NSString stringWithFormat:@"%.0f%%", v]
            : (self.mode == 1 ? [NSString stringWithFormat:@"%.0fW", v]
                              : [NSString stringWithFormat:@"%.0f°", v]);
        [label drawAtPoint:CGPointMake(W - 30, y - 5) withAttributes:tickAttrs];
    }

    CGFloat plotW = W - 34;
    UIBezierPath *line = [UIBezierPath bezierPath];
    CGPoint first = CGPointZero, last = CGPointZero;
    double peakV = -1e9, peakT = 0;
    BOOL started = NO;
    for (NSDictionary *pt in pts) {
        double v = [self valueOfPoint:pt];
        if (v < -100 || !isfinite(v)) continue;
        double t = [[pt objectForKey:@"t"] doubleValue];
        CGFloat x = (CGFloat)(t / duration) * plotW;
        CGFloat y = H - (CGFloat)((v - lo) / (hi - lo)) * H;
        y = MAX(1, MIN(H - 1, y));
        CGPoint p = CGPointMake(x, y);
        if (!started) { [line moveToPoint:p]; first = p; started = YES; }
        else [line addLineToPoint:p];
        last = p;
        if (v > peakV) { peakV = v; peakT = t; }
    }
    if (!started) return;

    // 面积填充
    UIBezierPath *fill = [line copy];
    [fill addLineToPoint:CGPointMake(last.x, H)];
    [fill addLineToPoint:CGPointMake(first.x, H)];
    [fill closePath];
    UIColor *tint = self.tint ?: BCChgOrange();
    CGContextSaveGState(ctx);
    [fill addClip];
    NSArray *colors = @[(id)[tint colorWithAlphaComponent:0.26].CGColor,
                        (id)[tint colorWithAlphaComponent:0.02].CGColor];
    CGGradientRef grad = CGGradientCreateWithColors(NULL, (__bridge CFArrayRef)colors, NULL);
    CGContextDrawLinearGradient(ctx, grad, CGPointMake(0, 0), CGPointMake(0, H), 0);
    CGGradientRelease(grad);
    CGContextRestoreGState(ctx);

    line.lineWidth = 2.0;
    line.lineJoinStyle = kCGLineJoinRound;
    line.lineCapStyle = kCGLineCapRound;
    [tint setStroke];
    [line stroke];

    // 峰值：功率画最大功率点，温度画最高温点，电量不画（右端就是当前值）
    if (self.mode != 0) {
        CGFloat x = (CGFloat)(peakT / duration) * plotW;
        CGFloat y = H - (CGFloat)((peakV - lo) / (hi - lo)) * H;
        UIBezierPath *dot = [UIBezierPath bezierPathWithArcCenter:CGPointMake(x, MAX(3, MIN(H - 3, y)))
                                                           radius:3 startAngle:0
                                                         endAngle:M_PI * 2 clockwise:YES];
        [tint setFill];
        [dot fill];
    }

    // 时间轴：总时长不到 3 分钟带秒，避免三个标签全一样
    if (self.startDate) {
        BOOL withSec = duration < 180;
        NSDictionary *axisAttrs = @{NSFontAttributeName: BCChgNumberFont(9, UIFontWeightRegular),
                                    NSForegroundColorAttributeName: BCChgLabel3()};
        NSString *left = [BCChgTimeFmt(withSec) stringFromDate:self.startDate];
        NSString *mid = [BCChgTimeFmt(withSec) stringFromDate:
                         [self.startDate dateByAddingTimeInterval:duration / 2]];
        NSString *right = [BCChgTimeFmt(withSec) stringFromDate:
                           [self.startDate dateByAddingTimeInterval:duration]];
        [left drawAtPoint:CGPointMake(0, H + 5) withAttributes:axisAttrs];
        CGSize ms = [mid sizeWithAttributes:axisAttrs];
        if (plotW > ms.width + 60) [mid drawAtPoint:CGPointMake((plotW - ms.width) / 2, H + 5) withAttributes:axisAttrs];
        CGSize rs = [right sizeWithAttributes:axisAttrs];
        [right drawAtPoint:CGPointMake(plotW - rs.width, H + 5) withAttributes:axisAttrs];
    }
}
@end

#pragma mark - 曲线卡（分段切换）

@interface BCChgChartCard : BCChgCard
@property (nonatomic, strong) UISegmentedControl *seg;
@property (nonatomic, strong) BCChgChart *chart;
@property (nonatomic, copy) void (^onModeChange)(NSInteger mode);
- (void)applyPoints:(NSArray *)points duration:(double)duration start:(NSDate *)start;
@end

@implementation BCChgChartCard
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _seg = [[UISegmentedControl alloc] initWithItems:@[@"电量", @"功率", @"温度"]];
    _seg.selectedSegmentIndex = 0;
    _seg.translatesAutoresizingMaskIntoConstraints = NO;
    _seg.apportionsSegmentWidthsByContent = YES;
    [_seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged];
    [self addSubview:_seg];

    _chart = [[BCChgChart alloc] initWithFrame:CGRectZero];
    _chart.translatesAutoresizingMaskIntoConstraints = NO;
    _chart.backgroundColor = [UIColor clearColor];
    _chart.tint = BCChgOrange();
    _chart.mode = 0;
    [self addSubview:_chart];

    [NSLayoutConstraint activateConstraints:@[
        [_seg.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
        [_seg.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [_seg.heightAnchor constraintEqualToConstant:30],
        [_seg.widthAnchor constraintEqualToConstant:174],

        [_chart.topAnchor constraintEqualToAnchor:_seg.bottomAnchor constant:8],
        [_chart.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
        [_chart.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [_chart.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10],
        [_chart.heightAnchor constraintEqualToConstant:150],
    ]];
    return self;
}

- (void)segChanged {
    NSInteger mode = self.seg.selectedSegmentIndex;
    self.chart.mode = mode;
    self.chart.tint = (mode == 0) ? BCChgOrange() : (mode == 1 ? BCChgBlue() : BCChgRed());
    if (self.onModeChange) self.onModeChange(mode);
}

- (void)applyPoints:(NSArray *)points duration:(double)duration start:(NSDate *)start {
    self.chart.points = points;
    self.chart.duration = duration;
    self.chart.startDate = start;
}
@end

#pragma mark - 横向小标题 + 数值

@interface BCChgStatColumn : UIView
@property (nonatomic, strong) UILabel *title;
@property (nonatomic, strong) UILabel *value;
@property (nonatomic, strong) UILabel *unit;
@property (nonatomic, strong) UILabel *sub;
@end

@implementation BCChgStatColumn
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _title = [[UILabel alloc] init];
    _title.font = [UIFont systemFontOfSize:11 weight:UIFontWeightRegular];
    _title.textColor = BCChgLabel2();
    _title.textAlignment = NSTextAlignmentCenter;

    _value = [[UILabel alloc] init];
    _value.font = BCChgNumberFont(23, UIFontWeightSemibold);
    _value.textColor = BCChgLabel();
    _value.textAlignment = NSTextAlignmentRight;
    _value.adjustsFontSizeToFitWidth = YES;
    _value.minimumScaleFactor = 0.6;

    _unit = [[UILabel alloc] init];
    _unit.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    _unit.textColor = BCChgLabel2();
    _unit.textAlignment = NSTextAlignmentLeft;

    UIStackView *valueRow = [[UIStackView alloc] initWithArrangedSubviews:@[_value, _unit]];
    valueRow.axis = UILayoutConstraintAxisHorizontal;
    valueRow.alignment = UIStackViewAlignmentLastBaseline;
    valueRow.spacing = 2;

    _sub = [[UILabel alloc] init];
    _sub.font = BCChgNumberFont(10, UIFontWeightRegular);
    _sub.textColor = BCChgLabel3();
    _sub.textAlignment = NSTextAlignmentCenter;
    _sub.adjustsFontSizeToFitWidth = YES;
    _sub.minimumScaleFactor = 0.7;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_title, valueRow, _sub]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 1;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:self.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:4],
        [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-4],
    ]];
    return self;
}
@end

@interface BCChgPowerCard : BCChgCard
@property (nonatomic, strong) BCChgStatColumn *c1;
@property (nonatomic, strong) BCChgStatColumn *c2;
@property (nonatomic, strong) BCChgStatColumn *c3;
@property (nonatomic, strong) UIView *effTrack;
@property (nonatomic, strong) UIView *effFill;
@property (nonatomic, strong) UILabel *effLabel;
@property (nonatomic) double effRatio;
- (void)setAverageMode:(BOOL)avg;
- (void)applyIn:(double)inW inV:(double)inV inA:(double)inA
            bat:(double)batW batV:(double)batV batA:(double)batA
           loss:(double)lossW eff:(double)eff hasIn:(BOOL)hasIn
        batVEst:(BOOL)batVEst archived:(BOOL)archived;
@end

@implementation BCChgPowerCard
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _c1 = [[BCChgStatColumn alloc] initWithFrame:CGRectZero];
    _c2 = [[BCChgStatColumn alloc] initWithFrame:CGRectZero];
    _c3 = [[BCChgStatColumn alloc] initWithFrame:CGRectZero];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_c1, _c2, _c3]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.distribution = UIStackViewDistributionFillEqually;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:row];

    _effTrack = [[UIView alloc] init];
    _effTrack.backgroundColor = [BCChgSep() colorWithAlphaComponent:0.5];
    _effTrack.layer.cornerRadius = BCSpace4;
    _effTrack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_effTrack];

    _effFill = [[UIView alloc] init];
    _effFill.backgroundColor = BCChgGreen();
    _effFill.layer.cornerRadius = BCSpace4;
    _effFill.translatesAutoresizingMaskIntoConstraints = YES;
    [_effTrack addSubview:_effFill];

    _effLabel = [[UILabel alloc] init];
    _effLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    _effLabel.textColor = BCChgLabel2();
    _effLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_effLabel];

    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:11],
        [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
        [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],

        [_effTrack.topAnchor constraintEqualToAnchor:row.bottomAnchor constant:9],
        [_effTrack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
        [_effTrack.heightAnchor constraintEqualToConstant:5],
        [_effTrack.trailingAnchor constraintEqualToAnchor:_effLabel.leadingAnchor constant:-10],
        [_effTrack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-11],

        [_effLabel.centerYAnchor constraintEqualToAnchor:_effTrack.centerYAnchor],
        [_effLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
        [_effLabel.widthAnchor constraintEqualToConstant:62],
    ]];
    [self setAverageMode:NO];
    return self;
}

- (void)setAverageMode:(BOOL)avg {
    self.c1.title.text = avg ? @"平均输入" : @"输入";
    self.c2.title.text = avg ? @"平均电池" : @"电池";
    self.c3.title.text = avg ? @"平均损耗" : @"损耗";
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect r = self.effTrack.bounds;
    self.effFill.frame = CGRectMake(0, 0, r.size.width * self.effRatio, r.size.height);
}

- (void)applyIn:(double)inW inV:(double)inV inA:(double)inA
            bat:(double)batW batV:(double)batV batA:(double)batA
           loss:(double)lossW eff:(double)eff hasIn:(BOOL)hasIn
        batVEst:(BOOL)batVEst archived:(BOOL)archived {
    self.c1.value.text = hasIn ? BCChgWatts(inW) : @"—";
    self.c1.unit.text = hasIn ? @"W" : @"";
    // 归档模式下这两个数是那次会话结束前的最后一帧（涓流），和上面的平均值
    // 「4.9W」放在一起会让人以为算错了，标清「收尾时」。
    self.c1.sub.text = (inV > 0)
        ? [NSString stringWithFormat:@"%@%.2fV %.2fA", archived ? @"收尾时 " : @"", inV, inA]
        : @"—";

    self.c2.value.text = BCChgWatts(batW);
    self.c2.unit.text = @"W";
    // 电压是按电量估的（两条读数都掉到保护板侧的低压），标个 ≈ 别让人当成实测。
    // 归档模式下这组电压电流是那次会话结束前的最后一帧，不写「收尾时」会被
    // 当成此刻的读数——页面顶上可是写着「未在充电」。
    if (batV > 0) {
        NSString *tail = [NSString stringWithFormat:@"%@%.2fV %.2fA", batVEst ? @"≈" : @"", batV, batA];
        self.c2.sub.text = archived ? [NSString stringWithFormat:@"收尾时 %@", tail] : tail;
    } else {
        self.c2.sub.text = @"—";
    }

    self.c3.value.text = (lossW > 0.05) ? BCChgWatts(lossW) : @"—";
    self.c3.unit.text = (lossW > 0.05) ? @"W" : @"";
    // 这个差值不只是转换损耗，还包括亮屏时整机直接从充电器取走的那部分
    self.c3.sub.text = (lossW > 0.05) ? @"含整机取电" : @"—";

    self.c1.hidden = !hasIn;
    BOOL showEff = (hasIn && eff > 0);
    self.effTrack.hidden = !showEff;
    self.effLabel.hidden = !showEff;
    // 叫「进电池」不叫「效率」也不叫「充入」：
    //   · 分母是充电口功率、分子是进电池的功率，差值主要是整机在用电，按「效率」理解会以为充电器白干；
    //   · 「充入 70%」又容易被读成「电量充进去了 70 个点」，而记录里明明是 53%→92%（39 个点）。
    self.effLabel.text = showEff ? [NSString stringWithFormat:@"进电池 %.0f%%", eff] : @"";
    self.effRatio = MAX(0.02, MIN(1.0, eff / 100.0));
    [self setNeedsLayout];
}
@end

#pragma mark - 温度卡

@interface BCChgThermalBar : UIView
@property (nonatomic) double value;   // °C
@end
@implementation BCChgThermalBar

// 深浅色切换后 CGColor 不会自己变，得重画一遍。
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    [self setNeedsDisplay];
}
- (void)setValue:(double)value {
    _value = value;
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    UIBezierPath *bg = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, W, H) cornerRadius:H / 2];
    [BCChgSep() setFill];
    [bg fill];
    if (!BCChgTempOK(self.value)) return;
    CGFloat ratio = MAX(0.03, MIN(1.0, (self.value - 25.0) / 25.0));
    UIBezierPath *fill = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, W * ratio, H)
                                                       cornerRadius:H / 2];
    [BCChgTempColor(self.value) setFill];
    [fill fill];
}
@end

@interface BCChgTempRow : UIView
@property (nonatomic, strong) UILabel *name;
@property (nonatomic, strong) UILabel *source;   // 原始传感器名，用来核对温度来源
@property (nonatomic, strong) UILabel *value;
@property (nonatomic, strong) BCChgThermalBar *bar;
@end

@implementation BCChgTempRow
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _name = [[UILabel alloc] init];
    _name.font = [UIFont systemFontOfSize:12.5];
    _name.textColor = BCChgLabel2();

    _source = [[UILabel alloc] init];
    _source.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightRegular];
    _source.textColor = BCChgLabel3();
    _source.lineBreakMode = NSLineBreakByTruncatingTail;
    _source.hidden = YES;

    UIStackView *labelBox = [[UIStackView alloc] initWithArrangedSubviews:@[_name, _source]];
    labelBox.axis = UILayoutConstraintAxisVertical;
    labelBox.spacing = 1;
    labelBox.alignment = UIStackViewAlignmentLeading;

    _value = [[UILabel alloc] init];
    _value.font = BCChgNumberFont(14, UIFontWeightSemibold);
    _value.textColor = BCChgLabel();
    _value.textAlignment = NSTextAlignmentRight;

    _bar = [[BCChgThermalBar alloc] initWithFrame:CGRectZero];
    _bar.backgroundColor = [UIColor clearColor];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[labelBox, _value, _bar]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:self.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [labelBox.widthAnchor constraintEqualToConstant:96],
        [_value.widthAnchor constraintEqualToConstant:56],
        [_bar.heightAnchor constraintEqualToConstant:5],
    ]];
    return self;
}
@end

@interface BCChgThermalCard : BCChgCard
@property (nonatomic, strong) UILabel *title;
@property (nonatomic, strong) UILabel *peak;
@property (nonatomic, strong) UILabel *detail;
@property (nonatomic, strong) NSMutableArray<BCChgTempRow *> *rows;
@property (nonatomic, strong) UIStackView *listStack;
@property (nonatomic, copy) void (^onTap)(void);
@property (nonatomic) BOOL live;   // YES：此刻的读数；NO：某次充电记录的峰值
@property (nonatomic) BOOL canShowDetail;   // 没有 HID 句柄时点进去也是空的，不露入口
- (void)applyRows:(NSArray<NSDictionary *> *)rows;   // [{name, c, src}]
- (void)applyRecord:(NSDictionary *)rec;
- (void)applySource:(BCChgTempRow *)row src:(NSString *)src;
- (void)updateHeaderForRows:(NSArray<NSDictionary *> *)rows peak:(double)peak;
@end

@implementation BCChgThermalCard
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _title = [[UILabel alloc] init];
    _title.text = @"温度";
    _title.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    _title.textColor = BCChgLabel();

    _peak = [[UILabel alloc] init];
    _peak.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    _peak.textColor = BCChgLabel2();
    _peak.textAlignment = NSTextAlignmentRight;

    _detail = [[UILabel alloc] init];
    _detail.font = [UIFont systemFontOfSize:11.5];
    _detail.textColor = BCChgBlue();
    _detail.text = @"明细 ›";
    _detail.textAlignment = NSTextAlignmentRight;
    _detail.hidden = YES;
    _detail.userInteractionEnabled = YES;
    [_detail addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(handleTap)]];

    _rows = [NSMutableArray array];
    UIStackView *list = [[UIStackView alloc] init];
    list.axis = UILayoutConstraintAxisVertical;
    list.spacing = 5;
    list.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:list];
    _listStack = list;

    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:_title];
    [header addSubview:_peak];
    [header addSubview:_detail];
    _title.translatesAutoresizingMaskIntoConstraints = NO;
    _peak.translatesAutoresizingMaskIntoConstraints = NO;
    _detail.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:header];

    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
        [header.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
        [header.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
        [header.heightAnchor constraintEqualToConstant:18],
        [_title.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [_title.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [_detail.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [_detail.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [_detail.widthAnchor constraintEqualToConstant:40],
        [_peak.trailingAnchor constraintEqualToAnchor:_detail.leadingAnchor constant:-6],
        [_peak.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [_peak.leadingAnchor constraintGreaterThanOrEqualToAnchor:_title.trailingAnchor constant:6],

        [list.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:7],
        [list.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
        [list.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
        [list.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10],
    ]];
    return self;
}

- (void)handleTap {
    if (self.onTap) self.onTap();
}

- (void)applyRows:(NSArray<NSDictionary *> *)rows {
    // 有明细可看时才露入口。历史记录模式也不露：那时候没有实时 HID 句柄，
    // 点进去只能看到一颗电池温度，反而像是页面坏了。
    // 未插电时同样没有 HID 句柄，只显示这句话，不显示「明细 ›」。
    _detail.hidden = (self.onTap == nil || !self.live || !self.canShowDetail);

    // 每秒刷新时行数一般不变，直接改文本，避免布局抖动
    if (rows.count > 0 && rows.count == self.rows.count) {
        BOOL same = YES;
        for (NSUInteger i = 0; i < rows.count; i++) {
            if (![self.rows[i].name.text isEqualToString:rows[i][@"name"]]) { same = NO; break; }
        }
        if (same) {
            double peak = -1;
            for (NSUInteger i = 0; i < rows.count; i++) {
                double c = [rows[i][@"c"] doubleValue];
                self.rows[i].value.text = BCChgTempOK(c) ? [NSString stringWithFormat:@"%.1f°C", c] : @"—";
                self.rows[i].bar.value = c;
                [self applySource:self.rows[i] src:rows[i][@"src"]];
                if (c > peak) peak = c;
            }
            [self updateHeaderForRows:rows peak:peak];
            return;
        }
    }

    for (UIView *v in self.listStack.arrangedSubviews) {
        [self.listStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    [self.rows removeAllObjects];

    if (rows.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.font = [UIFont systemFontOfSize:11.5];
        empty.textColor = BCChgLabel3();
        empty.numberOfLines = 0;
        empty.text = @"暂时读不到温度传感器";
        [self.listStack addArrangedSubview:empty];
        self.title.text = self.live ? @"温度 · 实时" : @"温度";
        self.peak.text = @"";
        return;
    }

    double peak = -1;
    for (NSDictionary *item in rows) {
        BCChgTempRow *row = [[BCChgTempRow alloc] initWithFrame:CGRectZero];
        row.name.text = item[@"name"];
        [self applySource:row src:item[@"src"]];
        double c = [item[@"c"] doubleValue];
        row.value.text = BCChgTempOK(c) ? [NSString stringWithFormat:@"%.1f°C", c] : @"—";
        row.bar.value = c;
        if (c > peak) peak = c;
        [self.listStack addArrangedSubview:row];
        [self.rows addObject:row];
    }
    [self updateHeaderForRows:rows peak:peak];
}

- (void)applySource:(BCChgTempRow *)row src:(NSString *)src {
    BOOL has = [src isKindOfClass:[NSString class]] && src.length;
    row.source.hidden = !has;
    row.source.text = has ? src : @"";
}

- (void)updateHeaderForRows:(NSArray<NSDictionary *> *)rows peak:(double)peak {
    // 实时页统一叫「温度」：未插电时 HID 温度页通常读不到，只剩电池保护板
    // 这一路，但用户要的是「现在多少度」，写「电池温度」反而像换了一张卡。
    // 不写「机身温度」——最高那一行往往是 SoC 或没名字的传感器，
    // 叫机身温度会让人以为整机都这么烫。
    // 记录详情页仍是单行「电池」，那是那次充电存下来的峰值。
    self.title.text = self.live ? @"温度 · 实时" : @"温度";
    self.peak.text = (!self.live && peak > 0 && rows.count > 1)
        ? [NSString stringWithFormat:@"峰值 %.1f°C", peak] : @"";
}

- (void)applyRecord:(NSDictionary *)rec {
    self.live = NO;   // 历史记录里是那一次的峰值，不是此刻
    // 记录里只有电池 / 充电 IC / SoC 三个区域的峰值，闪存和其他当时没存，不列。
    NSMutableArray *rows = [NSMutableArray array];
    double battery = BCChgZoneMax(rec, @"maxBatteryC");
    double charger = BCChgZoneMax(rec, @"maxChargerC");
    double soc = BCChgZoneMax(rec, @"maxSocC");
    if (!BCChgTempOK(battery)) battery = [rec[@"maxTemp"] doubleValue];
    if (BCChgTempOK(battery)) [rows addObject:@{@"name": @"电池", @"c": @(battery)}];
    if (BCChgTempOK(charger)) [rows addObject:@{@"name": @"充电 IC", @"c": @(charger)}];
    if (BCChgTempOK(soc)) [rows addObject:@{@"name": @"SoC", @"c": @(soc)}];
    [self applyRows:rows];
}
@end

#pragma mark - 充电器卡

@interface BCChgAdapterCard : BCChgCard
@property (nonatomic, strong) UILabel *icon;
@property (nonatomic, strong) UILabel *name;
@property (nonatomic, strong) UILabel *detail;
- (void)applyAdapter:(NSDictionary *)adapter inV:(double)inV inA:(double)inA
           archived:(BOOL)archived peakIn:(double)peakInW;
@end

@implementation BCChgAdapterCard
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _icon = [[UILabel alloc] init];
    _icon.font = [UIFont systemFontOfSize:20];
    _icon.text = @"⚡️";
    _icon.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_icon];

    _name = [[UILabel alloc] init];
    _name.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    _name.textColor = BCChgLabel();
    _name.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_name];

    _detail = [[UILabel alloc] init];
    _detail.font = [UIFont systemFontOfSize:11.5];
    _detail.textColor = BCChgLabel2();
    _detail.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_detail];

    [NSLayoutConstraint activateConstraints:@[
        [_icon.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14],
        [_icon.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_name.leadingAnchor constraintEqualToAnchor:_icon.trailingAnchor constant:8],
        [_name.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
        [_name.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [_detail.leadingAnchor constraintEqualToAnchor:_name.leadingAnchor],
        [_detail.topAnchor constraintEqualToAnchor:_name.bottomAnchor constant:3],
        [_detail.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [self.heightAnchor constraintEqualToConstant:56],
    ]];
    return self;
}

// archived = YES 表示「某一次已完成记录用过的充电器」，不是此刻插着的。
// 这种情况下不能写「5.0V / 3.00A 档」：那两个数来自 AdapterDetails 的基础档，
// 在那次充电里也未必成立，而且没有实测输入轨可以纠正。只写能核实的部分：
// 是否无线、那次记录里的峰值输入功率。
- (void)applyAdapter:(NSDictionary *)adapter inV:(double)inV inA:(double)inA
           archived:(BOOL)archived peakIn:(double)peakInW {
    NSMutableArray *bits = [NSMutableArray array];
    double mv = [adapter[@"mv"] doubleValue];
    double ma = [adapter[@"ma"] doubleValue];
    double watts = [adapter[@"watts"] doubleValue];
    NSString *name = adapter[@"name"] ?: @"充电器";

    if (archived) {
        if ([adapter[@"wireless"] boolValue]) [bits addObject:@"无线"];
        if (peakInW > 0) {
            [bits addObject:[NSString stringWithFormat:@"峰值输入 %@ W", BCChgWatts(peakInW)]];
        } else {
            [bits addObject:@"未记录输入功率"];
        }
        self.name.text = [NSString stringWithFormat:@"本次使用 · %@", name];
        self.name.textColor = BCChgLabel2();
        self.detail.text = [bits componentsJoinedByString:@" · "];
        self.alpha = 0.72;
        return;
    }

    // 档位电压以「实测输入轨」为准。iOS 15+ 的 AdapterDetails 在部分机型上
    // 一直报基础档 5V，而 VQ0u 已经是 9V 了——照 AdapterDetails 写会显示成
    // 5V/15W，和上方的实测 9V 自相矛盾。实测高于 5.5V 就说明协议已经升压，
    // 再向上取到最近的 PD 档（5/9/15/20V），别把线损后的 8.25V 当成档位。
    if (inV > 5.5 && inV * 1000.0 > mv) mv = BCChgNearestPDVoltage(inV) * 1000.0;
    // 「档位」和「最大」都是充电器能给的上限，不是此刻实际给了多少；
    // 实测功率在上面那张卡的「输入」里，两个数不一样是正常的（控温会压电流）。
    if (mv > 0) {
        NSString *volt = [NSString stringWithFormat:@"%.1fV", mv / 1000.0];
        if (ma > 0) [bits addObject:[NSString stringWithFormat:@"%@/%.2fA 档", volt, ma / 1000.0]];
        else [bits addObject:[NSString stringWithFormat:@"%@", volt]];
    }
    // 上限 = 档位电压 × 该档电流，别用 AdapterDetails 里按 5V 算出来的 15W
    if (mv > 0 && ma > 0) {
        double va = mv * ma / 1000000.0;
        if (va > watts) watts = va;
    }
    if (watts > 0) [bits addObject:[NSString stringWithFormat:@"上限 %.0fW", watts]];
    // 本次已经到过的峰值。iPhone 的峰值只维持几分钟，之后必然降流；
    // 只写「最大 27W」会让人以为一直该跑 27W，补一个实测峰值才知道到底跑到过多少。
    if (peakInW > 0 && peakInW > inV * inA + 1.5) {
        [bits addObject:[NSString stringWithFormat:@"峰值 %.0fW", peakInW]];
    }
    if ([adapter[@"wireless"] boolValue]) [bits addObject:@"无线"];
    self.name.text = name;
    self.name.textColor = BCChgLabel();
    self.detail.text = bits.count ? [bits componentsJoinedByString:@" · "] : @"未读到协商信息";
    self.alpha = 1.0;
}
@end

#pragma mark - 充电瓶颈提示

// 输入功率不是「充电器多少瓦就该跑多少瓦」，它取三者的最小值：
//   手机自己要多少（电量、电池温度、屏幕亮不亮）、充电器这一档能给多少、
//   线材能过多大电流。这里按「最可能卡住的那一个」排序，只输出一句结论，
//   不堆参数——参数上面两张卡已经写全了。
static NSString *BCChgBottleneckText(double percent, double tempC,
                                     double inV, double inA, double batW,
                                     NSDictionary *adapter) {
    if (inV <= 0.1 || inA <= 0.01) return nil;
    // 进电池的功率明显大于口上读数：MiniWatts 在 17/18 上确认的「半值」现象，
    // 两个传感器一起读一半时效率看不出来，只有这一条能提醒用户读数偏低。
    if (batW > inV * inA * 1.10) {
        return @"输入传感器读数偏低（MiniWatts 同款半值现象）：实际输入功率可能更高，以进电池功率为准。";
    }

    double mv = [adapter[@"mv"] doubleValue] / 1000.0;
    double ma = [adapter[@"ma"] doubleValue] / 1000.0;
    double rated = [adapter[@"watts"] doubleValue];
    // AdapterDetails 在部分机型恒报 5V 基础档，实测已经升压就取最近的 PD 档。
    if (inV > 5.5 && inV > mv) mv = BCChgNearestPDVoltage(inV);

    // 1) 只停在 5V：根本没进 PD 高压档
    if (inV < 6.0 && (mv >= 9.0 || rated >= 18.0)) {
        return @"只协商到 5V：线材可能不支持 PD，或这个充电口被分给了别的设备。";
    }
    // 2) 温度是最硬的限制，优先于电量和档位
    if (tempC >= 40.0) {
        return [NSString stringWithFormat:
                @"电池 %.1f°C，系统在压电流保护电芯；降到 35°C 以下才会恢复。", tempC];
    }
    if (tempC >= 37.5) {
        return [NSString stringWithFormat:
                @"电池 %.1f°C 偏高，已经接近降流线；摘掉厚壳、别放床上会快一些。", tempC];
    }
    // 3) 80% 以后进恒压段，电流本来就会一路掉到几百 mA
    if (percent >= 80.0) {
        return [NSString stringWithFormat:
                @"电量 %.0f%%，已进入恒压段：电流会一路降到几百 mA，这是正常的。", percent];
    }

    double cap = mv * ma;   // 这一档的理论上限
    double watt = inV * inA;
    // 4) 明显低于档位上限：先看是不是整机在吃，再看充电器/线材
    if (cap > 1.0 && watt < cap * 0.65) {
        double load = MAX(0.0, watt - batW);
        if (load >= 1.5) {
            return [NSString stringWithFormat:
                    @"屏幕和整机正在用掉约 %.1fW，进电池的功率自然比输入少。", load];
        }
        if (percent >= 60.0) {
            return [NSString stringWithFormat:
                    @"电量 %.0f%%，功率会随电量逐步下降；峰值通常只在 50%% 以下出现。", percent];
        }
        return [NSString stringWithFormat:
                @"充电器只给了 %.1fW（这档上限 %.0fW）：可能多口分配，或线材在压流。", watt, cap];
    }
    // 5) 已经贴着档位上限
    if (cap > 1.0 && watt >= cap * 0.85) {
        return [NSString stringWithFormat:
                @"已跑到 %.0fW，接近这档的 %.0fW 上限；想再快只能换支持更高档位的充电器。",
                watt, cap];
    }
    return nil;
}

@interface BCChgHintCard : BCChgCard
@property (nonatomic, strong) UILabel *label;
@end

@implementation BCChgHintCard
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _label = [[UILabel alloc] init];
    _label.font = [UIFont systemFontOfSize:11.5];
    _label.textColor = BCChgLabel2();
    _label.numberOfLines = 0;
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_label];
    [NSLayoutConstraint activateConstraints:@[
        [_label.topAnchor constraintEqualToAnchor:self.topAnchor constant:9],
        [_label.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-9],
        [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14],
        [_label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
    ]];
    return self;
}
- (void)applyText:(NSString *)text {
    self.label.text = text ?: @"";
    self.hidden = (text.length == 0);
}
@end

#pragma mark - 历史行

@interface BCChgSpark : UIView
@property (nonatomic, strong) NSArray *points;
@end
@implementation BCChgSpark

// 深浅色切换后 CGColor 不会自己变，得重画一遍。
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    [self setNeedsDisplay];
}
- (void)setPoints:(NSArray *)points { _points = points; [self setNeedsDisplay]; }
- (void)drawRect:(CGRect)rect {
    NSArray *pts = self.points;
    if (pts.count < 2) return;
    double minV = 1e9, maxV = -1e9, maxT = 0;
    for (NSDictionary *pt in pts) {
        double p = [pt[@"p"] doubleValue], t = [pt[@"t"] doubleValue];
        if (p < minV) minV = p;
        if (p > maxV) maxV = p;
        if (t > maxT) maxT = t;
    }
    if (maxT <= 0) return;
    if (maxV - minV < 1) { maxV += 0.5; minV -= 0.5; }
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    UIBezierPath *line = [UIBezierPath bezierPath];
    BOOL started = NO;
    for (NSDictionary *pt in pts) {
        double p = [pt[@"p"] doubleValue], t = [pt[@"t"] doubleValue];
        CGFloat x = (CGFloat)(t / maxT) * W;
        CGFloat y = H - (CGFloat)((p - minV) / (maxV - minV)) * H;
        CGPoint point = CGPointMake(x, MAX(1, MIN(H - 1, y)));
        if (!started) { [line moveToPoint:point]; started = YES; }
        else [line addLineToPoint:point];
    }
    line.lineWidth = 1.6;
    line.lineJoinStyle = kCGLineJoinRound;
    [BCChgOrange() setStroke];
    [line stroke];
}
@end

@interface BCChgHistoryRow : UIControl
@property (nonatomic, strong) UILabel *day;
@property (nonatomic, strong) UILabel *meta;
@property (nonatomic, strong) UILabel *mah;
@property (nonatomic, strong) BCChgSpark *spark;
@property (nonatomic, copy) void (^onTap)(void);
- (void)applyRecord:(NSDictionary *)rec;
@end

@implementation BCChgHistoryRow

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    self.backgroundColor = BCThemeGlassDeep();
    self.layer.borderColor = BCThemeBorder().CGColor;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = BCThemeGlassDeep();
    self.layer.cornerRadius = BCRadiusInner;   // = 外圆角 20 - 内边距 8
    if (@available(iOS 13.0, *)) self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 0.5;
    self.layer.borderColor = BCThemeBorder().CGColor;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    [self addTarget:self action:@selector(handleTap) forControlEvents:UIControlEventTouchUpInside];

    _day = [[UILabel alloc] init];
    _day.font = BCChgNumberFont(14, UIFontWeightMedium);
    _day.textColor = BCChgLabel();

    _meta = [[UILabel alloc] init];
    _meta.font = [UIFont systemFontOfSize:11.5];
    _meta.textColor = BCChgLabel2();

    _mah = [[UILabel alloc] init];
    _mah.font = BCChgNumberFont(15, UIFontWeightSemibold);
    _mah.textColor = BCChgLabel();
    _mah.textAlignment = NSTextAlignmentRight;

    _spark = [[BCChgSpark alloc] initWithFrame:CGRectZero];
    _spark.backgroundColor = [UIColor clearColor];

    UIStackView *left = [[UIStackView alloc] initWithArrangedSubviews:@[_day, _meta]];
    left.axis = UILayoutConstraintAxisVertical;
    left.spacing = 3;
    left.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:left];

    UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[_mah, _spark]];
    right.axis = UILayoutConstraintAxisVertical;
    right.alignment = UIStackViewAlignmentTrailing;
    right.spacing = 6;
    right.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:right];

    [NSLayoutConstraint activateConstraints:@[
        [left.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14],
        [left.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [left.trailingAnchor constraintLessThanOrEqualToAnchor:right.leadingAnchor constant:-10],
        [right.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [right.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [right.widthAnchor constraintEqualToConstant:78],
        [_spark.widthAnchor constraintEqualToConstant:78],
        [_spark.heightAnchor constraintEqualToConstant:18],
        [self.heightAnchor constraintEqualToConstant:56],
    ]];
    return self;
}

- (void)applyRecord:(NSDictionary *)rec {
    NSDate *start = [rec[@"start"] isKindOfClass:[NSDate class]] ? rec[@"start"] : nil;
    self.day.text = start ? [BCChgDayFmt() stringFromDate:start] : @"—";
    double sp = [rec[@"startPercent"] doubleValue];
    double ep = [rec[@"endPercent"] doubleValue];
    double mah = [rec[@"mah"] doubleValue];
    double sec = [rec[@"seconds"] doubleValue];
    double hot = BCChgMaxHot(rec);

    NSMutableArray *bits = [NSMutableArray array];
    [bits addObject:[NSString stringWithFormat:@"%.0f%% → %.0f%%", sp, ep]];
    [bits addObject:BCChgDurationShort(sec)];
    if (BCChgTempOK(hot)) {
        [bits addObject:[NSString stringWithFormat:@"最高 %.1f°C（电池）", hot]];
    }
    self.meta.text = [bits componentsJoinedByString:@" · "];
    self.mah.text = [NSString stringWithFormat:@"%@ mAh", BCChgGrouped(mah)];
    self.spark.points = rec[@"points"];
}

- (void)handleTap {
    if (self.onTap) self.onTap();
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.55 : 1.0;
}
@end

@interface BCChgSectionTitle : UIView
@property (nonatomic, strong) UILabel *label;
@end
@implementation BCChgSectionTitle
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _label = [[UILabel alloc] init];
    _label.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    _label.textColor = BCChgLabel2();
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_label];
    [NSLayoutConstraint activateConstraints:@[
        [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:4],
        [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [self.heightAnchor constraintEqualToConstant:26],
    ]];
    return self;
}
@end

@interface BCChgLinkRow : UIControl
@property (nonatomic, strong) UILabel *label;
@property (nonatomic, strong) UILabel *arrow;
@end
@implementation BCChgLinkRow

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    self.backgroundColor = BCThemeGlassDeep();
    self.layer.borderColor = BCThemeBorder().CGColor;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = BCThemeGlassDeep();
    self.layer.cornerRadius = BCRadiusInner;
    if (@available(iOS 13.0, *)) self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 0.5;
    self.layer.borderColor = BCThemeBorder().CGColor;
    _label = [[UILabel alloc] init];
    _label.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    _label.textColor = BCChgLabel2();
    _label.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_label];
    _arrow = [[UILabel alloc] init];
    _arrow.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    _arrow.textColor = BCChgLabel3();
    _arrow.text = @"›";
    _arrow.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_arrow];
    [NSLayoutConstraint activateConstraints:@[
        [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14],
        [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_arrow.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [_arrow.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [self.heightAnchor constraintEqualToConstant:40],
    ]];
    return self;
}
@end

#pragma mark - 信息行卡片

@interface BCChgInfoCard : BCChgCard
- (void)applyRows:(NSArray<NSArray<NSString *> *> *)rows;
@end

@implementation BCChgInfoCard {
    UIStackView *_stack;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _stack = [[UIStackView alloc] init];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 0;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_stack];
    [NSLayoutConstraint activateConstraints:@[
        [_stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:4],
        [_stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14],
        [_stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14],
        [_stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-4],
    ]];
    return self;
}

- (void)applyRows:(NSArray<NSArray<NSString *> *> *)rows {
    for (UIView *v in _stack.arrangedSubviews) {
        [_stack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    BOOL first = YES;
    for (NSArray *pair in rows) {
        if (!first) {
            UIView *line = [[UIView alloc] init];
            line.backgroundColor = [BCChgSep() colorWithAlphaComponent:0.6];
            line.translatesAutoresizingMaskIntoConstraints = NO;
            [line.heightAnchor constraintEqualToConstant:0.5].active = YES;
            [_stack addArrangedSubview:line];
        }
        first = NO;

        UIView *row = [[UIView alloc] init];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [row.heightAnchor constraintEqualToConstant:32].active = YES;
        UILabel *k = [[UILabel alloc] init];
        k.font = [UIFont systemFontOfSize:12.5];
        k.textColor = BCChgLabel2();
        k.text = pair.firstObject;
        k.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *v = [[UILabel alloc] init];
        v.font = BCChgNumberFont(12.5, UIFontWeightMedium);
        v.textColor = BCChgLabel();
        v.text = pair.count > 1 ? pair[1] : @"";
        v.textAlignment = NSTextAlignmentRight;
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [row addSubview:k];
        [row addSubview:v];
        [NSLayoutConstraint activateConstraints:@[
            [k.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
            [k.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [v.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
            [v.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [v.leadingAnchor constraintGreaterThanOrEqualToAnchor:k.trailingAnchor constant:8],
        ]];
        [_stack addArrangedSubview:row];
    }
}
@end

#pragma mark - 滚动容器

static UIStackView *BCChgInstallScroll(UIViewController *vc) {
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    scroll.showsVerticalScrollIndicator = YES;
    // 默认 delaysContentTouches=YES：第一次点按会先被滚动视图扣住 150ms，
    // 手指稍有一点位移就被判成滚动，行本身的 TouchUpInside 收不到，
    // 用户体感就是「要点两下才进得去」。这里关掉延迟，单击立刻交给行。
    scroll.delaysContentTouches = NO;
    scroll.canCancelContentTouches = YES;
    [vc.view addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 7;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:vc.view.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:vc.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:vc.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:vc.view.bottomAnchor],

        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:8],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-16],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32],
    ]];
    return stack;
}

#pragma mark - 单条记录详情

@interface BCChargeDetailController : UIViewController
@property (nonatomic, strong) NSDictionary *record;
@end

@implementation BCChargeDetailController

- (void)viewDidLoad {
    [super viewDidLoad];
    BCThemeInstall(self);   // 渐变背景，跟随深浅色
    NSDictionary *rec = self.record;
    NSDate *start = [rec[@"start"] isKindOfClass:[NSDate class]] ? rec[@"start"] : nil;
    self.title = start ? [BCChgDayFmt() stringFromDate:start] : @"充电详情";

    UIStackView *stack = BCChgInstallScroll(self);

    // 概览：充入 / 用时 / 平均功率
    BCChgCard *overview = [[BCChgCard alloc] initWithFrame:CGRectZero];
    BCChgStatColumn *c1 = [[BCChgStatColumn alloc] initWithFrame:CGRectZero];
    BCChgStatColumn *c2 = [[BCChgStatColumn alloc] initWithFrame:CGRectZero];
    BCChgStatColumn *c3 = [[BCChgStatColumn alloc] initWithFrame:CGRectZero];
    double mah = [rec[@"mah"] doubleValue];
    double sec = [rec[@"seconds"] doubleValue];
    double avgW = [rec[@"avgW"] doubleValue];
    c1.title.text = @"充入"; c1.value.text = BCChgGrouped(mah); c1.unit.text = @"mAh"; c1.sub.text = @" ";
    c2.title.text = @"用时"; c2.value.text = BCChgDurationShort(sec); c2.unit.text = @""; c2.sub.text = @" ";
    c3.title.text = @"平均"; c3.value.text = BCChgWatts(avgW); c3.unit.text = @"W"; c3.sub.text = @" ";
    UIStackView *ovRow = [[UIStackView alloc] initWithArrangedSubviews:@[c1, c2, c3]];
    ovRow.axis = UILayoutConstraintAxisHorizontal;
    ovRow.distribution = UIStackViewDistributionFillEqually;
    ovRow.translatesAutoresizingMaskIntoConstraints = NO;
    [overview addSubview:ovRow];
    [NSLayoutConstraint activateConstraints:@[
        [ovRow.topAnchor constraintEqualToAnchor:overview.topAnchor constant:14],
        [ovRow.bottomAnchor constraintEqualToAnchor:overview.bottomAnchor constant:-14],
        [ovRow.leadingAnchor constraintEqualToAnchor:overview.leadingAnchor constant:6],
        [ovRow.trailingAnchor constraintEqualToAnchor:overview.trailingAnchor constant:-6],
    ]];
    [stack addArrangedSubview:overview];

    // 曲线
    BCChgChartCard *chart = [[BCChgChartCard alloc] initWithFrame:CGRectZero];
    [chart applyPoints:rec[@"points"] duration:sec start:start];
    [stack addArrangedSubview:chart];

    // 平均功率流
    double avgIn = [rec[@"avgInW"] doubleValue];
    double avgBat = [rec[@"avgBatW"] doubleValue];
    double loss = [rec[@"avgLossW"] doubleValue];
    double eff = [rec[@"avgEff"] doubleValue];
    if (avgIn <= 0 && avgBat <= 0) avgBat = avgW;
    BCChgPowerCard *power = [[BCChgPowerCard alloc] initWithFrame:CGRectZero];
    [power setAverageMode:YES];
    NSDictionary *lastRails = [rec[@"lastRails"] isKindOfClass:[NSDictionary class]] ? rec[@"lastRails"] : nil;
    [power applyIn:avgIn
              inV:[lastRails[@"inV"] doubleValue]
              inA:[lastRails[@"inA"] doubleValue]
              bat:avgBat
             batV:[lastRails[@"batV"] doubleValue]
             batA:[lastRails[@"batA"] doubleValue]
             loss:loss eff:eff hasIn:(avgIn > 0)
          batVEst:[lastRails[@"batVEst"] boolValue] archived:NO];
    [stack addArrangedSubview:power];

    // 温度
    BCChgThermalCard *thermal = [[BCChgThermalCard alloc] initWithFrame:CGRectZero];
    [thermal applyRecord:rec];
    [stack addArrangedSubview:thermal];

    // 充电器（这条记录用过的那只）
    NSDictionary *adapter = [rec[@"adapter"] isKindOfClass:[NSDictionary class]] ? rec[@"adapter"] : nil;
    if (adapter.count) {
        BCChgAdapterCard *ad = [[BCChgAdapterCard alloc] initWithFrame:CGRectZero];
        // 整页都是那次记录，标题写「本次使用」，只写能核实的信息
        [ad applyAdapter:adapter
                     inV:[lastRails[@"inV"] doubleValue]
                     inA:[lastRails[@"inA"] doubleValue]
                archived:YES
                  peakIn:[rec[@"peakInW"] doubleValue]];
        [stack addArrangedSubview:ad];
    }

    // 明细
    NSMutableArray *rows = [NSMutableArray array];
    if (start) [rows addObject:@[@"开始", [BCChgTimeFmt(YES) stringFromDate:start]]];
    NSDate *end = [rec[@"end"] isKindOfClass:[NSDate class]] ? rec[@"end"] : nil;
    if (end) [rows addObject:@[@"结束", [BCChgTimeFmt(YES) stringFromDate:end]]];
    double peakIn = [rec[@"peakInW"] doubleValue];
    double peakBat = [rec[@"peakW"] doubleValue];
    if (peakIn > 0) [rows addObject:@[@"峰值输入", [NSString stringWithFormat:@"%@ W", BCChgWatts(peakIn)]]];
    if (peakBat > 0) [rows addObject:@[@"峰值进电池", [NSString stringWithFormat:@"%@ W", BCChgWatts(peakBat)]]];
    double wh = [rec[@"wh"] doubleValue];
    if (wh > 0) [rows addObject:@[@"充电量", [NSString stringWithFormat:@"%.1f Wh", wh]]];
    double maxHot = BCChgMaxHot(rec);
    if (BCChgTempOK(maxHot)) {
        [rows addObject:@[@"电池最高温", [NSString stringWithFormat:@"%.1f°C", maxHot]]];
    }
    if ([rec[@"aborted"] boolValue]) [rows addObject:@[@"状态", @"未完整结束"]];
    if (rows.count) {
        BCChgInfoCard *info = [[BCChgInfoCard alloc] initWithFrame:CGRectZero];
        [info applyRows:rows];
        [stack addArrangedSubview:info];
    }
}

@end

#pragma mark - 温度传感器明细

// 「闪存 51.0°C」这种结论是从传感器名字里推出来的，名字本身必须能看到，
// 否则归类错了谁也不知道。这一页把每一颗传感器的原始名、温度、归类和
// 采纳/丢弃原因全列出来。
@interface BCChgSensorRow : UIView
@property (nonatomic, strong) UILabel *name;
@property (nonatomic, strong) UILabel *meta;
@property (nonatomic, strong) UILabel *value;
@property (nonatomic, strong) UIView *dot;
@end

@implementation BCChgSensorRow
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _dot = [[UIView alloc] init];
    _dot.layer.cornerRadius = 3.0;
    _dot.translatesAutoresizingMaskIntoConstraints = NO;

    _name = [[UILabel alloc] init];
    _name.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    _name.textColor = BCChgLabel();
    _name.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _name.numberOfLines = 1;

    _meta = [[UILabel alloc] init];
    _meta.font = [UIFont systemFontOfSize:10];
    _meta.textColor = BCChgLabel3();
    _meta.numberOfLines = 1;
    _meta.lineBreakMode = NSLineBreakByTruncatingTail;

    _value = [[UILabel alloc] init];
    _value.font = BCChgNumberFont(14, UIFontWeightSemibold);
    _value.textColor = BCChgLabel();
    _value.textAlignment = NSTextAlignmentRight;
    _value.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_name, _meta]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 1;
    text.translatesAutoresizingMaskIntoConstraints = NO;

    [self addSubview:_dot];
    [self addSubview:text];
    [self addSubview:_value];
    [NSLayoutConstraint activateConstraints:@[
        [_dot.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_dot.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_dot.widthAnchor constraintEqualToConstant:6],
        [_dot.heightAnchor constraintEqualToConstant:6],

        [text.leadingAnchor constraintEqualToAnchor:_dot.trailingAnchor constant:8],
        [text.topAnchor constraintEqualToAnchor:self.topAnchor],
        [text.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
        [_value.leadingAnchor constraintGreaterThanOrEqualToAnchor:text.trailingAnchor constant:8],
        [_value.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_value.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_value.widthAnchor constraintEqualToConstant:64],
    ]];
    return self;
}
@end

@interface BCChargeSensorsController : UIViewController
@property (nonatomic, strong) NSDictionary *hid;
@end

@implementation BCChargeSensorsController {
    UIStackView *_stack;
    UILabel *_countLabel;
    UILabel *_adoptLabel;
    UILabel *_listHead;
    UIStackView *_list;
    NSMutableArray<BCChgSensorRow *> *_rows;
    NSMutableDictionary<NSString *, BCChgSensorRow *> *_rowMap;
    NSMutableArray<NSString *> *_order;   // 首次进入按温度降序定下来，之后不再重排，免得每秒跳
    NSTimer *_timer;
    dispatch_queue_t _queue;
    BOOL _reading;
    BOOL _built;
    BOOL _appeared;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    BCThemeInstall(self);   // 渐变背景，跟随深浅色
    self.title = @"温度传感器";
    _queue = dispatch_queue_create("com.ytj.batterycycletime.sensors", DISPATCH_QUEUE_SERIAL);
    _rows = [NSMutableArray array];
    _rowMap = [NSMutableDictionary dictionary];
    _order = [NSMutableArray array];

    _stack = BCChgInstallScroll(self);
    [self buildStatic];
    [self applyHid:BCReadHIDSensors()];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appDidEnterBackground)
               name:UIApplicationDidEnterBackgroundNotification object:nil];
    [nc addObserver:self selector:@selector(appWillEnterForeground)
               name:UIApplicationWillEnterForegroundNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)appDidEnterBackground {
    [_timer invalidate];
    _timer = nil;
}

- (void)appWillEnterForeground {
    if (_appeared) [self startTimer];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _appeared = YES;
    [self startTimer];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    _appeared = NO;
    [_timer invalidate];
    _timer = nil;
}

- (void)startTimer {
    [_timer invalidate];
    _timer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self
                                            selector:@selector(tick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}

// 和充电页一样：HID 读取放后台串行队列，主线程只负责改文字。
- (void)tick {
    if (_reading) return;
    _reading = YES;
    __weak typeof(self) ws = self;
    dispatch_async(_queue, ^{
        NSDictionary *hid = BCReadHIDSensors();
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(ws) strongSelf = ws;
            if (!strongSelf) return;
            strongSelf->_reading = NO;
            [strongSelf applyHid:hid];
        });
    });
}

// 骨架只建一次，后面每秒只改数值，不重建视图。
- (void)buildStatic {
    BCChgCard *top = [[BCChgCard alloc] initWithFrame:CGRectZero];

    _countLabel = [[UILabel alloc] init];
    _countLabel.font = BCChgNumberFont(30, UIFontWeightMedium);
    _countLabel.textColor = BCChgLabel();
    _countLabel.text = @"—";

    _adoptLabel = [[UILabel alloc] init];
    _adoptLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    _adoptLabel.textColor = BCChgLabel2();

    UILabel *note = [[UILabel alloc] init];
    note.font = [UIFont systemFontOfSize:12];
    note.textColor = BCChgLabel2();
    note.numberOfLines = 0;
    note.text = @"数据来自 IO HID 事件系统（温度页 0xff00 / usage 5），温度已是 °C。"
                @"这一页每秒自动刷新。灰色点是被丢掉的读数，下面写了原因。";

    for (UILabel *l in @[_countLabel, _adoptLabel, note]) {
        l.translatesAutoresizingMaskIntoConstraints = NO;
        [top addSubview:l];
    }
    [NSLayoutConstraint activateConstraints:@[
        [_countLabel.topAnchor constraintEqualToAnchor:top.topAnchor constant:12],
        [_countLabel.leadingAnchor constraintEqualToAnchor:top.leadingAnchor constant:16],
        [_adoptLabel.leadingAnchor constraintEqualToAnchor:_countLabel.trailingAnchor constant:6],
        [_adoptLabel.lastBaselineAnchor constraintEqualToAnchor:_countLabel.lastBaselineAnchor],
        [note.topAnchor constraintEqualToAnchor:_countLabel.bottomAnchor constant:5],
        [note.leadingAnchor constraintEqualToAnchor:top.leadingAnchor constant:16],
        [note.trailingAnchor constraintEqualToAnchor:top.trailingAnchor constant:-16],
        [note.bottomAnchor constraintEqualToAnchor:top.bottomAnchor constant:-12],
    ]];
    [_stack addArrangedSubview:top];

    BCChgCard *card = [[BCChgCard alloc] initWithFrame:CGRectZero];
    _listHead = [[UILabel alloc] init];
    _listHead.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    _listHead.textColor = BCChgLabel();
    _listHead.text = @"全部读数";
    _listHead.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:_listHead];

    _list = [[UIStackView alloc] init];
    _list.axis = UILayoutConstraintAxisVertical;
    _list.spacing = 7;
    _list.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:_list];

    [NSLayoutConstraint activateConstraints:@[
        [_listHead.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
        [_listHead.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [_listHead.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],

        [_list.topAnchor constraintEqualToAnchor:_listHead.bottomAnchor constant:8],
        [_list.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [_list.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [_list.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
    ]];
    [_stack addArrangedSubview:card];

    UILabel *rule = [[UILabel alloc] init];
    rule.font = [UIFont systemFontOfSize:11];
    rule.textColor = BCChgLabel3();
    rule.numberOfLines = 0;
    rule.text = @"「电池 / 充电 IC / 闪存 / SoC / 未命名」是按传感器名字里的关键词分的，不是另外测的："
                @"nand、flash、ssd → 闪存；battery、gauge、cell、pack → 电池；"
                @"charger、chg、usb、tcpm、vbus → 充电 IC；soc、pmu、die、cpu、gpu → SoC；"
                @"wlc、coil、magsafe → 无线线圈。名字是「Unknown Source」的，是系统没给名字的传感器，"
                @"读数在 20°C 以上就照常采纳，归到「未命名」；关键词都没命中的落到「其他」。"
                @"所以如果某颗明显不是闪存却被归到了闪存，把这颗的名字发我，我改映射表。";
    [_stack addArrangedSubview:rule];
}

- (void)applyHid:(NSDictionary *)hid {
    NSArray *all = ([hid isKindOfClass:[NSDictionary class]] && [hid[@"all"] isKindOfClass:[NSArray class]])
                   ? hid[@"all"] : @[];
    NSArray *sorted = [all sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        double va = [a[@"v"] doubleValue], vb = [b[@"v"] doubleValue];
        if (va == vb) return NSOrderedSame;
        return va > vb ? NSOrderedAscending : NSOrderedDescending;
    }];

    NSUInteger adopted = 0;
    for (NSDictionary *t in sorted) if ([t[@"ok"] boolValue]) adopted++;
    _countLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)sorted.count];
    _adoptLabel.text = [NSString stringWithFormat:@"颗 · 采纳 %lu 颗", (unsigned long)adopted];
    _listHead.text = [NSString stringWithFormat:@"全部读数 · %lu 颗", (unsigned long)sorted.count];

    // 插拔充电器会让整组传感器出现或消失，只有这种时候才重建行；
    // 平时名字集合不变，只改数值——否则每秒重排会一直闪。
    BOOL same = _built && (sorted.count == _order.count);
    if (same) {
        for (NSDictionary *t in sorted) {
            NSString *n = t[@"name"];
            if (![n isKindOfClass:[NSString class]] || ![_order containsObject:n]) { same = NO; break; }
        }
    }

    if (!same) {
        for (UIView *v in _list.arrangedSubviews) {
            [_list removeArrangedSubview:v];
            [v removeFromSuperview];
        }
        [_rows removeAllObjects];
        [_rowMap removeAllObjects];
        [_order removeAllObjects];

        for (NSDictionary *t in sorted) {
            NSString *name = [t[@"name"] isKindOfClass:[NSString class]] ? t[@"name"] : @"";
            if (!name.length || _rowMap[name]) continue;
            BCChgSensorRow *row = [[BCChgSensorRow alloc] initWithFrame:CGRectZero];
            [_list addArrangedSubview:row];
            [_rows addObject:row];
            _rowMap[name] = row;
            [_order addObject:name];
        }

        if (sorted.count == 0) {
            UILabel *empty = [[UILabel alloc] init];
            empty.font = [UIFont systemFontOfSize:11.5];
            empty.textColor = BCChgLabel3();
            empty.numberOfLines = 0;
            empty.text = @"读不到温度页。可能是机型没暴露这组传感器，或者当前没有插电。";
            [_list addArrangedSubview:empty];
        }
        _built = YES;
    }

    for (NSDictionary *t in sorted) {
        NSString *name = [t[@"name"] isKindOfClass:[NSString class]] ? t[@"name"] : @"";
        BCChgSensorRow *row = _rowMap[name];
        if (row) [self applyItem:t toRow:row];
    }
}

- (void)applyItem:(NSDictionary *)t toRow:(BCChgSensorRow *)row {
    double c = [t[@"v"] doubleValue];
    row.name.text = t[@"name"];
    row.value.text = BCChgTempOK(c) ? [NSString stringWithFormat:@"%.1f°C", c] : @"—";

    BOOL ok = [t[@"ok"] boolValue];
    row.dot.backgroundColor = ok ? BCChgGreen() : BCChgSep();
    NSString *title = [t[@"title"] isKindOfClass:[NSString class]] ? t[@"title"] : @"其他";
    if (ok) {
        row.meta.text = [NSString stringWithFormat:@"%@ · 采纳", title];
        row.name.textColor = BCChgLabel();
        row.value.textColor = BCChgLabel();
    } else {
        NSString *why = [t[@"why"] length] ? t[@"why"] : @"不可用";
        row.meta.text = [NSString stringWithFormat:@"%@ · 丢弃（%@）", title, why];
        row.name.textColor = BCChgLabel2();
        row.value.textColor = BCChgLabel2();
    }
}

@end

#pragma mark - 全部记录

@interface BCChargeHistoryController : UIViewController
@property (nonatomic, strong) NSArray *history;
@end

@implementation BCChargeHistoryController

- (void)viewDidLoad {
    [super viewDidLoad];
    BCThemeInstall(self);   // 渐变背景，跟随深浅色
    self.title = @"全部记录";
    UIStackView *stack = BCChgInstallScroll(self);
    for (NSDictionary *rec in self.history) {
        BCChgHistoryRow *row = [[BCChgHistoryRow alloc] initWithFrame:CGRectZero];
        row.spark.hidden = YES;
        [row applyRecord:rec];
        __weak typeof(self) ws = self;
        row.onTap = ^{
            BCChargeDetailController *vc = [BCChargeDetailController new];
            vc.record = rec;
            [ws.navigationController pushViewController:vc animated:YES];
        };
        [stack addArrangedSubview:row];
    }
}

@end

#pragma mark - 充电记录页

// 必须是 PSViewController 的子类：Preferences 在 push 详情页时会发
// setRootController:/setParentController:/setSpecifier:，普通 UIViewController
// 收到这些消息会直接崩。
@interface BCChargeController : PSViewController
@end

@implementation BCChargeController {
    UIStackView *_stack;
    BCChgHeroCard *_hero;
    BCChgChartCard *_chartCard;
    UILabel *_replayBar;      // 未充电时的「这是上一次记录」说明条
    BCChgPowerCard *_powerCard;
    BCChgThermalCard *_thermalCard;
    BCChgAdapterCard *_adapterCard;
    BCChgHintCard *_hintCard;      // 「为什么现在只有 xxW」的一句话结论
    BCChgSectionTitle *_historyTitle;
    UIStackView *_historyStack;
    BCChgLinkRow *_allRow;
    BCChgLinkRow *_clearRow;
    UILabel *_footer;

    NSTimer *_timer;
    dispatch_queue_t _queue;
    BOOL _reading;
    BOOL _appeared;                 // 页面是否在屏幕上（切后台时停表用）
    NSTimeInterval _lastStoreRead;

    NSDictionary *_store;
    NSDictionary *_live;
    NSArray *_history;
    NSDictionary *_rtBat;
    NSDictionary *_rtHid;
    NSMutableArray *_tail;
    NSUInteger _historyBuilt;
    NSInteger _chartMode;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"充电记录";
    BCThemeInstall(self);   // 渐变背景，跟随深浅色

    _queue = dispatch_queue_create("com.ytj.batterycycletime.chargeui", DISPATCH_QUEUE_SERIAL);
    _tail = [NSMutableArray array];
    _history = @[];

    _stack = BCChgInstallScroll(self);

    _hero = [[BCChgHeroCard alloc] initWithFrame:CGRectZero];
    [_stack addArrangedSubview:_hero];

    _chartCard = [[BCChgChartCard alloc] initWithFrame:CGRectZero];
    __weak typeof(self) ws = self;
    _chartCard.onModeChange = ^(NSInteger mode) {
        __strong typeof(ws) strongSelf = ws;
        if (strongSelf) strongSelf->_chartMode = mode;
    };
    [_stack addArrangedSubview:_chartCard];

    // 未在充电时，下面几张卡（曲线、平均功率、温度、充电器）都属于「上一次」。
    // 之前只有圆环下面一行小字提到时间，卡片本身没有上下文，容易被当成此刻的读数，
    // 于是出现「明明写着未在充电，下面却有 6.7W 输入、53.8°C、pd charger」的矛盾。
    _replayBar = [[UILabel alloc] init];
    _replayBar.font = [UIFont systemFontOfSize:12];
    _replayBar.textColor = BCChgLabel2();
    _replayBar.numberOfLines = 0;
    _replayBar.hidden = YES;
    [_stack addArrangedSubview:_replayBar];

    _powerCard = [[BCChgPowerCard alloc] initWithFrame:CGRectZero];
    [_stack addArrangedSubview:_powerCard];

    _thermalCard = [[BCChgThermalCard alloc] initWithFrame:CGRectZero];
    _thermalCard.onTap = ^{
        __strong typeof(ws) strongSelf = ws;
        if (!strongSelf) return;
        BCChargeSensorsController *vc = [BCChargeSensorsController new];
        vc.hid = strongSelf->_rtHid;
        [strongSelf.navigationController pushViewController:vc animated:YES];
    };
    [_stack addArrangedSubview:_thermalCard];

    _adapterCard = [[BCChgAdapterCard alloc] initWithFrame:CGRectZero];
    [_stack addArrangedSubview:_adapterCard];

    _hintCard = [[BCChgHintCard alloc] initWithFrame:CGRectZero];
    _hintCard.hidden = YES;
    [_stack addArrangedSubview:_hintCard];

    _historyTitle = [[BCChgSectionTitle alloc] initWithFrame:CGRectZero];
    _historyTitle.label.text = @"历史记录";
    [_stack addArrangedSubview:_historyTitle];

    _historyStack = [[UIStackView alloc] init];
    _historyStack.axis = UILayoutConstraintAxisVertical;
    _historyStack.spacing = 6;
    [_stack addArrangedSubview:_historyStack];

    _allRow = [[BCChgLinkRow alloc] initWithFrame:CGRectZero];
    [_allRow addTarget:self action:@selector(openAllHistory) forControlEvents:UIControlEventTouchUpInside];
    [_stack addArrangedSubview:_allRow];

    _clearRow = [[BCChgLinkRow alloc] initWithFrame:CGRectZero];
    _clearRow.label.text = @"清除历史记录";
    _clearRow.label.textColor = BCChgRed();
    _clearRow.arrow.hidden = YES;
    [_clearRow addTarget:self action:@selector(confirmClearHistory) forControlEvents:UIControlEventTouchUpInside];
    _clearRow.hidden = YES;   // 没有历史时不显示
    [_stack addArrangedSubview:_clearRow];

    _footer = [[UILabel alloc] init];
    _footer.font = [UIFont systemFontOfSize:11];
    _footer.textColor = BCChgLabel3();
    _footer.numberOfLines = 0;
    _footer.text = @"只记录「插电 → 拔电」的完整过程，最多保留 100 条。"
                   @"页面上方的数字每秒刷新，曲线每 15 秒落盘一次。";
    [_stack addArrangedSubview:_footer];

    // 先把当前电池读出来，否则第一帧会短暂显示「没有温度传感器」。
    _rtBat = BCReadChargeBattery();
    [self reloadStoreForce:YES];
    [self refresh];

    // 页面不可见就停表：除了 pop / push 会走 viewDidDisappear，
    // App 退到后台时也要显式停——主线程的 NSTimer 在后台仍可能被唤醒，
    // 那样每秒读一次 HID 就是纯浪费。
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appDidEnterBackground)
               name:UIApplicationDidEnterBackgroundNotification object:nil];
    [nc addObserver:self selector:@selector(appWillEnterForeground)
               name:UIApplicationWillEnterForegroundNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)appDidEnterBackground {
    [_timer invalidate];
    _timer = nil;
}

- (void)appWillEnterForeground {
    if (_appeared) [self startTimer];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _appeared = YES;
    [self startTimer];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    _appeared = NO;
    [_timer invalidate];
    _timer = nil;
}

- (void)startTimer {
    [_timer invalidate];
    _timer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self
                                            selector:@selector(tick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    [self tick];
}

- (void)tick {
    if (_reading) return;
    // 只要这个页面在屏幕上，就每秒读一次：温度卡的四路传感器（电池 / 充电 IC /
    // 闪存 / 其他）变化虽然慢，但读数停着不动会让人以为插件卡住了。
    // 省电靠「页面不可见就停表」——离开这个页面时定时器已 invalidate，
    // App 切到后台也会停，不该靠把前台刷新降到 3 秒来省。
    _reading = YES;
    __weak typeof(self) ws = self;
    dispatch_async(_queue, ^{
        NSDictionary *bat = BCReadChargeBattery();
        // 温度卡里的充电 IC、闪存、其他都来自 HID 温度页，和插不插电无关。
        // 以前只在充电时读 HID，未充电就只剩电池保护板那一路，卡片只有一行。
        NSDictionary *hid = BCReadHIDSensors();
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(ws) strongSelf = ws;
            if (!strongSelf) return;
            strongSelf->_reading = NO;
            [strongSelf applyRealtimeBat:bat hid:hid];
        });
    });
}

- (void)applyRealtimeBat:(NSDictionary *)bat hid:(NSDictionary *)hid {
    _rtBat = bat;
    _rtHid = hid;

    [self reloadStoreForce:NO];
    [self appendTailPoint];
    [self refresh];
}

- (void)reloadStoreForce:(BOOL)force {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (!force && now - _lastStoreRead < 3.0) return;
    _lastStoreRead = now;

    NSDictionary *store = BCChgStore();
    NSDictionary *live = BCChgLiveOf(store);
    NSDate *oldStart = [_live[@"start"] isKindOfClass:[NSDate class]] ? _live[@"start"] : nil;
    NSDate *newStart = [live[@"start"] isKindOfClass:[NSDate class]] ? live[@"start"] : nil;
    if (![oldStart isEqualToDate:newStart]) [_tail removeAllObjects];

    _store = store;
    _live = live;
    _history = BCChgHistoryOf(store);
}

- (void)appendTailPoint {
    if (!_live || !_rtBat) return;
    NSDate *start = [_live[@"start"] isKindOfClass:[NSDate class]] ? _live[@"start"] : nil;
    if (!start) return;
    double t = [[NSDate date] timeIntervalSinceDate:start];
    double p = [_rtBat[@"percent"] doubleValue];
    if (t <= 0 || p < 0) return;

    NSDictionary *rails = BCHIDPowerRails(_rtHid, _rtBat);
    NSDictionary *thermal = BCHIDThermalSummary(_rtHid);
    NSDictionary *hottest = [thermal isKindOfClass:[NSDictionary class]] ? thermal[@"hottest"] : nil;
    double hot = [hottest[@"v"] doubleValue];
    // 曲线上的电池温度与温度卡同一路（HID gas gauge），避免曲线和卡片各说各话
    double temp = [thermal[@"zones"][@"battery"][@"v"] doubleValue];
    if (!(temp > 1.0 && temp < 110.0)) temp = [_rtBat[@"tempC"] doubleValue];
    double mah = [_live[@"mah"] doubleValue];

    [_tail addObject:@{@"t": @(t), @"p": @(p),
                       @"w": rails[@"batW"] ?: @0,
                       @"hot": @(hot > 0 ? hot : -1),
                       @"temp": @(temp > 1 ? temp : -1),
                       @"m": @(mah)}];
    while (_tail.count > 90) [_tail removeObjectAtIndex:0];
}

- (NSArray *)chartPointsLive:(NSDictionary *)live {
    NSMutableArray *pts = [NSMutableArray array];
    NSArray *saved = [live[@"points"] isKindOfClass:[NSArray class]] ? live[@"points"] : @[];
    [pts addObjectsFromArray:saved];
    double lastT = pts.count ? [pts.lastObject[@"t"] doubleValue] : -1;
    for (NSDictionary *pt in _tail) {
        if ([pt[@"t"] doubleValue] > lastT + 0.4) [pts addObject:pt];
    }
    return pts;
}

// 温度行：电池 / 充电 IC / 闪存 / 其他全部来自 HID 温度页，和「温度传感器」
// 明细页是同一路读数。IOKit 的 Temperature 在部分机型上是 0.01°C，旧换算会
// 高 11°C（卡片 42.8、温度页 31.6 就是这么来的），只在 HID 读不到时兜底。
- (NSArray *)thermalRows {
    NSDictionary *thermal = BCHIDThermalSummary(_rtHid);
    NSDictionary *zones = [thermal isKindOfClass:[NSDictionary class]] ? thermal[@"zones"] : nil;
    NSMutableArray *rows = [NSMutableArray array];
    NSArray *defs = @[@[@"battery", @"电池"], @[@"charger", @"充电 IC"], @[@"storage", @"闪存"]];
    for (NSArray *d in defs) {
        NSDictionary *t = [zones[d[0]] isKindOfClass:[NSDictionary class]] ? zones[d[0]] : nil;
        double c = [t[@"v"] doubleValue];
        if ([d[0] isEqualToString:@"battery"] && !BCChgTempOK(c)) {
            double io = [_rtBat[@"tempC"] doubleValue];
            if (BCChgTempOK(io)) c = io;
        }
        if (!BCChgTempOK(c)) continue;
        [rows addObject:@{@"name": d[1], @"c": @(c), @"src": t[@"name"] ?: @""}];
    }
    // 「其他」把未命名和关键词没命中的算在一起，取更热的那颗
    NSDictionary *best = nil;
    for (NSString *key in @[@"unnamed", @"other"]) {
        NSDictionary *t = [zones[key] isKindOfClass:[NSDictionary class]] ? zones[key] : nil;
        if (!t) continue;
        if (!best || [t[@"v"] doubleValue] > [best[@"v"] doubleValue]) best = t;
    }
    if (best) [rows addObject:@{@"name": @"其他", @"c": best[@"v"], @"src": best[@"name"] ?: @""}];
    if (!rows.count) {
        double b = [_rtBat[@"tempC"] doubleValue];
        if (BCChgTempOK(b)) [rows addObject:@{@"name": @"电池", @"c": @(b)}];
    }
    return rows;
}

- (void)refresh {
    NSDictionary *live = _live;
    NSDictionary *last = _history.count ? _history.firstObject : nil;
    NSDictionary *rec = live ?: last;

    double percent = [_rtBat[@"percent"] doubleValue];
    if (percent < 0 && rec) {
        percent = live ? [live[@"lastPercent"] doubleValue] : [rec[@"endPercent"] doubleValue];
    }

    // 顶栏
    if (live) {
        NSDictionary *rails = BCHIDPowerRails(_rtHid, _rtBat);
        double power = [rails[@"batW"] doubleValue];
        NSDate *start = [live[@"start"] isKindOfClass:[NSDate class]] ? live[@"start"] : nil;
        double sec = start ? [[NSDate date] timeIntervalSinceDate:start] : 0;
        // 不再预测「还有多久充满」：电流随温度、电量、亮屏状态一直在变，
        // 按最近一分钟的增量外推，充到一半以后只会越来越离谱。
        // 只报已经发生的事：这次充进去多少。
        double startPct = [live[@"startPercent"] doubleValue];
        double capMah = [_rtBat[@"maxMah"] doubleValue];
        double added = (capMah > 100 && startPct > 0 && startPct <= 100 && percent > startPct)
            ? (percent - startPct) / 100.0 * capMah : -1;
        NSString *status = [NSString stringWithFormat:@"充电中 · 已充 %@", BCChgDurationShort(sec)];
        NSString *detail = (added >= 1)
            ? [NSString stringWithFormat:@"本次已充入 %@ mAh", BCChgGrouped(added)]
            : @"";
        if ([live[@"fullAt"] isKindOfClass:[NSDate class]]) {
            status = @"已充满";
            detail = @"涓流阶段不再计时";
        }
        [_hero applyPercent:percent power:power status:status detail:detail];
    } else if (last) {
        NSDate *start = [last[@"start"] isKindOfClass:[NSDate class]] ? last[@"start"] : nil;
        NSString *detail = start ? [NSString stringWithFormat:@"最近一次 %@", [BCChgDayFmt() stringFromDate:start]]
                                 : @"插上充电器开始记录";
        [_hero applyPercent:percent power:0 status:@"未在充电" detail:detail];
    } else {
        [_hero applyPercent:percent power:0 status:@"未在充电" detail:@"插上充电器开始记录"];
    }

    // 曲线
    if (live) {
        NSDate *start = [live[@"start"] isKindOfClass:[NSDate class]] ? live[@"start"] : nil;
        double duration = start ? [[NSDate date] timeIntervalSinceDate:start] : 0;
        [_chartCard applyPoints:[self chartPointsLive:live] duration:duration start:start];
    } else if (last) {
        [_chartCard applyPoints:last[@"points"] duration:[last[@"seconds"] doubleValue]
                          start:[last[@"start"] isKindOfClass:[NSDate class]] ? last[@"start"] : nil];
    } else {
        [_chartCard applyPoints:@[] duration:0 start:nil];
    }

    // 回放条：未充电时明确告诉用户「下面这些都是上一次的」
    if (!live && last) {
        NSDate *s = [last[@"start"] isKindOfClass:[NSDate class]] ? last[@"start"] : nil;
        double sp = [last[@"startPercent"] doubleValue];
        double ep = [last[@"endPercent"] doubleValue];
        double sec = [last[@"seconds"] doubleValue];
        NSMutableArray *parts = [NSMutableArray array];
        if (s) [parts addObject:[BCChgDayFmt() stringFromDate:s]];
        if (sp > 0 || ep > 0) [parts addObject:[NSString stringWithFormat:@"%.0f%% → %.0f%%", sp, ep]];
        if (sec > 0) [parts addObject:BCChgDurationShort(sec)];
        NSString *tail = parts.count ? [parts componentsJoinedByString:@" · "] : @"";
        _replayBar.text = tail.length
            ? [NSString stringWithFormat:@"以下为最近一次充电（%@），不是此刻读数", tail]
            : @"以下为最近一次充电的数据，不是此刻读数";
        _replayBar.hidden = NO;
    } else {
        _replayBar.hidden = YES;
    }

    // 功率
    if (live) {
        NSDictionary *rails = BCHIDPowerRails(_rtHid, _rtBat);
        _powerCard.hidden = (rails == nil);
        if (rails) {
            [_powerCard setAverageMode:NO];
            [_powerCard applyIn:[rails[@"inW"] doubleValue]
                            inV:[rails[@"inV"] doubleValue]
                            inA:[rails[@"inA"] doubleValue]
                            bat:[rails[@"batW"] doubleValue]
                           batV:[rails[@"batV"] doubleValue]
                           batA:[rails[@"batA"] doubleValue]
                           loss:[rails[@"lossW"] doubleValue]
                            eff:[rails[@"eff"] doubleValue]
                          hasIn:[rails[@"hasIn"] boolValue]
                        batVEst:[rails[@"batVEst"] boolValue] archived:NO];
        }
    } else if (last) {
        double avgIn = [last[@"avgInW"] doubleValue];
        double avgBat = [last[@"avgBatW"] doubleValue];
        if (avgBat <= 0) avgBat = [last[@"avgW"] doubleValue];
        BOOL hasIn = (avgIn > 0);
        if (avgBat <= 0 && !hasIn) {
            _powerCard.hidden = YES;
        } else {
            _powerCard.hidden = NO;
            [_powerCard setAverageMode:YES];
            NSDictionary *rails = [last[@"lastRails"] isKindOfClass:[NSDictionary class]] ? last[@"lastRails"] : nil;
            [_powerCard applyIn:avgIn
                            inV:[rails[@"inV"] doubleValue]
                            inA:[rails[@"inA"] doubleValue]
                            bat:avgBat
                           batV:[rails[@"batV"] doubleValue]
                           batA:[rails[@"batA"] doubleValue]
                           loss:[last[@"avgLossW"] doubleValue]
                            eff:[last[@"avgEff"] doubleValue]
                          hasIn:hasIn
                        batVEst:[rails[@"batVEst"] boolValue] archived:YES];
        }
    } else {
        _powerCard.hidden = YES;
    }

    // 温度：电池 / 充电 IC / 闪存 / 其他。插不插电都显示同一组——
    // 没插电时这几路传感器照样有读数，之前只读电池保护板才只剩一行。
    _thermalCard.live = YES;
    _thermalCard.canShowDetail = (_rtHid != nil);
    [_thermalCard applyRows:[self thermalRows]];
    _thermalCard.hidden = NO;

    // 充电器：只在「正在充电」时显示。未充电时页面顶端已经写着「未在充电」，
    // 下面再挂一张上次的充电器卡，很容易被读成「现在还插着、还在供电」——
    // 这就是「没充电也显示充电功率」的来源。上次用的充电器放在记录详情页里看。
    NSDictionary *adapter = [live[@"adapter"] isKindOfClass:[NSDictionary class]] ? live[@"adapter"] : nil;
    if (live && adapter.count) {
        // 档位以上方实测的输入轨为准，AdapterDetails 里的 5V 基础档不可信
        NSDictionary *rail = BCHIDPowerRails(_rtHid, _rtBat);
        _adapterCard.hidden = NO;
        [_adapterCard applyAdapter:adapter
                               inV:[rail[@"inV"] doubleValue]
                               inA:[rail[@"inA"] doubleValue]
                          archived:NO
                            peakIn:[live[@"peakInW"] doubleValue]];
        // 只给一句最相关的结论：电量、温度、档位、整机取电，谁卡住就说谁。
        // 温度同样取 HID 电池这一路，否则 0.01°C 机型会被误判成「42.8°C 在压电流」。
        double tempC = [BCHIDThermalSummary(_rtHid)[@"zones"][@"battery"][@"v"] doubleValue];
        if (!(tempC > 1.0 && tempC < 110.0)) tempC = [_rtBat[@"tempC"] doubleValue];
        [_hintCard applyText:BCChgBottleneckText(percent, tempC,
                                                 [rail[@"inV"] doubleValue],
                                                 [rail[@"inA"] doubleValue],
                                                 [rail[@"batW"] doubleValue],
                                                 adapter)];
    } else {
        _adapterCard.hidden = YES;
        [_hintCard applyText:nil];
    }

    [self rebuildHistoryIfNeeded];
}

- (void)rebuildHistoryIfNeeded {
    NSUInteger count = _history.count;
    if (count == _historyBuilt) return;
    _historyBuilt = count;

    for (UIView *v in _historyStack.arrangedSubviews) {
        [_historyStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }

    NSUInteger show = MIN(count, 5);
    for (NSUInteger i = 0; i < show; i++) {
        NSDictionary *rec = _history[i];
        BCChgHistoryRow *row = [[BCChgHistoryRow alloc] initWithFrame:CGRectZero];
        [row applyRecord:rec];
        __weak typeof(self) ws = self;
        row.onTap = ^{
            BCChargeDetailController *vc = [BCChargeDetailController new];
            vc.record = rec;
            [ws.navigationController pushViewController:vc animated:YES];
        };
        [_historyStack addArrangedSubview:row];
    }

    _historyTitle.hidden = (count == 0);
    _historyStack.hidden = (count == 0);
    if (count == 0) {
        _allRow.hidden = YES;
        UILabel *empty = [[UILabel alloc] init];
        empty.font = [UIFont systemFontOfSize:12];
        empty.textColor = BCChgLabel2();
        empty.numberOfLines = 0;
        empty.text = @"还没有记录。插上充电器后会自动开始，拔线保存成一条。";
        [_historyStack addArrangedSubview:empty];
        _historyStack.hidden = NO;
    } else {
        _allRow.hidden = (count <= 5);
        _allRow.label.text = [NSString stringWithFormat:@"全部 %lu 条记录", (unsigned long)count];
    }
    _clearRow.hidden = (count == 0);
}

- (void)openAllHistory {
    if (!_history.count) return;
    BCChargeHistoryController *vc = [BCChargeHistoryController new];
    vc.history = _history;
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)confirmClearHistory {
    NSUInteger n = _history.count;
    NSString *msg = n
        ? [NSString stringWithFormat:@"将删除全部 %lu 条充电记录。正在进行的这一次会保留，删除后无法恢复。",
           (unsigned long)n]
        : @"当前没有历史记录可清除。";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"清除历史记录"
                                                               message:msg
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) ws = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"清除"
                                           style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction *a) {
        __strong typeof(ws) strongSelf = ws;
        [strongSelf doClearHistory];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)doClearHistory {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [BCChgFile stringByDeletingLastPathComponent];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];

    // 标记先落地。history 全在 SpringBoard 内存里，只删文件的话它 15 秒后落盘
    // 又原样写回来；看到这个标记它才会把内存里的历史一起丢掉。
    NSString *stamp = [NSString stringWithFormat:@"%.0f", [NSDate date].timeIntervalSince1970];
    [stamp writeToFile:BCChgClearFlag atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [fm removeItemAtPath:BCChgFile error:NULL];

    _store = @{};
    _live = nil;
    _history = @[];
    [_tail removeAllObjects];
    _historyBuilt = NSUIntegerMax;   // 强制重建历史区（0 会和初值相等被跳过）
    _lastStoreRead = 0;
    [self refresh];
}

@end
