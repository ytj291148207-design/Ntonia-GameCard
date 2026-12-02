#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <errno.h>
#import <math.h>
#import <sqlite3.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>

static NSString * const BCStatePath       = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static NSString * const BCLegacyStatePath = @"/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist";
static NSString * const BCPowerLogDir     = @"/var/mobile/Library/BatteryLife";

// PowerLog 的文件名不保证一直是 CurrentPowerlog.PLSQL，RootHide 下
// Preferences 进程还可能被沙盒直接挡住。这里实地探测一次，把「到底哪一步
// 失败」写进诊断，而不是笼统地说「不可读」。返回 nil 时 gPLPathError 有效。
static NSString *gPLPathError = nil;
static NSString *BCResolvePowerLogPath(void) {
    static NSString *cached = nil;
    static BOOL tried = NO;
    if (tried) return cached;
    tried = YES;

    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in @[@"CurrentPowerlog.PLSQL", @"CurrentPowerlog.plsql",
                             @"CurrentPowerlog.PLSQL.gz", @"CurrentPowerlog.sqlite"]) {
        NSString *path = [BCPowerLogDir stringByAppendingPathComponent:name];
        if ([fm isReadableFileAtPath:path]) { cached = path; return cached; }
    }

    NSError *err = nil;
    NSArray *list = [fm contentsOfDirectoryAtPath:BCPowerLogDir error:&err];
    if (list) {
        for (NSString *name in list) {
            if ([name.lowercaseString hasSuffix:@".plsql"]) {
                NSString *path = [BCPowerLogDir stringByAppendingPathComponent:name];
                if ([fm isReadableFileAtPath:path]) { cached = path; return cached; }
                gPLPathError = [NSString stringWithFormat:@"无权限 %@", name];
                return nil;
            }
        }
        gPLPathError = [NSString stringWithFormat:@"目录内无 PLSQL（%lu 项）", (unsigned long)list.count];
        return nil;
    }
    // NSError.code 用的是 Cocoa 域，不是 POSIX errno：
    // 260 = NSFileReadNoSuchFileError（文件/目录不存在），257 = 无权限。
    if (err.code == NSFileReadNoSuchFileError || err.code == 260 || err.code == ENOENT) {
        gPLPathError = @"目录不存在";
    } else if (err.code == NSFileReadNoPermissionError || err.code == 257 || err.code == EACCES) {
        gPLPathError = @"沙盒拒绝";
    } else {
        gPLPathError = [NSString stringWithFormat:@"读取失败（%ld）", (long)err.code];
    }
    return nil;
}

// BatteryPower.m 编进设置 bundle，绝不在 SpringBoard 里读 AppleSmartBattery。
extern double BCCapacityMilliampHours(void);
extern double BCCurrentCapacityMilliampHours(void);

static double BCCachedCapacityMah(void) {
    static double cached = -1;
    static NSTimeInterval lastTry = 0;
    NSTimeInterval now = [NSDate.date timeIntervalSince1970];
    if (cached < 100 && now - lastTry > 60) {
        lastTry = now;
        cached = BCCapacityMilliampHours();
    }
    return cached >= 100 ? cached : -1;
}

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

// 排序方式存在设置页自己的地方，不能塞进 state.plist：
// 那个文件由 SpringBoard 每 5 秒整体重写一次，写进去会被下一轮采样冲掉。
// 0 = 按使用时间，1 = 按耗电。文件写一份、NSUserDefaults 写一份，哪边能读就用哪边。
static NSString * const BCSortDefaultsSuite = @"com.ytj.batterycycletime";
static NSString * const BCSortModeKey       = @"sortMode";
static NSString * const BCSortPath          = @"/var/mobile/Library/Preferences/BatteryCycleTime/sort.plist";

// 进程内的唯一真相。设置 App 的沙盒未必允许写 /var/mobile/Library/Preferences，
// 之前只认磁盘，写失败就等于「点了没反应」。现在内存先改，磁盘只是备份。
static NSInteger gSortMode = -1;

static NSInteger BCReadSortMode(void) {
    if (gSortMode >= 0) return gSortMode;

    // 设置页自己的容器偏好，一定可写。
    NSUserDefaults *own = [NSUserDefaults standardUserDefaults];
    if ([own objectForKey:BCSortModeKey] != nil) {
        gSortMode = [own integerForKey:BCSortModeKey] == 1 ? 1 : 0;
        return gSortMode;
    }
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:BCSortPath];
    NSNumber *mode = dict[@"mode"];
    if ([mode isKindOfClass:NSNumber.class]) {
        gSortMode = mode.integerValue == 1 ? 1 : 0;
        return gSortMode;
    }
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:BCSortDefaultsSuite];
    gSortMode = [defaults integerForKey:BCSortModeKey] == 1 ? 1 : 0;
    return gSortMode;
}

static void BCWriteSortMode(NSInteger mode) {
    NSInteger value = (mode == 1 ? 1 : 0);
    gSortMode = value;                  // 内存立刻生效，磁盘写不进去也不影响本次切换

    NSUserDefaults *own = [NSUserDefaults standardUserDefaults];
    [own setInteger:value forKey:BCSortModeKey];
    [own synchronize];

    [[NSFileManager defaultManager] createDirectoryAtPath:[BCSortPath stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    [@{@"mode": @(value)} writeToFile:BCSortPath atomically:YES];

    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:BCSortDefaultsSuite];
    [defaults setInteger:value forKey:BCSortModeKey];
    [defaults synchronize];
}

#pragma mark - 排序控件

// 0.4.2 用整行点击（PSLinkCell）不触发 didSelect；0.4.3 用系统
// PSSegmentCell 在本机渲染成空白（Preferences 私有实现差异）。
// 干脆自绘：PSTableCell 上放原生 UISegmentedControl，触摸由控件自己
// 处理，不经过表格选中逻辑，一定有字、一定点得动。
static NSString * const BCSortChangedNotification = @"BCSortModeChanged";
static const NSInteger BCSortSegmentTag = 9401;
static const NSInteger BCSortTitleTag   = 9402;

@interface BCSortCell : PSTableCell
@end

@implementation BCSortCell {
    UILabel *_bcTitle;
    UISegmentedControl *_bcSegment;
}

// Preferences 创建自定义 cell 时可能走带 specifier 的初始化，也可能只走
// 普通的 initWithStyle:，两条路都接住，控件一定会被建出来。
- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) [self bcSetupSubviews];
    return self;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) [self bcSetupSubviews];
    return self;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self bcSetupSubviews];
    _bcSegment.selectedSegmentIndex = BCReadSortMode();
    [self setNeedsLayout];
}

