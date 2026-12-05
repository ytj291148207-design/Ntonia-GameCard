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
static NSString * const BCPowerLogLegacyDir   = @"/var/mobile/Library/BatteryLife";
static NSString * const BCPowerLogSystemGroup  = @"/var/containers/Shared/SystemGroup/systemgroup.com.apple.powerlog/Library/BatteryLife";

// PowerLog 数据库位置随系统版本变化：
//   iOS 9–14   /var/mobile/Library/BatteryLife
//   iOS 15+    /var/containers/Shared/SystemGroup/systemgroup.com.apple.powerlog/Library/BatteryLife
// 老代码只认第一个路径，所以 iOS 15/16 上必然「读不到」。这里把两个位置都
// 探测一遍，并对 system group 目录名做模糊兜底。RootHide 下 Preferences
// 进程仍可能被沙盒挡住——失败原因写进 gPLPathError 供诊断页显示。
static NSString *gPLPathError = nil;

static NSArray<NSString *> *BCPowerLogCandidateDirs(void) {
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    [dirs addObject:BCPowerLogLegacyDir];
    [dirs addObject:BCPowerLogSystemGroup];
    // iOS 15/16/17 的 PowerLog 都放在 system group 容器里，但容器目录名
    // （GUID）不保证一定含 "powerlog" 字样。为覆盖 17–17.3.1，遍历所有
    // SystemGroup 子目录，凡是存在 Library/BatteryLife 的都纳入候选，
    // 后面的 BCFindPowerLogInDir 会逐个验证可读性。
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *sgRoot = @"/var/containers/Shared/SystemGroup";
    NSArray *groups = [fm contentsOfDirectoryAtPath:sgRoot error:nil];
    for (NSString *g in groups) {
        NSString *dir = [[sgRoot stringByAppendingPathComponent:g]
                         stringByAppendingPathComponent:@"Library/BatteryLife"];
        if ([dirs containsObject:dir]) continue;
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:dir isDirectory:&isDir] && isDir) {
            [dirs addObject:dir];
        }
    }
    return dirs;
}

// 在某目录里找可读的 PowerLog 文件。返回 path，或返回 nil 并把失败原因写进 reason。
static NSString *BCFindPowerLogInDir(NSString *dir, NSString **reason) {
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in @[@"CurrentPowerlog.PLSQL", @"CurrentPowerlog.plsql",
                             @"CurrentPowerlog.PLSQL.gz", @"CurrentPowerlog.sqlite"]) {
        NSString *path = [dir stringByAppendingPathComponent:name];
        if ([fm isReadableFileAtPath:path]) return path;
    }

    NSError *err = nil;
    NSArray *list = [fm contentsOfDirectoryAtPath:dir error:&err];
    if (list) {
        for (NSString *name in list) {
            if (![name.lowercaseString hasSuffix:@".plsql"]) continue;
            NSString *path = [dir stringByAppendingPathComponent:name];
            if ([fm isReadableFileAtPath:path]) return path;
            if (reason) *reason = [NSString stringWithFormat:@"无权限 %@", name];
            return nil;
        }
        if (reason) *reason = [NSString stringWithFormat:@"目录内无 PLSQL（%lu 项）", (unsigned long)list.count];
        return nil;
    }
    // NSError.code 用的是 Cocoa 域，不是 POSIX errno：
    // 260 = NSFileReadNoSuchFileError（文件/目录不存在），257 = 无权限。
    if (reason) {
        if (err.code == NSFileReadNoSuchFileError || err.code == 260 || err.code == ENOENT) {
            *reason = @"目录不存在";
        } else if (err.code == NSFileReadNoPermissionError || err.code == 257 || err.code == EACCES) {
            *reason = @"沙盒拒绝";
        } else {
            *reason = [NSString stringWithFormat:@"读取失败（%ld）", (long)err.code];
        }
    }
    return nil;
}

static NSString *BCResolvePowerLogPath(void) {
    static NSString *cached = nil;
    static BOOL tried = NO;
    if (tried) return cached;
    tried = YES;

    NSString *lastReason = nil;
    for (NSString *dir in BCPowerLogCandidateDirs()) {
        NSString *path = BCFindPowerLogInDir(dir, &lastReason);
        if (path) { cached = path; return cached; }
    }
    gPLPathError = lastReason.length ? lastReason : @"找不到 PowerLog";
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

// 电池容量（mAh）。优先问 IOKit，读不到再用 SpringBoard 记下来的值。
static double BCCapacityFromState(NSDictionary *d) {
    double cap = BCCachedCapacityMah();
    if (cap < 100) cap = [d[@"batteryCapacityMah"] doubleValue];
    return cap >= 100 ? cap : 0;
}

// 本轮放电量（mAh）=（拔线电量 − 当前电量）/100 × 容量。
// 主页面、进程页、诊断行都用这一个式子，避免三处数字互相打架。
static double BCTotalDischargeMah(NSDictionary *d) {
    double cap = BCCapacityFromState(d);
    double start = [d[@"cycleStartPercent"] doubleValue];
    double current = [d[@"lastBatteryPercent"] doubleValue];
    if (cap > 0 && start > 0 && current >= 0 && start > current) {
        return (start - current) / 100.0 * cap;
    }
    return 0;
}

static UIColor *BCOrange(void) { return [UIColor colorWithRed:1.00 green:0.58 blue:0.00 alpha:1.0]; }
static UIColor *BCNeutral(void){ return [UIColor colorWithWhite:0.47 alpha:1.0]; }

// 应用时长双色条：亮屏用「阳光黄」，息屏（暗屏还在运行）用「夜蓝」。
// 用 dynamicProvider 跟随系统深浅色自动切换，不写死一套颜色。
static UIColor *BCSunYellow(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        BOOL dark = (tc.userInterfaceStyle == UIUserInterfaceStyleDark);
        return dark ? [UIColor colorWithRed:1.00 green:0.78 blue:0.10 alpha:1.0]
                    : [UIColor colorWithRed:0.98 green:0.68 blue:0.03 alpha:1.0];
    }];
}
static UIColor *BCNightBlue(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        BOOL dark = (tc.userInterfaceStyle == UIUserInterfaceStyleDark);
        return dark ? [UIColor colorWithRed:0.45 green:0.63 blue:1.00 alpha:1.0]
                    : [UIColor colorWithRed:0.22 green:0.41 blue:0.87 alpha:1.0];
    }];
}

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
// PSSegmentCell 渲染成空白；0.4.4/0.4.5 用 UISegmentedControl，字有了却
// 点不动 —— 设置页每秒刷新一次，每次刷新都会重设 selectedSegmentIndex
// 和 frame，正好把正在进行的那次触摸打断。
// 0.4.6 改成自绘胶囊 + 手势识别：刷新只改颜色，不碰触摸中的控件。
static NSString * const BCSortChangedNotification = @"BCSortModeChanged";
static const NSInteger BCSortSegmentTag = 9401;
static const NSInteger BCSortTitleTag   = 9402;

@interface BCPillSwitch : UIView
@property (nonatomic) NSInteger selectedIndex;
@property (nonatomic, copy) void (^onChange)(NSInteger index);
- (instancetype)initWithItems:(NSArray<NSString *> *)items;
@end

@implementation BCPillSwitch {
    UIView *_track;
    UIView *_thumb;
    NSMutableArray<UILabel *> *_labels;
    NSInteger _selected;
}

- (instancetype)initWithItems:(NSArray<NSString *> *)items {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.userInteractionEnabled = YES;
    self.backgroundColor = [UIColor clearColor];
    _selected = 0;

    _track = [UIView new];
    _track.backgroundColor = [UIColor tertiarySystemFillColor];
    _track.userInteractionEnabled = NO;
    [self addSubview:_track];

    _thumb = [UIView new];
    _thumb.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    _thumb.layer.cornerCurve = kCACornerCurveContinuous;
    _thumb.layer.shadowColor = UIColor.blackColor.CGColor;
    _thumb.layer.shadowOpacity = 0.12;
    _thumb.layer.shadowRadius = 2.5;
    _thumb.layer.shadowOffset = CGSizeMake(0, 1);
    _thumb.userInteractionEnabled = NO;
    [self addSubview:_thumb];

    _labels = [NSMutableArray array];
    for (NSString *text in items) {
        UILabel *l = [UILabel new];
        l.text = text;
        l.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        l.textAlignment = NSTextAlignmentCenter;
        l.userInteractionEnabled = NO;
        [self addSubview:l];
        [_labels addObject:l];
    }

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(bcTapped:)];
    [self addGestureRecognizer:tap];
    [self bcApplySelection];
    return self;
}

- (NSInteger)selectedIndex {
    return _selected;
}

- (void)setSelectedIndex:(NSInteger)index {
    NSInteger count = (NSInteger)_labels.count;
    if (count == 0) return;
    index = MAX(0, MIN(count - 1, index));
    if (index == _selected) { [self bcApplySelection]; return; }
    _selected = index;
    [self bcApplySelection];
}

- (void)bcApplySelection {
    for (NSInteger i = 0; i < (NSInteger)_labels.count; i++) {
        UILabel *l = _labels[i];
        l.textColor = (i == _selected) ? [UIColor labelColor] : [UIColor secondaryLabelColor];
        l.font = [UIFont systemFontOfSize:13
                                   weight:(i == _selected ? UIFontWeightSemibold : UIFontWeightMedium)];
    }
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    if (w <= 0 || h <= 0) return;
    _track.frame = self.bounds;
    _track.layer.cornerRadius = h / 2.0;

    NSInteger n = MAX(1, (NSInteger)_labels.count);
    CGFloat inset = 2.0;
    CGFloat itemW = (w - inset * 2) / n;
    _thumb.frame = CGRectMake(inset + _selected * itemW, inset, itemW, h - inset * 2);
    _thumb.layer.cornerRadius = MAX(4.0, (h - inset * 2) / 2.0 - 1.0);
    for (NSInteger i = 0; i < n; i++) {
        _labels[i].frame = CGRectMake(inset + i * itemW, 0, itemW, h);
    }
}

- (void)bcTapped:(UITapGestureRecognizer *)gesture {
    if (_labels.count < 2) return;
    CGPoint p = [gesture locationInView:self];
    NSInteger idx = (p.x < self.bounds.size.width / 2.0) ? 0 : 1;
    if (idx == _selected) return;
    _selected = idx;
    [self bcApplySelection];
    if (self.onChange) self.onChange(idx);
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
// 能量表里按硬件拆分的列（RootNodeID：10=Display、37=基带、11=WiFi…）。
// iOS 12 之后的 PLAccountingOperator_Aggregate_RootNodeEnergy 每行是
// 「某个节点 × 某个硬件」的能耗，有了它才能把屏幕那部分单独拎出来。
static NSString *gPLRootCol = nil;
// Nodes 表里代表屏幕的硬件节点 ID（查不到就是 -1，这时不做屏幕分摊，宁可不做也不乱算）。
static long long gPLDisplayNodeID = -1;
static NSString *gPLSchemaError = nil;

// 在节点表里找屏幕硬件节点。硬件节点名历史上叫 Display / Backlight，
// 大小写与后缀各版本略有差异，用 LIKE 兜住。
static long long BCFindDisplayNodeID(sqlite3 *db) {
    if (!gPLNodeTable || !gPLNodePK || !gPLNameCol) return -1;
    NSString *sql = [NSString stringWithFormat:
        @"SELECT %@ FROM %@ WHERE lower(%@) LIKE '%%display%%' "
         "OR lower(%@) LIKE '%%backlight%%' OR lower(%@) LIKE '%%screen%%' LIMIT 1",
        BCQuotedIdentifier(gPLNodePK), BCQuotedIdentifier(gPLNodeTable),
        BCQuotedIdentifier(gPLNameCol), BCQuotedIdentifier(gPLNameCol),
        BCQuotedIdentifier(gPLNameCol)];
    sqlite3_stmt *stmt = NULL;
    long long found = -1;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
        if (sqlite3_step(stmt) == SQLITE_ROW) found = sqlite3_column_int64(stmt, 0);
        sqlite3_finalize(stmt);
    }
    return found;
}

static BOOL BCDetectPowerLogSchema(sqlite3 *db) {
    NSTimeInterval now = [NSDate.date timeIntervalSince1970];
    if (gPLSchemaReady && now - gPLSchemaStamp < 300) return gPLSchemaValid;
    gPLSchemaReady = YES;
    gPLSchemaStamp = now;
    gPLSchemaValid = NO;
    gPLSchemaError = nil;

    NSString *bestEnergyTable = nil, *bestEnergyCol = nil, *bestTimeCol = nil, *bestNodeFK = nil;
    NSString *bestNodeTable = nil, *bestNodePK = nil, *bestNameCol = nil, *bestRootCol = nil;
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
            // 硬件维度：RootNodeID。没有这一列（老系统）就不做屏幕拆分。
            NSString *rootCol = BCColumnExact(cols, @"RootNodeID");
            if (!rootCol) rootCol = BCColumnContaining(cols, @"rootnode", nil);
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
                bestRootCol = rootCol;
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
        gPLRootCol = bestRootCol;
        gPLDisplayNodeID = BCFindDisplayNodeID(db);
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
//   shares   bundle id -> 该 app 能耗占总能耗比例（0~1，即苹果「设置-电池」的百分比口径）
//   mah      bundle id -> 能耗换算的中间值，调用方会用「本轮总放电」重新校准成 mAh
//   totalMah 能量表所有节点的能耗总和（量纲不保证，仅作诊断 / 校准用）
//   nodes    原始节点名 -> 能耗，供进程页按名匹配
//   rows/table/epoch/error/tableRows 诊断信息
static NSDictionary *BCReadPowerUsage(NSDate *since) {
    NSMutableDictionary *result = [@{
        @"shares": @{}, @"mah": @{}, @"nodes": @{}, @"totalMah": @0.0,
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

    // 表总行数：诊断用，用来区分「能量表本身是空的」和「本轮时间窗口没对上」。
    NSInteger tableRows = 0;
    {
        NSString *countSql = [NSString stringWithFormat:@"SELECT COUNT(*) FROM %@",
                              BCQuotedIdentifier(gPLEnergyTable)];
        sqlite3_stmt *cs = NULL;
        if (sqlite3_prepare_v2(db, countSql.UTF8String, -1, &cs, NULL) == SQLITE_OK) {
            if (sqlite3_step(cs) == SQLITE_ROW) tableRows = sqlite3_column_int(cs, 0);
            sqlite3_finalize(cs);
        }
    }

    // 有 RootNodeID 且找到了屏幕硬件节点时，多查一列硬件维度，
    // 这样除了总量，还能单独拿到「屏幕」这一项，用于后面的按使用时间分摊。
    BOOL hasRoot = (gPLRootCol.length > 0 && gPLDisplayNodeID > 0);
    NSString *sql = hasRoot
        ? [NSString stringWithFormat:
            @"SELECT n.%@, e.%@, SUM(e.%@) FROM %@ e LEFT JOIN %@ n ON n.%@ = e.%@ "
             "WHERE e.%@ >= ? GROUP BY n.%@, e.%@",
            BCQuotedIdentifier(gPLNameCol), BCQuotedIdentifier(gPLRootCol),
            BCQuotedIdentifier(gPLEnergyCol),
            BCQuotedIdentifier(gPLEnergyTable), BCQuotedIdentifier(gPLNodeTable),
            BCQuotedIdentifier(gPLNodePK), BCQuotedIdentifier(gPLNodeFK),
            BCQuotedIdentifier(gPLTimeCol), BCQuotedIdentifier(gPLNameCol),
            BCQuotedIdentifier(gPLRootCol)]
        : [NSString stringWithFormat:
            @"SELECT n.%@, SUM(e.%@) FROM %@ e LEFT JOIN %@ n ON n.%@ = e.%@ "
             "WHERE e.%@ >= ? GROUP BY n.%@",
            BCQuotedIdentifier(gPLNameCol), BCQuotedIdentifier(gPLEnergyCol),
            BCQuotedIdentifier(gPLEnergyTable), BCQuotedIdentifier(gPLNodeTable),
            BCQuotedIdentifier(gPLNodePK), BCQuotedIdentifier(gPLNodeFK),
            BCQuotedIdentifier(gPLTimeCol), BCQuotedIdentifier(gPLNameCol)];

    double total = 0;
    NSInteger rows = 0;
    double displayEnergy = 0;      // 屏幕硬件节点的总能耗
    double appDisplayEnergy = 0;   // 其中已经被系统归到具体 App 的部分
    double homeDisplayEnergy = 0;  // 归到 SpringBoard / backboardd 的部分（桌面、锁屏）
    NSMutableDictionary<NSString *, NSNumber *> *sums = [NSMutableDictionary dictionary];
    // 原始节点名 -> mAh。守护进程在 PowerLog 里也可能有独立节点（Daemon:xxx /
    // com.apple.xxx），进程页拿它去对名字，对得上就用实测值，对不上退回 CPU 占比。
    NSMutableDictionary<NSString *, NSNumber *> *nodes = [NSMutableDictionary dictionary];

    // 时间窗口分三档依次放宽，保证能读出每个 app 的耗电占比：
    //   1) 本轮开始以来（cycleStart）——最贴合「本轮」，但刚拔线时往往还没有新行；
    //   2) 最近 24 小时——苹果「设置-电池」默认也是这个口径，数据完整；
    //   3) 全表兜底。
    // PowerLog 的能量表每小时整点才写一条，timestamp 是「该小时起始时间」，
    // 所以刚拔线不到一小时，按本轮窗口过滤必然一条都查不到，会误判成「没有记录」。
    double dayAgo = nowEpoch - 86400.0;
    NSArray<NSNumber *> *windows = @[@(start), @(dayAgo), @(-1.0)];
    BOOL queryFailed = NO;
    for (NSNumber *ws in windows) {
        [sums removeAllObjects];
        [nodes removeAllObjects];
        total = 0; rows = 0; displayEnergy = 0; appDisplayEnergy = 0; homeDisplayEnergy = 0;
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_double(stmt, 1, ws.doubleValue);
            while (sqlite3_step(stmt) == SQLITE_ROW) {
                rows++;
                double energy = sqlite3_column_double(stmt, hasRoot ? 2 : 1);
                if (energy <= 0) continue;
                total += energy;
                const unsigned char *text = sqlite3_column_text(stmt, 0);
                NSString *nodeName = text ? [NSString stringWithUTF8String:(const char *)text] : nil;
                if (nodeName.length) {
                    nodes[nodeName] = @([nodes[nodeName] doubleValue] + energy / 1000.0);
                }
                NSString *bid = BCBundleFromNode(nodeName);
                if (bid.length) sums[bid] = @([sums[bid] doubleValue] + energy);
                if (hasRoot && sqlite3_column_int64(stmt, 1) == gPLDisplayNodeID) {
                    displayEnergy += energy;
                    if (bid.length) {
                        appDisplayEnergy += energy;
                    } else if (nodeName.length) {
                        NSString *lower = nodeName.lowercaseString;
                        if ([lower containsString:@"springboard"] || [lower containsString:@"backboard"]) {
                            homeDisplayEnergy += energy;
                        }
                    }
                }
            }
            sqlite3_finalize(stmt);
        } else {
            queryFailed = YES;
        }
        if (total > 0) break;
    }

    result[@"display"] = @(displayEnergy / 1000.0);
    result[@"appDisplay"] = @(appDisplayEnergy / 1000.0);
    result[@"homeDisplay"] = @(homeDisplayEnergy / 1000.0);
    result[@"displayKnown"] = @(displayEnergy > 0);

    result[@"rows"] = @(rows);
    result[@"nodes"] = nodes;
    result[@"table"] = gPLEnergyTable ?: @"";
    result[@"epoch"] = epoch ?: @"";
    result[@"tableRows"] = @(tableRows);
    if (queryFailed) {
        result[@"error"] = @"PowerLog 查询失败";
    } else if (total > 0 && sums.count > 0) {
        NSMutableDictionary *shares = [NSMutableDictionary dictionary];
        NSMutableDictionary *mah = [NSMutableDictionary dictionary];
        for (NSString *bid in sums) {
            double energy = [sums[bid] doubleValue];
            shares[bid] = @(energy / total);
            // 这里只是中间值（量纲不保证），真正的 mAh 由 buildAppRows 用
            // 「占比 × 本轮实际放电量」算出来，单位换算问题在那里被完全抵消。
            mah[bid] = @(energy / 1000.0);
        }
        result[@"shares"] = shares;
        result[@"mah"] = mah;
        result[@"totalMah"] = @(total / 1000.0);
    } else if (total > 0) {
        result[@"error"] = @"能量行存在，但没有应用节点";
    } else if (tableRows == 0) {
        result[@"error"] = @"能量表为空（系统未写入）";
    } else {
        result[@"error"] = @"能量表有记录但无法解析";
    }

    sqlite3_close(db);
    return result;
}

#pragma mark - 顶部信息卡

// 参考图 2：插件图标置顶居中，下面依次是插件名称、小字版本号与作者。
@interface BCHeroCard : UIView
@property(nonatomic,strong) UIImageView *icon;
@property(nonatomic,strong) UILabel *name;
@property(nonatomic,strong) UILabel *meta;
@end

@implementation BCHeroCard

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.layer.cornerRadius = 10;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _icon = [UIImageView new];
    _icon.layer.cornerRadius = 14;
    _icon.layer.cornerCurve = kCACornerCurveContinuous;
    _icon.clipsToBounds = YES;
    _icon.contentMode = UIViewContentModeScaleAspectFill;
    [self addSubview:_icon];

    _name = [UILabel new];
    _name.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    _name.textAlignment = NSTextAlignmentCenter;
    _name.text = @"电池周期";
    [self addSubview:_name];

    _meta = [UILabel new];
    _meta.font = [UIFont systemFontOfSize:12];
    _meta.textColor = [UIColor secondaryLabelColor];
    _meta.textAlignment = NSTextAlignmentCenter;
    _meta.text = @"版本 2.1 · 作者 Ntonia";
    [self addSubview:_meta];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    self.icon.frame = CGRectMake((w - 60.0) / 2.0, 16, 60, 60);
    self.name.frame = CGRectMake(16, 88, w - 32, 22);
    self.meta.frame = CGRectMake(16, 114, w - 32, 16);
}

@end

// 顶部说明文字：正文 + 加粗署名。
@interface BCDescCard : UIView
@property(nonatomic,strong) UILabel *body;
@property(nonatomic,strong) UILabel *sign;
@end

@implementation BCDescCard

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.layer.cornerRadius = 10;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _body = [UILabel new];
    _body.numberOfLines = 0;
    _body.font = [UIFont systemFontOfSize:13];
    _body.textColor = [UIColor secondaryLabelColor];
    _body.lineBreakMode = NSLineBreakByWordWrapping;
    [self addSubview:_body];

    _sign = [UILabel new];
    _sign.numberOfLines = 1;
    _sign.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    _sign.textColor = [UIColor labelColor];
    [self addSubview:_sign];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat textW = w - 32;
    CGSize bodySize = [self.body sizeThatFits:CGSizeMake(textW, CGFLOAT_MAX)];
    self.body.frame = CGRectMake(16, 14, textW, bodySize.height);
    self.sign.frame = CGRectMake(16, 14 + bodySize.height + 8, textW, 18);
}

