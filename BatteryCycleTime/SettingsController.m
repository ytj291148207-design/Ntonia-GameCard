#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <math.h>
#import <sqlite3.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>

static NSString * const BCStatePath       = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static NSString * const BCLegacyStatePath = @"/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist";
static NSString * const BCPowerLogPath    = @"/var/mobile/Library/BatteryLife/CurrentPowerlog.PLSQL";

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

#pragma mark - 应用图标

@interface LSApplicationProxy : NSObject
+ (instancetype)applicationProxyForIdentifier:(NSString *)identifier;
- (NSData *)iconDataForVariant:(int)variant;
@end

@interface UIImage (BCPrivateIcon)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bid format:(int)format scale:(CGFloat)scale;
@end

static NSCache *BCIconCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 80;
    });
    return cache;
}

// 优先取 LaunchServices 的图标数据，失败再退回 UIKit 私有方法，最后交给调用方画占位图。
static UIImage *BCAppIcon(NSString *bid) {
    if (!bid.length) return nil;
    UIImage *cached = [BCIconCache() objectForKey:bid];
    if (cached) return cached;

    UIImage *image = nil;
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    if (proxyClass && [proxyClass respondsToSelector:@selector(applicationProxyForIdentifier:)]) {
        id proxy = ((id (*)(id, SEL, id))objc_msgSend)(proxyClass,
                                                       @selector(applicationProxyForIdentifier:), bid);
        if ([proxy respondsToSelector:@selector(iconDataForVariant:)]) {
            NSMethodSignature *sig = [proxy methodSignatureForSelector:@selector(iconDataForVariant:)];
            if (sig) {
                NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
                inv.target = proxy;
                inv.selector = @selector(iconDataForVariant:);
                int variant = 2;   // 60x60 @3x
                [inv setArgument:&variant atIndex:2];
                [inv invoke];
                __unsafe_unretained NSData *data = nil;
                [inv getReturnValue:&data];
                if (data.length) image = [UIImage imageWithData:data];
            }
        }
    }
    if (!image && [UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
        image = ((id (*)(id, SEL, id, int, CGFloat))objc_msgSend)([UIImage class],
                @selector(_applicationIconImageForBundleIdentifier:format:scale:), bid, 2, 3.0);
    }
    if (image) [BCIconCache() setObject:image forKey:bid];
    return image;
}

#pragma mark - 耗电（PowerLog）

static NSString *BCFirstTable(sqlite3 *db, NSString *pattern) {
    NSString *sql = [NSString stringWithFormat:
                     @"SELECT name FROM sqlite_master WHERE type='table' AND name LIKE '%@' LIMIT 1", pattern];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) != SQLITE_OK) return nil;
    NSString *name = nil;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char *text = sqlite3_column_text(stmt, 0);
        if (text) name = [NSString stringWithUTF8String:(const char *)text];
    }
    sqlite3_finalize(stmt);
    return name;
}

// 节点名形如 App:com.tencent.xin，取出 bundle id
static NSString *BCBundleFromNode(NSString *node) {
    if (![node isKindOfClass:NSString.class]) return nil;
    for (NSString *prefix in @[@"App:", @"Application:", @"app:"]) {
        if ([node hasPrefix:prefix]) {
            NSString *rest = [node substringFromIndex:prefix.length];
            NSRange colon = [rest rangeOfString:@":"];
            if (colon.location != NSNotFound) rest = [rest substringToIndex:colon.location];
            return rest.length ? rest : nil;
        }
    }
    return nil;
}