- (void)bcSetupSubviews {
    if (_bcSegment) return;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.accessoryType = UITableViewCellAccessoryNone;
    if ([self respondsToSelector:@selector(textLabel)]) self.textLabel.hidden = YES;

    _bcTitle = [UILabel new];
    _bcTitle.tag = BCSortTitleTag;
    _bcTitle.text = @"排序";
    _bcTitle.font = [UIFont systemFontOfSize:16];
    _bcTitle.textColor = [UIColor labelColor];
    [self.contentView addSubview:_bcTitle];

    _bcSegment = [[UISegmentedControl alloc] initWithItems:@[@"按时间", @"按耗电"]];
    _bcSegment.tag = BCSortSegmentTag;
    _bcSegment.selectedSegmentIndex = BCReadSortMode();
    [_bcSegment addTarget:self action:@selector(bcSegmentChanged:)
         forControlEvents:UIControlEventValueChanged];
    [self.contentView addSubview:_bcSegment];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.contentView.bounds.size.width;
    CGFloat H = self.contentView.bounds.size.height;
    [_bcTitle sizeToFit];
    _bcTitle.frame = CGRectMake(16, (H - _bcTitle.frame.size.height) / 2.0,
                                _bcTitle.frame.size.width, _bcTitle.frame.size.height);
    CGFloat x = CGRectGetMaxX(_bcTitle.frame) + 12;
    _bcSegment.frame = CGRectMake(x, (H - 30) / 2.0, MAX(150, W - x - 16), 30);
}

- (void)bcSegmentChanged:(UISegmentedControl *)sender {
    BCWriteSortMode(sender.selectedSegmentIndex);
    [[NSNotificationCenter defaultCenter] postNotificationName:BCSortChangedNotification object:nil];
}

@end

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

// PowerLog 的真实 schema（iOS 15/16）：
//   PLAccountingOperator_EventNone_Nodes(ID, Name, ...)
//   PLAccountingOperator_Aggregate_RootNodeEnergy(ID, timestamp, Energy, NodeID, RootNodeID, ...)
// 0.3.3 要求节点表有 Z_PK、时间按 2001 参考时间算、节点名必须带 "App:" 前缀，
// 三个条件在真机上都不成立，所以永远查不出任何应用。
// 这里改成按真实列名识别，并用表内 MAX(timestamp) 自动判断时间基准。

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

static NSString *BCQuotedIdentifier(NSString *name) {
    return [NSString stringWithFormat:@"\"%@\"",
            [name stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]];
}

static NSArray *BCTableColumns(sqlite3 *db, NSString *table) {
    NSMutableArray *cols = [NSMutableArray array];
    NSString *sql = [NSString stringWithFormat:@"PRAGMA table_info(%@)", BCQuotedIdentifier(table)];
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

static NSString *BCColumnExact(NSArray *cols, NSString *name) {
    for (NSString *c in cols) {
        if ([c caseInsensitiveCompare:name] == NSOrderedSame) return c;
    }
    return nil;
}

static NSString *BCColumnContaining(NSArray *cols, NSString *key, NSArray<NSString *> *exclude) {
    for (NSString *c in cols) {
        NSString *lower = c.lowercaseString;
        if (![lower containsString:key]) continue;
        BOOL blocked = NO;
        for (NSString *e in exclude) {
            if ([lower containsString:e]) { blocked = YES; break; }
        }
        if (!blocked) return c;
    }
    return nil;
}

// 节点名形如 App:com.tencent.xin、Application:com.tencent.xin:123，
// 但真机上大多数就是裸 bundle id；三种都要认。
static NSString *BCBundleFromNode(NSString *node) {
    if (![node isKindOfClass:NSString.class]) return nil;
    NSString *s = [node stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!s.length) return nil;
    for (NSString *prefix in @[@"App:", @"Application:", @"app:"]) {
        if ([s hasPrefix:prefix]) {
            NSString *rest = [s substringFromIndex:prefix.length];
            NSRange colon = [rest rangeOfString:@":"];
            if (colon.location != NSNotFound) rest = [rest substringToIndex:colon.location];
            return rest.length ? rest : nil;
        }
    }
    if (s.length < 3 || s.length > 200) return nil;
    if ([s containsString:@" "] || [s containsString:@"/"]) return nil;
    if ([s hasPrefix:@"RootNode"] || [s hasPrefix:@"root"] || [s hasPrefix:@"Node"]) return nil;
    if (![s containsString:@"."]) return nil;
    if ([s rangeOfCharacterFromSet:[NSCharacterSet letterCharacterSet]].location == NSNotFound) return nil;
    return s;
}

static BOOL gPLSchemaReady = NO;
static BOOL gPLSchemaValid = NO;
static NSTimeInterval gPLSchemaStamp = 0;
static NSString *gPLEnergyTable = nil, *gPLEnergyCol = nil, *gPLTimeCol = nil, *gPLNodeFK = nil;
static NSString *gPLNodeTable = nil, *gPLNodePK = nil, *gPLNameCol = nil;
static NSString *gPLSchemaError = nil;

static BOOL BCDetectPowerLogSchema(sqlite3 *db) {
    NSTimeInterval now = [NSDate.date timeIntervalSince1970];
    if (gPLSchemaReady && now - gPLSchemaStamp < 300) return gPLSchemaValid;
    gPLSchemaReady = YES;
    gPLSchemaStamp = now;
    gPLSchemaValid = NO;
    gPLSchemaError = nil;

    NSString *bestEnergyTable = nil, *bestEnergyCol = nil, *bestTimeCol = nil, *bestNodeFK = nil;
    NSString *bestNodeTable = nil, *bestNodePK = nil, *bestNameCol = nil;
    int bestEnergyScore = -1, bestNodeScore = -1;

    for (NSString *t in BCAllTables(db)) {
        NSString *lower = t.lowercaseString;
        NSArray *cols = BCTableColumns(db, t);

        NSString *energy = BCColumnExact(cols, @"Energy");
        if (!energy) energy = BCColumnContaining(cols, @"energy", nil);
        NSString *time = BCColumnExact(cols, @"timestamp");
        if (!time) time = BCColumnContaining(cols, @"timestamp", nil);
        if (energy && time) {
            NSString *nodeFK = BCColumnExact(cols, @"NodeID");
            if (!nodeFK) nodeFK = BCColumnContaining(cols, @"node", @[@"root"]);
            int score = 0;
            if ([t isEqualToString:@"PLAccountingOperator_Aggregate_RootNodeEnergy"]) score += 200;
            if ([lower containsString:@"rootnodeenergy"]) score += 80;
            if ([lower containsString:@"aggregate"]) score += 20;
            if ([lower containsString:@"energy"]) score += 10;
            if (nodeFK) score += 40;
            if (score > bestEnergyScore) {
                bestEnergyScore = score;
                bestEnergyTable = t;
                bestEnergyCol = energy;
                bestTimeCol = time;
                bestNodeFK = nodeFK;
            }
        }

        NSString *name = BCColumnExact(cols, @"Name");
        if (!name) name = BCColumnContaining(cols, @"name", nil);
        NSString *pk = BCColumnExact(cols, @"ID");
        if (!pk) pk = BCColumnExact(cols, @"Z_PK");
        if (!pk) pk = BCColumnContaining(cols, @"_pk", nil);
        if (name && pk) {
            int score = 0;
            if ([t isEqualToString:@"PLAccountingOperator_EventNone_Nodes"]) score += 200;
            if ([lower containsString:@"nodes"]) score += 60;
            else if ([lower containsString:@"node"]) score += 20;
            if ([lower containsString:@"accounting"]) score += 20;
            if (score > bestNodeScore) {
                bestNodeScore = score;
                bestNodeTable = t;
                bestNodePK = pk;
                bestNameCol = name;
            }
        }
    }

    if (bestEnergyTable && bestNodeTable && bestEnergyCol && bestTimeCol &&
        bestNodeFK && bestNameCol && bestNodePK) {
        gPLEnergyTable = bestEnergyTable;
        gPLEnergyCol = bestEnergyCol;
        gPLTimeCol = bestTimeCol;
        gPLNodeFK = bestNodeFK;
        gPLNodeTable = bestNodeTable;
        gPLNodePK = bestNodePK;
        gPLNameCol = bestNameCol;
        gPLSchemaValid = YES;
    } else {
        gPLSchemaError = @"未找到能量表/节点表";
    }
    return gPLSchemaValid;
}

static NSString *BCPowerLogEpoch(sqlite3 *db, double *nowValue) {
    double maxTs = 0;
    NSString *sql = [NSString stringWithFormat:@"SELECT MAX(%@) FROM %@",
                     BCQuotedIdentifier(gPLTimeCol), BCQuotedIdentifier(gPLEnergyTable)];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
        if (sqlite3_step(stmt) == SQLITE_ROW) maxTs = sqlite3_column_double(stmt, 0);
        sqlite3_finalize(stmt);
    }
    double nowUnix = [NSDate.date timeIntervalSince1970];
    double nowRef = [NSDate.date timeIntervalSinceReferenceDate];
    if (maxTs <= 0) { *nowValue = nowUnix; return @"unix(空表)"; }
    if (fabs(maxTs - nowUnix) <= fabs(maxTs - nowRef)) {
        *nowValue = nowUnix;
        return @"unix";
    }
    *nowValue = nowRef;
    return @"2001ref";
}

