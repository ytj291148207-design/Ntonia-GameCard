#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>

static NSString * const BCStatePath       = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static NSString * const BCLegacyStatePath = @"/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist";

static UIColor *BCOrange(void) { return [UIColor colorWithRed:1.00 green:0.58 blue:0.00 alpha:1.0]; }
static UIColor *BCBlue(void)   { return [UIColor colorWithRed:0.33 green:0.43 blue:0.84 alpha:1.0]; }
static UIColor *BCNeutral(void){ return [UIColor colorWithWhite:0.47 alpha:1.0]; }

static NSDictionary *BCReadState(void) {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:BCStatePath];
    if (![dict isKindOfClass:NSDictionary.class]) {
        dict = [NSDictionary dictionaryWithContentsOfFile:BCLegacyStatePath];
    }
    return [dict isKindOfClass:NSDictionary.class] ? dict : @{};
}

#pragma mark - 顶部双环

@interface BCRingsView : UIView
@property(nonatomic,strong) CAShapeLayer *onTrack;
@property(nonatomic,strong) CAShapeLayer *onArc;
@property(nonatomic,strong) CAShapeLayer *offTrack;
@property(nonatomic,strong) CAShapeLayer *offArc;
@property(nonatomic,strong) UILabel *onPercent;
@property(nonatomic,strong) UILabel *offPercent;
@property(nonatomic,strong) UILabel *onName;
@property(nonatomic,strong) UILabel *offName;
- (void)updateOnFraction:(double)onFrac;
@end

@implementation BCRingsView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.layer.cornerRadius = 12;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _onTrack  = [self trackLayer];
    _onArc    = [self arcLayerWithColor:BCOrange()];
    _offTrack = [self trackLayer];
    _offArc   = [self arcLayerWithColor:BCBlue()];

    _onPercent  = [self percentLabel];
    _offPercent = [self percentLabel];
    _onName     = [self nameLabelWithText:@"亮屏"];
    _offName    = [self nameLabelWithText:@"熄屏"];

    [self addSubview:_onPercent];
    [self addSubview:_offPercent];
    [self addSubview:_onName];
    [self addSubview:_offName];
    return self;
}

- (CAShapeLayer *)trackLayer {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.fillColor = nil;
    l.strokeColor = [UIColor tertiarySystemFillColor].CGColor;
    l.lineWidth = 11;
    [self.layer addSublayer:l];
    return l;
}

- (CAShapeLayer *)arcLayerWithColor:(UIColor *)color {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.fillColor = nil;
    l.strokeColor = color.CGColor;
    l.lineWidth = 11;
    l.lineCap = kCALineCapButt;
    l.strokeEnd = 0;
    [self.layer addSublayer:l];
    return l;
}

- (UILabel *)percentLabel {
    UILabel *l = [UILabel new];
    l.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBold];
    l.textAlignment = NSTextAlignmentCenter;
    return l;
}

- (UILabel *)nameLabelWithText:(NSString *)text {
    UILabel *l = [UILabel new];
    l.text = text;
    l.font = [UIFont systemFontOfSize:13];
    l.textColor = [UIColor secondaryLabelColor];
    l.textAlignment = NSTextAlignmentCenter;
    return l;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat cy = 80, r = 50;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (int i = 0; i < 2; i++) {
        CGFloat cx = w * (i == 0 ? 0.26 : 0.74);
        UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(cx, cy)
                                                            radius:r
                                                        startAngle:-M_PI_2
                                                          endAngle:M_PI * 1.5
                                                         clockwise:YES];
        CAShapeLayer *track = (i == 0) ? self.onTrack : self.offTrack;
        CAShapeLayer *arc   = (i == 0) ? self.onArc : self.offArc;
        track.path = path.CGPath;
        arc.path = path.CGPath;
        track.frame = self.bounds;
        arc.frame = self.bounds;
    }
    [CATransaction commit];

    self.onPercent.frame  = CGRectMake(w * 0.26 - 50, cy - 12, 100, 24);
    self.offPercent.frame = CGRectMake(w * 0.74 - 50, cy - 12, 100, 24);
    self.onName.frame     = CGRectMake(w * 0.26 - 60, 144, 120, 18);
    self.offName.frame    = CGRectMake(w * 0.74 - 60, 144, 120, 18);
}