@end

#pragma mark - 顶部短进度条

// 亮屏 / 息屏占比的短横条：两端用太阳 / 月亮小图标代替文字，条本身缩短。
@interface BCRingsView : UIView
@property(nonatomic,strong) UIImageView *leftIcon;
@property(nonatomic,strong) UIImageView *rightIcon;
@property(nonatomic,strong) UIView *barTrack;
@property(nonatomic,strong) UIView *barOn;
@property(nonatomic,strong) UIView *barOff;
- (void)updateOnFraction:(double)onFrac;
@end

@implementation BCRingsView {
    double _fraction;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];

    _leftIcon = [UIImageView new];
    _leftIcon.contentMode = UIViewContentModeScaleAspectFit;
    _leftIcon.tintColor = BCSunYellow();
    _leftIcon.image = [UIImage systemImageNamed:@"sun.max.fill"];
    [self addSubview:_leftIcon];

    _rightIcon = [UIImageView new];
    _rightIcon.contentMode = UIViewContentModeScaleAspectFit;
    _rightIcon.tintColor = BCNightBlue();
    _rightIcon.image = [UIImage systemImageNamed:@"moon.fill"];
    [self addSubview:_rightIcon];

    _barTrack = [UIView new];
    _barTrack.backgroundColor = [UIColor tertiarySystemFillColor];
    _barTrack.layer.cornerRadius = 5;
    _barTrack.layer.cornerCurve = kCACornerCurveContinuous;
    _barTrack.clipsToBounds = YES;
    [self addSubview:_barTrack];

    _barOn = [UIView new];
    _barOn.backgroundColor = BCSunYellow();
    [_barTrack addSubview:_barOn];

    _barOff = [UIView new];
    _barOff.backgroundColor = BCNightBlue();
    [_barTrack addSubview:_barOff];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat icon = 20.0;
    CGFloat gap = 8.0;
    CGFloat barH = 10.0;
    self.leftIcon.frame = CGRectMake(0, (h - icon) / 2.0, icon, icon);
    self.rightIcon.frame = CGRectMake(w - icon, (h - icon) / 2.0, icon, icon);
    CGFloat barX = icon + gap;
    CGFloat barW = MAX(0, w - (icon + gap) * 2.0);
    self.barTrack.frame = CGRectMake(barX, (h - barH) / 2.0, barW, barH);
    [self bcRefreshBar];
}

- (void)bcRefreshBar {
    CGFloat w = self.barTrack.bounds.size.width;
    if (w <= 0) return;
    double f = MAX(0.0, MIN(1.0, _fraction));
    CGFloat onW = w * f;
    CGFloat h = self.barTrack.bounds.size.height;
    self.barOn.frame = CGRectMake(0, 0, onW, h);
    self.barOff.frame = CGRectMake(onW, 0, w - onW, h);
}

- (void)updateOnFraction:(double)onFrac {
    _fraction = MAX(0.0, MIN(1.0, onFrac));
    [self bcRefreshBar];
}

@end

#pragma mark - 顶部统计卡（亮屏/息屏/合计 + 短进度条 + 状态行）

// 三行（亮屏 / 息屏 / 合计）与短进度条、状态信息并进同一张卡片。
static const CGFloat BCHeaderStatRowHeight = 46.0;
static const CGFloat BCHeaderRingHeight   = 28.0;
static const CGFloat BCHeaderRowHeight    = 29.0;

@interface BCHeaderView : UIView
@property(nonatomic,strong) BCRingsView *rings;
@property(nonatomic,strong) UIView *separator;
@property(nonatomic,strong) NSMutableArray<UILabel *> *titles;
@property(nonatomic,strong) NSMutableArray<UILabel *> *values;
@property(nonatomic,strong) NSMutableArray<UIView *> *statBoxes;
@property(nonatomic,strong) NSMutableArray<UILabel *> *statNames;
@property(nonatomic,strong) NSMutableArray<UILabel *> *statVals;
- (void)updateRows:(NSArray<NSDictionary *> *)rows;
- (void)updateStats:(NSArray<NSDictionary *> *)stats;
@end

@implementation BCHeaderView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.layer.cornerRadius = 10;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _statBoxes = [NSMutableArray array];
    _statNames = [NSMutableArray array];
    _statVals  = [NSMutableArray array];
    for (NSInteger i = 0; i < 3; i++) {
        UIView *box = [UIView new];
        box.layer.cornerRadius = 7;
        box.layer.cornerCurve = kCACornerCurveContinuous;
        UIImageView *iv = [UIImageView new];
        iv.tag = 7701;
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.tintColor = [UIColor whiteColor];
        [box addSubview:iv];
        [self addSubview:box];
        [_statBoxes addObject:box];

        UILabel *n = [UILabel new];
        n.font = [UIFont systemFontOfSize:15];
        n.textColor = [UIColor labelColor];
        [self addSubview:n];
        [_statNames addObject:n];

        UILabel *v = [UILabel new];
        v.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
        v.textAlignment = NSTextAlignmentRight;
        v.adjustsFontSizeToFitWidth = YES;
        v.minimumScaleFactor = 0.75;
        [self addSubview:v];
        [_statVals addObject:v];
    }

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

- (void)updateStats:(NSArray<NSDictionary *> *)stats {
    for (NSInteger i = 0; i < (NSInteger)self.statBoxes.count; i++) {
        UIView *box = self.statBoxes[i];
        UILabel *n = self.statNames[i];
        UILabel *v = self.statVals[i];
        if (i < (NSInteger)stats.count) {
            NSDictionary *s = stats[i];
            box.hidden = NO; n.hidden = NO; v.hidden = NO;
            box.backgroundColor = s[@"ic"] ?: [UIColor systemGrayColor];
            UIImageView *iv = [box viewWithTag:7701];
            iv.image = [UIImage systemImageNamed:s[@"icon"]];
            n.text = s[@"t"];
            v.text = s[@"v"];
            v.textColor = s[@"c"] ?: [UIColor labelColor];
        } else {
            box.hidden = YES; n.hidden = YES; v.hidden = YES;
        }
    }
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
    CGFloat y = 8;

    // 三行统计
    for (NSInteger i = 0; i < (NSInteger)self.statBoxes.count; i++) {
        UIView *box = self.statBoxes[i];
        UILabel *n = self.statNames[i];
        UILabel *v = self.statVals[i];
        if (box.hidden) continue;
        box.frame = CGRectMake(16, y + 9, 28, 28);
        UIImageView *iv = [box viewWithTag:7701];
        iv.frame = CGRectInset(box.bounds, 6, 6);
        CGSize vs = [v sizeThatFits:CGSizeMake(w * 0.5, BCHeaderStatRowHeight)];
        CGFloat vw = MIN(vs.width, w * 0.5);
        n.frame = CGRectMake(56, y, w - 32 - 56 - vw - 8, BCHeaderStatRowHeight);
        v.frame = CGRectMake(w - 32 - vw, y, vw, BCHeaderStatRowHeight);
        y += BCHeaderStatRowHeight;
    }

    // 短进度条
    self.rings.frame = CGRectMake(16, y, w - 32, BCHeaderRingHeight);
    y += BCHeaderRingHeight + 2;

    self.separator.frame = CGRectMake(16, y, w - 32, 0.5);
    y += 6.5;

    // 状态行
    CGFloat nameW = MIN(120.0, w * 0.42);
    for (NSInteger i = 0; i < (NSInteger)self.titles.count; i++) {
        UILabel *t = self.titles[i];
        UILabel *v = self.values[i];
        if (t.hidden) continue;
        t.frame = CGRectMake(16, y, nameW, BCHeaderRowHeight);
        v.frame = CGRectMake(16 + nameW + 8, y, w - 32 - nameW - 8, BCHeaderRowHeight);
        y += BCHeaderRowHeight;
    }
}

@end

#pragma mark - 顶部整体（信息卡 + 说明 + 统计卡）

// tableHeaderView 的内容：置顶图标卡 + 说明文字 + 本轮统计卡，竖着排。
@interface BCTopHeaderView : UIView
@property(nonatomic,strong) BCHeroCard *hero;
@property(nonatomic,strong) BCDescCard *desc;
@property(nonatomic,strong) BCHeaderView *stat;
@property(nonatomic) CGFloat insetX;
- (void)setIconImage:(UIImage *)img;
- (CGFloat)contentHeight;
@end

@implementation BCTopHeaderView {
    CGFloat _heroH;
    CGFloat _descH;
    CGFloat _statH;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];

    _heroH = 144.0;
    _statH = 8 + 3 * BCHeaderStatRowHeight + BCHeaderRingHeight + 2 + 0.5 + 6 + 6 * BCHeaderRowHeight + 8;
    _descH = 90.0;

    _hero = [[BCHeroCard alloc] initWithFrame:CGRectZero];
    [self addSubview:_hero];

    _desc = [[BCDescCard alloc] initWithFrame:CGRectZero];
    _desc.body.text = @"此插件主要的作用是停止充电后记录亮屏与息屏的时间，便于查看续航是否有问题，可查的 app 的耗电量是否正常。";
    _desc.sign.text = @"Ntonia —— 如其无用，卸之可也";
    [self addSubview:_desc];

    _stat = [[BCHeaderView alloc] initWithFrame:CGRectZero];
    [self addSubview:_stat];

    return self;
}

- (void)setIconImage:(UIImage *)img {
    if (img) {
        self.hero.icon.image = img;
        self.hero.icon.backgroundColor = [UIColor clearColor];
    }
}

- (CGFloat)contentHeight {
    CGFloat w = self.bounds.size.width;
    if (w <= 0) w = [UIScreen mainScreen].bounds.size.width;
    CGFloat cw = w - self.insetX * 2;
    if (cw <= 0) cw = w - 32;
    CGSize bodySize = [self.desc.body sizeThatFits:CGSizeMake(cw - 32, CGFLOAT_MAX)];
    _descH = 14 + bodySize.height + 8 + 18 + 14;
    return _heroH + 12 + _descH + 12 + _statH;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat x = self.insetX;
    CGFloat cw = w - x * 2;
    CGSize bodySize = [self.desc.body sizeThatFits:CGSizeMake(cw - 32, CGFLOAT_MAX)];
    _descH = 14 + bodySize.height + 8 + 18 + 14;

    self.hero.frame = CGRectMake(x, 0, cw, _heroH);
    self.desc.frame = CGRectMake(x, _heroH + 12, cw, _descH);
    self.stat.frame = CGRectMake(x, _heroH + 12 + _descH + 12, cw, _statH);
}

@end

#pragma mark - 说明页

// 统计规则和诊断口径单独成页，主页面只留数字，不再被大段说明撑长。
// 0.4.6：原来把所有段落塞进一个 UILabel，多行文本在滚动视图里算不出高度，
// 每段只显示一行就被截断成「…」。现在一段一个 label，竖着堆，逐段换行。
static NSArray<NSDictionary *> *BCInfoBlocks(void) {
    return @[
        @{@"h": @"统计规则", @"b": @[
            @"① 电量充满 100% 后拔掉充电器，本轮开始计时（第一次使用需要先充满一次）。",
            @"② 亮屏、息屏按实测的屏幕状态分别累加，两者之和就是本轮合计。",
            @"③ 一旦接上充电器，本轮立即冻结并记录结束时间，数值保留；下次拔线从 0 开始新的一轮。",
            @"④ 屏幕状态每 5 秒实测一次，本页每秒刷新，并把最近几秒补上，所以秒数连续跳动。",
            @"⑤ 应用时长按进程存活累计，每秒刷新；只要进程还在跑就算，不看前台后台 —— 锁屏听歌、后台下载、分屏双开都照常累计。这段时长独立于亮屏与息屏，不从屏幕时间里扣。",
            @"⑥ 耗电按「拔线时电量 − 当前电量」的百分比差乘电池容量换算，不做估算。",
            @"⑦ 注销、重启不会重置本轮，只有接上充电器才会结束本轮。插件停机超过 2 分钟的空档不补记，避免把停机时间算进结果。"
        ]},
        @{@"h": @"充电记录", @"b": @[
            @"插上充电器后自动开始记录，每 3 秒采一个点（电量、温度、功率），拔线后保存，最多保留 100 条。",
            @"曲线里橙色实线是电量，红色虚线是电池温度，两者各用各的比例尺；红点标的是这次充电的最高温。",
            @"「充入」优先用电池原始容量差计算（最准）；读不到容量时按电流积分或百分比差兜底。",
            @"「平均」= 充电量 ÷ 用时。手机在充电时会边充边耗，实际进入电池的能量会比充电器输出略低，属正常。",
            @"充到 100% 后停表，之后插着的涓流时间不计入；只统计「插电 → 拔电」的完整过程，中途重启也不会丢（每 6 秒落一次盘）。"
        ]},
        @{@"h": @"应用耗电怎么来的", @"b": @[
            @"每个应用的耗电百分比，和苹果「设置-电池」里看到的是同一份数据，都来自系统自带的耗电数据库。",
            @"这份数据把屏幕、CPU、网络等耗电都记到「当时正在用的那个应用」头上。所以微信刷得久，屏幕那部分耗电也算微信的，和苹果显示的口径一致，不是只算 CPU。",
            @"本插件只多算一步：把百分比换成 mAh，用「该应用百分比 × 本轮实际放电量」。实际放电量是拔线后掉的电量 × 电池容量，实测得来。",
            @"刚拔线不到一小时，系统还没写新数据，会先用最近 24 小时的比例；实在读不到才退回按 CPU 时间估算。",
            @"点任意应用行，可在「使用时间」与「耗电 % / mAh」之间切换。"
        ]},
        @{@"h": @"应用列表怎么操作", @"b": @[
            @"列表第一行可在「按时间 / 按耗电」之间切换：按时间看本轮跑了多久，按耗电看本轮用了多少电。",
            @"点按任意应用行，可在「使用时间」与「耗电 % / mAh」之间切换显示。",
            @"点「其他进程」进入进程排行（本轮所有进程，含应用）；这一行的耗电就是本轮全部放电量。"
        ]},
        @{@"h": @"进程页看什么", @"b": @[
            @"「其他进程」点进去是本轮所有进程的排行（含应用），可切「按时长 / 按耗电」。",
            @"耗电优先用系统记录（标「实测」）；读不到该进程能耗的，才按 CPU 时间占比估算（标「估算」），只作参考。",
            @"屏幕是整块屏幕的开销，本来不属于哪个进程。插件会按「你亮屏使用每个应用的时间」把屏幕那部分电摊回去：连着刷两小时抖音，这两小时的屏幕电就记在抖音头上，行尾标「含屏」。已经由系统归过的那部分不重复算。",
            @"剩下摊不出去的（桌面、锁屏、息屏待机、射频、内核）放在顶部「屏幕 / 射频 / 系统（未归类）」。顶部「合计」= 各进程 + 未归类，正好等于本轮放电量。",
            @"以 root 运行的系统守护进程读不到 CPU，只显示运行时长，耗电列显示「—」。"
        ]},
        @{@"h": @"诊断说明", @"b": @[
            @"这一组用于反馈问题。CPU 采集显示 rusage4 / taskinfo，说明应用 CPU 可读；后面的三个数字依次是成功 / 失败 / 受限次数，这份数据只用于耗电兜底折算。",
            @"电池容量 / 剩余：容量由设置包从 IOKit 读取，百分比是本轮最后一次采样值。",
            @"PowerLog：显示「已连接」说明读到了苹果自带的耗电数据库，应用耗电百分比就是从这里来的；后面的数字是读到的能量记录条数。",
            @"屏幕分摊：显示「已接入」说明读到了系统记录的屏幕能耗，会按你亮屏使用各应用的时间摊回去；显示「未找到屏幕节点」说明这台机器的库结构对不上，屏幕电继续留在「未归类」，不会乱摊。",
            @"本轮放电：拔线时电量减当前电量，再乘电池容量，就是本轮实际用掉的 mAh。",
            @"本轮第 N 次启动：注销或重启 SpringBoard 后计数加一；「本轮开始」不变，就说明数据没有被重新计算。"
        ]}
    ];
}