// 返回：
//   shares   bundle id -> 占总能量比例（0~1）
//   mah      bundle id -> 本轮能量换算的 mAh（PowerLog 单位按 1/1000 mAh 处理）
//   totalMah 全表能量换算的总 mAh
//   rows/table/epoch/error 诊断信息
static NSDictionary *BCReadPowerUsage(NSDate *since) {
    NSMutableDictionary *result = [@{
        @"shares": @{}, @"mah": @{}, @"totalMah": @0.0,
        @"rows": @0, @"table": @"", @"epoch": @"", @"error": @""
    } mutableCopy];

    NSString *logPath = BCResolvePowerLogPath();
    if (!logPath) {
        result[@"error"] = gPLPathError.length ? gPLPathError : @"找不到 PowerLog";
        return result;
    }

    sqlite3 *db = NULL;
    if (sqlite3_open_v2(logPath.fileSystemRepresentation, &db,
                        SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) != SQLITE_OK) {
        int code = db ? sqlite3_errcode(db) : -1;
        if (db) sqlite3_close(db);
        result[@"error"] = [NSString stringWithFormat:@"打开失败（%d）", code];
        return result;
    }
    sqlite3_busy_timeout(db, 800);

    if (!BCDetectPowerLogSchema(db)) {
        result[@"error"] = gPLSchemaError ?: @"PowerLog schema 不匹配";
        sqlite3_close(db);
        return result;
    }

    double nowEpoch = 0;
    NSString *epoch = BCPowerLogEpoch(db, &nowEpoch);
    NSTimeInterval elapsed = since ? [NSDate.date timeIntervalSinceDate:since] : 86400.0;
    if (elapsed < 0 || elapsed > 7 * 86400.0) elapsed = 86400.0;
    double start = nowEpoch - elapsed;

    NSString *sql = [NSString stringWithFormat:
        @"SELECT n.%@, SUM(e.%@) FROM %@ e LEFT JOIN %@ n ON n.%@ = e.%@ "
         "WHERE e.%@ >= ? GROUP BY n.%@",
        BCQuotedIdentifier(gPLNameCol), BCQuotedIdentifier(gPLEnergyCol),
        BCQuotedIdentifier(gPLEnergyTable), BCQuotedIdentifier(gPLNodeTable),
        BCQuotedIdentifier(gPLNodePK), BCQuotedIdentifier(gPLNodeFK),
        BCQuotedIdentifier(gPLTimeCol), BCQuotedIdentifier(gPLNameCol)];

    double total = 0;
    NSInteger rows = 0;
    NSMutableDictionary<NSString *, NSNumber *> *sums = [NSMutableDictionary dictionary];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_double(stmt, 1, start);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            rows++;
            double energy = sqlite3_column_double(stmt, 1);
            if (energy <= 0) continue;
            total += energy;
            const unsigned char *text = sqlite3_column_text(stmt, 0);
            if (!text) continue;
            NSString *bid = BCBundleFromNode([NSString stringWithUTF8String:(const char *)text]);
            if (bid.length) sums[bid] = @([sums[bid] doubleValue] + energy);
        }
        sqlite3_finalize(stmt);
    } else {
        result[@"error"] = @"PowerLog 查询失败";
    }

    result[@"rows"] = @(rows);
    result[@"table"] = gPLEnergyTable ?: @"";
    result[@"epoch"] = epoch ?: @"";
    if (total > 0 && sums.count > 0) {
        NSMutableDictionary *shares = [NSMutableDictionary dictionary];
        NSMutableDictionary *mah = [NSMutableDictionary dictionary];
        for (NSString *bid in sums) {
            double energy = [sums[bid] doubleValue];
            shares[bid] = @(energy / total);
            mah[bid] = @(energy / 1000.0);   // iOS 10+ RootNodeEnergy 单位为 1/1000 mAh
        }
        result[@"shares"] = shares;
        result[@"mah"] = mah;
        result[@"totalMah"] = @(total / 1000.0);
    } else {
        result[@"error"] = total > 0 ? @"能量行存在，但没有应用节点" : @"本轮没有能量记录";
    }

    sqlite3_close(db);
    return result;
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
    // 背景交给外层的 BCHeaderView 画，这样圆环卡片和下面的分组卡片
    // 用同一个宽度与圆角，不会一边宽一边窄。
    self.backgroundColor = [UIColor clearColor];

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
    l.lineWidth = 8;
    [self.layer addSublayer:l];
    return l;
}

- (CAShapeLayer *)arcLayerWithColor:(UIColor *)color {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.fillColor = nil;
    l.strokeColor = color.CGColor;
    l.lineWidth = 8;
    l.lineCap = kCALineCapButt;
    l.strokeEnd = 0;
    [self.layer addSublayer:l];
    return l;
}

- (UILabel *)percentLabel {
    UILabel *l = [UILabel new];
    l.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    l.textAlignment = NSTextAlignmentCenter;
    return l;
}