- (void)updateOnFraction:(double)onFrac {
    double f = MAX(0.0, MIN(1.0, onFrac));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.onArc.strokeEnd = f;
    self.offArc.strokeStart = (f >= 0.999 ? 1.0 : f);
    self.offArc.strokeEnd = 1.0;
    [CATransaction commit];
    self.onPercent.text = [NSString stringWithFormat:@"%.0f%%", f * 100];
    self.offPercent.text = [NSString stringWithFormat:@"%.0f%%", (1.0 - f) * 100];
    self.onPercent.textColor = BCOrange();
    self.offPercent.textColor = BCBlue();
}

@end

#pragma mark - 设置页

static const NSInteger BCTagIcon  = 9101;
static const NSInteger BCTagTitle = 9102;
static const NSInteger BCTagValue = 9103;
static const NSInteger BCTagDot   = 9104;

@interface BatteryCycleTimeSettingsController : PSListController
@property(nonatomic,strong) NSTimer *refreshTimer;
@property(nonatomic,strong) NSDictionary<NSString *, NSDictionary *> *values;
@property(nonatomic,strong) BCRingsView *ringsView;
@end

@implementation BatteryCycleTimeSettingsController

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    NSMutableArray *items = [NSMutableArray array];

    [items addObject:[PSSpecifier groupSpecifierWithName:@"本轮"]];
    for (NSArray *row in @[@[@"screenOnSeconds", @"亮屏", @"sun.max.fill"],
                           @[@"screenOffSeconds", @"熄屏", @"moon.fill"],
                           @[@"totalSeconds", @"合计", @"equal"]]) {
        PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:row[1]
                                                           target:self
                                                              set:NULL
                                                              get:NULL
                                                           detail:Nil
                                                             cell:PSStaticTextCell
                                                             edit:Nil];
        [spec setProperty:row[0] forKey:@"BatteryCycleKey"];
        [spec setProperty:row[2] forKey:@"BatteryCycleIcon"];
        [items addObject:spec];
    }

    [items addObject:[PSSpecifier groupSpecifierWithName:@"状态与时间"]];
    for (NSArray *row in @[@[@"active", @"统计状态"],
                           @[@"screenState", @"采样状态"],
                           @[@"lastCharging", @"电源状态"],
                           @[@"cycleStart", @"本轮开始"],
                           @[@"cycleEnd", @"本轮结束"]]) {
        PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:row[1]
                                                           target:self
                                                              set:NULL
                                                              get:NULL
                                                           detail:Nil
                                                             cell:PSStaticTextCell
                                                             edit:Nil];
        [spec setProperty:row[0] forKey:@"BatteryCycleKey"];
        [items addObject:spec];
    }

    PSSpecifier *help = [PSSpecifier groupSpecifierWithName:@"统计规则"];
    NSString *rules =
        @"① 充满 100% 后拔掉充电器，本轮开始计时（首次使用需充满一次）。\n"
        @"② 亮屏、熄屏按实测的屏幕状态分别累加，二者之和即本轮合计。\n"
        @"③ 一旦接上充电器，本轮立即冻结并记录结束时间，数值保留；下次拔线从 0 开始。\n"
        @"④ 每 5 秒实测一次屏幕亮/灭，本页每秒刷新并用最近一次采样向前外推，所以秒数连续跳动。\n"
        @"⑤ 插件停机（重启、注销）超过 10 分钟的空档不补记，单次最多补 1 小时，避免把停机时间算进结果。";
    [help setProperty:rules forKey:@"footerText"];
    [items addObject:help];

    _specifiers = [items copy];
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"电池周期-屏幕使用情况统计";
    [self buildHeader];
    [self refreshValues];
}

- (void)buildHeader {
    CGFloat width = self.table.bounds.size.width;
    if (width <= 0) width = [UIScreen mainScreen].bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 196)];
    header.backgroundColor = [UIColor clearColor];
    BCRingsView *rings = [[BCRingsView alloc] initWithFrame:CGRectMake(16, 12, width - 32, 176)];
    rings.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [header addSubview:rings];
    self.ringsView = rings;
    self.table.tableHeaderView = header;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.table.tableHeaderView;
    CGFloat width = self.table.bounds.size.width;
    if (header && width > 0 && fabs(header.frame.size.width - width) > 0.5) {
        header.frame = CGRectMake(0, 0, width, 196);
        self.ringsView.frame = CGRectMake(16, 12, width - 32, 176);
        [self.ringsView setNeedsLayout];
        [self.ringsView layoutIfNeeded];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.refreshTimer invalidate];
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(refreshValues) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.refreshTimer forMode:NSRunLoopCommonModes];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
}