// 返回 bundle id -> 占总耗电比例（0~1）。读不到就返回 nil，由界面显示 “—”。
static NSDictionary *BCReadPowerUsage(NSDate *since) {
    if (![[NSFileManager defaultManager] isReadableFileAtPath:BCPowerLogPath]) return nil;

    sqlite3 *db = NULL;
    if (sqlite3_open_v2(BCPowerLogPath.fileSystemRepresentation, &db,
                        SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        return nil;
    }
    sqlite3_busy_timeout(db, 800);

    NSDictionary *map = nil;
    NSString *energyTable = BCFirstTable(db, @"%RootNodeEnergy%");
    NSString *nodeTable = BCFirstTable(db, @"%EventNone_Nodes%");
    if (energyTable && nodeTable) {
        double start = since ? since.timeIntervalSince1970
                             : ([NSDate.date timeIntervalSince1970] - 86400.0);
        NSString *sql = [NSString stringWithFormat:
            @"SELECT n.name, SUM(e.energy) FROM %@ e LEFT JOIN %@ n ON n.node_id = e.node_id "
             "WHERE e.timestamp >= ? GROUP BY n.name", energyTable, nodeTable];
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_double(stmt, 1, start);
            double total = 0;
            NSMutableDictionary *sums = [NSMutableDictionary dictionary];
            while (sqlite3_step(stmt) == SQLITE_ROW) {
                double energy = sqlite3_column_double(stmt, 1);
                if (energy <= 0) continue;
                total += energy;
                const unsigned char *text = sqlite3_column_text(stmt, 0);
                if (!text) continue;
                NSString *bid = BCBundleFromNode([NSString stringWithUTF8String:(const char *)text]);
                if (bid.length) sums[bid] = @([sums[bid] doubleValue] + energy);
            }
            sqlite3_finalize(stmt);

            if (total > 0 && sums.count > 0) {
                NSMutableDictionary *result = [NSMutableDictionary dictionary];
                for (NSString *bid in sums) result[bid] = @([sums[bid] doubleValue] / total);
                map = result;
            }
        }
    }
    sqlite3_close(db);
    return map;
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

static NSString *BCClock(double value) {
    NSInteger seconds = MAX(0, (NSInteger)value);
    return [NSString stringWithFormat:@"%ld:%02ld:%02ld",
            (long)(seconds / 3600), (long)((seconds % 3600) / 60), (long)(seconds % 60)];
}

#pragma mark - 进程明细页

// 「其他进程」点进去看到的页面：按本轮累计 CPU 时间列出所有进程。
// 数据由 SpringBoard 侧用 proc_listpids + proc_pid_rusage 采集（cocoatop 用的也是这套）。
@interface BCProcessController : PSListController
@property(nonatomic,strong) NSTimer *timer;
@property(nonatomic,strong) NSArray<NSDictionary *> *rows;
@property(nonatomic) NSUInteger rowCount;
@end

static const NSInteger BCTagProcName  = 9301;
static const NSInteger BCTagProcValue = 9302;
static const NSInteger BCTagProcSub   = 9303;

@implementation BCProcessController

- (void)loadRows {
    NSDictionary *d = BCReadState();
    NSDictionary *usage = d[@"procUsage"];
    NSDictionary *names = d[@"procNames"];
    if (![usage isKindOfClass:NSDictionary.class] || !usage.count) {
        self.rows = @[];
        return;
    }
    if (![names isKindOfClass:NSDictionary.class]) names = @{};

    NSArray *keys = [usage keysSortedByValueUsingSelector:@selector(compare:)];
    NSMutableArray *list = [NSMutableArray array];
    for (NSInteger i = (NSInteger)keys.count - 1; i >= 0 && list.count < 200; i--) {
        NSString *k = keys[(NSUInteger)i];
        double sec = [usage[k] doubleValue];
        if (sec < 0.5) continue;
        NSString *name = [names[k] isKindOfClass:NSString.class] ? names[k] : nil;
        [list addObject:@{@"pid": k, @"name": name.length ? name : [@"pid " stringByAppendingString:k], @"sec": @(sec)}];
    }
    self.rows = list;
}

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    [self loadRows];

    NSMutableArray *items = [NSMutableArray array];
    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:@"进程"];
    [group setProperty:@"统计的是各进程在本轮内累计消耗的 CPU 时间（用户态 + 内核态），"
                      @"与上一页「其他进程」的亮屏时长口径不同，用来看后台究竟是谁在跑。"
                forKey:@"footerText"];
    [items addObject:group];

    if (!self.rows.count) {
        PSSpecifier *empty = [PSSpecifier preferenceSpecifierNamed:@"还没有进程记录"
                                                            target:self set:NULL get:NULL
                                                            detail:Nil cell:PSStaticTextCell edit:Nil];
        [empty setProperty:@84 forKey:@"height"];
        [items addObject:empty];
    } else {
        for (NSDictionary *row in self.rows) {
            PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:row[@"name"]
                                                               target:self set:NULL get:NULL
                                                               detail:Nil cell:PSStaticTextCell edit:Nil];
            [spec setProperty:[@"proc:" stringByAppendingString:row[@"pid"]] forKey:@"BatteryCycleKey"];
            [spec setProperty:@52 forKey:@"height"];
            [items addObject:spec];
        }
    }
    _specifiers = [items copy];
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"进程明细";
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.timer invalidate];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self
                                                selector:@selector(tick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self.timer invalidate];
    self.timer = nil;
}