- (UILabel *)nameLabelWithText:(NSString *)text {
    UILabel *l = [UILabel new];
    l.text = text;
    l.font = [UIFont systemFontOfSize:12];
    l.textColor = [UIColor secondaryLabelColor];
    l.textAlignment = NSTextAlignmentCenter;
    return l;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    // 半径同时受宽度（两环并排不打架）和高度（留出名字那一行）约束。
    CGFloat r = MIN(w * 0.21, MAX(22.0, (h - 22) / 2.0 - 4));
    CGFloat cy = h / 2.0 - 9;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (int i = 0; i < 2; i++) {
        CGFloat cx = w * (i == 0 ? 0.27 : 0.73);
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

    self.onPercent.frame  = CGRectMake(w * 0.27 - 44, cy - 10, 88, 20);
    self.offPercent.frame = CGRectMake(w * 0.73 - 44, cy - 10, 88, 20);
    self.onName.frame     = CGRectMake(w * 0.27 - 44, cy + r + 5, 88, 15);
    self.offName.frame    = CGRectMake(w * 0.73 - 44, cy + r + 5, 88, 15);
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

#pragma mark - 顶部卡片（圆环 + 状态行）

// 把「状态与时间」并进圆环卡片：省掉一整个分组的高度，状态信息就贴在
// 百分比下面，一眼看完。卡片宽度跟下面的分组卡片用同一套边距与圆角。
static const CGFloat BCHeaderRowHeight = 29.0;
static const CGFloat BCHeaderRingHeight = 96.0;

@interface BCHeaderView : UIView
@property(nonatomic,strong) BCRingsView *rings;
@property(nonatomic,strong) UIView *separator;
@property(nonatomic,strong) NSMutableArray<UILabel *> *titles;
@property(nonatomic,strong) NSMutableArray<UILabel *> *values;
- (void)updateRows:(NSArray<NSDictionary *> *)rows;
@end

@implementation BCHeaderView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.layer.cornerRadius = 10;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _rings = [[BCRingsView alloc] initWithFrame:CGRectZero];
    [self addSubview:_rings];

    _separator = [UIView new];
    _separator.backgroundColor = [UIColor separatorColor];
    [self addSubview:_separator];

    _titles = [NSMutableArray array];
    _values = [NSMutableArray array];
    for (NSInteger i = 0; i < 6; i++) {
        UILabel *t = [UILabel new];
        t.font = [UIFont systemFontOfSize:14];
        t.textColor = [UIColor labelColor];
        [self addSubview:t];
        [_titles addObject:t];

        UILabel *v = [UILabel new];
        v.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightRegular];
        v.textColor = [UIColor secondaryLabelColor];
        v.textAlignment = NSTextAlignmentRight;
        v.adjustsFontSizeToFitWidth = YES;
        v.minimumScaleFactor = 0.75;
        [self addSubview:v];
        [_values addObject:v];
    }
    return self;
}

- (void)updateRows:(NSArray<NSDictionary *> *)rows {
    for (NSInteger i = 0; i < self.titles.count; i++) {
        UILabel *t = self.titles[i];
        UILabel *v = self.values[i];
        if (i < (NSInteger)rows.count) {
            NSDictionary *row = rows[i];
            t.hidden = NO;
            v.hidden = NO;
            t.text = row[@"t"];
            v.text = row[@"v"];
            v.textColor = row[@"c"] ?: [UIColor secondaryLabelColor];
        } else {
            t.hidden = YES;
            v.hidden = YES;
            t.text = nil;
            v.text = nil;
        }
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    self.rings.frame = CGRectMake(0, 4, w, BCHeaderRingHeight);
    self.separator.frame = CGRectMake(16, 4 + BCHeaderRingHeight, w - 32, 0.5);
    CGFloat y = 4 + BCHeaderRingHeight + 6;
    CGFloat nameW = MIN(120.0, w * 0.42);
    for (NSInteger i = 0; i < self.titles.count; i++) {
        UILabel *t = self.titles[i];
        UILabel *v = self.values[i];
        if (t.hidden) continue;
        t.frame = CGRectMake(16, y, nameW, BCHeaderRowHeight);
        v.frame = CGRectMake(16 + nameW + 8, y, w - 32 - nameW - 8, BCHeaderRowHeight);
        y += BCHeaderRowHeight;
    }
}

@end

#pragma mark - 说明页

// 统计规则和诊断口径单独成页，主页面只留数字，不再被大段说明撑长。
static NSAttributedString *BCInfoAttributedText(void) {
    UIFont *headFont = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    UIFont *bodyFont = [UIFont systemFontOfSize:14];
    UIColor *bodyColor = [UIColor secondaryLabelColor];

    NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
    para.lineSpacing = 4.0;

    NSMutableAttributedString *out = [NSMutableAttributedString new];
    __block BOOL first = YES;
    void (^addHead)(NSString *) = ^(NSString *text) {
        if (!first) {
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"
                                                                       attributes:@{NSFontAttributeName: bodyFont}]];
        }
        first = NO;
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:text
                                                                   attributes:@{
            NSFontAttributeName: headFont,
            NSForegroundColorAttributeName: [UIColor labelColor],
            NSParagraphStyleAttributeName: para
        }]];
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"
                                                                   attributes:@{NSFontAttributeName: bodyFont}]];
    };

    addHead(@"统计规则");
    NSArray *rules = @[
        @"① 充满 100% 后拔掉充电器，本轮开始计时（首次使用需充满一次）。",
        @"② 亮屏、熄屏按实测的屏幕状态分别累加，二者之和即本轮合计。",
        @"③ 一旦接上充电器，本轮立即冻结并记录结束时间，数值保留；下次拔线从 0 开始。",
        @"④ 屏幕状态每 5 秒实测一次，本页每秒刷新并把最近几秒补上，所以秒数连续跳动。",
        @"⑤ 应用时长按进程存活累计，每秒刷新；列表可在「按时间」和「按耗电」之间切换排序。",
        @"⑥ 耗电按「拔线时电量 − 当前电量」的百分比差乘电池容量换算，不估算。",
        @"⑦ 插件停机（重启、注销）超过 10 分钟的空档不补记，单次最多补 1 小时，避免把停机时间算进结果。"
    ];
    for (NSString *rule in rules) {
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:rule attributes:@{
            NSFontAttributeName: bodyFont,
            NSForegroundColorAttributeName: bodyColor,
            NSParagraphStyleAttributeName: para
        }]];
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n\n"
                                                                   attributes:@{NSFontAttributeName: bodyFont}]];
    }

    addHead(@"诊断说明");
    NSArray *diag = @[
        @"这一组用于反馈问题。CPU 采集显示 rusage4 / taskinfo，说明应用 CPU 可读，这份数据只用于耗电兜底折算。",
        @"电池容量 / 剩余：容量由设置包从 IOKit 读取，百分比是本轮最后一次采样值。",
        @"本轮放电：拔线时电量与当前电量的百分比差乘电池容量。",
        @"PowerLog 读不到时，每个应用的耗电按累计 CPU 时间占比分摊本轮总耗电。"
    ];
    for (NSString *line in diag) {
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:line attributes:@{
            NSFontAttributeName: bodyFont,
            NSForegroundColorAttributeName: bodyColor,
            NSParagraphStyleAttributeName: para
        }]];
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n\n"
                                                                   attributes:@{NSFontAttributeName: bodyFont}]];
    }
    return out;
}