@interface BCInfoController : UIViewController
@property(nonatomic,strong) NSMutableArray<UILabel *> *bcBodyLabels;
@end

@implementation BCInfoController

- (UILabel *)bcLabelWithText:(NSString *)text
                        font:(UIFont *)font
                       color:(UIColor *)color
                     spacing:(CGFloat)spacing {
    UILabel *label = [UILabel new];
    label.numberOfLines = 0;
    label.font = font;
    label.textColor = color;
    label.lineBreakMode = NSLineBreakByWordWrapping;
    if (spacing > 0) {
        NSMutableParagraphStyle *para = [NSMutableParagraphStyle new];
        para.lineSpacing = spacing;
        para.lineBreakMode = NSLineBreakByWordWrapping;
        label.attributedText = [[NSAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: color,
            NSParagraphStyleAttributeName: para
        }];
    } else {
        label.text = text;
    }
    // 竖排时不允许被压缩，否则又会被挤成一行。
    [label setContentCompressionResistancePriority:UILayoutPriorityRequired
                                           forAxis:UILayoutConstraintAxisVertical];
    [label setContentHuggingPriority:UILayoutPriorityRequired
                             forAxis:UILayoutConstraintAxisVertical];
    return label;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"说明";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.bcBodyLabels = [NSMutableArray array];

    UIScrollView *scroll = [UIScrollView new];
    scroll.alwaysBounceVertical = YES;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 7.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];

    BOOL firstBlock = YES;
    for (NSDictionary *block in BCInfoBlocks()) {
        UILabel *head = [self bcLabelWithText:block[@"h"]
                                        font:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]
                                       color:[UIColor labelColor]
                                     spacing:2.0];
        if (!firstBlock) [stack setCustomSpacing:18.0 afterView:stack.arrangedSubviews.lastObject];
        [stack addArrangedSubview:head];
        [stack setCustomSpacing:6.0 afterView:head];
        firstBlock = NO;

        for (NSString *line in block[@"b"]) {
            UILabel *body = [self bcLabelWithText:line
                                           font:[UIFont systemFontOfSize:14]
                                          color:[UIColor secondaryLabelColor]
                                        spacing:3.0];
            [self.bcBodyLabels addObject:body];
            [stack addArrangedSubview:body];
        }
    }

    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [stack.topAnchor constraintEqualToAnchor:scroll.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:-20],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:-28]
    ]];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // 给每个段落一个明确的换行宽度，滚动的长文本才能算出正确高度。
    CGFloat width = CGRectGetWidth(self.view.bounds) - 40.0;
    if (width <= 0) return;
    for (UILabel *label in self.bcBodyLabels) {
        if (fabs(label.preferredMaxLayoutWidth - width) > 0.5) {
            label.preferredMaxLayoutWidth = width;
            [label invalidateIntrinsicContentSize];
        }
    }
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
@property(nonatomic,strong) UILabel *onLabel;      // ☀️ 亮屏时长
@property(nonatomic,strong) UILabel *offLabel;     // 🌙 暗屏时长
@property(nonatomic,strong) UIView *barTrack;      // 亮屏轨道
@property(nonatomic,strong) UIView *barFill;       // 亮屏填充（阳光黄）
@property(nonatomic,strong) UIView *barTrackOff;   // 暗屏轨道
@property(nonatomic,strong) UIView *barFillOff;    // 暗屏填充（夜蓝）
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

    _onLabel = [UILabel new];
    _onLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
    _onLabel.textAlignment = NSTextAlignmentRight;
    _onLabel.userInteractionEnabled = NO;
    [self.contentView addSubview:_onLabel];

    _offLabel = [UILabel new];
    _offLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
    _offLabel.textAlignment = NSTextAlignmentRight;
    _offLabel.userInteractionEnabled = NO;
    [self.contentView addSubview:_offLabel];

    _barTrack = [UIView new];
    _barTrack.layer.cornerRadius = 2;
    _barTrack.backgroundColor = [UIColor tertiarySystemFillColor];
    _barTrack.userInteractionEnabled = NO;
    [self.contentView addSubview:_barTrack];

    _barFill = [UIView new];
    _barFill.layer.cornerRadius = 2;
    _barFill.userInteractionEnabled = NO;
    [self.contentView addSubview:_barFill];

    _barTrackOff = [UIView new];
    _barTrackOff.layer.cornerRadius = 2;
    _barTrackOff.backgroundColor = [UIColor tertiarySystemFillColor];
    _barTrackOff.userInteractionEnabled = NO;
    [self.contentView addSubview:_barTrackOff];

    _barFillOff = [UIView new];
    _barFillOff.layer.cornerRadius = 2;
    _barFillOff.userInteractionEnabled = NO;
    [self.contentView addSubview:_barFillOff];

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
    double onSec = [row[@"onSec"] isKindOfClass:NSNumber.class] ? [row[@"onSec"] doubleValue] : 0;
    double offSec = [row[@"offSec"] isKindOfClass:NSNumber.class] ? [row[@"offSec"] doubleValue] : 0;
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

    double fracOn = 0, fracOff = 0;
    BOOL dual = NO;   // 时间模式 = 亮屏 / 暗屏双条并列
    if (row) {
        if (powerMode) {
            // 耗电模式：保持橙色占比条（这是耗电占比，不是「亮 / 暗」时长）
            fracOn = (pct >= 0) ? MIN(1.0, MAX(0.0, pct)) : 0;
            fracOff = 0;
        } else if (isOther) {
            fracOn = 0; fracOff = 0;   // 时间不显示，进度条也不画
        } else {
            dual = YES;
            if (maxSeconds > 0) {
                fracOn = MIN(1.0, onSec / maxSeconds);
                fracOff = MIN(1.0, offSec / maxSeconds);
            }
        }
    }

    // 方案 C：亮屏 / 暗屏各一条满宽条，左侧标签标注时长。
    self.onLabel.hidden = !dual;
    self.offLabel.hidden = !dual;
    if (dual) {
        self.onLabel.text = [NSString stringWithFormat:@"☀️ %@", BCClock(onSec)];
        self.offLabel.text = [NSString stringWithFormat:@"🌙 %@", BCClock(offSec)];
        self.onLabel.textColor = BCSunYellow();
        self.offLabel.textColor = BCNightBlue();
    }

    self.barFill.backgroundColor = isOther ? [UIColor systemGray3Color]
                                  : (powerMode ? BCOrange() : BCSunYellow());
    self.barFillOff.backgroundColor = BCNightBlue();
    self.barFill.hidden = (fracOn <= 0.001);
    self.barFillOff.hidden = (fracOff <= 0.001) || !dual;
    self.barFill.tag = (NSInteger)lround(MIN(1.0, MAX(0.0, fracOn)) * 10000.0);
    self.barFillOff.tag = (NSInteger)lround(MIN(1.0, MAX(0.0, fracOff)) * 10000.0);
    self.barTrack.hidden = (row == nil) || (!powerMode && !dual);
    self.barTrackOff.hidden = !dual;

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

    BOOL dual = !self.barTrackOff.hidden;
    if (dual) {
        // 方案 C：第一行「图标 + 名字 + 总时长」，下面两行「☀️ 亮屏」「🌙 暗屏」各一条满宽条。
        self.appIcon.frame = CGRectMake(32, 9, 30, 30);
        self.appName.frame = CGRectMake(74, 12,
                                        MAX(40, self.appValue.frame.origin.x - 74 - 8), 18);
        self.appValue.frame = CGRectMake(valueRight - vw, 12, vw, 18);

        CGFloat trackX = 74 + 82;   // 时长标签占 74~150，右侧留 6pt 到轨道
        CGFloat barWidth = MAX(0, right - trackX);
        CGFloat fracOn = (CGFloat)self.barFill.tag / 10000.0;
        CGFloat fracOff = (CGFloat)self.barFillOff.tag / 10000.0;
        CGFloat onW = (fracOn > 0) ? MAX(3, barWidth * fracOn) : 0;
        CGFloat offW = (fracOff > 0) ? MAX(3, barWidth * fracOff) : 0;

        self.onLabel.frame = CGRectMake(74, 44, 76, 13);
        self.offLabel.frame = CGRectMake(74, 62, 76, 13);
        self.barTrack.frame = CGRectMake(trackX, 48, barWidth, 4);
        self.barFill.frame = CGRectMake(trackX, 48, onW, 4);
        self.barTrackOff.frame = CGRectMake(trackX, 66, barWidth, 4);
        self.barFillOff.frame = CGRectMake(trackX, 66, offW, 4);
    } else {
        // 单条（耗电占比），「其他进程」无条时 barTrack 已 hidden，这里统一兜底。
        self.appIcon.frame = CGRectMake(32, (H - 30) / 2.0 - 3, 30, 30);
        self.appName.frame = CGRectMake(74, (H - 18) / 2.0 - 3,
                                        MAX(40, self.appValue.frame.origin.x - 74 - 8), 18);
        self.appValue.frame = CGRectMake(valueRight - vw, (H - 18) / 2.0 - 3, vw, 18);

        CGFloat barWidth = MAX(0, right - 74);
        self.barTrack.frame = CGRectMake(74, H - 12, barWidth, 3);
        CGFloat fracOn = (CGFloat)self.barFill.tag / 10000.0;
        CGFloat onW = (fracOn > 0) ? MAX(4, barWidth * fracOn) : 0;
        self.barFill.frame = CGRectMake(74, H - 12, onW, 3);
    }
}

@end

#pragma mark - 充电记录：数据与格式化

static NSString * const BCChargeStorePath = @"/var/mobile/Library/Preferences/BatteryCycleTime/charging.plist";

static NSDictionary *BCChargeStore(void) {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:BCChargeStorePath];
    return [d isKindOfClass:NSDictionary.class] ? d : @{};
}
static NSArray<NSDictionary *> *BCChargeHistoryOf(NSDictionary *store) {
    NSArray *h = store[@"history"];
    return [h isKindOfClass:NSArray.class] ? h : @[];
}
static NSDictionary *BCChargeLiveOf(NSDictionary *store) {
    NSDictionary *l = store[@"live"];
    return [l isKindOfClass:NSDictionary.class] ? l : nil;
}

static NSDateFormatter *BCChargeDateFormatter(void) {
    static NSDateFormatter *f = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        f.dateFormat = @"M月d日 HH:mm";
    });
    return f;
}
static NSDateFormatter *BCChargeClockFormatter(void) {
    static NSDateFormatter *f = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        f.dateFormat = @"HH:mm";
    });
    return f;
}
// 短时充电（不到 3 分钟）用带秒的格式，不然三个刻度会打出两个一样的 HH:mm
static NSDateFormatter *BCChargeClockSecondsFormatter(void) {
    static NSDateFormatter *f = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        f.dateFormat = @"HH:mm:ss";
    });
    return f;
}

static NSString *BCChargeGrouped(double value) {
    static NSNumberFormatter *f = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSNumberFormatter new];
        f.numberStyle = NSNumberFormatterDecimalStyle;
        f.maximumFractionDigits = 0;
        f.minimumFractionDigits = 0;
        f.usesGroupingSeparator = YES;
    });
    return [f stringFromNumber:@(MAX(0.0, value))] ?: @"0";
}

static NSString *BCChargeDuration(double seconds) {
    NSInteger s = MAX(0, (NSInteger)lround(seconds));
    if (s < 60) return [NSString stringWithFormat:@"%lds", (long)s];
    NSInteger m = s / 60, h = m / 60;
    if (h > 0) return [NSString stringWithFormat:@"%ldh%02ldm", (long)h, (long)(m % 60)];
    return [NSString stringWithFormat:@"%ldm", (long)m];
}

// 电池温度的合理区间。超出这个范围说明单位没对上或者读串了（曾经出现过 118.8°C），
// 一律按无效处理：不画线、不参与最高温、显示 —。
static BOOL BCChargeTempOK(double t) { return (t > -10.0 && t < 65.0); }

// 记录里的「机身最高温」。旧记录没有 maxHotC 这个键，直接 doubleValue 会得到 0，
// 而 0°C 正好落在有效区间里，会显示成 0.0°C——所以必须按键存在与否判断。
static double BCMaxHot(NSDictionary *rec) {
    NSNumber *n = [rec[@"maxHotC"] isKindOfClass:[NSNumber class]] ? rec[@"maxHotC"] : nil;
    if (n && BCChargeTempOK(n.doubleValue)) return n.doubleValue;
    return [rec[@"maxTemp"] doubleValue];
}

// 曲线上的温度点：优先用「全机最热」（hot），旧记录没有这个字段就退回电池温度。
static double BCPointTemp(NSDictionary *pt) {
    double h = [pt[@"hot"] doubleValue];
    if (BCChargeTempOK(h)) return h;
    return [pt[@"temp"] doubleValue];
}

// 把 HID 的原始传感器名缩成能放进一行的小标签。名字因机型而异，认不出来就截断原名。
static NSString *BCChargeShortSensorName(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]] || raw.length == 0) return @"";
    NSString *s = raw.lowercaseString;
    if ([s containsString:@"tdie"] || [s containsString:@"tcal"] || [s containsString:@"soc"] ||
        [s containsString:@"cpu"] || [s containsString:@"gpu"] || [s containsString:@"ane"] ||
        [s containsString:@"pmu"]) return @"SoC";
    if ([s containsString:@"charger"] || [s containsString:@"chg"] || [s containsString:@"tcpm"] ||
        [s containsString:@"usb"] || [s containsString:@"vbus"]) return @"充电 IC";
    if ([s containsString:@"gauge"] || [s containsString:@"batt"] || [s containsString:@"cell"]) return @"电池";
    if ([s containsString:@"nand"] || [s containsString:@"ssd"] || [s containsString:@"flash"]) return @"闪存";
    if ([s containsString:@"wlc"] || [s containsString:@"coil"] || [s containsString:@"magsafe"]) return @"无线线圈";
    if ([s containsString:@"cam"]) return @"相机";
    if ([s containsString:@"modem"] || [s containsString:@"baseband"] || [s containsString:@"wifi"] ||
        [s containsString:@"antenna"] || [s containsString:@"cellular"]) return @"基带";
    if ([s containsString:@"display"] || [s containsString:@"lcd"] || [s containsString:@"oled"]) return @"屏幕";
    return raw.length > 14 ? [[raw substringToIndex:14] stringByAppendingString:@"…"] : raw;
}
static NSString *BCChargeTempText(double t) {
    return BCChargeTempOK(t) ? [NSString stringWithFormat:@"%.1f°C", t] : @"—";
}

// 一条记录实际用了多久：有 seconds 用 seconds，没有就用起止时间算。
static double BCChargeSeconds(NSDictionary *rec, BOOL live) {
    NSDate *start = [rec[@"start"] isKindOfClass:NSDate.class] ? rec[@"start"] : nil;
    if (live) return start ? MAX(0, [NSDate.date timeIntervalSinceDate:start]) : 0;
    double sec = [rec[@"seconds"] doubleValue];
    if (sec > 0) return sec;
    NSDate *end = [rec[@"end"] isKindOfClass:NSDate.class] ? rec[@"end"] : nil;
    if (start && end) return MAX(0, [end timeIntervalSinceDate:start]);
    return 0;
}

static NSAttributedString *BCMetricText(NSString *value, NSString *unit) {
    NSMutableAttributedString *s = [[NSMutableAttributedString alloc]
        initWithString:value ?: @"—"
            attributes:@{NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:17 weight:UIFontWeightSemibold],
                         NSForegroundColorAttributeName: [UIColor labelColor]}];
    if (unit.length) {
        [s appendAttributedString:[[NSAttributedString alloc]
            initWithString:[@" " stringByAppendingString:unit]
                attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:10 weight:UIFontWeightRegular],
                             NSForegroundColorAttributeName: [UIColor secondaryLabelColor]}]];
    }
    return s;
}