- (void)tick {
    [self loadRows];
    if (self.rows.count != self.rowCount) {
        self.rowCount = self.rows.count;
        _specifiers = nil;
        [self reloadSpecifiers];
    }
    for (UITableViewCell *cell in self.table.visibleCells) {
        NSIndexPath *ip = [self.table indexPathForCell:cell];
        if (ip) [self configureCell:cell atIndexPath:ip];
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSNumber *height = [spec propertyForKey:@"height"];
    if ([height isKindOfClass:NSNumber.class] && height.doubleValue > 0) return height.doubleValue;
    return [super tableView:tableView heightForRowAtIndexPath:indexPath];
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    [self configureCell:cell atIndexPath:indexPath];
}

- (void)configureCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];
    if (![key hasPrefix:@"proc:"]) return;
    NSString *pid = [key substringFromIndex:5];

    NSDictionary *row = nil;
    for (NSDictionary *r in self.rows) {
        if ([r[@"pid"] isEqualToString:pid]) { row = r; break; }
    }

    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if ([cell respondsToSelector:@selector(textLabel)]) cell.textLabel.hidden = YES;
    UIView *content = cell.contentView;
    CGFloat W = content.bounds.size.width;
    CGFloat H = content.bounds.size.height;

    UILabel *name = [content viewWithTag:BCTagProcName];
    if (!name) {
        name = [UILabel new];
        name.tag = BCTagProcName;
        name.font = [UIFont systemFontOfSize:15];
        name.lineBreakMode = NSLineBreakByTruncatingTail;
        [content addSubview:name];
    }
    name.text = row[@"name"];
    name.textColor = [UIColor labelColor];

    UILabel *value = [content viewWithTag:BCTagProcValue];
    if (!value) {
        value = [UILabel new];
        value.tag = BCTagProcValue;
        value.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
        [content addSubview:value];
    }
    value.text = row ? BCClock([row[@"sec"] doubleValue]) : @"—";
    value.textColor = [UIColor labelColor];
    [value sizeToFit];
    value.frame = CGRectMake(W - 32 - value.frame.size.width, (H - 18) / 2.0, value.frame.size.width, 18);

    UILabel *sub = [content viewWithTag:BCTagProcSub];
    if (!sub) {
        sub = [UILabel new];
        sub.tag = BCTagProcSub;
        sub.font = [UIFont systemFontOfSize:12];
        sub.textColor = [UIColor secondaryLabelColor];
        [content addSubview:sub];
    }
    sub.text = [@"PID " stringByAppendingString:pid];
    sub.frame = CGRectMake(32, H / 2.0 + 2, MAX(60, value.frame.origin.x - 32 - 8), 15);

    name.frame = CGRectMake(32, H / 2.0 - 19, MAX(60, value.frame.origin.x - 32 - 8), 18);
}

@end

#pragma mark - 设置页

static const NSInteger BCTagIcon  = 9101;
static const NSInteger BCTagTitle = 9102;
static const NSInteger BCTagValue = 9103;
static const NSInteger BCTagDot   = 9104;
static const NSInteger BCTagAppIcon  = 9201;
static const NSInteger BCTagAppName  = 9202;
static const NSInteger BCTagAppValue = 9203;
static const NSInteger BCTagAppTrack = 9204;
static const NSInteger BCTagAppFill  = 9205;