@interface BCInfoController : UIViewController
@end

@implementation BCInfoController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"说明";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    UIScrollView *scroll = [UIScrollView new];
    scroll.alwaysBounceVertical = YES;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UILabel *label = [UILabel new];
    label.numberOfLines = 0;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.attributedText = BCInfoAttributedText();
    [scroll addSubview:label];

    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [label.topAnchor constraintEqualToAnchor:scroll.topAnchor constant:16],
        [label.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:20],
        [label.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:-28],
        [label.widthAnchor constraintEqualToAnchor:scroll.widthAnchor constant:-40]
    ]];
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
            if (mah < 0) {
                text = [NSString stringWithFormat:@"%.0f%%", pct * 100.0];
            } else if (mah < 10) {
                text = [NSString stringWithFormat:@"%.0f%% · %.1fmAh", pct * 100.0, mah];
            } else {
                text = [NSString stringWithFormat:@"%.0f%% · %.0fmAh", pct * 100.0, mah];
            }
        } else {
            text = @"—";
        }
    } else if (isOther) {
        // 「其他进程」是所有后台进程运行时长叠加出来的数，几十个进程相加没有参考意义，
        // 这里只保留入口作用，不再显示时长。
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
        else if (isOther) frac = 0;   // 时间不显示，进度条也不画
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

@implementation BCProcessController

- (void)loadRows {
    NSDictionary *d = BCReadState();
    NSDictionary *appRun = [d[@"appRun"] isKindOfClass:NSDictionary.class] ? d[@"appRun"] : @{};
    NSDictionary *appSeen = [d[@"appSeen"] isKindOfClass:NSDictionary.class] ? d[@"appSeen"] : @{};
    NSDictionary *appNames = [d[@"appNames"] isKindOfClass:NSDictionary.class] ? d[@"appNames"] : @{};
    NSDictionary *procRun = [d[@"procRun"] isKindOfClass:NSDictionary.class] ? d[@"procRun"] : @{};
    NSDictionary *procSeen = [d[@"procSeen"] isKindOfClass:NSDictionary.class] ? d[@"procSeen"] : @{};
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;

    // 只按运行时长排。运行时长每 5 秒才真正采一次（SpringBoard 侧），这里按
    // 「上次累加时刻」把最近这几秒补上，页面每秒刷新时数字就在走。补的上限是 5 秒；
    // 进程已经死掉时戳会变旧，超过 6.5 秒就不再补，避免给死进程续命。
    NSMutableArray *list = [NSMutableArray array];

    for (NSString *bid in appRun) {
        double run = [appRun[bid] doubleValue];
        double stamp = [appSeen[bid] doubleValue];
        if (stamp > 0 && run > 0.5) {
            double age = now - stamp;
            if (age > 0 && age < 6.5) run += MIN(5.0, age);
        }
        if (run < 1.0) continue;
        NSString *name = [appNames[bid] isKindOfClass:NSString.class] ? appNames[bid] : bid;
        [list addObject:@{@"key": [@"app:" stringByAppendingString:bid],
                          @"name": name, @"run": @(run), @"app": @YES}];
    }

    for (NSString *name in procRun) {
        double run = [procRun[name] doubleValue];
        double stamp = [procSeen[name] doubleValue];
        if (stamp > 0 && run > 0.5) {
            double age = now - stamp;
            if (age > 0 && age < 6.5) run += MIN(5.0, age);
        }
        if (run < 1.0) continue;
        [list addObject:@{@"key": [@"proc:" stringByAppendingString:name],
                          @"name": name, @"run": @(run), @"app": @NO}];
    }

    [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        double ra = [a[@"run"] doubleValue], rb = [b[@"run"] doubleValue];
        if (ra != rb) return ra > rb ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"name"] localizedCompare:b[@"name"]];
    }];
    if (list.count > 300) [list removeObjectsInRange:NSMakeRange(300, list.count - 300)];
    self.rows = list;
}

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    [self loadRows];

    NSMutableArray *items = [NSMutableArray array];
    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:@"进程"];
    [group setProperty:@"右侧是本轮累计运行时长，每秒刷新（按最近一次采样外推）。"
                      @"按运行时长从长到短排，点「其他进程」可返回上一页。"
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
            [spec setProperty:row[@"key"] forKey:@"BatteryCycleKey"];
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
    if (![key hasPrefix:@"app:"] && ![key hasPrefix:@"proc:"]) return;

    NSDictionary *row = nil;
    for (NSDictionary *r in self.rows) {
        if ([r[@"key"] isEqualToString:key]) { row = r; break; }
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
    name.textColor = [row[@"app"] boolValue] ? [UIColor labelColor] : [UIColor secondaryLabelColor];

    UILabel *value = [content viewWithTag:BCTagProcValue];
    if (!value) {
        value = [UILabel new];
        value.tag = BCTagProcValue;
        value.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
        [content addSubview:value];
    }
    value.text = row ? BCClock([row[@"run"] doubleValue]) : @"—";
    value.textColor = [UIColor labelColor];
    [value sizeToFit];
    value.frame = CGRectMake(W - 32 - value.frame.size.width, (H - 18) / 2.0 - 3, value.frame.size.width, 18);

    name.frame = CGRectMake(32, (H - 18) / 2.0 - 3, MAX(60, value.frame.origin.x - 32 - 8), 18);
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
@property(nonatomic,strong) BCHeaderView *headerView;
@property(nonatomic,strong) NSArray<NSDictionary *> *appRows;
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *powerMap;
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *powerMahMap;
@property(nonatomic,strong) NSDictionary<NSString *, id> *powerInfo;
@property(nonatomic) double powerLogTotalMah;
@property(nonatomic) double batteryCapacityMah;
@property(nonatomic,strong) NSDate *powerStamp;
@property(nonatomic) BOOL powerLoading;
@property(nonatomic) BOOL powerMode;   // NO = 使用时间（默认），YES = 耗电百分比
@property(nonatomic) NSUInteger specifierAppCount;
@property(nonatomic) double maxAppSeconds;
@property(nonatomic) NSInteger lastSortMode;
@property(nonatomic) BOOL sortReloading;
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
        @"这段时长独立于亮屏与熄屏，不从屏幕时间里扣。\n"
        @"列表第一行可在「按时间 / 按耗电」之间切换；点按任意应用行，在看时长与看耗电（百分比 / mAh）之间切换；"
        @"点「其他进程」查看各进程的运行时长。";
    [appGroup setProperty:footer forKey:@"footerText"];
    [items addObject:appGroup];

    // 排序：自绘分段控件放在「应用使用」第一行，点标签即切，不依赖整行点击。
    PSSpecifier *sortSpec = [PSSpecifier preferenceSpecifierNamed:@"排序"
                                                           target:self
                                                              set:NULL
                                                              get:NULL
                                                           detail:Nil
                                                             cell:PSStaticTextCell
                                                             edit:Nil];
    [sortSpec setProperty:[BCSortCell class] forKey:PSCellClassKey];
    [sortSpec setProperty:@"sort" forKey:@"BatteryCycleKey"];
    [sortSpec setProperty:@48 forKey:@"height"];
    [items addObject:sortSpec];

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

    // 说明单独一页：主页面只留数字，规则和诊断口径点进去看。
    [items addObject:[PSSpecifier groupSpecifierWithName:@"关于"]];
    PSSpecifier *info = [PSSpecifier preferenceSpecifierNamed:@"说明"
                                                      target:self
                                                         set:NULL
                                                         get:NULL
                                                      detail:[BCInfoController class]
                                                        cell:PSLinkCell
                                                        edit:Nil];
    [items addObject:info];

    PSSpecifier *diag = [PSSpecifier groupSpecifierWithName:@"诊断"];
    [diag setProperty:@"用于反馈问题，各项含义见「说明」。" forKey:@"footerText"];
    [items addObject:diag];
    for (NSArray *row in @[@[@"diagVersion", @"插件版本"],
                           @[@"diagHeartbeat", @"最近心跳"],
                           @[@"diagCPU", @"CPU 采集"],
                           @[@"diagProc", @"进程识别"],
                           @[@"diagBattery", @"电池容量 / 剩余"],
                           @[@"diagPowerLog", @"PowerLog"],
                           @[@"diagMah", @"本轮放电"]]) {
        // 这台机器根本读不到 PowerLog 的话，这一行不显示，免得天天看一条错误。
        if ([row[0] isEqualToString:@"diagPowerLog"] && !BCResolvePowerLogPath()) continue;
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

    _specifiers = [items copy];
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"电池周期-屏幕使用情况统计";
    self.lastSortMode = -1;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(bcSortModeChanged:)
                                                 name:BCSortChangedNotification
                                               object:nil];
    [self buildHeader];
    [self refreshValues];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// 分段控件是在 cell 内部改的值，此刻重建整表会把正在处理触摸的那个 cell
// 拆掉，所以推迟一帧再重排。
- (void)bcSortModeChanged:(NSNotification *)note {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf applySortModeChange]; });
}