#pragma mark - 充电曲线

// 电量实线 + 温度虚线，温度和电量各用各的比例尺（温度压在下半区，
// 不然两条线会互相穿来穿去）。点按时间均匀排布，3 秒一个原始点。
@interface BCChargeChartView : UIView
@property(nonatomic,strong) NSArray<NSDictionary *> *points;
@property(nonatomic,strong) NSDate *startDate;
@property(nonatomic) double duration;
@end

@implementation BCChargeChartView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.contentMode = UIViewContentModeRedraw;
    }
    return self;
}

- (void)setPoints:(NSArray<NSDictionary *> *)points {
    _points = points;
    [self setNeedsDisplay];
}
- (void)setStartDate:(NSDate *)startDate {
    _startDate = startDate;
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGFloat W = CGRectGetWidth(rect), H = CGRectGetHeight(rect);
    if (W < 40 || H < 50) return;

    CGFloat top = 8, bottom = H - 18;
    CGFloat plotH = MAX(10, bottom - top);
    NSArray *pts = self.points;

    if (pts.count < 2) {
        UIBezierPath *dash = [UIBezierPath bezierPath];
        [dash moveToPoint:CGPointMake(0, top + plotH * 0.65)];
        [dash addLineToPoint:CGPointMake(W, top + plotH * 0.65)];
        dash.lineWidth = 1.2;
        CGFloat pattern[2] = {3, 3};
        [dash setLineDash:pattern count:2 phase:0];
        [[UIColor tertiaryLabelColor] setStroke];
        [dash stroke];
        return;
    }

    double minP = 1000, maxP = -1000, minT = 1000, maxT = -1000;
    double tEnd = 0;
    for (NSDictionary *pt in pts) {
        double p = [pt[@"p"] doubleValue];
        if (p >= 0 && p <= 105) {
            minP = MIN(minP, p); maxP = MAX(maxP, p);
        }
        double t = BCPointTemp(pt);
        if (BCChargeTempOK(t)) {
            minT = MIN(minT, t); maxT = MAX(maxT, t);
        }
        tEnd = MAX(tEnd, [pt[@"t"] doubleValue]);
    }
    if (maxP < 0) { minP = 0; maxP = 100; }
    if (tEnd <= 0) tEnd = MAX(1, (double)(pts.count - 1));

    // 电量比例尺：上下各留一点，至少覆盖 8 个百分点，小段充电不会被拉成锯齿
    double pSpan = MAX(0.0, maxP - minP);
    double pPad = MAX(1.6, pSpan * 0.16);
    double pLo = MAX(0, minP - pPad), pHi = MIN(100, maxP + pPad);
    if (pHi - pLo < 8) {
        double mid = (pHi + pLo) / 2.0;
        pLo = MAX(0, mid - 4); pHi = MIN(100, mid + 4);
        if (pHi - pLo < 8) { pLo = 0; pHi = 8; }
    }
    if (pHi <= pLo) pHi = pLo + 1;

    BOOL hasTemp = (maxT > -100);
    double tLo = 0, tHi = 1;
    if (hasTemp) {
        double span = MAX(0.8, maxT - minT);
        tLo = minT - span * 0.18;
        tHi = maxT + span * 0.18;
        if (tHi - tLo < 2.0) { double mid = (tHi + tLo) / 2.0; tLo = mid - 1; tHi = mid + 1; }
    }

    // x：按时间比例
    #define BC_X(t) (CGFloat)((t) / tEnd * W)
    #define BC_Y_P(p) (CGFloat)(bottom - ((p) - pLo) / (pHi - pLo) * plotH)
    #define BC_Y_T(t) (CGFloat)(bottom - ((t) - tLo) / (tHi - tLo) * plotH * 0.58)

    // 电量：折线 + 渐变填充
    UIBezierPath *line = [UIBezierPath bezierPath];
    BOOL started = NO;
    for (NSDictionary *pt in pts) {
        double p = [pt[@"p"] doubleValue];
        if (p < 0) continue;
        CGPoint point = CGPointMake(BC_X([pt[@"t"] doubleValue]), BC_Y_P(p));
        if (!started) { [line moveToPoint:point]; started = YES; }
        else [line addLineToPoint:point];
    }

    if (started) {
        UIBezierPath *area = [line copy];
        [area addLineToPoint:CGPointMake(W, bottom)];
        [area addLineToPoint:CGPointMake(0, bottom)];
        [area closePath];

        CGContextSaveGState(ctx);
        [area addClip];
        UIColor *c0 = [BCOrange() colorWithAlphaComponent:0.30];
        UIColor *c1 = [BCOrange() colorWithAlphaComponent:0.0];
        CGGradientRef gradient = CGGradientCreateWithColors(NULL,
            (__bridge CFArrayRef)@[(id)c0.CGColor, (id)c1.CGColor], NULL);
        if (gradient) {
            CGContextDrawLinearGradient(ctx, gradient,
                                        CGPointMake(0, top), CGPointMake(0, bottom), 0);
            CGGradientRelease(gradient);
        }
        CGContextRestoreGState(ctx);

        line.lineWidth = 2.2;
        line.lineJoinStyle = kCGLineJoinRound;
        line.lineCapStyle = kCGLineCapRound;
        [BCOrange() setStroke];
        [line stroke];
    }

    // 温度：红色虚线，压在下半区
    if (hasTemp) {
        UIBezierPath *temp = [UIBezierPath bezierPath];
        BOOL tempOpen = NO;
        for (NSDictionary *pt in pts) {
            double t = BCPointTemp(pt);
            if (!BCChargeTempOK(t)) { tempOpen = NO; continue; }
            CGPoint point = CGPointMake(BC_X([pt[@"t"] doubleValue]), BC_Y_T(t));
            if (!tempOpen) { [temp moveToPoint:point]; tempOpen = YES; }
            else [temp addLineToPoint:point];
        }
        temp.lineWidth = 1.5;
        CGFloat pattern[2] = {3.0, 2.4};
        [temp setLineDash:pattern count:2 phase:0];
        [[UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:0.85] setStroke];
        [temp stroke];
    }

    // 峰值温度标注
    if (hasTemp) {
        double peakT = -1000, peakAt = 0;
        for (NSDictionary *pt in pts) {
            double t = BCPointTemp(pt);
            if (BCChargeTempOK(t) && t > peakT) { peakT = t; peakAt = [pt[@"t"] doubleValue]; }
        }
        if (peakT > -100) {
            CGPoint cp = CGPointMake(BC_X(peakAt), BC_Y_T(peakT));
            UIBezierPath *dot = [UIBezierPath bezierPathWithArcCenter:cp radius:3.2
                                                              startAngle:0 endAngle:M_PI * 2
                                                            clockwise:YES];
            [[UIColor systemBackgroundColor] setFill];
            [dot fill];
            [[UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:1.0] setStroke];
            dot.lineWidth = 1.7;
            [dot stroke];

            NSString *text = [NSString stringWithFormat:@"%.1f°C", peakT];
            NSDictionary *attrs = @{NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightMedium],
                                    NSForegroundColorAttributeName: [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:1.0]};
            CGSize size = [text sizeWithAttributes:attrs];
            CGFloat tx = cp.x + 6;
            if (tx + size.width > W) tx = cp.x - 6 - size.width;
            CGFloat ty = cp.y - size.height - 3;
            if (ty < 0) ty = cp.y + 4;
            [text drawAtPoint:CGPointMake(MAX(0, tx), ty) withAttributes:attrs];
        }
    }

    // 时间轴
    if (self.startDate) {
        NSDictionary *attrs = @{NSFontAttributeName: [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightRegular],
                                NSForegroundColorAttributeName: [UIColor tertiaryLabelColor]};
        NSString *left = [BCChargeClockFormatter() stringFromDate:self.startDate];
        NSString *mid = [BCChargeClockFormatter() stringFromDate:
                         [self.startDate dateByAddingTimeInterval:tEnd / 2.0]];
        NSString *right = [BCChargeClockFormatter() stringFromDate:
                           [self.startDate dateByAddingTimeInterval:tEnd]];
        // 总时长不到 3 分钟：刻度只到分钟，左右会显示成同一时刻，改用带秒的格式
        if (tEnd < 180) {
            NSDateFormatter *sf = BCChargeClockSecondsFormatter();
            left = [sf stringFromDate:self.startDate];
            mid = [sf stringFromDate:[self.startDate dateByAddingTimeInterval:tEnd / 2.0]];
            right = [sf stringFromDate:[self.startDate dateByAddingTimeInterval:tEnd]];
        }
        [left drawAtPoint:CGPointMake(0, bottom + 5) withAttributes:attrs];
        CGSize ms = [mid sizeWithAttributes:attrs];
        if (W > ms.width + 30) [mid drawAtPoint:CGPointMake((W - ms.width) / 2.0, bottom + 5) withAttributes:attrs];
        CGSize rs = [right sizeWithAttributes:attrs];
        if (W > rs.width + 30) [right drawAtPoint:CGPointMake(W - rs.width, bottom + 5) withAttributes:attrs];
    }

    #undef BC_X
    #undef BC_Y_P
    #undef BC_Y_T
}

@end

#pragma mark - 充电卡片（曲线 + 图例）

@interface BCChargeCardView : UIView
@property(nonatomic,strong) UILabel *titleLabel;
@property(nonatomic,strong) UILabel *rangeLabel;
@property(nonatomic,strong) BCChargeChartView *chart;
@property(nonatomic,strong) UIView *legendRow;
@property(nonatomic,strong) UILabel *legendPower;
@property(nonatomic,strong) UILabel *legendTemp;
- (void)applyRecord:(NSDictionary *)rec live:(BOOL)live;
@end

@implementation BCChargeCardView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.layer.cornerRadius = 10;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _titleLabel = [UILabel new];
    _titleLabel.font = [UIFont systemFontOfSize:11];
    _titleLabel.textColor = [UIColor secondaryLabelColor];
    [self addSubview:_titleLabel];

    _rangeLabel = [UILabel new];
    _rangeLabel.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightSemibold];
    _rangeLabel.textColor = [UIColor labelColor];
    [self addSubview:_rangeLabel];

    _chart = [BCChargeChartView new];
    [self addSubview:_chart];

    _legendRow = [UIView new];
    [self addSubview:_legendRow];

    _legendPower = [UILabel new];
    _legendPower.font = [UIFont systemFontOfSize:10];
    _legendPower.textColor = [UIColor secondaryLabelColor];
    _legendPower.text = @"● 电量";
    _legendPower.textColor = BCOrange();
    [_legendRow addSubview:_legendPower];

    _legendTemp = [UILabel new];
    _legendTemp.font = [UIFont systemFontOfSize:10];
    _legendTemp.text = @"● 机身温度";
    _legendTemp.textColor = [UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:1.0];
    [_legendRow addSubview:_legendTemp];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    CGFloat pad = 14;
    self.titleLabel.frame = CGRectMake(pad, 12, W - pad * 2, 14);
    self.rangeLabel.frame = CGRectMake(pad, 28, W - pad * 2, 20);
    self.chart.frame = CGRectMake(pad, 52, MAX(40, W - pad * 2), MAX(60, H - 52 - 30));
    self.legendRow.frame = CGRectMake(pad, H - 26, W - pad * 2, 14);
    [self.legendPower sizeToFit];
    self.legendPower.frame = CGRectMake(0, 1, self.legendPower.bounds.size.width, 12);
    [self.legendTemp sizeToFit];
    self.legendTemp.frame = CGRectMake(CGRectGetMaxX(self.legendPower.frame) + 14, 1,
                                       self.legendTemp.bounds.size.width, 12);
}

- (void)applyRecord:(NSDictionary *)rec live:(BOOL)live {
    if (!rec) {
        self.titleLabel.text = @"最近一次充电";
        self.rangeLabel.text = @"还没有充电记录";
        self.chart.points = @[];
        self.chart.startDate = nil;
        self.legendRow.hidden = YES;
        return;
    }

    NSDate *start = [rec[@"start"] isKindOfClass:NSDate.class] ? rec[@"start"] : nil;
    NSDate *end = [rec[@"end"] isKindOfClass:NSDate.class] ? rec[@"end"] : nil;
    double sp = [rec[@"startPercent"] doubleValue];
    // 充电中的记录还没有 endPercent，用最新的 lastPercent，否则会显示成「42% → 0%」。
    double ep = live ? [rec[@"lastPercent"] doubleValue] : [rec[@"endPercent"] doubleValue];

    if (live) {
        self.titleLabel.text = start
            ? [NSString stringWithFormat:@"充电中 · %@ 开始", [BCChargeClockFormatter() stringFromDate:start]]
            : @"充电中";
    } else if (start) {
        NSString *endText = nil;
        if (end) {
            BOOL sameDay = [[NSCalendar currentCalendar] isDate:end inSameDayAsDate:start];
            endText = sameDay ? [BCChargeClockFormatter() stringFromDate:end]
                              : [BCChargeDateFormatter() stringFromDate:end];
        }
        self.titleLabel.text = endText
            ? [NSString stringWithFormat:@"%@ – %@", [BCChargeDateFormatter() stringFromDate:start], endText]
            : [BCChargeDateFormatter() stringFromDate:start];
    } else {
        self.titleLabel.text = @"最近一次充电";
    }
    self.rangeLabel.text = [NSString stringWithFormat:@"%.0f%%  →  %.0f%%", MAX(0, sp), MAX(0, ep)];

    self.chart.points = rec[@"points"];
    self.chart.startDate = start;

    double maxTemp = [rec[@"maxTemp"] doubleValue];
    self.legendRow.hidden = NO;
    self.legendTemp.hidden = !BCChargeTempOK(maxTemp);
    [self setNeedsLayout];
}

@end

#pragma mark - 充电四格指标

@interface BCChargeMetricsView : UIView
@property(nonatomic,strong) NSArray<UILabel *> *titles;
@property(nonatomic,strong) NSArray<UILabel *> *values;
- (void)applyRecord:(NSDictionary *)rec live:(BOOL)live;
@end

@implementation BCChargeMetricsView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.layer.cornerRadius = 10;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    NSMutableArray *ts = [NSMutableArray array], *vs = [NSMutableArray array];
    for (NSString *name in @[@"充入", @"用时", @"平均", @"最高温"]) {
        UILabel *t = [UILabel new];
        t.text = name;
        t.font = [UIFont systemFontOfSize:10];
        t.textColor = [UIColor secondaryLabelColor];
        t.textAlignment = NSTextAlignmentCenter;
        [self addSubview:t];
        [ts addObject:t];

        UILabel *v = [UILabel new];
        v.text = @"—";
        v.textAlignment = NSTextAlignmentCenter;
        v.adjustsFontSizeToFitWidth = YES;
        v.minimumScaleFactor = 0.7;
        [self addSubview:v];
        [vs addObject:v];
    }
    _titles = ts;
    _values = vs;
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width;
    CGFloat colW = W / 4.0;
    for (NSInteger i = 0; i < 4; i++) {
        self.titles[i].frame = CGRectMake(colW * i, 12, colW, 13);
        self.values[i].frame = CGRectMake(colW * i + 2, 28, colW - 4, 22);
    }
}

- (void)applyRecord:(NSDictionary *)rec live:(BOOL)live {
    if (!rec) {
        for (UILabel *v in self.values) v.attributedText = BCMetricText(@"—", @"");
        return;
    }
    double sec = BCChargeSeconds(rec, live);
    double mah = [rec[@"mah"] doubleValue];
    double wh = [rec[@"wh"] doubleValue];
    double avgW = [rec[@"avgW"] doubleValue];
    if (avgW <= 0 && wh > 0 && sec > 1) avgW = wh / (sec / 3600.0);
    double maxTemp = BCMaxHot(rec);

    self.values[0].attributedText = BCMetricText(BCChargeGrouped(mah), @"mAh");
    self.values[1].attributedText = BCMetricText(BCChargeDuration(sec), @"");
    self.values[2].attributedText = BCMetricText(avgW > 0 ? [NSString stringWithFormat:@"%.1f", avgW] : @"—", @"W");
    self.values[3].attributedText = BCMetricText(BCChargeTempOK(maxTemp) ? [NSString stringWithFormat:@"%.1f", maxTemp] : @"—", @"°C");
}

@end

#pragma mark - 充电功率流 + 温度

// 充电器口上的功率 → 电芯的功率，中间差是线材和充电 IC 的损耗（基本都变成热）。
// 数据来自 HID 的 VQ0u×IQ0u 与 VQ0l×IQ0B；读不到时整张卡隐藏，不显示 0 误导人。
@interface BCChargeFlowView : UIView
@property(nonatomic,strong) UILabel *flowLabel;    // 27.0 W → 23.5 W
@property(nonatomic,strong) UILabel *effLabel;     // 效率 87%
@property(nonatomic,strong) UILabel *lossLabel;    // 损耗 3.5 W · Apple 35W
@property(nonatomic,strong) UILabel *tempLabel;    // 最高 41.2°C（SoC）· 电池 38.5°C
- (BOOL)applyRecord:(NSDictionary *)rec live:(BOOL)live;
@end

@implementation BCChargeFlowView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    self.layer.cornerRadius = 10;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _flowLabel = [UILabel new];
    _flowLabel.font = [UIFont monospacedDigitSystemFontOfSize:19 weight:UIFontWeightSemibold];
    _flowLabel.textColor = [UIColor labelColor];
    [self addSubview:_flowLabel];

    _effLabel = [UILabel new];
    _effLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
    _effLabel.textColor = BCOrange();
    _effLabel.textAlignment = NSTextAlignmentRight;
    [self addSubview:_effLabel];

    _lossLabel = [UILabel new];
    _lossLabel.font = [UIFont systemFontOfSize:11];
    _lossLabel.textColor = [UIColor secondaryLabelColor];
    [self addSubview:_lossLabel];

    _tempLabel = [UILabel new];
    _tempLabel.font = [UIFont systemFontOfSize:11];
    _tempLabel.textColor = [UIColor secondaryLabelColor];
    _tempLabel.numberOfLines = 1;
    _tempLabel.adjustsFontSizeToFitWidth = YES;
    _tempLabel.minimumScaleFactor = 0.8;
    [self addSubview:_tempLabel];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width, pad = 14;
    self.flowLabel.frame = CGRectMake(pad, 10, W - pad * 2 - 70, 24);
    self.effLabel.frame = CGRectMake(W - pad - 72, 14, 72, 18);
    self.lossLabel.frame = CGRectMake(pad, 36, W - pad * 2, 15);
    self.tempLabel.frame = CGRectMake(pad, 55, W - pad * 2, 15);
}

