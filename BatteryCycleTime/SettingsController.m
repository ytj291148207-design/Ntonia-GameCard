#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <math.h>
#import <sqlite3.h>
#import <IOKit/IOKitLib.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>

// 电池容量在设置页进程里读，绝不放进 SpringBoard —— 在 SpringBoard 里读
// AppleSmartBattery 会干扰系统电源管理，部分机型直接导致 SpringBoard 崩溃（安全模式）。
// 这里崩了最多设置页白屏，不影响系统。
static double BCReadCapacityMah(void) {
    double value = -1;
    io_service_t service = IOServiceGetMatchingService(
        kIOMasterPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (!service) return -1;
    CFTypeRef prop = IORegistryEntryCreateCFProperty(
        service, CFSTR("AppleRawMaxCapacity"), kCFAllocatorDefault, 0);
    if (prop) {
        if (CFGetTypeID(prop) == CFNumberGetTypeID()) {
            int64_t x = 0;
            if (CFNumberGetValue((CFNumberRef)prop, kCFNumberSInt64Type, &x)) value = (double)x;
        }
        CFRelease(prop);
    }
    if (value < 100) {
        prop = IORegistryEntryCreateCFProperty(
            service, CFSTR("DesignCapacity"), kCFAllocatorDefault, 0);
        if (prop) {
            if (CFGetTypeID(prop) == CFNumberGetTypeID()) {
                int64_t x = 0;
                if (CFNumberGetValue((CFNumberRef)prop, kCFNumberSInt64Type, &x)) {
                    if (value < 100) value = (double)x;
                }
            }
            CFRelease(prop);
        }
    }
    IOObjectRelease(service);
    return value;
}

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

static NSArray *BCAllTables(sqlite3 *db) {
    NSMutableArray *tables = [NSMutableArray array];
    const char *sql = "SELECT name FROM sqlite_master WHERE type='table'";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            const unsigned char *text = sqlite3_column_text(stmt, 0);
            if (text) [tables addObject:[NSString stringWithUTF8String:(const char *)text]];
        }
        sqlite3_finalize(stmt);
    }
    return tables;
}

static NSArray *BCTableColumns(sqlite3 *db, NSString *table) {
    NSMutableArray *cols = [NSMutableArray array];
    NSString *sql = [NSString stringWithFormat:@"PRAGMA table_info(\"%@\")", table];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            const unsigned char *text = sqlite3_column_text(stmt, 1);
            if (text) [cols addObject:[NSString stringWithUTF8String:(const char *)text]];
        }
        sqlite3_finalize(stmt);
    }
    return cols;
}