- (void)applySortModeChange {
    if (self.sortReloading) return;
    self.sortReloading = YES;
    self.lastSortMode = BCReadSortMode();
    _specifiers = nil;
    [self reloadSpecifiers];
    self.specifierAppCount = self.appRows.count;
    [self refreshValues];
    self.sortReloading = NO;
}

- (CGFloat)bcHeaderCardHeight {
    return 4 + BCHeaderRingHeight + 6 + 6 * BCHeaderRowHeight + 8;
}

// 卡片左右边距跟着表格自己的 layoutMargins 走，和下面的分组卡片对齐，
// 不会再出现「圆环卡片比别处窄一截」。
- (CGFloat)bcHeaderInset {
    CGFloat inset = self.table.layoutMargins.left;
    if (inset <= 0) inset = 16;
    return inset;
}

- (void)buildHeader {
    CGFloat width = self.table.bounds.size.width;
    if (width <= 0) width = [UIScreen mainScreen].bounds.size.width;
    CGFloat inset = [self bcHeaderInset];
    CGFloat cardH = [self bcHeaderCardHeight];
    CGFloat headerH = cardH + 12;

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, headerH)];
    header.backgroundColor = [UIColor clearColor];
    BCHeaderView *card = [[BCHeaderView alloc] initWithFrame:CGRectMake(inset, 8, width - inset * 2, cardH)];
    card.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [header addSubview:card];
    self.headerView = card;
    self.table.tableHeaderView = header;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.table.tableHeaderView;
    CGFloat width = self.table.bounds.size.width;
    if (!header || width <= 0) return;

    CGFloat inset = [self bcHeaderInset];
    CGFloat cardH = [self bcHeaderCardHeight];
    CGFloat headerH = cardH + 12;
    if (fabs(header.frame.size.height - headerH) > 0.5 ||
        fabs(header.frame.size.width - width) > 0.5) {
        header.frame = CGRectMake(0, 0, width, headerH);
        self.table.tableHeaderView = header;   // 重新赋值，表格才会认新高度
    }
    self.headerView.frame = CGRectMake(inset, 8, width - inset * 2, cardH);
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

// 本轮累计放电量（mAh）。统一用「电量百分比差 × 电池容量」：
// 百分比是系统公布、单调可信的量，容量由设置包从 IOKit 读（4436mAh 这种）。
// 不再用 MobileGestalt 的 BatteryCurrentCapacity —— 它给的是百分比，
// 当 mAh 差值用会算出「剩余 49mAh」「放电 3139mAh」这种错数。
- (double)totalDischargeMah:(NSDictionary *)d {
    double capacity = [self batteryCapacityMah];
    double start = [d[@"cycleStartPercent"] doubleValue];
    double current = [d[@"lastBatteryPercent"] doubleValue];
    if (capacity > 100 && start > 0 && current >= 0 && start > current) {
        return (start - current) / 100.0 * capacity;
    }
    // PowerLog 能量总和（单位 1/1000 mAh）兜底，读得到才用。
    if (self.powerLogTotalMah > 0) return self.powerLogTotalMah;
    return 0;
}

- (double)batteryCapacityMah {
    if (_batteryCapacityMah < 100) {
        _batteryCapacityMah = BCCachedCapacityMah();
        if (_batteryCapacityMah < 100) {
            NSDictionary *d = BCReadState();
            _batteryCapacityMah = [d[@"batteryCapacityMah"] doubleValue];
        }
    }
    return _batteryCapacityMah >= 100 ? _batteryCapacityMah : 0;
}

#pragma mark - 排序

- (id)getSortModeForSpecifier:(PSSpecifier *)spec {
    return @(BCReadSortMode());
}