- (BOOL)applyRecord:(NSDictionary *)rec live:(BOOL)live {
    if (![rec isKindOfClass:[NSDictionary class]]) {
        self.hidden = YES;
        return NO;
    }

    double inW = 0, batW = 0, lossW = 0, eff = 0;
    NSDictionary *flow = [rec[@"lastFlow"] isKindOfClass:[NSDictionary class]] ? rec[@"lastFlow"] : nil;
    if (live && flow) {
        inW = [flow[@"inW"] doubleValue];
        batW = [flow[@"batW"] doubleValue];
        lossW = [flow[@"lossW"] doubleValue];
        eff = [flow[@"eff"] doubleValue];
    } else {
        inW = [rec[@"avgInW"] doubleValue];
        batW = [rec[@"avgBatW"] doubleValue];
        lossW = [rec[@"avgLossW"] doubleValue];
        eff = [rec[@"avgEff"] doubleValue];
    }

    double hot = BCMaxHot(rec);
    NSString *hotName = [rec[@"maxHotName"] isKindOfClass:[NSString class]] ? rec[@"maxHotName"] : @"";
    double battT = [rec[@"maxTemp"] doubleValue];

    BOOL hasPower = (inW > 0.5 || batW > 0.5);
    BOOL hasTemp = BCChargeTempOK(hot);
    if (!hasPower && !hasTemp) {
        self.hidden = YES;
        return NO;
    }
    self.hidden = NO;

    if (hasPower) {
        NSString *arrow = (inW > 0.5 && batW > 0.5)
            ? [NSString stringWithFormat:@"%.1f W → %.1f W", inW, batW]
            : (inW > 0.5 ? [NSString stringWithFormat:@"%.1f W", inW]
                         : [NSString stringWithFormat:@"→ %.1f W", batW]);
        self.flowLabel.text = arrow;
        self.flowLabel.hidden = NO;

        BOOL hasEff = (eff > 1 && eff <= 100.5 && inW > 0.5 && batW > 0.5);
        self.effLabel.text = hasEff ? [NSString stringWithFormat:@"效率 %.0f%%", eff] : @"";
        self.effLabel.hidden = !hasEff;

        NSMutableArray *bits = [NSMutableArray array];
        if (lossW > 0.05) [bits addObject:[NSString stringWithFormat:@"损耗 %.1f W", lossW]];
        NSDictionary *ad = [rec[@"adapter"] isKindOfClass:[NSDictionary class]] ? rec[@"adapter"] : nil;
        NSString *adName = [ad[@"name"] isKindOfClass:[NSString class]] ? ad[@"name"] : @"";
        double adW = [ad[@"watts"] doubleValue];
        if (adName.length) {
            [bits addObject:adW > 0 ? [NSString stringWithFormat:@"%@ %.0fW", adName, adW] : adName];
        }
        self.lossLabel.text = [bits componentsJoinedByString:@" · "];
        self.lossLabel.hidden = (bits.count == 0);
    } else {
        self.flowLabel.hidden = YES;
        self.effLabel.hidden = YES;
        self.lossLabel.hidden = YES;
    }

    if (hasTemp) {
        NSString *name = BCChargeShortSensorName(hotName);
        NSString *text = name.length
            ? [NSString stringWithFormat:@"最高 %.1f°C（%@）", hot, name]
            : [NSString stringWithFormat:@"最高 %.1f°C", hot];
        if (BCChargeTempOK(battT) && fabs(battT - hot) > 0.4) {
            text = [text stringByAppendingFormat:@" · 电池 %.1f°C", battT];
        }
        self.tempLabel.text = text;
        self.tempLabel.hidden = NO;
    } else {
        self.tempLabel.hidden = YES;
    }
    return YES;
}

@end

#pragma mark - 充电历史行

@interface BCChargeCell : PSTableCell
@property(nonatomic,strong) UILabel *dateLabel;
@property(nonatomic,strong) UILabel *rangeLabel;
@property(nonatomic,strong) UILabel *mahLabel;
@property(nonatomic,strong) UILabel *metaLabel;
@property(nonatomic,copy) void (^tapHandler)(void);
- (void)applyRecord:(NSDictionary *)rec;
@end

@implementation BCChargeCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
               reuseIdentifier:(NSString *)reuseIdentifier
                     specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    if ([self respondsToSelector:@selector(textLabel)]) self.textLabel.hidden = YES;
    if ([self respondsToSelector:@selector(detailTextLabel)]) self.detailTextLabel.hidden = YES;

    _dateLabel = [UILabel new];
    _dateLabel.font = [UIFont systemFontOfSize:15];
    _dateLabel.textColor = [UIColor labelColor];
    [self.contentView addSubview:_dateLabel];

    _rangeLabel = [UILabel new];
    _rangeLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
    _rangeLabel.textColor = [UIColor secondaryLabelColor];
    [self.contentView addSubview:_rangeLabel];

    _mahLabel = [UILabel new];
    _mahLabel.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightSemibold];
    _mahLabel.textColor = [UIColor labelColor];
    _mahLabel.textAlignment = NSTextAlignmentRight;
    [self.contentView addSubview:_mahLabel];

    _metaLabel = [UILabel new];
    _metaLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
    _metaLabel.textColor = [UIColor secondaryLabelColor];
    _metaLabel.textAlignment = NSTextAlignmentRight;
    [self.contentView addSubview:_metaLabel];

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

- (void)applyRecord:(NSDictionary *)rec {
    NSDate *start = [rec[@"start"] isKindOfClass:NSDate.class] ? rec[@"start"] : nil;
    self.dateLabel.text = start ? [BCChargeDateFormatter() stringFromDate:start] : @"充电记录";
    double sp = [rec[@"startPercent"] doubleValue];
    double ep = [rec[@"endPercent"] doubleValue];
    self.rangeLabel.text = [NSString stringWithFormat:@"%.0f%% → %.0f%%", MAX(0, sp), MAX(0, ep)];

    self.mahLabel.text = [NSString stringWithFormat:@"%@ mAh", BCChargeGrouped([rec[@"mah"] doubleValue])];
    double sec = BCChargeSeconds(rec, NO);
    double maxTemp = BCMaxHot(rec);
    NSString *meta = BCChargeDuration(sec);
    if (BCChargeTempOK(maxTemp)) meta = [NSString stringWithFormat:@"%@ · %.1f°C", meta, maxTemp];
    self.metaLabel.text = meta;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.contentView.bounds.size.width, H = self.contentView.bounds.size.height;
    CGFloat right = W - 22;
    self.mahLabel.frame = CGRectMake(W / 2.0 - 20, 12, W / 2.0 + 20 - 22, 18);
    self.metaLabel.frame = CGRectMake(W / 2.0 - 20, 33, W / 2.0 + 20 - 22, 14);
    self.dateLabel.frame = CGRectMake(16, 12, W / 2.0 - 30, 18);
    self.rangeLabel.frame = CGRectMake(16, 33, W / 2.0 - 30, 14);
    (void)right;
    (void)H;
}

@end

#pragma mark - 充电详情页

// 点历史记录进来：同一张曲线 + 四格 + 详细参数。
@interface BCChargeDetailController : UIViewController
@property(nonatomic,strong) NSDictionary *record;
@end

@implementation BCChargeDetailController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"充电详情";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    UIScrollView *scroll = [UIScrollView new];
    scroll.alwaysBounceVertical = YES;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    BCChargeCardView *card = [[BCChargeCardView alloc] initWithFrame:CGRectZero];
    [card applyRecord:self.record live:NO];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:card];

    BCChargeMetricsView *metrics = [[BCChargeMetricsView alloc] initWithFrame:CGRectZero];
    [metrics applyRecord:self.record live:NO];
    metrics.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:metrics];

    BCChargeFlowView *flow = [[BCChargeFlowView alloc] initWithFrame:CGRectZero];
    BOOL hasFlow = [flow applyRecord:self.record live:NO];
    flow.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:flow];

    UIView *info = [UIView new];
    info.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    info.layer.cornerRadius = 10;
    info.layer.cornerCurve = kCACornerCurveContinuous;
    info.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:info];

    NSMutableArray<NSArray *> *rows = [NSMutableArray array];
    double wh = [self.record[@"wh"] doubleValue];
    double peakW = [self.record[@"peakW"] doubleValue];
    double peakWT = [self.record[@"peakWT"] doubleValue];
    NSDate *start = [self.record[@"start"] isKindOfClass:NSDate.class] ? self.record[@"start"] : nil;
    if (wh > 0) [rows addObject:@[@"充电量", [NSString stringWithFormat:@"%.1f Wh", wh]]];
    if (peakW > 0) {
        NSString *when = @"";
        if (start && peakWT > 0) {
            when = [NSString stringWithFormat:@" · %@",
                    [BCChargeClockFormatter() stringFromDate:[start dateByAddingTimeInterval:peakWT]]];
        }
        [rows addObject:@[@"峰值功率", [NSString stringWithFormat:@"%.1f W%@", peakW, when]]];
    }
    NSString *tempLine = @"—";
    double st = [self.record[@"startTemp"] doubleValue];
    double et = [self.record[@"endTemp"] doubleValue];
    if (BCChargeTempOK(st) || BCChargeTempOK(et)) {
        tempLine = [NSString stringWithFormat:@"%@ → %@", BCChargeTempText(st), BCChargeTempText(et)];
    }
    [rows addObject:@[@"电池温度", tempLine]];

    // 功率流与全机温度（2.4 新增，旧记录没有这些字段就整段跳过）
    double avgInW = [self.record[@"avgInW"] doubleValue];
    double avgBatW = [self.record[@"avgBatW"] doubleValue];
    double avgLossW = [self.record[@"avgLossW"] doubleValue];
    double avgEff = [self.record[@"avgEff"] doubleValue];
    double peakInW = [self.record[@"peakInW"] doubleValue];
    if (avgInW > 0.5) [rows addObject:@[@"输入功率", [NSString stringWithFormat:@"%.1f W", avgInW]]];
    if (avgBatW > 0.5) [rows addObject:@[@"进电池", [NSString stringWithFormat:@"%.1f W", avgBatW]]];
    if (avgLossW > 0.05) [rows addObject:@[@"路径损耗", [NSString stringWithFormat:@"%.1f W", avgLossW]]];
    if (avgEff > 1) [rows addObject:@[@"充电效率", [NSString stringWithFormat:@"%.0f%%", avgEff]]];
    if (peakInW > 0.5) [rows addObject:@[@"峰值输入", [NSString stringWithFormat:@"%.1f W", peakInW]]];

    double maxHot = BCMaxHot(self.record);
    if (BCChargeTempOK(maxHot)) {
        NSString *name = BCChargeShortSensorName(self.record[@"maxHotName"]);
        NSString *line = name.length
            ? [NSString stringWithFormat:@"%.1f°C（%@）", maxHot, name]
            : [NSString stringWithFormat:@"%.1f°C", maxHot];
        [rows addObject:@[@"机身最高温", line]];
    }

    NSDictionary *ad = [self.record[@"adapter"] isKindOfClass:[NSDictionary class]] ? self.record[@"adapter"] : nil;
    if (ad.count) {
        NSMutableArray *parts = [NSMutableArray array];
        if ([ad[@"name"] isKindOfClass:[NSString class]]) [parts addObject:ad[@"name"]];
        double w = [ad[@"watts"] doubleValue];
        double mv = [ad[@"mv"] doubleValue];
        double ma = [ad[@"ma"] doubleValue];
        if (w > 0) [parts addObject:[NSString stringWithFormat:@"%.0fW", w]];
        if (mv > 0 && ma > 0) {
            [parts addObject:[NSString stringWithFormat:@"%.1fV/%.2fA", mv / 1000.0, ma / 1000.0]];
        }
        if ([ad[@"wireless"] boolValue]) [parts addObject:@"无线"];
        if (parts.count) [rows addObject:@[@"充电器", [parts componentsJoinedByString:@" · "]]];
    }

    NSArray *pts = self.record[@"points"];
    [rows addObject:@[@"采样间隔", [NSString stringWithFormat:@"3 秒（曲线 %lu 点）", (unsigned long)pts.count]]];
    [rows addObject:@[@"记录状态", [self.record[@"aborted"] boolValue] ? @"中途结束" : @"插电 → 拔电 完整记录"]];

    CGFloat y = 0;
    for (NSArray *row in rows) {
        UILabel *key = [UILabel new];
        key.text = row[0];
        key.font = [UIFont systemFontOfSize:13];
        key.textColor = [UIColor secondaryLabelColor];
        key.frame = CGRectMake(14, y, 120, 20);
        [info addSubview:key];

        UILabel *val = [UILabel new];
        val.text = row[1];
        val.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
        val.textColor = [UIColor labelColor];
        val.textAlignment = NSTextAlignmentRight;
        val.frame = CGRectMake(120, y, MAX(60, [UIScreen mainScreen].bounds.size.width - 32 - 14 - 120 - 14), 20);
        [info addSubview:val];

        y += 32;
        if (row != rows.lastObject) {
            UIView *line = [[UIView alloc] initWithFrame:CGRectMake(14, y - 6, [UIScreen mainScreen].bounds.size.width - 32 - 28, 0.5)];
            line.backgroundColor = [UIColor separatorColor];
            [info addSubview:line];
        }
    }

    CGFloat pad = 16;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [card.topAnchor constraintEqualToAnchor:scroll.topAnchor constant:12],
        [card.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:pad],
        [card.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:-pad],
        [card.heightAnchor constraintEqualToConstant:236],

        [metrics.topAnchor constraintEqualToAnchor:card.bottomAnchor constant:10],
        [metrics.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:pad],
        [metrics.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:-pad],
        [metrics.heightAnchor constraintEqualToConstant:66],

        [flow.topAnchor constraintEqualToAnchor:metrics.bottomAnchor constant:(hasFlow ? 10 : 0)],
        [flow.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:pad],
        [flow.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:-pad],
        [flow.heightAnchor constraintEqualToConstant:(hasFlow ? 82 : 0)],

        [info.topAnchor constraintEqualToAnchor:flow.bottomAnchor constant:10],
        [info.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor constant:pad],
        [info.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:-pad],
        [info.heightAnchor constraintEqualToConstant:rows.count * 32 + 8],
        [info.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:-24]
    ]];
}

@end

#pragma mark - 充电记录页

@interface BCChargeController : PSListController
@property(nonatomic,strong) UIView *headerContainer;
@property(nonatomic,strong) BCChargeCardView *card;
@property(nonatomic,strong) BCChargeMetricsView *metrics;
@property(nonatomic,strong) BCChargeFlowView *flow;
@property(nonatomic,strong) NSArray<NSDictionary *> *history;
@property(nonatomic,strong) NSDictionary *live;
@property(nonatomic,strong) NSTimer *timer;
@property(nonatomic) NSUInteger lastHistoryCount;
@end

@implementation BCChargeController

- (CGRect)bcGroupFrame {
    if ([self.table numberOfSections] > 0 && [self.table numberOfRowsInSection:0] > 0) {
        CGRect rect = [self.table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
        if (rect.size.width > 120) return rect;
    }
    CGFloat width = self.table.bounds.size.width;
    CGFloat inset = self.table.layoutMargins.left;
    if (inset <= 0) inset = 16;
    return CGRectMake(inset, 0, MAX(0, width - inset * 2), 0);
}

- (void)loadStore {
    NSDictionary *store = BCChargeStore();
    self.history = BCChargeHistoryOf(store);
    self.live = BCChargeLiveOf(store);
}

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    [self loadStore];

    NSMutableArray *items = [NSMutableArray array];
    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:@"历史记录"];
    [group setProperty:@"只记录「插电 → 拔电」的完整过程，最多保留 100 条。点任意一条看当次的完整曲线。"
               forKey:@"footerText"];
    [items addObject:group];

    if (!self.history.count) {
        PSSpecifier *empty = [PSSpecifier preferenceSpecifierNamed:@"还没有充电记录"
                                                            target:self set:NULL get:NULL
                                                            detail:Nil cell:PSStaticTextCell edit:Nil];
        [empty setProperty:@84 forKey:@"height"];
        [items addObject:empty];
    } else {
        for (NSUInteger i = 0; i < self.history.count; i++) {
            PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:@""
                                                               target:self set:NULL get:NULL
                                                               detail:Nil cell:PSStaticTextCell edit:Nil];
            [spec setProperty:[NSString stringWithFormat:@"charge:%lu", (unsigned long)i]
                       forKey:@"BatteryCycleKey"];
            [spec setProperty:@66 forKey:@"height"];
            [items addObject:spec];
        }
    }
    _specifiers = [items copy];
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"充电记录";
    [self buildHeader];
}

- (void)buildHeader {
    CGFloat width = self.table.bounds.size.width;
    if (width <= 0) width = [UIScreen mainScreen].bounds.size.width;

    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 338)];
    container.backgroundColor = [UIColor clearColor];

    self.card = [[BCChargeCardView alloc] initWithFrame:CGRectZero];
    self.metrics = [[BCChargeMetricsView alloc] initWithFrame:CGRectZero];
    self.flow = [[BCChargeFlowView alloc] initWithFrame:CGRectZero];
    [container addSubview:self.card];
    [container addSubview:self.metrics];
    [container addSubview:self.flow];
    self.headerContainer = container;
    self.table.tableHeaderView = container;
    [self applyDataToHeader];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self loadStore];
    _specifiers = nil;
    [self reloadSpecifiers];
    self.lastHistoryCount = self.history.count;
    [self applyDataToHeader];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.timer invalidate];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:3.0 target:self
                                                selector:@selector(tick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self.timer invalidate];
    self.timer = nil;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *container = self.headerContainer;
    CGFloat width = self.table.bounds.size.width;
    if (!container || width <= 0) return;

    CGRect group = [self bcGroupFrame];
    CGFloat inset = group.origin.x > 0 ? group.origin.x : 16;
    CGFloat cardW = MAX(200, width - inset * 2);

    BOOL changed = fabs(container.frame.size.width - width) > 0.5;
    CGFloat baseHeight = 12 + 236 + 10 + 66;   // 曲线卡 + 四格
    CGFloat flowHeight = self.flow.hidden ? 0 : (10 + 82);
    container.frame = CGRectMake(0, 0, width, baseHeight + flowHeight + 12);
    self.card.frame = CGRectMake(inset, 12, cardW, 236);
    self.metrics.frame = CGRectMake(inset, 12 + 236 + 10, cardW, 66);
    self.flow.frame = CGRectMake(inset, baseHeight + 10, cardW, 82);
    // reloadSpecifiers 有时会把 tableHeaderView 摘掉，这里每次都确认挂回去。
    if (changed || self.table.tableHeaderView != container) {
        self.table.tableHeaderView = container;
    }
}