static NSString *BCColumnContaining(NSArray *cols, NSString *key) {
    for (NSString *c in cols) {
        if ([c.lowercaseString containsString:key]) return c;
    }
    return nil;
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

    // 动态定位「能量表」与「节点表」。CoreData 的表名/列名在不同 iOS 版本间会变，
    // 所以不写死 RootNodeEnergy / Node，而是按列名特征找，尽量做到版本无关。
    NSString *energyTable = nil, *energyCol = nil, *timeCol = nil, *nodeFKCol = nil;
    NSString *nodeTable = nil, *nodePKCol = nil, *nameCol = nil;
    for (NSString *t in BCAllTables(db)) {
        NSString *lower = t.lowercaseString;
        NSArray *cols = BCTableColumns(db, t);
        NSString *e = BCColumnContaining(cols, @"energy");
        NSString *ti = BCColumnContaining(cols, @"timestamp");
        if (e && ti) {
            // 优先 RootNodeEnergy（按应用汇总的能量），普通 NodeEnergy 只作兜底
            if (!energyTable || [lower containsString:@"root"]) {
                energyTable = t; energyCol = e; timeCol = ti;
                nodeFKCol = BCColumnContaining(cols, @"node");
            }
        }
        if (!nodeTable && [lower containsString:@"node"]) {
            NSString *nm = BCColumnContaining(cols, @"name");
            NSString *pk = BCColumnContaining(cols, @"z_pk");
            if (nm && pk) { nodeTable = t; nameCol = nm; nodePKCol = pk; }
        }
    }

    NSDictionary *map = nil;
    if (energyTable && nodeTable && energyCol && timeCol && nodeFKCol && nameCol && nodePKCol) {
        // CoreData 把日期存成「距 2001-01-01 的秒数」，不是 Unix 时间戳，这里必须用 reference date
        double start = since ? since.timeIntervalSinceReferenceDate
                             : ([NSDate.date timeIntervalSinceReferenceDate] - 86400.0);
        NSString *sql = [NSString stringWithFormat:
            @"SELECT n.%@, SUM(e.%@) FROM %@ e LEFT JOIN %@ n ON n.%@ = e.%@ "
             "WHERE e.%@ >= ? GROUP BY n.%@",
            nameCol, energyCol, energyTable, nodeTable, nodePKCol, nodeFKCol, timeCol, nameCol];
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

static NSString *BCClock(double value) {
    NSInteger seconds = MAX(0, (NSInteger)value);
    return [NSString stringWithFormat:@"%ld:%02ld:%02ld",
            (long)(seconds / 3600), (long)((seconds % 3600) / 60), (long)(seconds % 60)];
}

#pragma mark - 应用行（自定义 cell）

// PSStaticTextCell 在偏好设置框架里被当成不可选中的静态文本，
// 手势挂在 contentView 上也常被表格的触摸处理吃掉，点了没反应。
// 这里用 PSTableCell 子类自己排版、自己接 touchesEnded，点击一定落到代码里。
@interface BCAppCell : PSTableCell
@property(nonatomic,strong) UIImageView *appIcon;
@property(nonatomic,strong) UILabel *appName;
@property(nonatomic,strong) UILabel *appValue;
@property(nonatomic,strong) UIView *barTrack;
@property(nonatomic,strong) UIView *barFill;
@property(nonatomic,strong) UIImageView *chevron;
@property(nonatomic,copy) void (^tapHandler)(void);
- (void)applyRow:(NSDictionary *)row powerMode:(BOOL)powerMode maxSeconds:(double)maxSeconds;
@end

@implementation BCAppCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
               reuseIdentifier:(NSString *)reuseIdentifier
                     specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.separatorInset = UIEdgeInsetsMake(0, 74, 0, 0);
    self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    if ([self respondsToSelector:@selector(textLabel)]) self.textLabel.hidden = YES;
    if ([self respondsToSelector:@selector(detailTextLabel)]) self.detailTextLabel.hidden = YES;

    _appIcon = [UIImageView new];
    _appIcon.layer.cornerRadius = 7;
    _appIcon.layer.cornerCurve = kCACornerCurveContinuous;
    _appIcon.clipsToBounds = YES;
    _appIcon.userInteractionEnabled = NO;
    [self.contentView addSubview:_appIcon];

    _appName = [UILabel new];
    _appName.font = [UIFont systemFontOfSize:15];
    _appName.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.contentView addSubview:_appName];

    _appValue = [UILabel new];
    _appValue.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
    _appValue.textAlignment = NSTextAlignmentRight;
    [self.contentView addSubview:_appValue];

    _barTrack = [UIView new];
    _barTrack.layer.cornerRadius = 1.5;
    _barTrack.backgroundColor = [UIColor tertiarySystemFillColor];
    _barTrack.userInteractionEnabled = NO;
    [self.contentView addSubview:_barTrack];

    _barFill = [UIView new];
    _barFill.layer.cornerRadius = 1.5;
    _barFill.userInteractionEnabled = NO;
    [self.contentView addSubview:_barFill];

    _chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
    _chevron.tintColor = [UIColor tertiaryLabelColor];
    _chevron.contentMode = UIViewContentModeScaleAspectFit;
    _chevron.userInteractionEnabled = NO;
    _chevron.hidden = YES;
    [self.contentView addSubview:_chevron];

    // 点击直接用手势接管，不依赖表格的选中机制（PSStaticTextCell 的教训）
    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(bcHandleTap)];
    [self.contentView addGestureRecognizer:tap];

    return self;
}

- (void)bcHandleTap {
    UIColor *original = self.backgroundColor;
    self.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.10];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ weakSelf.backgroundColor = original; });
    if (self.tapHandler) self.tapHandler();
}