- (void)setSortMode:(id)value forSpecifier:(PSSpecifier *)spec {
    BCWriteSortMode([value integerValue]);
    // 分段控件在回调里改自己的选中态，这里延后一拍再重建列表，
    // 避免把正在处理的控件连同 cell 一起释放。
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf buildAppRows];
        strongSelf->_specifiers = nil;
        [strongSelf reloadSpecifiers];
        strongSelf.specifierAppCount = strongSelf.appRows.count;
        [strongSelf refreshValues];
    });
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
    NSDictionary *powerMah = self.powerMahMap;

    // PowerLog 的单位在不同系统上可能是 1/1000 mAh，也可能是别的量纲。
    // 只要本轮已经有一个可信的总 mAh，就用它校准 PowerLog，保证各应用之和能对上。
    double logScale = 1.0;
    if (totalMah > 0 && self.powerLogTotalMah > 0) {
        double s = totalMah / self.powerLogTotalMah;
        if (s > 0.0001 && s < 100.0) logScale = s;
    }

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
    double appPowerSum = 0;   // 只统计 PowerLog 给出的应用占比
    double appMahSum = 0;
    for (NSDictionary *item in items) {
        NSString *bid = item[@"bid"];
        double sec = [item[@"sec"] doubleValue];
        double pct = -1;
        NSNumber *fromLog = [power[bid] isKindOfClass:NSNumber.class] ? power[bid] : nil;
        if (fromLog) {
            pct = fromLog.doubleValue;
            appPowerSum += MAX(0.0, pct);
        } else if (cpuTotal > 0.001) {
            // PowerLog 读不到时按累计 CPU 时间折算；cpuTotal 现在是整轮累计，不再是单次采样。
            pct = [cpus[bid] doubleValue] / cpuTotal;
        }

        double mah = -1;
        NSNumber *logMah = [powerMah[bid] isKindOfClass:NSNumber.class] ? powerMah[bid] : nil;
        if (logMah && logMah.doubleValue >= 0) {
            mah = logMah.doubleValue * logScale;
        } else if (pct >= 0 && totalMah > 0) {
            mah = pct * totalMah;
        }
        if (mah >= 0) appMahSum += mah;

        NSString *name = [names[bid] isKindOfClass:NSString.class] ? names[bid] : nil;
        [rows addObject:@{@"bid": bid,
                          @"name": name.length ? name : bid,
                          @"sec": @(sec),
                          @"power": @(pct),
                          @"mah": @(mah)}];
    }

    // 排序只作用于应用行，「其他进程」永远固定在最后。
    // 按耗电排时，mAh 优先；只有百分比没有 mAh 的排在后面（-1 兜底）。
    if (BCReadSortMode() == 1) {
        [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            double ma = [a[@"mah"] doubleValue], mb = [b[@"mah"] doubleValue];
            double pa = [a[@"power"] doubleValue], pb = [b[@"power"] doubleValue];
            double va = ma >= 0 ? ma : pa;
            double vb = mb >= 0 ? mb : pb;
            if (va != vb) return va > vb ? NSOrderedAscending : NSOrderedDescending;
            double sa = [a[@"sec"] doubleValue], sb = [b[@"sec"] doubleValue];
            if (sa != sb) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"name"] localizedCompare:b[@"name"]];
        }];
    } else {
        [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            double sa = [a[@"sec"] doubleValue], sb = [b[@"sec"] doubleValue];
            if (sa != sb) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"name"] localizedCompare:b[@"name"]];
        }];
    }

    // 「其他进程」：未归类到应用的运行时长，同时是进入进程明细页的入口。
    double otherSec = [d[@"otherRun"] doubleValue];
    double otherStamp = [d[@"otherSeen"] doubleValue];
    if (otherSec > 0.5 && otherStamp > 0) {
        otherSec += MIN(12.0, MAX(0.0, now - otherStamp));
    }
    double otherPct = -1;
    if (power.count > 0) {
        otherPct = MAX(0.0, 1.0 - appPowerSum);
    } else if (cpuTotal > 0.001) {
        otherPct = [d[@"otherCPU"] doubleValue] / cpuTotal;
    }
    double otherMah = -1;
    if (totalMah > 0) {
        otherMah = MAX(0.0, totalMah - appMahSum);
    } else if (self.powerLogTotalMah > 0) {
        otherMah = MAX(0.0, self.powerLogTotalMah - appMahSum);
    }
    [rows addObject:@{@"bid": @"__other__",
                      @"name": @"其他进程",
                      @"sec": @(MAX(0.0, otherSec)),
                      @"power": @(otherPct),
                      @"mah": @(otherMah),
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
        NSDictionary *info = BCReadPowerUsage(since);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.powerLoading = NO;
            self.powerStamp = [NSDate date];
            self.powerInfo = info;
            self.powerMap = [info[@"shares"] isKindOfClass:NSDictionary.class] ? info[@"shares"] : @{};
            self.powerMahMap = [info[@"mah"] isKindOfClass:NSDictionary.class] ? info[@"mah"] : @{};
            self.powerLogTotalMah = [info[@"totalMah"] doubleValue];
            [self buildAppRows];
        });
    });
}