- (void)applyDataToHeader {
    NSDictionary *rec = self.live ?: (self.history.count ? self.history.firstObject : nil);
    BOOL live = (self.live != nil);
    [self.card applyRecord:rec live:live];
    [self.metrics applyRecord:rec live:live];
    [self.flow applyRecord:rec live:live];
    // 功率卡显示/隐藏会改变 header 高度，这里把 tableHeaderView 重新挂一次让它量高度
    UIView *container = self.headerContainer;
    if (container && self.table.tableHeaderView == container) {
        CGRect f = container.frame;
        f.size.height = 12 + 236 + 10 + 66 + (self.flow.hidden ? 0 : 10 + 82) + 12;
        container.frame = f;
        self.table.tableHeaderView = container;
    }
}

- (void)tick {
    NSDictionary *store = BCChargeStore();
    NSArray *history = BCChargeHistoryOf(store);
    NSDictionary *live = BCChargeLiveOf(store);
    BOOL countChanged = (history.count != self.lastHistoryCount);
    BOOL liveChanged = ((live != nil) != (self.live != nil));
    self.history = history;
    self.live = live;
    [self applyDataToHeader];
    if (countChanged || liveChanged || history.count != self.lastHistoryCount) {
        self.lastHistoryCount = history.count;
        _specifiers = nil;
        [self reloadSpecifiers];
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSNumber *height = [spec propertyForKey:@"height"];
    if ([height isKindOfClass:NSNumber.class] && height.doubleValue > 0) return height.doubleValue;
    return [super tableView:tableView heightForRowAtIndexPath:indexPath];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];
    if ([key hasPrefix:@"charge:"]) {
        static NSString *identifier = @"BCChargeRow";
        BCChargeCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
        if (!cell) {
            cell = [[BCChargeCell alloc] initWithStyle:UITableViewCellStyleDefault
                                       reuseIdentifier:identifier
                                             specifier:spec];
        }
        NSUInteger idx = (NSUInteger)[key substringFromIndex:7].integerValue;
        if (idx < self.history.count) {
            NSDictionary *rec = self.history[idx];
            [cell applyRecord:rec];
            __weak typeof(self) weakSelf = self;
            cell.tapHandler = ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || idx >= strongSelf.history.count) return;
                BCChargeDetailController *vc = [BCChargeDetailController new];
                vc.record = strongSelf.history[idx];
                [strongSelf.navigationController pushViewController:vc animated:YES];
            };
        }
        return cell;
    }
    return [super tableView:tableView cellForRowAtIndexPath:indexPath];
}

@end

#pragma mark - 进程明细页

// 「其他进程」点进去看到的页面：本轮所有进程的排行。
// 数据由 SpringBoard 侧用 proc_listpids + proc_pid_rusage 采集（cocoatop 用的也是这套）。
// 0.4.6 起加「按耗电」：耗电 = 该进程 CPU 时间 ÷ 全部进程 CPU 时间 × 本轮放电量，
// 能直接看出谁最费 CPU。以 root 运行的守护进程读不到 CPU，只显示运行时长。
@interface BCProcessController : PSListController <UISearchBarDelegate>
@property(nonatomic,strong) NSTimer *timer;
@property(nonatomic,strong) NSArray<NSDictionary *> *rows;
@property(nonatomic) NSUInteger rowCount;
@property(nonatomic) NSInteger mode;          // 0 = 按时长，1 = 按耗电
@property(nonatomic) double totalMah;
@property(nonatomic) double maxRun;
@property(nonatomic) double maxMah;
@property(nonatomic) double powerLogTotal;
@property(nonatomic) double powerDisplayMah;      // 屏幕硬件节点的总能耗（换算前）
@property(nonatomic) double powerAppDisplayMah;   // 其中系统已归到 App 的部分
@property(nonatomic) double powerHomeDisplayMah;  // 其中算在 SpringBoard/backboardd 行里的部分
@property(nonatomic) BOOL powerDisplayKnown;
@property(nonatomic) BOOL powerLoading;
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *appMahMap;
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *nodeMahMap;
// 搜索：导航栏放大镜展开搜索框，按进程名过滤
@property(nonatomic,strong) UISearchBar *searchBar;
@property(nonatomic,copy) NSString *searchText;
@end

static const NSInteger BCTagProcName  = 9301;
static const NSInteger BCTagProcValue = 9302;
static const NSInteger BCTagProcSub   = 9303;
static const NSInteger BCTagProcBar   = 9304;
static const NSInteger BCTagProcSort  = 9305;

// 进程页也记住上次选的是时长还是耗电；默认按耗电，进来直接看最大的是谁。
static NSInteger gProcSortMode = 1;

@implementation BCProcessController

- (void)loadRows {
    NSDictionary *d = BCReadState();
    NSDictionary *appRun = [d[@"appRun"] isKindOfClass:NSDictionary.class] ? d[@"appRun"] : @{};
    NSDictionary *appSeen = [d[@"appSeen"] isKindOfClass:NSDictionary.class] ? d[@"appSeen"] : @{};
    NSDictionary *appNames = [d[@"appNames"] isKindOfClass:NSDictionary.class] ? d[@"appNames"] : @{};
    NSDictionary *appCPU = [d[@"appCPU"] isKindOfClass:NSDictionary.class] ? d[@"appCPU"] : @{};
    NSDictionary *appCPUOK = [d[@"appCPUOK"] isKindOfClass:NSDictionary.class] ? d[@"appCPUOK"] : @{};
    NSDictionary *procRun = [d[@"procRun"] isKindOfClass:NSDictionary.class] ? d[@"procRun"] : @{};
    NSDictionary *procSeen = [d[@"procSeen"] isKindOfClass:NSDictionary.class] ? d[@"procSeen"] : @{};
    NSDictionary *procCPU = [d[@"procCPU"] isKindOfClass:NSDictionary.class] ? d[@"procCPU"] : @{};
    NSDictionary *procCPUOK = [d[@"procCPUOK"] isKindOfClass:NSDictionary.class] ? d[@"procCPUOK"] : @{};
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;

    double cpuTotal = [d[@"cpuTotal"] doubleValue];
    double totalMah = BCTotalDischargeMah(d);
    self.totalMah = totalMah;

    // PowerLog 的 mAh 与「百分比差 × 容量」可能差一个比例（库里的单位不总是
    // 1/1000 mAh），主页面有一个校准系数，这里跟着用同一套，两个页面才对得上。
    double logScale = 1.0;
    if (totalMah > 0 && self.powerLogTotal > 0) {
        double s = totalMah / self.powerLogTotal;
        if (s > 0.0001 && s < 100.0) logScale = s;
    }

    // 把 PowerLog 的节点名（Daemon:backboardd、com.apple.backboardd…）建成
    // 「尾名 -> mAh」索引。守护进程能对上就直接用系统记录，对不上再退回 CPU 占比。
    NSMutableDictionary<NSString *, NSNumber *> *nodeIndex = [NSMutableDictionary dictionary];
    for (NSString *key in self.nodeMahMap) {
        NSNumber *value = self.nodeMahMap[key];
        if (![value isKindOfClass:NSNumber.class] || value.doubleValue <= 0) continue;
        NSMutableArray<NSString *> *candidates = [NSMutableArray arrayWithObject:key];
        NSRange colon = [key rangeOfString:@":" options:NSBackwardsSearch];
        if (colon.location != NSNotFound && colon.location + 1 < key.length) {
            [candidates addObject:[key substringFromIndex:colon.location + 1]];
        }
        for (NSString *candidate in candidates) {
            NSString *lower = candidate.lowercaseString;
            if (nodeIndex[lower].doubleValue < value.doubleValue) nodeIndex[lower] = value;
            NSRange dot = [candidate rangeOfString:@"." options:NSBackwardsSearch];
            if (dot.location != NSNotFound && dot.location + 1 < candidate.length) {
                NSString *tail = [[candidate substringFromIndex:dot.location + 1] lowercaseString];
                if (nodeIndex[tail].doubleValue < value.doubleValue) nodeIndex[tail] = value;
            }
        }
    }

    // 运行时长每 5 秒才真正采一次（SpringBoard 侧），这里按「上次累加时刻」把
    // 最近几秒补上，让页面每秒都在走；超过 6.5 秒说明进程已经不在了，不再补。
    NSMutableArray *list = [NSMutableArray array];

    for (NSString *bid in appRun) {
        double run = [appRun[bid] doubleValue];
        double stamp = [appSeen[bid] doubleValue];
        if (stamp > 0 && run > 0.5) {
            double age = now - stamp;
            if (age > 0 && age < 6.5) run += MIN(5.0, age);
        }
        if (run < 1.0) continue;

        double cpu = [appCPU[bid] doubleValue];
        BOOL cpuOK = (cpu > 0) || [appCPUOK[bid] boolValue];
        double mah = -1;
        BOOL measured = NO;
        NSNumber *logged = self.appMahMap[bid];
        if ([logged isKindOfClass:NSNumber.class] && logged.doubleValue >= 0) {
            mah = logged.doubleValue * logScale;
            measured = YES;
        } else if (cpuOK && cpu > 0 && cpuTotal > 0.001 && totalMah > 0) {
            mah = cpu / cpuTotal * totalMah;
        }
        NSString *name = [appNames[bid] isKindOfClass:NSString.class] ? appNames[bid] : bid;
        [list addObject:@{@"key": [@"app:" stringByAppendingString:bid],
                          @"name": name,
                          @"run": @(run),
                          @"cpu": @(cpuOK ? cpu : -1),
                          @"mah": @(mah),
                          @"measured": @(measured),
                          @"app": @YES}];
    }

    for (NSString *name in procRun) {
        double run = [procRun[name] doubleValue];
        double stamp = [procSeen[name] doubleValue];
        if (stamp > 0 && run > 0.5) {
            double age = now - stamp;
            if (age > 0 && age < 6.5) run += MIN(5.0, age);
        }
        if (run < 1.0) continue;

        double cpu = [procCPU[name] doubleValue];
        BOOL cpuOK = (cpu > 0) || [procCPUOK[name] boolValue];
        double mah = -1;
        NSNumber *noded = nodeIndex[name.lowercaseString];
        if ([noded isKindOfClass:NSNumber.class] && noded.doubleValue > 0) {
            mah = noded.doubleValue * logScale;
        } else if (cpuOK && cpu > 0 && cpuTotal > 0.001 && totalMah > 0) {
            mah = cpu / cpuTotal * totalMah;
        }
        [list addObject:@{@"key": [@"proc:" stringByAppendingString:name],
                          @"name": name,
                          @"run": @(run),
                          @"cpu": @(cpuOK ? cpu : -1),
                          @"mah": @(mah),
                          @"measured": @NO,
                          @"app": @NO}];
    }

    // 屏幕耗电分摊：PowerLog 里屏幕是独立硬件节点（Display），系统通常只把
    // 前台 app 那部分归到 App，桌面 / 锁屏 / 息屏的屏幕电没有主人，就堆在
    // 「未归类」里。这里按「亮屏使用时长」把还没有归属的那部分屏幕电摊回
    // 当时在用的 App：你连着刷了两小时抖音，这两小时的屏幕电就记在抖音头上。
    // 已经由系统归过的那部分（appDisplay）会先扣掉，不会重复计算。
    if (self.powerDisplayKnown && self.powerDisplayMah > 0 && totalMah > 0 && list.count) {
        // 只摊「还没进任何行」的那部分屏幕电：系统已归到 App 的、以及已经
        // 算在 SpringBoard / backboardd 行里的，都要先扣掉，避免重复计算。
        double rest = MAX(0.0, self.powerDisplayMah - self.powerAppDisplayMah -
                               self.powerHomeDisplayMah) * logScale;
        // 兜底：摊出去的不能超过「未归类」里实际剩的钱，账必须闭合。
        double accountedPre = 0;
        for (NSDictionary *row in list) {
            double m = [row[@"mah"] doubleValue];
            if (m >= 0) accountedPre += m;
        }
        rest = MIN(rest, MAX(0.0, totalMah - accountedPre));

        NSDictionary *front = [d[@"appFront"] isKindOfClass:NSDictionary.class] ? d[@"appFront"] : @{};
        NSDictionary *onMap = [d[@"appRunOn"] isKindOfClass:NSDictionary.class] ? d[@"appRunOn"] : @{};
        NSMutableDictionary<NSString *, NSNumber *> *weights = [NSMutableDictionary dictionary];
        double weightSum = 0;
        for (NSDictionary *row in list) {
            if (![row[@"app"] boolValue]) continue;
            NSString *bid = [row[@"key"] hasPrefix:@"app:"] ? [row[@"key"] substringFromIndex:4] : nil;
            if (!bid.length) continue;
            // 优先用前台亮屏时长（真正的「在用」），没有这项数据再退回亮屏运行时长。
            double w = [front[bid] doubleValue];
            if (w <= 0) w = [onMap[bid] doubleValue];
            if (w <= 0) continue;
            weights[bid] = @(w);
            weightSum += w;
        }
        if (rest > 0.5 && weightSum > 0) {
            // 只摊「亮屏时间里确实在用 App」的那一段：桌面、锁屏上滑来滑去的时间
            // 没有对应 App，那部分屏幕电仍然留在「未归类」。
            double screenOnSec = [d[@"screenOnSeconds"] doubleValue];
            if (screenOnSec > 1.0) rest *= MIN(1.0, weightSum / screenOnSec);
        }
        if (rest > 0.5 && weightSum > 0) {
            NSMutableArray *adjusted = [NSMutableArray arrayWithCapacity:list.count];
            for (NSDictionary *row in list) {
                NSString *bid = [row[@"key"] hasPrefix:@"app:"] ? [row[@"key"] substringFromIndex:4] : nil;
                double w = bid ? [weights[bid] doubleValue] : 0;
                if (w > 0) {
                    NSMutableDictionary *m = [row mutableCopy];
                    double share = rest * w / weightSum;
                    m[@"mah"] = @([row[@"mah"] doubleValue] + share);
                    m[@"screen"] = @(share);
                    [adjusted addObject:m];
                } else {
                    [adjusted addObject:row];
                }
            }
            list = adjusted;
        }
    }

    if (self.mode == 1) {
        // 有耗电数的排前面；都没有就按 CPU，再按运行时长。
        [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            double ma = [a[@"mah"] doubleValue], mb = [b[@"mah"] doubleValue];
            BOOL oa = (ma >= 0), ob = (mb >= 0);
            if (oa != ob) return oa ? NSOrderedAscending : NSOrderedDescending;
            if (oa && ma != mb) return ma > mb ? NSOrderedAscending : NSOrderedDescending;
            double ca = [a[@"cpu"] doubleValue], cb = [b[@"cpu"] doubleValue];
            if (ca != cb) return ca > cb ? NSOrderedAscending : NSOrderedDescending;
            double ra = [a[@"run"] doubleValue], rb = [b[@"run"] doubleValue];
            if (ra != rb) return ra > rb ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"name"] localizedCompare:b[@"name"]];
        }];
    } else {
        [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            double ra = [a[@"run"] doubleValue], rb = [b[@"run"] doubleValue];
            if (ra != rb) return ra > rb ? NSOrderedAscending : NSOrderedDescending;
            double ca = [a[@"cpu"] doubleValue], cb = [b[@"cpu"] doubleValue];
            if (ca != cb) return ca > cb ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"name"] localizedCompare:b[@"name"]];
        }];
    }
    // 账目闭合：先用「全部进程」算未归类耗电，再做 300 行截断。这样按耗电排序时，
    // 被截断丢掉的尾部小进程不会被错当成「未归类」，这一行在两种排序下数值一致。
    double accountedMah = 0;
    for (NSDictionary *row in list) {
        double m = [row[@"mah"] doubleValue];
        if (m >= 0) accountedMah += m;
    }
    double unaccountedMah = totalMah > 0 ? MAX(0.0, totalMah - accountedMah) : 0;

    if (list.count > 300) [list removeObjectsInRange:NSMakeRange(300, list.count - 300)];

    // 「屏幕 / 射频 / 系统（未归类）」固定置顶，两种排序模式下都一眼能看到，
    // 不用滚到底部找；它只显示 mAh，不参与时长 / 耗电的进度条基准。
    if (totalMah > 0) {
        [list insertObject:@{@"key": @"unaccounted",
                             @"name": @"屏幕 / 射频 / 系统（未归类）",
                             @"run": @(-1),
                             @"cpu": @(-1),
                             @"mah": @(unaccountedMah),
                             @"measured": @NO,
                             @"app": @NO,
                             @"unaccounted": @YES}
                   atIndex:0];
        // 顶部「合计」：各进程 + 未归类 = 本轮放电，用户不用自己一行行加。
        [list insertObject:@{@"key": @"total",
                             @"name": @"合计",
                             @"run": @(-1),
                             @"cpu": @(-1),
                             @"mah": @(totalMah),
                             @"measured": @NO,
                             @"app": @NO,
                             @"total": @YES}
                   atIndex:0];
    }

    double maxRun = 0, maxMah = 0;
    for (NSDictionary *row in list) {
        if ([row[@"unaccounted"] boolValue] || [row[@"total"] boolValue]) continue;
        maxRun = MAX(maxRun, [row[@"run"] doubleValue]);
        maxMah = MAX(maxMah, [row[@"mah"] doubleValue]);
    }
    self.maxRun = maxRun;
    self.maxMah = maxMah;
    self.rows = list;
}