- (void)applyRow:(NSDictionary *)row powerMode:(BOOL)powerMode maxSeconds:(double)maxSeconds {
    BOOL isOther = [row[@"other"] boolValue];
    NSString *bid = [row[@"bid"] isKindOfClass:NSString.class] ? row[@"bid"] : @"";
    double sec = [row[@"sec"] isKindOfClass:NSNumber.class] ? [row[@"sec"] doubleValue] : 0;
    double pct = [row[@"power"] isKindOfClass:NSNumber.class] ? [row[@"power"] doubleValue] : -1;
    double mah = [row[@"mah"] isKindOfClass:NSNumber.class] ? [row[@"mah"] doubleValue] : -1;

    UIImage *image = isOther ? nil : BCAppIcon(bid);
    if (image) {
        self.appIcon.image = image;
        self.appIcon.backgroundColor = [UIColor clearColor];
        self.appIcon.contentMode = UIViewContentModeScaleAspectFill;
        self.appIcon.tintColor = nil;
    } else {
        self.appIcon.contentMode = UIViewContentModeCenter;
        self.appIcon.backgroundColor = isOther ? [UIColor systemGray2Color] : [UIColor systemGray3Color];
        UIImageSymbolConfiguration *cfg =
            [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIFontWeightSemibold];
        self.appIcon.image = [UIImage systemImageNamed:(isOther ? @"ellipsis" : @"app.fill")
                                      withConfiguration:cfg];
        self.appIcon.tintColor = [UIColor whiteColor];
    }

    self.appName.text = [row[@"name"] isKindOfClass:NSString.class] ? row[@"name"] : bid;
    self.appName.textColor = isOther ? [UIColor secondaryLabelColor] : [UIColor labelColor];

    NSString *text;
    if (powerMode) {
        if (pct >= 0) {
            text = (mah >= 0.5) ? [NSString stringWithFormat:@"%.0f%% · %.0fmAh", pct * 100.0, mah]
                                : [NSString stringWithFormat:@"%.0f%%", pct * 100.0];
        } else {
            text = @"—";
        }
    } else if (isOther && sec < 1.0) {
        text = @"—";
    } else {
        text = row ? BCClock(sec) : @"—";
    }
    self.appValue.text = text;
    self.appValue.textColor = isOther ? [UIColor secondaryLabelColor] : [UIColor labelColor];
    [self.appValue sizeToFit];

    double frac = 0;
    if (row) {
        if (powerMode) frac = (pct >= 0) ? MIN(1.0, MAX(0.0, pct)) : 0;
        else frac = (maxSeconds > 0) ? MIN(1.0, sec / maxSeconds) : 0;
    }
    self.barFill.backgroundColor = isOther ? [UIColor systemGray3Color] : BCOrange();
    self.barFill.hidden = (frac <= 0.001);
    self.barFill.tag = (NSInteger)lround(MIN(1.0, MAX(0.0, frac)) * 10000.0);  // 比例，layout 里还原
    self.barTrack.hidden = (row == nil);

    self.chevron.hidden = !isOther;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.contentView.bounds.size.width;
    CGFloat H = self.contentView.bounds.size.height;
    CGFloat right = W - 32;

    CGFloat valueRight = right;
    if (!self.chevron.hidden) {
        self.chevron.frame = CGRectMake(right - 8, (H - 20) / 2.0 - 3, 8, 13);
        valueRight = right - 8 - 7;
    }
    CGFloat vw = self.appValue.bounds.size.width;
    self.appValue.frame = CGRectMake(valueRight - vw, (H - 18) / 2.0 - 3, vw, 18);

    self.appIcon.frame = CGRectMake(32, (H - 30) / 2.0 - 3, 30, 30);
    self.appName.frame = CGRectMake(74, (H - 18) / 2.0 - 3,
                                    MAX(40, self.appValue.frame.origin.x - 74 - 8), 18);

    CGFloat barWidth = MAX(0, right - 74);
    self.barTrack.frame = CGRectMake(74, H - 12, barWidth, 3);
    CGFloat frac = (CGFloat)self.barFill.tag / 10000.0;
    CGFloat fillWidth = (frac > 0) ? MAX(4, barWidth * frac) : 0;
    self.barFill.frame = CGRectMake(74, H - 12, fillWidth, 3);
}

@end