- (void)refreshValues {
    // 兜底：分段控件改完值如果通知没送到（Preferences 有时会吞），
    // 这里每秒比对一次，发现变了同样重排。
    NSInteger sortMode = BCReadSortMode();
    if (self.lastSortMode >= 0 && sortMode != self.lastSortMode) {
        [self applySortModeChange];
        return;
    }
    self.lastSortMode = sortMode;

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

    NSTimeInterval hbAge = heartbeat ? [NSDate.date timeIntervalSinceDate:heartbeat] : -1;
    NSString *hbText = hbAge >= 0 ? [NSString stringWithFormat:@"%.0f 秒前", hbAge] : @"无心跳";

    NSDictionary *cpuDiag = [d[@"cpuDiag"] isKindOfClass:NSDictionary.class] ? d[@"cpuDiag"] : nil;
    NSString *cpuText = @"不可用";
    if (cpuDiag) {
        cpuText = [NSString stringWithFormat:@"%@ · 成功 %@ / 失败 %@ / 受限 %@",
                   cpuDiag[@"source"] ?: @"none", cpuDiag[@"ok"] ?: @0,
                   cpuDiag[@"fail"] ?: @0, cpuDiag[@"denied"] ?: @0];
    }

    NSString *procText = [NSString stringWithFormat:@"应用 %@ · 进程 %@",
                          d[@"appCount"] ?: @0, d[@"procCount"] ?: @0];

    double cap = [self batteryCapacityMah];
    double pct = [d[@"lastBatteryPercent"] doubleValue];
    NSString *batText = @"读不到";
    if (cap > 0 && pct >= 0) {
        batText = [NSString stringWithFormat:@"%.0fmAh · 剩 %.0f%%", cap, pct];
    } else if (cap > 0) {
        batText = [NSString stringWithFormat:@"%.0fmAh · 剩 —", cap];
    } else if (pct >= 0) {
        batText = [NSString stringWithFormat:@"容量 — · 剩 %.0f%%", pct];
    }

    NSString *plText = @"尚未读取";
    if (self.powerInfo) {
        NSString *err = self.powerInfo[@"error"];
        if ([err isKindOfClass:NSString.class] && err.length) {
            plText = err;
        } else {
            plText = [NSString stringWithFormat:@"%@ · %@ · %@ 行",
                      self.powerInfo[@"table"] ?: @"", self.powerInfo[@"epoch"] ?: @"",
                      self.powerInfo[@"rows"] ?: @0];
        }
    }

    // 与列表、总耗电用同一套口径，避免诊断数字和界面数字打架。
    double cycleMah = [self totalDischargeMah:d];
    NSString *mahText = cycleMah > 0
        ? [NSString stringWithFormat:@"%.0fmAh · 百分比差", cycleMah]
        : @"暂无记录";

    // 上次拔线时的电量。老数据里可能没有这个键，显示 — 而不是 0%。
    double startPct = [d[@"cycleStartPercent"] doubleValue];
    NSString *startPctText = (startPct > 0 && startPct <= 100)
        ? [NSString stringWithFormat:@"%.0f%%", startPct] : @"—";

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
        @"cycleStartLevel": @{@"t": @"拔电电量", @"v": startPctText, @"c": [UIColor secondaryLabelColor]},
        @"cycleEnd": @{@"t": @"本轮结束", @"v": [self stringForDate:d[@"cycleEnd"]], @"c": [UIColor secondaryLabelColor]},
        @"appEmpty": @{@"t": @"还没有应用使用记录", @"v": @"", @"c": [UIColor secondaryLabelColor]},
        @"diagVersion": @{@"t": @"插件版本", @"v": @"0.4.5-1", @"c": [UIColor secondaryLabelColor]},
        @"diagHeartbeat": @{@"t": @"最近心跳", @"v": hbText, @"c": [UIColor secondaryLabelColor]},
        @"diagCPU": @{@"t": @"CPU 采集", @"v": cpuText, @"c": [UIColor secondaryLabelColor]},
        @"diagProc": @{@"t": @"进程识别", @"v": procText, @"c": [UIColor secondaryLabelColor]},
        @"diagBattery": @{@"t": @"电池容量 / 剩余", @"v": batText, @"c": [UIColor secondaryLabelColor]},
        @"diagPowerLog": @{@"t": @"PowerLog", @"v": plText, @"c": [UIColor secondaryLabelColor]},
        @"diagMah": @{@"t": @"本轮放电", @"v": mahText, @"c": [UIColor secondaryLabelColor]}
    };

    double total = on + off;
    [self.headerView.rings updateOnFraction:(total > 0 ? on / total : 0.5)];

    // 状态行直接贴在圆环下面，不再单占一个分组。
    [self.headerView updateRows:@[
        @{@"t": @"统计状态", @"v": status, @"c": dotColor},
        @{@"t": @"采样状态", @"v": screen, @"c": [UIColor secondaryLabelColor]},
        @{@"t": @"电源状态",
          @"v": [NSString stringWithFormat:@"%@ · %@", charging ? @"充电中" : @"未充电", level],
          @"c": [UIColor secondaryLabelColor]},
        @{@"t": @"本轮开始", @"v": [self stringForDate:d[@"cycleStart"]], @"c": [UIColor secondaryLabelColor]},
        @{@"t": @"拔电电量", @"v": startPctText, @"c": [UIColor secondaryLabelColor]},
        @{@"t": @"本轮结束", @"v": [self stringForDate:d[@"cycleEnd"]], @"c": [UIColor secondaryLabelColor]}
    ]];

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
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    if (spec.cellType == PSLinkCell || spec.cellType == PSLinkListCell) {
        [tableView deselectRowAtIndexPath:indexPath animated:NO];
        // 自己 push 一次，不完全指望 PSListController 的默认实现
        // （它的 didSelect 被我们覆盖后，默认逻辑就不会跑了）。
        Class cls = spec.detailControllerClass;
        if (!cls) {
            id raw = [spec propertyForKey:PSDetailControllerClassKey];
            if ([raw isKindOfClass:[NSString class]]) cls = NSClassFromString(raw);
            else if (raw) cls = (Class)raw;
        }
        if (cls && [cls isSubclassOfClass:[UIViewController class]]) {
            UIViewController *vc = [[cls alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
            return;
        }
        [super tableView:tableView didSelectRowAtIndexPath:indexPath];
        return;
    }
    // 应用行的点击由 cell 自己处理，这里只负责取消高亮
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
}

// 排序行的兜底安装：无论 cell 是自定义类还是系统默认类，都保证
// 「排序」标题 + 分段控件出现在正确位置、能点。
- (void)bcInstallSortSegmentOnCell:(UITableViewCell *)cell {
    UIView *content = cell.contentView;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;
    if ([cell respondsToSelector:@selector(textLabel)]) cell.textLabel.hidden = YES;

    UILabel *title = [content viewWithTag:BCSortTitleTag];
    UISegmentedControl *seg = (UISegmentedControl *)[content viewWithTag:BCSortSegmentTag];

    if (!seg) {
        if (!title) {
            title = [UILabel new];
            title.tag = BCSortTitleTag;
            title.text = @"排序";
            title.font = [UIFont systemFontOfSize:16];
            title.textColor = [UIColor labelColor];
            [content addSubview:title];
        }
        seg = [[UISegmentedControl alloc] initWithItems:@[@"按时间", @"按耗电"]];
        seg.tag = BCSortSegmentTag;
        [seg addTarget:self action:@selector(bcSegmentValueChanged:)
      forControlEvents:UIControlEventValueChanged];
        [content addSubview:seg];
    }
    seg.selectedSegmentIndex = BCReadSortMode();

    CGFloat W = content.bounds.size.width;
    CGFloat H = content.bounds.size.height;
    if (W <= 0) W = self.table.bounds.size.width;
    if (H <= 0) H = 48;
    CGFloat x = 16;
    if (title) {
        [title sizeToFit];
        title.frame = CGRectMake(16, (H - title.frame.size.height) / 2.0,
                                 title.frame.size.width, title.frame.size.height);
        x = CGRectGetMaxX(title.frame) + 12;
    }
    seg.frame = CGRectMake(x, (H - 30) / 2.0, MAX(150, W - x - 16), 30);
}

- (void)bcSegmentValueChanged:(UISegmentedControl *)sender {
    BCWriteSortMode(sender.selectedSegmentIndex);
    [[NSNotificationCenter defaultCenter] postNotificationName:BCSortChangedNotification object:nil];
}


- (void)configureCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    // 分段控件由 Preferences 自己排版，别在上面叠自定义 label
    if (spec.cellType == PSSegmentCell) return;

    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];

    // 排序行兜底：万一 Preferences 忽略了 cellClass、用了默认 cell，
    // 这里照样把分段控件装上去，保证一定有字、一定点得动。
    if ([key isEqualToString:@"sort"]) {
        [self bcInstallSortSegmentOnCell:cell];
        return;
    }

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
    cell.accessoryType = UITableViewCellAccessoryNone;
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
    // 诊断项的值可能很长（PowerLog 的错误原因是整句），不设上限会从右往左
    // 溢出、压住左边的标题（截图里「PowerLogwerLog…」就是这么来的）。
    // 这里给标题留出位置，超长自动缩字并截断。
    value.adjustsFontSizeToFitWidth = YES;
    value.minimumScaleFactor = 0.72;
    value.lineBreakMode = NSLineBreakByTruncatingTail;
    value.numberOfLines = 1;

    CGFloat titleW = title.frame.size.width;
    CGFloat maxVW = MAX(60.0, W - 32 - titleW - 16);
    CGSize fit = [value sizeThatFits:CGSizeMake(maxVW, H)];
    CGFloat vw = MIN(fit.width, maxVW);
    CGFloat vx = W - 32 - vw;
    value.frame = CGRectMake(vx, (H - fit.height) / 2.0, vw, fit.height);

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