// 搜索过滤：关键字为空显示全部；否则只保留进程名包含关键字的行。
// 只过滤展示，不改 self.rows，耗电/时长数据仍按全量算。
- (NSArray<NSDictionary *> *)displayRows {
    NSString *q = [self.searchText stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!q.length) return self.rows;
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (NSDictionary *row in self.rows) {
        if ([row[@"total"] boolValue]) continue;   // 搜索时藏掉合计行，只留匹配的进程
        NSString *name = row[@"name"];
        if ([name isKindOfClass:NSString.class] &&
            [name localizedCaseInsensitiveContainsString:q]) {
            [out addObject:row];
        }
    }
    return out;
}

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    [self loadRows];

    NSMutableArray *items = [NSMutableArray array];
    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:@"进程排行"];
    [group setProperty:@"「耗电」优先用系统记录（标「实测」）；读不到进程能耗的，按 CPU 时间占比估算（标「估算」），用来看谁最费 CPU，不是精确电量。\n"
                      @"「实测·含屏」= 这行电里已经把你亮屏使用它的那段时间的屏幕耗电摊进来了（按使用时长占比）。\n"
                      @"顶部的「合计」= 各进程 + 未归类，正好等于本轮放电量；息屏待机的电也在「未归类」里。\n"
                      @"以 root 运行的系统守护进程，SpringBoard 读不到 CPU，只能显示运行时长，耗电列是「—」。"
                forKey:@"footerText"];
    [items addObject:group];

    PSSpecifier *sortSpec = [PSSpecifier preferenceSpecifierNamed:@"排序"
                                                           target:self set:NULL get:NULL
                                                           detail:Nil cell:PSStaticTextCell edit:Nil];
    [sortSpec setProperty:@"procsort" forKey:@"BatteryCycleKey"];
    [sortSpec setProperty:@48 forKey:@"height"];
    [items addObject:sortSpec];

    NSArray<NSDictionary *> *shown = [self displayRows];
    if (!shown.count) {
        BOOL searching = self.searchText.length > 0;
        PSSpecifier *empty = [PSSpecifier preferenceSpecifierNamed:(searching ? @"没有匹配的进程" : @"还没有进程记录")
                                                            target:self set:NULL get:NULL
                                                            detail:Nil cell:PSStaticTextCell edit:Nil];
        [empty setProperty:@84 forKey:@"height"];
        [items addObject:empty];
    } else {
        for (NSDictionary *row in shown) {
            PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:row[@"name"]
                                                               target:self set:NULL get:NULL
                                                               detail:Nil cell:PSStaticTextCell edit:Nil];
            [spec setProperty:row[@"key"] forKey:@"BatteryCycleKey"];
            [spec setProperty:@56 forKey:@"height"];
            [items addObject:spec];
        }
    }
    _specifiers = [items copy];
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"进程排行";
    self.mode = gProcSortMode;
    // 导航栏右侧放大镜：展开/收起搜索框，按进程名过滤列表。
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemSearch
                             target:self
                             action:@selector(bcToggleSearch)];
    // 主页面没来得及读 PowerLog 时，进来自己补一次，保证「耗电」列不是空的。
    if (!self.appMahMap.count && !self.nodeMahMap.count) [self bcLoadPowerUsage];
}

#pragma mark 搜索

- (void)bcEndSearch {
    [self.searchBar resignFirstResponder];
    self.table.tableHeaderView = nil;
    self.searchText = nil;
    self.searchBar.text = @"";
    _specifiers = nil;
    [self reloadSpecifiers];
    self.rowCount = [self displayRows].count;
}

- (void)bcToggleSearch {
    // 已经展开：再点一次收起并清空关键字。
    if (self.searchBar && self.table.tableHeaderView == self.searchBar) {
        [self bcEndSearch];
        return;
    }
    if (!self.searchBar) {
        UISearchBar *bar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.table.bounds.size.width, 48)];
        bar.delegate = self;
        bar.placeholder = @"搜索进程名";
        bar.searchBarStyle = UISearchBarStyleDefault;
        bar.showsCancelButton = YES;
        bar.autocorrectionType = UITextAutocorrectionTypeNo;
        bar.autocapitalizationType = UITextAutocapitalizationTypeNone;
        self.searchBar = bar;
    }
    self.searchBar.frame = CGRectMake(0, 0, self.table.bounds.size.width, 48);
    self.table.tableHeaderView = self.searchBar;
    [self.searchBar becomeFirstResponder];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    self.searchText = searchText;
    _specifiers = nil;
    [self reloadSpecifiers];
    self.rowCount = [self displayRows].count;
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    [self bcEndSearch];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // 旋转 / 换尺寸时让搜索框跟表格同宽，否则会停在旧宽度。
    if (self.searchBar && self.table.tableHeaderView == self.searchBar) {
        CGFloat w = self.table.bounds.size.width;
        if (w > 0 && fabs(self.searchBar.frame.size.width - w) > 0.5) {
            self.searchBar.frame = CGRectMake(0, 0, w, 48);
            self.table.tableHeaderView = self.searchBar;
        }
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.mode != gProcSortMode) {
        self.mode = gProcSortMode;
        _specifiers = nil;
        [self reloadSpecifiers];
    }
    self.rowCount = [self displayRows].count;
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

- (void)bcLoadPowerUsage {
    if (self.powerLoading) return;
    self.powerLoading = YES;
    NSDictionary *state = BCReadState();
    NSDate *since = [state[@"cycleStart"] isKindOfClass:NSDate.class] ? state[@"cycleStart"] : nil;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *info = BCReadPowerUsage(since);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.powerLoading = NO;
            strongSelf.appMahMap = [info[@"mah"] isKindOfClass:NSDictionary.class] ? info[@"mah"] : @{};
            strongSelf.nodeMahMap = [info[@"nodes"] isKindOfClass:NSDictionary.class] ? info[@"nodes"] : @{};
            strongSelf.powerLogTotal = [info[@"totalMah"] doubleValue];
            strongSelf.powerDisplayMah = [info[@"display"] doubleValue];
            strongSelf.powerAppDisplayMah = [info[@"appDisplay"] doubleValue];
            strongSelf.powerHomeDisplayMah = [info[@"homeDisplay"] doubleValue];
            strongSelf.powerDisplayKnown = [info[@"displayKnown"] boolValue];
            strongSelf->_specifiers = nil;
            [strongSelf reloadSpecifiers];
            strongSelf.rowCount = [strongSelf displayRows].count;
        });
    });
}

- (void)tick {
    [self loadRows];
    NSUInteger shown = [self displayRows].count;
    if (shown != self.rowCount) {
        self.rowCount = shown;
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

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    if ([[spec propertyForKey:@"BatteryCycleKey"] isEqualToString:@"procsort"]) {
        // 同主页面：排序行单独用 PSTableCell，不用 PSStaticTextCell。
        static NSString *identifier = @"BCProcSortRow";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
        if (!cell) {
            cell = [[PSTableCell alloc] initWithStyle:UITableViewCellStyleDefault
                                      reuseIdentifier:identifier
                                            specifier:spec];
        }
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.userInteractionEnabled = YES;
        cell.contentView.userInteractionEnabled = YES;
        [self configureCell:cell atIndexPath:indexPath];
        return cell;
    }
    return [super tableView:tableView cellForRowAtIndexPath:indexPath];
}

- (void)bcInstallSortControlOnCell:(UITableViewCell *)cell {
    UIView *content = cell.contentView;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;
    if ([cell respondsToSelector:@selector(textLabel)]) cell.textLabel.hidden = YES;

    UILabel *title = [content viewWithTag:BCSortTitleTag];
    if (!title) {
        title = [UILabel new];
        title.tag = BCSortTitleTag;
        title.text = @"排序";
        title.font = [UIFont systemFontOfSize:16];
        title.textColor = [UIColor labelColor];
        [content addSubview:title];
    }
    BCPillSwitch *sw = (BCPillSwitch *)[content viewWithTag:BCTagProcSort];
    if (!sw) {
        sw = [[BCPillSwitch alloc] initWithItems:@[@"按时长", @"按耗电"]];
        sw.tag = BCTagProcSort;
        __weak typeof(self) weakSelf = self;
        sw.onChange = ^(NSInteger index) { [weakSelf bcSortChanged:index]; };
        [content addSubview:sw];
    }
    title.hidden = NO;
    sw.hidden = NO;
    sw.selectedIndex = self.mode;

    CGFloat W = content.bounds.size.width;
    CGFloat H = content.bounds.size.height;
    if (W <= 0) W = self.table.bounds.size.width;
    if (H <= 0) H = 48;
    [title sizeToFit];
    title.frame = CGRectMake(16, (H - title.frame.size.height) / 2.0,
                             title.frame.size.width, title.frame.size.height);
    CGFloat x = CGRectGetMaxX(title.frame) + 12;
    sw.frame = CGRectMake(x, (H - 30) / 2.0, MAX(150, W - x - 16), 30);
    [sw setNeedsLayout];
}

- (void)bcSortChanged:(NSInteger)index {
    gProcSortMode = index;
    self.mode = index;
    // 推迟一拍再重建：此刻还在处理分段控件自己的触摸事件。
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf loadRows];
        strongSelf->_specifiers = nil;
        [strongSelf reloadSpecifiers];
        strongSelf.rowCount = [strongSelf displayRows].count;
    });
}

- (void)configureCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];
    if ([key isEqualToString:@"procsort"]) {
        [self bcInstallSortControlOnCell:cell];
        return;
    }
    UIView *staleSwitch = [cell.contentView viewWithTag:BCTagProcSort];
    if (staleSwitch) staleSwitch.hidden = YES;
    UIView *staleTitle = [cell.contentView viewWithTag:BCSortTitleTag];
    if (staleTitle) staleTitle.hidden = YES;
    if (![key hasPrefix:@"app:"] && ![key hasPrefix:@"proc:"] &&
        ![key isEqualToString:@"unaccounted"] && ![key isEqualToString:@"total"]) return;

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

    UILabel *sub = [content viewWithTag:BCTagProcSub];
    if (!sub) {
        sub = [UILabel new];
        sub.tag = BCTagProcSub;
        sub.font = [UIFont systemFontOfSize:11];
        sub.textColor = [UIColor secondaryLabelColor];
        sub.lineBreakMode = NSLineBreakByTruncatingTail;
        [content addSubview:sub];
    }

    UILabel *value = [content viewWithTag:BCTagProcValue];
    if (!value) {
        value = [UILabel new];
        value.tag = BCTagProcValue;
        value.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
        value.textAlignment = NSTextAlignmentRight;
        [content addSubview:value];
    }

    UIView *bar = [content viewWithTag:BCTagProcBar];
    if (!bar) {
        bar = [UIView new];
        bar.tag = BCTagProcBar;
        bar.layer.cornerRadius = 1.5;
        bar.backgroundColor = BCOrange();
        bar.userInteractionEnabled = NO;
        [content addSubview:bar];
    }

    // 两次 tick 之间进程可能已经退出，specifier 还在但 row 没了；
    // 给一个空壳，避免把 0mAh 当成真实数据画出来。
    if (!row) {
        row = @{@"name": spec.name ?: @"", @"run": @0, @"cpu": @(-1),
                @"mah": @(-1), @"app": @NO, @"measured": @NO};
    }

    name.text = row[@"name"];
    name.textColor = ([row[@"app"] boolValue] || [row[@"unaccounted"] boolValue] ||
                      [row[@"total"] boolValue]) ? [UIColor labelColor] : [UIColor secondaryLabelColor];

    double run = [row[@"run"] doubleValue];
    double cpu = [row[@"cpu"] doubleValue];
    double mah = [row[@"mah"] doubleValue];
    BOOL measured = [row[@"measured"] boolValue];
    BOOL unaccounted = [row[@"unaccounted"] boolValue];
    BOOL isTotal = [row[@"total"] boolValue];
    BOOL cpuOK = (cpu >= 0);

    name.font = [UIFont systemFontOfSize:15 weight:isTotal ? UIFontWeightSemibold : UIFontWeightRegular];
    value.font = [UIFont monospacedDigitSystemFontOfSize:15
                                                  weight:isTotal ? UIFontWeightSemibold : UIFontWeightRegular];

    if (isTotal) {
        // 顶部合计：各进程 + 未归类，正好等于本轮放电量，省得自己加。
        sub.text = @"各进程 + 未归类 = 本轮放电（含息屏待机）";
        value.text = mah >= 0 ? [NSString stringWithFormat:@"%.0fmAh", mah] : @"—";
        value.textColor = [UIColor labelColor];
    } else if (unaccounted) {
        // 无进程归属的耗电：两种排序模式下都只显示 mAh，不参与时长排序。
        sub.text = @"屏幕 / 射频 / 内核 / 息屏待机等无进程归属的耗电";
        value.text = mah >= 0 ? [NSString stringWithFormat:@"%.0fmAh", mah] : @"—";
        value.textColor = [UIColor labelColor];
    } else {
        NSString *cpuText = cpuOK ? [NSString stringWithFormat:@"CPU %@", BCClock(cpu)] : @"CPU 不可读";
        NSString *sourceText = measured ? @"实测" : @"估算";
        // 「含屏」= 这行 mAh 里已经按亮屏使用时长摊进了屏幕耗电。
        if ([row[@"screen"] doubleValue] > 0.5) {
            sourceText = [sourceText stringByAppendingString:@"·含屏"];
        }
        if (self.mode == 1) {
            if (mah >= 0) {
                double share = self.totalMah > 0 ? mah / self.totalMah * 100.0 : 0;
                sub.text = [NSString stringWithFormat:@"%@ · 占比 %.0f%% · %@", cpuText, share, sourceText];
            } else {
                sub.text = [NSString stringWithFormat:@"%@ · 运行 %@", cpuText, BCClock(run)];
            }
            if (mah >= 0) {
                value.text = mah < 10 ? [NSString stringWithFormat:@"%.1fmAh", mah]
                                      : [NSString stringWithFormat:@"%.0fmAh", mah];
                value.textColor = [UIColor labelColor];
            } else {
                value.text = @"—";
                value.textColor = [UIColor tertiaryLabelColor];
            }
        } else {
            sub.text = (mah >= 0)
                ? [NSString stringWithFormat:@"%@ · %.0fmAh %@", cpuText, mah, sourceText]
                : cpuText;
            value.text = BCClock(run);
            value.textColor = [UIColor labelColor];
        }
    }
    [value sizeToFit];

    CGFloat vw = MIN(value.frame.size.width, W * 0.42);
    value.frame = CGRectMake(W - 32 - vw, (H - 18) / 2.0 - 6, vw, 18);
    name.frame = CGRectMake(32, 8, MAX(60, W - 32 - vw - 40), 18);
    sub.frame = CGRectMake(32, 27, MAX(60, W - 32 - vw - 40), 14);

    CGFloat frac = 0;
    if (row && !unaccounted && !isTotal) {
        if (self.mode == 1 && mah >= 0) frac = self.maxMah > 0 ? mah / self.maxMah : 0;
        else if (self.mode == 0) frac = self.maxRun > 0 ? run / self.maxRun : 0;
    }
    CGFloat barW = MAX(0, W - 64);
    bar.hidden = unaccounted || isTotal || (frac <= 0.001);
    bar.frame = CGRectMake(32, H - 8, MAX(4, barW * MIN(1.0, frac)), 3);
    bar.backgroundColor = [row[@"app"] boolValue] ? BCOrange() : [UIColor systemGray3Color];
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
@property(nonatomic,strong) BCTopHeaderView *topHeader;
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

    // 亮屏 / 息屏 / 合计三行已经挪到顶部统计卡里（tableHeaderView），
    // 这里不再作为 specifier 重复出现。
    // 充电记录是独立页，入口放最上面，新功能不用往下翻。
    [items addObject:[PSSpecifier groupSpecifierWithName:@"充电"]];
    PSSpecifier *charge = [PSSpecifier preferenceSpecifierNamed:@"充电记录"
                                                         target:self
                                                            set:NULL
                                                            get:NULL
                                                         detail:[BCChargeController class]
                                                           cell:PSLinkCell
                                                           edit:Nil];
    [items addObject:charge];

    [self buildAppRows];
    PSSpecifier *appGroup = [PSSpecifier groupSpecifierWithName:@"应用使用"];
    [items addObject:appGroup];

    // 排序：自绘胶囊控件放在「应用使用」第一行，点哪边切哪边。
    PSSpecifier *sortSpec = [PSSpecifier preferenceSpecifierNamed:@"排序"
                                                           target:self
                                                              set:NULL
                                                              get:NULL
                                                           detail:Nil
                                                             cell:PSStaticTextCell
                                                             edit:Nil];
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
            // 方案 C 双条并列行更高；「其他进程」只做入口，保持单行高。
            CGFloat h = [row[@"other"] boolValue] ? 54 : 78;
            [spec setProperty:@(h) forKey:@"height"];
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
                           @[@"diagRestart", @"本轮启动"],
                           @[@"diagHeartbeat", @"最近心跳"],
                           @[@"diagCPU", @"CPU 采集"],
                           @[@"diagProc", @"进程识别"],
                           @[@"diagBattery", @"电池容量 / 剩余"],
                           @[@"diagPowerLog", @"PowerLog"],
                           @[@"diagScreen", @"屏幕分摊"],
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
    self.title = @"电池周期";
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
    [self buildAppRows];        // 先按新顺序算好，-specifiers 才会用新数组
    _specifiers = nil;
    [self reloadSpecifiers];
    self.specifierAppCount = self.appRows.count;
    [self refreshValues];
    self.sortReloading = NO;
}

// 设置 bundle 里的插件图标，供顶部信息卡使用。
- (UIImage *)bcSettingsIcon {
    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    NSString *path = [bundle pathForResource:@"icon@3x" ofType:@"png"];
    if (!path) path = [bundle pathForResource:@"icon" ofType:@"png"];
    return path ? [UIImage imageWithContentsOfFile:path] : nil;
}