// 主数值只显示 时:分:秒，秒数作为小字后缀单独排版
- (NSString *)clock:(double)value {
    NSInteger seconds = MAX(0, (NSInteger)value);
    return [NSString stringWithFormat:@"%ld:%02ld:%02ld",
            (long)(seconds / 3600), (long)((seconds % 3600) / 60), (long)(seconds % 60)];
}

- (NSString *)secondsText:(double)value {
    return [NSString stringWithFormat:@"%ld 秒", (long)MAX(0, (NSInteger)value)];
}

- (NSString *)stringForDate:(NSDate *)date {
    if (![date isKindOfClass:NSDate.class]) return @"尚无记录";
    return [NSDateFormatter localizedStringFromDate:date
                                          dateStyle:NSDateFormatterShortStyle
                                          timeStyle:NSDateFormatterShortStyle];
}

- (void)refreshValues {
    NSDictionary *d = BCReadState();
    BOOL active = [d[@"active"] boolValue];
    BOOL charging = [d[@"lastCharging"] boolValue];
    NSInteger percent = [d[@"lastBatteryPercent"] respondsToSelector:@selector(integerValue)]
                        ? [d[@"lastBatteryPercent"] integerValue] : -1;
    double on = [d[@"screenOnSeconds"] doubleValue];
    double off = [d[@"screenOffSeconds"] doubleValue];

    // 只有 SpringBoard 仍在按心跳写文件时才做「实时外推」，否则数据永远停在最后一次采样。
    NSDate *lastTick = [d[@"lastTick"] isKindOfClass:NSDate.class] ? d[@"lastTick"] : nil;
    NSDate *heartbeat = [d[@"lastHeartbeat"] isKindOfClass:NSDate.class] ? d[@"lastHeartbeat"] : nil;
    NSTimeInterval age = heartbeat ? [NSDate.date timeIntervalSinceDate:heartbeat] : CGFLOAT_MAX;
    BOOL live = age >= 0 && age < 120;

    if (active && live && lastTick) {
        double delta = MAX(0, [NSDate.date timeIntervalSinceDate:lastTick]);
        // 采样点是 5 秒一次，外推窗口只补最近这一小段，超过 6 秒说明心跳异常，不再外推
        if (delta < 6.0) {
            if ([d[@"lastTickScreenOn"] boolValue]) on += delta; else off += delta;
        }
    }

    NSString *status;
    UIColor *dotColor = [UIColor systemGrayColor];
    if (active) {
        if (live) {
            status = @"正在统计";
            dotColor = [UIColor systemGreenColor];
        } else {
            status = @"统计中（插件未上报）";
            dotColor = [UIColor systemOrangeColor];
        }
    } else if ([d[@"hasStarted"] boolValue]) {
        status = @"本轮已结束，等待拔线";
    } else {
        status = @"等待充满至 100%";
    }

    NSString *level = percent >= 0 ? [NSString stringWithFormat:@"%ld%%", (long)percent] : @"未知";
    NSString *screen = @"未知";
    if ([d[@"screenOnNow"] respondsToSelector:@selector(boolValue)]) {
        screen = [d[@"screenOnNow"] boolValue] ? @"屏幕亮着" : @"屏幕熄灭";
    }

    self.values = @{
        @"screenOnSeconds": @{@"t": @"亮屏", @"v": [self clock:on], @"s": [self secondsText:on],
                              @"c": BCOrange(), @"ic": BCOrange()},
        @"screenOffSeconds": @{@"t": @"熄屏", @"v": [self clock:off], @"s": [self secondsText:off],
                               @"c": BCBlue(), @"ic": BCBlue()},
        @"totalSeconds": @{@"t": @"合计", @"v": [self clock:on + off], @"s": [self secondsText:on + off],
                           @"c": [UIColor labelColor], @"ic": BCNeutral()},
        @"active": @{@"t": @"统计状态", @"v": status, @"c": [UIColor secondaryLabelColor], @"d": dotColor},
        @"screenState": @{@"t": @"采样状态", @"v": screen, @"c": [UIColor secondaryLabelColor]},
        @"lastCharging": @{@"t": @"电源状态",
                           @"v": [NSString stringWithFormat:@"%@ · %@", charging ? @"充电中" : @"未充电", level],
                           @"c": [UIColor secondaryLabelColor]},
        @"cycleStart": @{@"t": @"本轮开始", @"v": [self stringForDate:d[@"cycleStart"]], @"c": [UIColor secondaryLabelColor]},
        @"cycleEnd": @{@"t": @"本轮结束", @"v": [self stringForDate:d[@"cycleEnd"]], @"c": [UIColor secondaryLabelColor]}
    };

    double total = on + off;
    [self.ringsView updateOnFraction:(total > 0 ? on / total : 0.5)];

    for (UITableViewCell *cell in self.table.visibleCells) {
        NSIndexPath *ip = [self.table indexPathForCell:cell];
        if (ip) [self configureCell:cell atIndexPath:ip];
    }
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    [self configureCell:cell atIndexPath:indexPath];
}