#pragma mark - 设置页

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
    NSDictionary *cpus = d[@"procCPU"];
    NSDictionary *runs = d[@"procRun"];
    if (![cpus isKindOfClass:NSDictionary.class]) cpus = @{};
    if (![runs isKindOfClass:NSDictionary.class]) runs = @{};
    if (!cpus.count && !runs.count) {
        self.rows = @[];
        return;
    }

    NSArray *keys = [cpus keysSortedByValueUsingSelector:@selector(compare:)];
    NSMutableArray *list = [NSMutableArray array];
    for (NSInteger i = (NSInteger)keys.count - 1; i >= 0 && list.count < 300; i--) {
        NSString *name = keys[(NSUInteger)i];
        double cpu = [cpus[name] doubleValue];
        double run = [runs[name] doubleValue];
        if (cpu < 0.1 && run < 1.0) continue;
        [list addObject:@{@"name": name, @"cpu": @(cpu), @"run": @(run)}];
    }
    self.rows = list;
}

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    [self loadRows];

    NSMutableArray *items = [NSMutableArray array];
    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:@"进程"];
    [group setProperty:@"右侧是各进程在本轮内累计消耗的 CPU 时间（用户态 + 内核态），"
                      @"副标题是它在运行状态下的累计时长。CPU 时间低并不代表没在跑，"
                      @"播放、下载这类进程大多在等 I/O。数据每 5 秒刷新一次。"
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
            [spec setProperty:[@"proc:" stringByAppendingString:row[@"name"]] forKey:@"BatteryCycleKey"];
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
    NSString *name0 = [key substringFromIndex:5];

    NSDictionary *row = nil;
    for (NSDictionary *r in self.rows) {
        if ([r[@"name"] isEqualToString:name0]) { row = r; break; }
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
    value.text = row ? BCClock([row[@"cpu"] doubleValue]) : @"—";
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
    double runSec = row ? [row[@"run"] doubleValue] : 0;
    sub.text = runSec > 0 ? [NSString stringWithFormat:@"运行 %@", BCClock(runSec)] : @"";
    sub.frame = CGRectMake(32, H / 2.0 + 2, MAX(60, value.frame.origin.x - 32 - 8), 15);

    name.frame = CGRectMake(32, H / 2.0 - 19, MAX(60, value.frame.origin.x - 32 - 8), 18);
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
@property(nonatomic,strong) NSArray<NSDictionary *> *appRows;
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *powerMap;
@property(nonatomic,strong) NSDate *powerStamp;
@property(nonatomic) BOOL powerLoading;
@property(nonatomic) BOOL powerMode;   // NO = 使用时间（默认），YES = 耗电百分比
@property(nonatomic) NSUInteger specifierAppCount;
@property(nonatomic) double maxAppSeconds;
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
    NSString *footer =
        @"只要应用还在运行就计入，不看前台后台：锁屏听歌、后台下载、分屏双开都会照常累计。\n"
        @"这段时长独立于亮屏与熄屏，不从屏幕时间里扣。点按任意一行，可在使用时间与耗电（百分比 / mAh）之间切换；"
        @"点「其他进程」查看各进程的运行时长与 CPU 时间。";
    [appGroup setProperty:footer forKey:@"footerText"];
    [items addObject:appGroup];
    if (self.appRows.count == 0) {
        PSSpecifier *empty = [PSSpecifier preferenceSpecifierNamed:@"还没有应用运行记录"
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

// 本轮累计放电量（mAh）= 电量百分比差 × 电池容量。
// 容量在这里（设置页进程）读 IOKit，绝不让 SpringBoard 碰；
// 百分比来自 SpringBoard 每 5 秒写入的状态。都拿不到返回 0，界面显示 —。
- (double)totalDischargeMah:(NSDictionary *)d {
    double start = [d[@"cycleStartPercent"] doubleValue];
    double current = [d[@"lastBatteryPercent"] doubleValue];
    if (!(start > 0 && current > 0 && start > current)) return 0;
    static double cachedCapacity = -1;
    if (cachedCapacity < 100) cachedCapacity = BCReadCapacityMah();
    double capacity = cachedCapacity > 100 ? cachedCapacity : [d[@"batteryCapacityMah"] doubleValue];
    if (capacity > 100) return (start - current) / 100.0 * capacity;
    return 0;
}

- (void)buildAppRows {
    NSDictionary *d = BCReadState();
    NSDictionary *run = [d[@"appRun"] isKindOfClass:NSDictionary.class] ? d[@"appRun"] : @{};
    NSDictionary *seen = [d[@"appSeen"] isKindOfClass:NSDictionary.class] ? d[@"appSeen"] : @{};
    NSDictionary *names = [d[@"appNames"] isKindOfClass:NSDictionary.class] ? d[@"appNames"] : @{};
    NSDictionary *cpus = [d[@"appCPU"] isKindOfClass:NSDictionary.class] ? d[@"appCPU"] : @{};
    NSArray *running = [d[@"appRunning"] isKindOfClass:NSArray.class] ? d[@"appRunning"] : @[];
    double cpuTotal = [d[@"cpuTotal"] doubleValue];
    double totalMah = [self totalDischargeMah:d];
    double now = [NSDate date].timeIntervalSince1970;
    NSDictionary *power = self.powerMap;

    // 运行中的应用补上「上次采样到现在」。采样 5 秒一次，这里最多补 12 秒，
    // 所以列表每秒刷新时每行都在走，而不是 5 秒跳一格。
    NSArray *sorted = [run keysSortedByValueUsingSelector:@selector(compare:)];
    NSMutableArray *items = [NSMutableArray array];
    for (NSInteger i = (NSInteger)sorted.count - 1; i >= 0; i--) {
        NSString *bid = sorted[(NSUInteger)i];
        double sec = [run[bid] doubleValue];
        if ([running containsObject:bid]) {
            double stamp = [seen[bid] doubleValue];
            if (stamp > 0) sec += MIN(12.0, MAX(0.0, now - stamp));
        }
        if (sec < 1.0) continue;
        [items addObject:@{@"bid": bid, @"sec": @(sec)}];
    }

    double maxSec = 0;
    for (NSDictionary *item in items) {
        double sec = [item[@"sec"] doubleValue];
        if (sec > maxSec) maxSec = sec;
    }

    NSMutableArray *rows = [NSMutableArray array];
    double appPowerSum = 0;
    for (NSDictionary *item in items) {
        NSString *bid = item[@"bid"];
        double sec = [item[@"sec"] doubleValue];
        double pct = -1;
        NSNumber *fromLog = [power[bid] isKindOfClass:NSNumber.class] ? power[bid] : nil;
        if (fromLog) {
            pct = fromLog.doubleValue;
            appPowerSum += pct;
        } else if (cpuTotal > 0.001) {
            // PowerLog 读不到时按 CPU 时间折算，保证这一列有数，页脚会说明口径
            pct = [cpus[bid] doubleValue] / cpuTotal;
        }
        NSString *name = [names[bid] isKindOfClass:NSString.class] ? names[bid] : nil;
        [rows addObject:@{@"bid": bid,
                          @"name": name.length ? name : bid,
                          @"sec": @(sec),
                          @"power": @(pct),
                          @"mah": @(pct >= 0 ? pct * totalMah : -1)}];
    }

    // 「其他进程」：未归类到应用的运行时长，同时是进入进程明细页的入口
    double otherSec = [d[@"otherRun"] doubleValue];
    double otherStamp = [d[@"otherSeen"] doubleValue];
    if (otherSec > 0.5 && otherStamp > 0) {
        otherSec += MIN(12.0, MAX(0.0, now - otherStamp));
    }
    double otherPct = -1;
    if (power) {
        otherPct = MAX(0.0, 1.0 - appPowerSum);
    } else if (cpuTotal > 0.001) {
        otherPct = [d[@"otherCPU"] doubleValue] / cpuTotal;
    }
    [rows addObject:@{@"bid": @"__other__",
                      @"name": @"其他进程",
                      @"sec": @(MAX(0.0, otherSec)),
                      @"power": @(otherPct),
                      @"mah": @(otherPct >= 0 ? otherPct * totalMah : -1),
                      @"other": @YES}];

    self.maxAppSeconds = maxSec;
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

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];
    if ([key hasPrefix:@"app:"]) {
        // 应用行不走 Preferences 的默认 cell：PSStaticTextCell 不可选中，点击事件会被拦掉。
        // 这里直接给自定义 cell，触摸与排版都由自己接管。
        static NSString *identifier = @"BCAppCell";
        BCAppCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
        if (!cell) {
            cell = [[BCAppCell alloc] initWithStyle:UITableViewCellStyleDefault
                                    reuseIdentifier:identifier
                                          specifier:spec];
        }
        [self configureCell:cell atIndexPath:indexPath];
        return cell;
    }
    return [super tableView:tableView cellForRowAtIndexPath:indexPath];
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath {
    [self configureCell:cell atIndexPath:indexPath];
}

#pragma mark - 应用行

// 点击回调由 BCAppCell 的 touchesEnded 调起，cell 已经确认是这一行本身。
- (void)handleTapForCell:(BCAppCell *)cell {
    NSIndexPath *ip = [self.table indexPathForCell:cell];
    if (!ip) return;
    PSSpecifier *spec = [self specifierAtIndexPath:ip];
    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];
    if (![key hasPrefix:@"app:"]) return;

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

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSNumber *height = [spec propertyForKey:@"height"];
    if ([height isKindOfClass:NSNumber.class] && height.doubleValue > 0) return height.doubleValue;
    return [super tableView:tableView heightForRowAtIndexPath:indexPath];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    // 应用行的点击由 cell 自己处理，这里只负责取消高亮
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
}


- (void)configureCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];
    if ([key hasPrefix:@"app:"] && [cell isKindOfClass:[BCAppCell class]]) {
        BCAppCell *appCell = (BCAppCell *)cell;
        [appCell applyRow:[self rowForBundleID:[key substringFromIndex:4]]
                powerMode:self.powerMode
               maxSeconds:self.maxAppSeconds];
        __weak typeof(self) weakSelf = self;
        __weak BCAppCell *weakCell = appCell;
        appCell.tapHandler = ^{ [weakSelf handleTapForCell:weakCell]; };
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