@interface BatteryCycleTimeSettingsController : PSListController
@property(nonatomic,strong) NSTimer *refreshTimer;
@property(nonatomic,strong) NSDictionary<NSString *, NSDictionary *> *values;
@property(nonatomic,strong) BCRingsView *ringsView;
@property(nonatomic,strong) NSArray<NSDictionary *> *appRows;
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *powerMap;
@property(nonatomic,strong) NSDate *powerStamp;
@property(nonatomic) BOOL powerLoading;
@property(nonatomic) BOOL powerMode;   // NO = 使用时间（默认），YES = 耗电百分比
@property(nonatomic) NSUInteger specifierAppCount;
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

    [self buildAppRows];
    PSSpecifier *appGroup = [PSSpecifier groupSpecifierWithName:@"应用使用"];
    NSString *footer = @"点按应用行，在使用时间与耗电（百分比 / mAh）之间切换；点「其他进程」可查看各进程的 CPU 时间。";
    BOOL onlyOther = self.appRows.count == 1 &&
                     [self.appRows.firstObject[@"bid"] isEqualToString:@"__other__"];
    if (onlyOther) {
        // 只识别到「其他进程」说明前台应用没取到，把探测路径写出来，方便定位
        NSString *probe = BCReadState()[@"frontProbe"];
        footer = [NSString stringWithFormat:@"暂未识别到前台应用（%@）。点按任意一行可切换显示。",
                  [probe isKindOfClass:NSString.class] ? probe : @"none"];
    }
    [appGroup setProperty:footer forKey:@"footerText"];
    [items addObject:appGroup];
    if (self.appRows.count == 0) {
        PSSpecifier *empty = [PSSpecifier preferenceSpecifierNamed:@"还没有应用使用记录"
                                                            target:self
                                                               set:NULL
                                                               get:NULL
                                                            detail:Nil
                                                              cell:PSStaticTextCell
                                                              edit:Nil];
        [empty setProperty:@"appEmpty" forKey:@"BatteryCycleKey"];
        [items addObject:empty];
    } else {
        for (NSDictionary *row in self.appRows) {
            PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:row[@"name"]
                                                               target:self
                                                                  set:NULL
                                                                  get:NULL
                                                               detail:Nil
                                                                 cell:PSStaticTextCell
                                                                 edit:Nil];
            [spec setProperty:[@"app:" stringByAppendingString:row[@"bid"]] forKey:@"BatteryCycleKey"];
            [spec setProperty:@54 forKey:@"height"];
            [items addObject:spec];
        }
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

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.powerMode = NO;          // 每次进入默认显示使用时间
    self.powerStamp = nil;        // 强制重读一次耗电
    [self buildAppRows];
    _specifiers = nil;            // 行数随应用数量变化，重建一次
    [self reloadSpecifiers];
    self.specifierAppCount = self.appRows.count;
    [self refreshValues];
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

// 主数值只显示 时:分:秒，不再附带秒数后缀
- (NSString *)clock:(double)value {
    return BCClock(value);
}

- (NSString *)stringForDate:(NSDate *)date {
    if (![date isKindOfClass:NSDate.class]) return @"尚无记录";
    return [NSDateFormatter localizedStringFromDate:date
                                          dateStyle:NSDateFormatterShortStyle
                                          timeStyle:NSDateFormatterShortStyle];
}

#pragma mark - 应用使用数据

// 与 refreshValues 一致的外推口径：只在心跳新鲜时补最近一小段。
- (double)liveScreenOn:(NSDictionary *)d {
    double on = [d[@"screenOnSeconds"] doubleValue] + [self liveDelta:d];
    return on;
}

// 「上一次采样到现在」这一小段秒数，用来让界面每秒都往前走。
// 只在心跳新鲜、屏幕亮着、距上次采样不到 6 秒时补，避免把异常缺口算进来。
- (double)liveDelta:(NSDictionary *)d {
    NSDate *lastTick = [d[@"lastTick"] isKindOfClass:NSDate.class] ? d[@"lastTick"] : nil;
    NSDate *heartbeat = [d[@"lastHeartbeat"] isKindOfClass:NSDate.class] ? d[@"lastHeartbeat"] : nil;
    NSTimeInterval age = heartbeat ? [NSDate.date timeIntervalSinceDate:heartbeat] : CGFLOAT_MAX;
    if (![d[@"active"] boolValue] || age < 0 || age >= 120 || !lastTick) return 0;
    double delta = MAX(0, [NSDate.date timeIntervalSinceDate:lastTick]);
    if (delta >= 6.0 || ![d[@"lastTickScreenOn"] boolValue]) return 0;
    return delta;
}

// 本轮累计放电量（mAh）。优先用 SpringBoard 按电流积分出来的值；
// 拿不到（或不足 5mAh）时退回「电量差 × 电池容量」的粗算。都拿不到返回 0，界面显示 —。
- (double)totalDischargeMah:(NSDictionary *)d {
    double mah = [d[@"cycleMah"] doubleValue];
    if (mah >= 5) return mah;
    double capacity = [d[@"batteryCapacityMah"] doubleValue];
    double start = [d[@"cycleStartPercent"] doubleValue];
    double current = [d[@"lastBatteryPercent"] doubleValue];
    if (capacity > 100 && start > 0 && current > 0 && start > current) {
        return (start - current) / 100.0 * capacity;
    }
    return 0;
}