- (void)configureCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];
    NSDictionary *info = key ? self.values[key] : nil;
    if (!info) return;

    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.separatorInset = UIEdgeInsetsMake(0, 32, 0, 0);
    if ([cell respondsToSelector:@selector(textLabel)]) cell.textLabel.hidden = YES;

    UIView *content = cell.contentView;
    CGFloat W = content.bounds.size.width;
    CGFloat H = content.bounds.size.height;

    UILabel *title = [content viewWithTag:BCTagTitle];
    if (!title) {
        title = [UILabel new];
        title.tag = BCTagTitle;
        title.font = [UIFont systemFontOfSize:16];
        [content addSubview:title];
    }
    title.text = info[@"t"];
    title.textColor = [UIColor labelColor];
    [title sizeToFit];

    UILabel *value = [content viewWithTag:BCTagValue];
    if (!value) {
        value = [UILabel new];
        value.tag = BCTagValue;
        value.font = [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightRegular];
        [content addSubview:value];
    }
    NSString *suffix = info[@"s"];
    if (suffix.length) {
        NSMutableAttributedString *as = [[NSMutableAttributedString alloc] initWithString:info[@"v"]
            attributes:@{NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightRegular],
                         NSForegroundColorAttributeName: info[@"c"]}];
        [as appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"  %@", suffix]
            attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:11],
                         NSForegroundColorAttributeName: [UIColor tertiaryLabelColor]}]];
        value.attributedText = as;
    } else {
        value.attributedText = nil;
        value.text = info[@"v"];
        value.textColor = info[@"c"];
    }
    [value sizeToFit];

    CGFloat vx = W - 32 - value.frame.size.width;
    value.frame = CGRectMake(vx, (H - value.frame.size.height) / 2.0, value.frame.size.width, value.frame.size.height);

    // 状态色点：紧贴数值左侧，数值本身仍与其它行右对齐
    UIView *dot = [content viewWithTag:BCTagDot];
    UIColor *dotColor = info[@"d"];
    if (dotColor) {
        if (!dot) {
            dot = [UIView new];
            dot.tag = BCTagDot;
            dot.layer.cornerRadius = 4;
            [content addSubview:dot];
        }
        dot.hidden = NO;
        dot.backgroundColor = dotColor;
        dot.frame = CGRectMake(vx - 14, (H - 8) / 2.0, 8, 8);
    } else if (dot) {
        dot.hidden = YES;
    }

    NSString *symbol = [spec propertyForKey:@"BatteryCycleIcon"];
    UIView *iconBox = [content viewWithTag:BCTagIcon];
    if (symbol) {
        if (!iconBox) {
            iconBox = [UIView new];
            iconBox.tag = BCTagIcon;
            iconBox.layer.cornerRadius = 7;
            iconBox.layer.cornerCurve = kCACornerCurveContinuous;
            UIImageView *iv = [UIImageView new];
            iv.tag = BCTagIcon + 1;
            iv.contentMode = UIViewContentModeScaleAspectFit;
            iv.tintColor = [UIColor whiteColor];
            [iconBox addSubview:iv];
            [content addSubview:iconBox];
        }
        iconBox.hidden = NO;
        iconBox.backgroundColor = info[@"ic"] ?: info[@"c"];
        iconBox.frame = CGRectMake(32, (H - 28) / 2.0, 28, 28);
        UIImageView *iv = [iconBox viewWithTag:BCTagIcon + 1];
        iv.image = [UIImage systemImageNamed:symbol];
        iv.frame = CGRectInset(iconBox.bounds, 6, 6);
        title.frame = CGRectMake(72, (H - title.frame.size.height) / 2.0, title.frame.size.width, title.frame.size.height);
    } else {
        if (iconBox) iconBox.hidden = YES;
        title.frame = CGRectMake(32, (H - title.frame.size.height) / 2.0, title.frame.size.width, title.frame.size.height);
    }
}
@end