// 分组卡片真正的左右边界：直接用第一行 cell 的 frame，而不是猜
// layoutMargins。0.4.5 用 layoutMargins 算出来的顶图比下面宽了 20pt，
// 现在两者严格同宽同起点，换机型 / 横屏也不会错位。
- (CGRect)bcGroupCardFrame {
    if ([self.table numberOfSections] > 0 && [self.table numberOfRowsInSection:0] > 0) {
        CGRect rect = [self.table rectForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
        if (rect.size.width > 120) return rect;
    }
    CGFloat width = self.table.bounds.size.width;
    CGFloat inset = self.table.layoutMargins.left;
    if (inset <= 0) inset = 16;
    return CGRectMake(inset, 0, MAX(0, width - inset * 2), 0);
}

- (void)buildHeader {
    CGFloat width = self.table.bounds.size.width;
    if (width <= 0) width = [UIScreen mainScreen].bounds.size.width;
    CGRect group = [self bcGroupCardFrame];

    BCTopHeaderView *top = [[BCTopHeaderView alloc] initWithFrame:CGRectZero];
    top.insetX = group.origin.x;
    [top setIconImage:[self bcSettingsIcon]];
    self.topHeader = top;
    self.headerView = top.stat;

    CGFloat headerH = top.contentHeight + 12;
    top.frame = CGRectMake(0, 0, width, headerH);
    self.table.tableHeaderView = top;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    BCTopHeaderView *top = self.topHeader;
    CGFloat width = self.table.bounds.size.width;
    if (!top || width <= 0) return;

    CGRect group = [self bcGroupCardFrame];
    top.insetX = group.origin.x;
    CGFloat headerH = top.contentHeight + 12;
    if (fabs(top.frame.size.height - headerH) > 0.5 ||
        fabs(top.frame.size.width - width) > 0.5) {
        top.frame = CGRectMake(0, 0, width, headerH);
        self.table.tableHeaderView = top;
    } else {
        [top setNeedsLayout];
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

// 本轮开始 / 结束统一显示「2026年12月2日 23:38」，不再跟着系统区域
// 变成 2/12/26 这种看不出年月日的短格式。
- (NSString *)stringForDate:(NSDate *)date {
    if (![date isKindOfClass:NSDate.class]) return @"尚无记录";
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        formatter.dateFormat = @"yyyy年M月d日 HH:mm";
    });
    return [formatter stringFromDate:date];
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
    double value = BCTotalDischargeMah(d);
    if (value > 0) return value;
    // PowerLog 能量总和（单位 1/1000 mAh）兜底，读得到才用。
    if (self.powerLogTotalMah > 0) return self.powerLogTotalMah;
    return 0;
}

- (double)batteryCapacityMah {
    if (_batteryCapacityMah < 100) {
        _batteryCapacityMah = BCCapacityFromState(BCReadState());
    }
    return _batteryCapacityMah >= 100 ? _batteryCapacityMah : 0;
}

#pragma mark - 排序

- (void)buildAppRows {
    NSDictionary *d = BCReadState();
    NSDictionary *run = [d[@"appRun"] isKindOfClass:NSDictionary.class] ? d[@"appRun"] : @{};
    NSDictionary *runOn = [d[@"appRunOn"] isKindOfClass:NSDictionary.class] ? d[@"appRunOn"] : @{};
    NSDictionary *runOff = [d[@"appRunOff"] isKindOfClass:NSDictionary.class] ? d[@"appRunOff"] : @{};
    NSDictionary *seen = [d[@"appSeen"] isKindOfClass:NSDictionary.class] ? d[@"appSeen"] : @{};
    NSDictionary *names = [d[@"appNames"] isKindOfClass:NSDictionary.class] ? d[@"appNames"] : @{};
    NSDictionary *cpus = [d[@"appCPU"] isKindOfClass:NSDictionary.class] ? d[@"appCPU"] : @{};
    NSArray *running = [d[@"appRunning"] isKindOfClass:NSArray.class] ? d[@"appRunning"] : @[];
    BOOL screenOnNow = [d[@"screenOnNow"] isKindOfClass:NSNumber.class] ? [d[@"screenOnNow"] boolValue] : YES;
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
        double onSec = [runOn[bid] doubleValue];
        double offSec = [runOff[bid] doubleValue];
        double sec = [run[bid] doubleValue];
        if ([running containsObject:bid]) {
            double stamp = [seen[bid] doubleValue];
            if (stamp > 0) {
                double extra = MIN(12.0, MAX(0.0, now - stamp));
                sec += extra;
                // 外推的增量按「当前屏幕状态」归到亮 / 暗，亮暗数字也跟着秒表走。
                if (screenOnNow) onSec += extra; else offSec += extra;
            }
        }
        if (sec < 1.0) continue;
        [items addObject:@{@"bid": bid, @"sec": @(sec), @"onSec": @(onSec), @"offSec": @(offSec)}];
    }

    double maxSec = 0;
    for (NSDictionary *item in items) {
        double t = [item[@"onSec"] doubleValue] + [item[@"offSec"] doubleValue];
        if (t > maxSec) maxSec = t;
    }

    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *item in items) {
        NSString *bid = item[@"bid"];
        double sec = [item[@"sec"] doubleValue];
        double onSec = [item[@"onSec"] doubleValue];
        double offSec = [item[@"offSec"] doubleValue];
        double pct = -1;
        NSNumber *fromLog = [power[bid] isKindOfClass:NSNumber.class] ? power[bid] : nil;
        if (fromLog) {
            pct = fromLog.doubleValue;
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
        NSString *name = [names[bid] isKindOfClass:NSString.class] ? names[bid] : nil;
        [rows addObject:@{@"bid": bid,
                          @"name": name.length ? name : bid,
                          @"sec": @(sec),
                          @"onSec": @(onSec),
                          @"offSec": @(offSec),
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
    // 「其他进程」点进去的明细页列出了本轮所有进程（含应用），
    // 所以这一行的耗电应等于本轮全部放电量，而不是「扣除应用后的剩余」。
    // 否则「其他进程 + 应用」会和「本轮放电」对不上。
    double otherPct = -1;
    double otherMah = -1;
    double otherTotal = totalMah > 0 ? totalMah : self.powerLogTotalMah;
    if (otherTotal > 0) {
        otherPct = 1.0;
        otherMah = otherTotal;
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
        // 这一行以前写「成功 309 / 失败 0 / 受限 0」，长度超过半屏，
        // 会和左边的「CPU 采集」压在一起并冲出卡片。改成 成功/失败/受限 三段数字。
        cpuText = [NSString stringWithFormat:@"%@ · %@/%@/%@",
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
            // 附上全表行数，一眼看出是「表空」还是「时间窗口没对上」。
            NSNumber *tr = self.powerInfo[@"tableRows"];
            plText = (tr && tr.integerValue >= 0)
                ? [NSString stringWithFormat:@"%@（全表 %@ 行）", err, tr]
                : err;
        } else {
            NSInteger plRows = [self.powerInfo[@"rows"] integerValue];
            plText = plRows > 0
                ? [NSString stringWithFormat:@"已连接 · 能量记录 %ld 条", (long)plRows]
                : @"已连接 · 暂无能量记录";
        }
    }

    // 与列表、总耗电用同一套口径，避免诊断数字和界面数字打架。
    double cycleMah = [self totalDischargeMah:d];
    NSString *mahText = @"暂无记录";
    if (cycleMah > 0 && cap > 100 && pct >= 0) {
        double startPctHere = [d[@"cycleStartPercent"] doubleValue];
        if (startPctHere > pct) {
            mahText = [NSString stringWithFormat:@"%.0fmAh（掉电 %.0f%% × %.0fmAh）",
                       cycleMah, startPctHere - pct, cap];
        } else {
            mahText = [NSString stringWithFormat:@"%.0fmAh", cycleMah];
        }
    } else if (cycleMah > 0) {
        mahText = [NSString stringWithFormat:@"%.0fmAh", cycleMah];
    }

    // 上次拔线时的电量。老数据里可能没有这个键，显示 — 而不是 0%。
    double startPct = [d[@"cycleStartPercent"] doubleValue];
    NSString *startPctText = (startPct > 0 && startPct <= 100)
        ? [NSString stringWithFormat:@"%.0f%%", startPct] : @"—";

    // SpringBoard 每重启（注销）一次加一。配合「本轮开始」一起看：
    // 开始时间没变，就说明注销没有把本轮清空。
    NSInteger restarts = [d[@"resumeCount"] integerValue];
    NSString *restartText = restarts > 0
        ? [NSString stringWithFormat:@"本轮第 %ld 次（未重置）", (long)(restarts + 1)]
        : @"本轮第 1 次";

    // 亮屏 / 息屏 / 合计：只显示时长，占比交给下面的短进度条。
    double total = on + off;

    // 屏幕分摊状态：有没有从 PowerLog 里认出屏幕这个硬件节点。
    NSString *screenText = @"—";
    if (self.powerInfo) {
        screenText = [self.powerInfo[@"displayKnown"] boolValue]
            ? @"已接入 · 按使用时长摊给 App"
            : @"未找到屏幕节点（不摊）";
    }

    self.values = @{
        @"screenOnSeconds": @{@"t": @"亮屏", @"v": [self clock:on], @"c": [UIColor labelColor], @"ic": BCSunYellow()},
        @"screenOffSeconds": @{@"t": @"息屏", @"v": [self clock:off], @"c": [UIColor labelColor], @"ic": BCNightBlue()},
        @"totalSeconds": @{@"t": @"合计", @"v": [self clock:total], @"c": [UIColor labelColor], @"ic": BCNeutral()},
        @"active": @{@"t": @"统计状态", @"v": status, @"c": [UIColor secondaryLabelColor], @"d": dotColor},
        @"screenState": @{@"t": @"采样状态", @"v": screen, @"c": [UIColor secondaryLabelColor]},
        @"lastCharging": @{@"t": @"电源状态",
                           @"v": [NSString stringWithFormat:@"%@ · %@", charging ? @"充电中" : @"未充电", level],
                           @"c": [UIColor secondaryLabelColor]},
        @"cycleStart": @{@"t": @"本轮开始", @"v": [self stringForDate:d[@"cycleStart"]], @"c": [UIColor secondaryLabelColor]},
        @"cycleStartLevel": @{@"t": @"拔电电量", @"v": startPctText, @"c": [UIColor secondaryLabelColor]},
        @"cycleEnd": @{@"t": @"本轮结束", @"v": [self stringForDate:d[@"cycleEnd"]], @"c": [UIColor secondaryLabelColor]},
        @"appEmpty": @{@"t": @"还没有应用使用记录", @"v": @"", @"c": [UIColor secondaryLabelColor]},
        @"diagVersion": @{@"t": @"插件版本", @"v": @"2.1-6", @"c": [UIColor secondaryLabelColor]},
        @"diagRestart": @{@"t": @"本轮启动", @"v": restartText, @"c": [UIColor secondaryLabelColor]},
        @"diagHeartbeat": @{@"t": @"最近心跳", @"v": hbText, @"c": [UIColor secondaryLabelColor]},
        @"diagCPU": @{@"t": @"CPU 采集", @"v": cpuText, @"c": [UIColor secondaryLabelColor]},
        @"diagProc": @{@"t": @"进程识别", @"v": procText, @"c": [UIColor secondaryLabelColor]},
        @"diagBattery": @{@"t": @"电池容量 / 剩余", @"v": batText, @"c": [UIColor secondaryLabelColor]},
        @"diagPowerLog": @{@"t": @"PowerLog", @"v": plText, @"c": [UIColor secondaryLabelColor]},
        @"diagScreen": @{@"t": @"屏幕分摊", @"v": screenText, @"c": [UIColor secondaryLabelColor]},
        @"diagMah": @{@"t": @"本轮放电", @"v": mahText, @"c": [UIColor secondaryLabelColor]}
    };

    // 三行统计与短进度条都在顶部统计卡里，这里一并刷新。
    [self.headerView updateStats:@[
        @{@"t": @"亮屏", @"v": [self clock:on], @"c": [UIColor labelColor], @"ic": BCSunYellow(), @"icon": @"sun.max.fill"},
        @{@"t": @"息屏", @"v": [self clock:off], @"c": [UIColor labelColor], @"ic": BCNightBlue(), @"icon": @"moon.fill"},
        @{@"t": @"合计", @"v": [self clock:total], @"c": [UIColor labelColor], @"ic": BCNeutral(), @"icon": @"timer"}
    ]];
    [self.headerView.rings updateOnFraction:(total > 0 ? on / total : 0.5)];

    // 状态行直接贴在横柱条下面，不再单占一个分组。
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
    if ([key isEqualToString:@"sort"]) {
        // 排序行也用自己的 cell，别用 PSStaticTextCell —— 那种 cell 是「静态文本」，
        // 在 Preferences 里本来就不为交互设计，之前的控件点不动很可能就是它。
        static NSString *sortIdentifier = @"BCSortRow";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:sortIdentifier];
        if (!cell) {
            cell = [[PSTableCell alloc] initWithStyle:UITableViewCellStyleDefault
                                      reuseIdentifier:sortIdentifier
                                            specifier:spec];
        }
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.userInteractionEnabled = YES;
        cell.contentView.userInteractionEnabled = YES;
        [self configureCell:cell atIndexPath:indexPath];
        return cell;
    }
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
        // 主页面刚读过的 PowerLog 结果直接带过去，进程页不用再查一次库。
        vc.appMahMap = self.powerMahMap ?: @{};
        vc.nodeMahMap = [self.powerInfo[@"nodes"] isKindOfClass:NSDictionary.class]
                        ? self.powerInfo[@"nodes"] : @{};
        vc.powerLogTotal = self.powerLogTotalMah;
        vc.powerDisplayMah = [self.powerInfo[@"display"] doubleValue];
        vc.powerAppDisplayMah = [self.powerInfo[@"appDisplay"] doubleValue];
        vc.powerHomeDisplayMah = [self.powerInfo[@"homeDisplay"] doubleValue];
        vc.powerDisplayKnown = [self.powerInfo[@"displayKnown"] boolValue];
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

// 排序行的安装：无论 Preferences 给出哪种 cell，都保证「排序」标题
// 和自绘胶囊出现、能点。胶囊只在第一次安装，之后每秒刷新只改选中态。
- (void)bcInstallSortControlOnCell:(UITableViewCell *)cell {
    UIView *content = cell.contentView;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;
    if ([cell respondsToSelector:@selector(textLabel)]) cell.textLabel.hidden = YES;

    UILabel *title = [content viewWithTag:BCSortTitleTag];
    if (!title) {
        title = [UILabel new];
        title.tag = BCSortTitleTag;
        title.text = @"排序";
        title.font = [UIFont systemFontOfSize:16];
        title.textColor = [UIColor labelColor];
        [content addSubview:title];
    }

    BCPillSwitch *sw = (BCPillSwitch *)[content viewWithTag:BCSortSegmentTag];
    if (!sw) {
        sw = [[BCPillSwitch alloc] initWithItems:@[@"按时间", @"按耗电"]];
        sw.tag = BCSortSegmentTag;
        __weak typeof(self) weakSelf = self;
        sw.onChange = ^(NSInteger index) { [weakSelf bcSortControlChanged:index]; };
        [content addSubview:sw];
    }
    title.hidden = NO;
    sw.hidden = NO;
    sw.selectedIndex = BCReadSortMode();

    CGFloat W = content.bounds.size.width;
    CGFloat H = content.bounds.size.height;
    if (W <= 0) W = self.table.bounds.size.width;
    if (H <= 0) H = 48;
    [title sizeToFit];
    title.frame = CGRectMake(16, (H - title.frame.size.height) / 2.0,
                             title.frame.size.width, title.frame.size.height);
    CGFloat x = CGRectGetMaxX(title.frame) + 12;
    sw.frame = CGRectMake(x, (H - 30) / 2.0, MAX(150, W - x - 16), 30);
    [sw setNeedsLayout];
}

- (void)bcSortControlChanged:(NSInteger)index {
    if (BCReadSortMode() == index) return;
    BCWriteSortMode(index);
    [[NSNotificationCenter defaultCenter] postNotificationName:BCSortChangedNotification object:nil];
}

- (void)configureCell:(UITableViewCell *)cell atIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndexPath:indexPath];
    // 分段控件由 Preferences 自己排版，别在上面叠自定义 label
    if (spec.cellType == PSSegmentCell) return;

    NSString *key = [spec propertyForKey:@"BatteryCycleKey"];

    // 排序行：无论 cell 是什么类，都把自绘胶囊装上去。
    if ([key isEqualToString:@"sort"]) {
        [self bcInstallSortControlOnCell:cell];
        return;
    }

    // PSStaticTextCell 是复用的：这一行如果拿到的 cell 之前装过排序控件，
    // 先把它藏起来，免得胶囊跑到「亮屏」「诊断」这些行上。
    UIView *staleSwitch = [cell.contentView viewWithTag:BCSortSegmentTag];
    if (staleSwitch) staleSwitch.hidden = YES;
    UIView *staleTitle = [cell.contentView viewWithTag:BCSortTitleTag];
    if (staleTitle) staleTitle.hidden = YES;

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
    // 标题过长时先缩字，再不行就截断，绝不让它把数值挤出卡片。
    title.adjustsFontSizeToFitWidth = YES;
    title.minimumScaleFactor = 0.8;
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    title.numberOfLines = 1;
    [title sizeToFit];

    // 标题起点：有图标从 72 开始，没图标从 32 开始。下面给数值算可用宽度时
    // 必须用这个真实起点 —— 以前按 0 算，长数值会往左顶进标题，并冲出卡片。
    BOOL bcHasIcon = ([spec propertyForKey:@"BatteryCycleIcon"] != nil);
    CGFloat bcTitleX = bcHasIcon ? 72.0 : 32.0;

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

    // 标题最多占卡片 46%，剩下留给数值，中间固定留 12pt 间距。
    CGFloat titleW = title.frame.size.width;
    CGFloat titleBudget = MIN(titleW, W * 0.46);
    CGFloat maxVW = MAX(64.0, W - 32 - (bcTitleX + titleBudget) - 12);
    CGSize fit = [value sizeThatFits:CGSizeMake(maxVW, H)];
    CGFloat vw = MIN(fit.width, maxVW);
    CGFloat vx = W - 32 - vw;
    value.frame = CGRectMake(vx, (H - fit.height) / 2.0, vw, fit.height);

    // 标题最终宽度：到数值左边再留 8pt 为止，超出部分缩字/截断，不会压住数值。
    CGFloat bcTitleW = MIN(titleW, MAX(0, vx - bcTitleX - 8));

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
        title.frame = CGRectMake(72, (H - title.frame.size.height) / 2.0, bcTitleW, title.frame.size.height);
    } else {
        if (iconBox) iconBox.hidden = YES;
        title.frame = CGRectMake(32, (H - title.frame.size.height) / 2.0, bcTitleW, title.frame.size.height);
    }
}
@end