- (void)buildAppRows {
    NSDictionary *d = BCReadState();
    double on = [self liveScreenOn:d];
    NSDictionary *usage = d[@"appUsage"];
    NSDictionary *names = d[@"appNames"];
    if (![usage isKindOfClass:NSDictionary.class]) usage = @{};

    NSArray *sorted = [usage keysSortedByValueUsingSelector:@selector(compare:)];
    NSMutableArray *picked = [NSMutableArray array];
    for (NSInteger i = (NSInteger)sorted.count - 1; i >= 0; i--) {
        NSString *bid = sorted[(NSUInteger)i];
        if ([usage[bid] doubleValue] >= 1.0) [picked addObject:bid];
    }

    NSDictionary *power = self.powerMap;
    double totalMah = [self totalDischargeMah:d];
    // 当前前台应用（分屏时可能两个）也要把这一小段补上，列表才会每秒跳动
    NSArray *frontApps = [d[@"frontApps"] isKindOfClass:NSArray.class] ? d[@"frontApps"] : nil;
    if (!frontApps.count) {
        NSString *single = [d[@"frontApp"] isKindOfClass:NSString.class] ? d[@"frontApp"] : nil;
        if (single.length) frontApps = @[single];
    }
    double liveDelta = [self liveDelta:d];
    double liveShare = frontApps.count ? liveDelta / (double)frontApps.count : 0;

    NSMutableArray *rows = [NSMutableArray array];
    double sum = 0, appPower = 0;
    for (NSString *bid in picked) {
        double sec = [usage[bid] doubleValue];
        if (liveShare > 0 && [frontApps containsObject:bid]) sec += liveShare;
        sum += sec;
        double pct = [power[bid] isKindOfClass:NSNumber.class] ? [power[bid] doubleValue] : -1;
        if (pct >= 0) appPower += pct;
        NSString *name = [names[bid] isKindOfClass:NSString.class] ? names[bid] : nil;
        [rows addObject:@{@"bid": bid,
                          @"name": name.length ? name : bid,
                          @"sec": @(sec),
                          @"frac": @(on > 0 ? MIN(1.0, sec / on) : 0),
                          @"power": @(pct),
                          @"mah": @(pct >= 0 ? pct * totalMah : -1)}];
    }

    double other = MAX(0.0, on - sum);
    // 「其他进程」始终保留：它既是差额的落点，也是进入进程明细页的入口
    {
        double otherPct = power ? MAX(0.0, 1.0 - appPower) : -1;
        [rows addObject:@{@"bid": @"__other__",
                          @"name": @"其他进程",
                          @"sec": @(other),
                          @"frac": @(on > 0 ? MIN(1.0, other / on) : 0),
                          @"power": @(otherPct),
                          @"mah": @(otherPct >= 0 ? otherPct * totalMah : -1),
                          @"other": @YES}];
    }
    self.appRows = rows;
}

- (NSDictionary *)rowForBundleID:(NSString *)bid {
    for (NSDictionary *row in self.appRows) {
        if ([row[@"bid"] isEqualToString:bid]) return row;
    }
    return nil;
}

// PowerLog 解析较重，放后台做，60 秒内复用结果。
- (void)loadPowerUsageIfNeeded {
    if (self.powerLoading) return;
    if (self.powerStamp && [NSDate.date timeIntervalSinceDate:self.powerStamp] < 60) return;
    self.powerLoading = YES;
    NSDictionary *state = BCReadState();
    NSDate *since = [state[@"cycleStart"] isKindOfClass:NSDate.class] ? state[@"cycleStart"] : nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *map = BCReadPowerUsage(since);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.powerLoading = NO;
            self.powerStamp = [NSDate date];
            self.powerMap = map;
        });
    });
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
        @"screenOnSeconds": @{@"t": @"亮屏", @"v": [self clock:on],
                              @"c": BCOrange(), @"ic": BCOrange()},
        @"screenOffSeconds": @{@"t": @"熄屏", @"v": [self clock:off],
                               @"c": BCBlue(), @"ic": BCBlue()},
        @"totalSeconds": @{@"t": @"合计", @"v": [self clock:on + off],
                           @"c": [UIColor labelColor], @"ic": BCNeutral()},
        @"active": @{@"t": @"统计状态", @"v": status, @"c": [UIColor secondaryLabelColor], @"d": dotColor},
        @"screenState": @{@"t": @"采样状态", @"v": screen, @"c": [UIColor secondaryLabelColor]},
        @"lastCharging": @{@"t": @"电源状态",
                           @"v": [NSString stringWithFormat:@"%@ · %@", charging ? @"充电中" : @"未充电", level],
                           @"c": [UIColor secondaryLabelColor]},
        @"cycleStart": @{@"t": @"本轮开始", @"v": [self stringForDate:d[@"cycleStart"]], @"c": [UIColor secondaryLabelColor]},
        @"cycleEnd": @{@"t": @"本轮结束", @"v": [self stringForDate:d[@"cycleEnd"]], @"c": [UIColor secondaryLabelColor]},
        @"appEmpty": @{@"t": @"还没有应用使用记录", @"v": @"", @"c": [UIColor secondaryLabelColor]}
    };

    double total = on + off;
    [self.ringsView updateOnFraction:(total > 0 ? on / total : 0.5)];

    [self loadPowerUsageIfNeeded];
    [self buildAppRows];

    // 页面停留期间又开了新应用：补一行，不打断当前滚动位置
    if (self.appRows.count != self.specifierAppCount) {
        _specifiers = nil;
        [self reloadSpecifiers];
        self.specifierAppCount = self.appRows.count;   // reload 内部会再算一次
    }

    for (UITableViewCell *cell in self.table.visibleCells) {
        NSIndexPath *ip = [self.table indexPathForCell:cell];
        if (ip) [self configureCell:cell atIndexPath:ip];
    }
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    [self configureCell:cell atIndexPath:indexPath];
}

#pragma mark - 应用行

- (void)configureAppCell:(UITableViewCell *)cell bundleID:(NSString *)bid {
    BOOL isOther = [bid isEqualToString:@"__other__"];
    NSDictionary *row = [self rowForBundleID:bid];

    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.separatorInset = UIEdgeInsetsMake(0, 74, 0, 0);
    if ([cell respondsToSelector:@selector(textLabel)]) cell.textLabel.hidden = YES;

    UIView *content = cell.contentView;
    // PSStaticTextCell 在偏好设置框架里默认不可选中，didSelect 走不到，
    // 所以这里直接挂手势，点一下就切换，不依赖表格的选中机制。
    BOOL hasTap = NO;
    for (UIGestureRecognizer *g in content.gestureRecognizers) {
        if ([g isKindOfClass:[UITapGestureRecognizer class]]) { hasTap = YES; break; }
    }
    if (!hasTap) {
        UITapGestureRecognizer *tap =
            [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleAppTap:)];
        [content addGestureRecognizer:tap];
        content.userInteractionEnabled = YES;
    }
    CGFloat W = content.bounds.size.width;
    CGFloat H = content.bounds.size.height;
    CGFloat right = W - 32;

    UIImageView *icon = (UIImageView *)[content viewWithTag:BCTagAppIcon];
    if (!icon) {
        icon = [UIImageView new];
        icon.tag = BCTagAppIcon;
        icon.layer.cornerRadius = 7;
        icon.layer.cornerCurve = kCACornerCurveContinuous;
        icon.clipsToBounds = YES;
        [content addSubview:icon];
    }
    icon.frame = CGRectMake(32, (H - 30) / 2.0, 30, 30);
    UIImage *appImage = isOther ? nil : BCAppIcon(bid);
    if (appImage) {
        icon.image = appImage;
        icon.backgroundColor = [UIColor clearColor];
        icon.contentMode = UIViewContentModeScaleAspectFill;
        icon.tintColor = nil;
    } else {
        icon.contentMode = UIViewContentModeCenter;
        icon.backgroundColor = isOther ? [UIColor systemGray2Color] : [UIColor systemGray3Color];
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:15
                                                                                        weight:UIFontWeightSemibold];
        icon.image = [UIImage systemImageNamed:(isOther ? @"ellipsis" : @"app.fill") withConfiguration:cfg];
        icon.tintColor = [UIColor whiteColor];
    }

    UILabel *name = [content viewWithTag:BCTagAppName];
    if (!name) {
        name = [UILabel new];
        name.tag = BCTagAppName;
        name.font = [UIFont systemFontOfSize:15];
        name.lineBreakMode = NSLineBreakByTruncatingTail;
        [content addSubview:name];
    }
    name.text = [row[@"name"] isKindOfClass:NSString.class] ? row[@"name"] : bid;
    name.textColor = isOther ? [UIColor secondaryLabelColor] : [UIColor labelColor];

    UILabel *value = [content viewWithTag:BCTagAppValue];
    if (!value) {
        value = [UILabel new];
        value.tag = BCTagAppValue;
        value.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
        [content addSubview:value];
    }

    double pct = [row[@"power"] isKindOfClass:NSNumber.class] ? [row[@"power"] doubleValue] : -1;
    NSString *text;
    if (self.powerMode) {
        if (pct >= 0) {
            double mah = [row[@"mah"] isKindOfClass:NSNumber.class] ? [row[@"mah"] doubleValue] : -1;
            if (mah >= 0.5) {
                text = [NSString stringWithFormat:@"%.0f%% · %.0fmAh", pct * 100.0, mah];
            } else {
                text = [NSString stringWithFormat:@"%.0f%%", pct * 100.0];
            }
        } else {
            text = @"—";
        }
    } else {
        text = row ? [self clock:[row[@"sec"] doubleValue]] : @"—";
    }
    value.text = text;
    value.textColor = isOther ? [UIColor secondaryLabelColor] : [UIColor labelColor];
    [value sizeToFit];
    value.frame = CGRectMake(right - value.frame.size.width, 8, value.frame.size.width, 18);

    name.frame = CGRectMake(74, 8, MAX(40, value.frame.origin.x - 74 - 8), 18);

    UIView *track = [content viewWithTag:BCTagAppTrack];
    if (!track) {
        track = [UIView new];
        track.tag = BCTagAppTrack;
        track.layer.cornerRadius = 1.5;
        [content addSubview:track];
    }
    UIView *fill = [content viewWithTag:BCTagAppFill];
    if (!fill) {
        fill = [UIView new];
        fill.tag = BCTagAppFill;
        fill.layer.cornerRadius = 1.5;
        [content addSubview:fill];
    }

    CGFloat barWidth = MAX(0, right - 74);
    double frac = 0;
    if (row) frac = self.powerMode ? MAX(0, MIN(1, pct)) : [row[@"frac"] doubleValue];
    CGFloat fillWidth = frac > 0 ? MAX(4, barWidth * frac) : 0;

    track.hidden = (row == nil);
    track.frame = CGRectMake(74, 37, barWidth, 3);
    track.backgroundColor = [UIColor tertiarySystemFillColor];

    fill.hidden = (row == nil || fillWidth <= 0);
    fill.frame = CGRectMake(74, 37, fillWidth, 3);
    fill.backgroundColor = isOther ? [UIColor systemGray3Color] : BCOrange();
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSNumber *height = [spec propertyForKey:@"height"];
    if ([height isKindOfClass:NSNumber.class] && height.doubleValue > 0) return height.doubleValue;
    return [super tableView:tableView heightForRowAtIndexPath:indexPath];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    // 点击由 contentView 上的手势处理（PSStaticTextCell 默认不响应选中），这里只负责取消高亮。
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
}

- (void)handleAppTap:(UITapGestureRecognizer *)gesture {
    UIView *view = gesture.view;
    UITableViewCell *cell = [view.superview isKindOfClass:[UITableViewCell class]]
                             ? (UITableViewCell *)view.superview : nil;
    if (!cell) return;
    NSIndexPath *ip = [self.table indexPathForCell:cell];
    if (!ip) return;
    PSSpecifier *spec = [self specifierAtIndexPath:ip];
    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];
    if (![key hasPrefix:@"app:"]) return;

    // 按下反馈：静态文本行没有系统高亮，手动闪一下
    cell.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.10];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    });

    NSString *bid = [key substringFromIndex:4];
    if ([bid isEqualToString:@"__other__"]) {
        BCProcessController *vc = [[BCProcessController alloc] init];
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }

    self.powerMode = !self.powerMode;
    for (UITableViewCell *c in self.table.visibleCells) {
        NSIndexPath *path = [self.table indexPathForCell:c];
        if (path) [self configureCell:c atIndexPath:path];
    }
}

- (void)configureCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];
    if ([key hasPrefix:@"app:"]) {
        [self configureAppCell:cell bundleID:[key substringFromIndex:4]];
        return;
    }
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
    value.text = info[@"v"];
    value.textColor = info[@"c"];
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
