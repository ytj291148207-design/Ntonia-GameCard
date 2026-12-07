#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <errno.h>
#import <math.h>
#import <sqlite3.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSViewController.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>
#import "BCTheme.h"

// 充电记录页在 ChargeUI.m 里实现，这里只需要类名能参与 specifier 的 detail 字段。
@interface BCChargeController : PSViewController
@end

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

// 本轮放电量的来源。诊断行要按来源写括号，不能再出现「数字 2mAh、
// 括号里写掉电 7% × 4393mAh」这种自相矛盾的句子。
typedef NS_ENUM(NSInteger, BCDischargeSource) {
    BCDischargeNone = 0,
    BCDischargePercent,     // 电量差 × 容量
    BCDischargeGauge,       // 库仑计残量差（只用于还没掉到 1% 的那一段）
};

// 本轮放电量（mAh）：
//   ① 已经掉了 1% 以上：一律用「电量差 × 容量」。百分比只在整数位跳，但它是
//      系统里唯一不会回跳的累计量；库仑计残量在温度变化、校准时会上下漂几十
//      mAh，拿它做差值就会出现「312 → 298 → 320」这种来回跳。
//   ② 还没掉满 1%（刚拔线那几十分钟）：用库仑计差值补这一段，取整到 5mAh，
//      否则每 5 秒 ±2mAh 的噪声也会让数字抖。
// 主页面、进程页、诊断行都走这一个式子，避免三处数字互相打架。
static double BCDischargeMah(NSDictionary *d, BCDischargeSource *source) {
    if (source) *source = BCDischargeNone;

    double cap = BCCapacityFromState(d);
    double startPct = [d[@"cycleStartPercent"] doubleValue];
    double curPct = [d[@"lastBatteryPercent"] doubleValue];
    double startMah = [d[@"cycleStartMah"] doubleValue];
    double lastMah = [d[@"lastRemainingMah"] doubleValue];

    // 已经掉了至少 1%：只走百分比口径。容量读不到就返回 0，绝不拿库仑计去
    // 覆盖一整段掉电——那样一旦残量跳变，又会回到几千 mAh 的老问题。
    if (startPct > 0 && startPct <= 100 && curPct >= 0 && curPct <= 100 && startPct > curPct) {
        if (cap < 100) return 0;
        if (source) *source = BCDischargePercent;
        return MIN(cap, (startPct - curPct) / 100.0 * cap);
    }

    // 百分比还没跳：只接受「不到 1% 对应容量」这一小段。更大说明起点是脏的
    // （3.5 早期会在 SpringBoard 重启后补记起点，差值只剩个位数）。
    if (startMah > 100 && lastMah > 100 && startMah > lastMah) {
        double diff = startMah - lastMah;
        if (diff > 0 && (cap < 100 || diff < cap * 0.02)) {
            if (source) *source = BCDischargeGauge;
            return MAX(1.0, round(diff / 5.0) * 5.0);
        }
    }
    return 0;
}

static double BCTotalDischargeMah(NSDictionary *d) {
    return BCDischargeMah(d, NULL);
}

// 分组表格的圆角是系统画在 backgroundView 上的：直接改 cell.backgroundColor
// 会把圆角盖成直角，所以改 backgroundView 的底色。系统在 layout 时会把
// backgroundView 裁成圆角，首行上圆角、末行下圆角都保留。
static void BCStyleGlassCell(UITableViewCell *cell) {
    if (!cell) return;
    // 只改系统 backgroundView 的底色，不动它的 frame 和圆角——
    // 首行上圆角、末行下圆角都是系统在 layout 时画上去的，自己换一个
    // backgroundView 会把这些圆角抹平，整组变成方块。
    if (cell.backgroundView) {
        cell.backgroundView.backgroundColor = BCThemeGlass();
    } else {
        cell.backgroundColor = BCThemeGlass();
    }
    cell.contentView.backgroundColor = [UIColor clearColor];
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
// 能量表里按硬件拆分的列（RootNodeID：屏幕、CPU、GPU、基带…）。
// iOS 12 之后的 PLAccountingOperator_Aggregate_RootNodeEnergy 每行是
// 「某个节点 × 某个硬件」的能耗，有了它才能把屏幕那部分单独拎出来。
static NSString *gPLRootCol = nil;
// 屏幕能耗在库里有两种记法，机型/系统版本不一样：
//   A. 硬件维度：每行是「App × 硬件」，屏幕那几行 RootNodeID = 屏幕节点编号；
//   B. 独立节点：屏幕就是 Nodes 表里一行（Name=Display），电全记在它自己名下。
// 编号（10 是常见值）并不通用，所以先按名字找到 Display 节点，再拿它的
// ID / NodeID 分别去试，哪一列能查出能量就用哪一列。两个都记下来：
static long long gPLDisplayRootValue = -1;  // A：energy.RootNodeID 里代表屏幕的值
static long long gPLDisplayOwnNode = -1;    // B：energy.NodeID 里屏幕自己那一行
static NSString *gPLDisplaySource = nil;    // 诊断用：最终认的是哪一种
static NSString *gPLNodeNumCol = nil;       // Nodes.NodeID（语义编号，和 ID 不是一回事）
static NSString *gPLSchemaError = nil;
static NSString *gPLDisplayReason = nil;    // 诊断页用：为什么没接入
// 老系统 / 部分机型把屏幕固定成 10 号，名字查不到时用它兜底。
static const long long BCPLRootNodeDisplay = 10;
// 射频（Wi-Fi / 蜂窝 / 基带 / 蓝牙）和屏幕是同一张能量表的同一个硬件维度，
// 但名字各机型差异大，而且常常不止一个节点（WiFi 与 Baseband 分开记），
// 所以认出来的值存成集合而不是单个编号。两种记法都保留，可能同时存在。
static NSSet<NSNumber *> *gPLRadioRootValues = nil;   // A：RootNodeID 里代表射频的值
static NSSet<NSNumber *> *gPLRadioOwnNodes  = nil;    // B：独立射频节点的 NodeID
static NSString *gPLRadioSource = nil;                // 诊断用：认出的是哪一种
static NSString *gPLRadioReason = nil;                // 诊断用：为什么没接入
static NSArray<NSString *> *gPLRadioNames = nil;      // 诊断用：认出的节点名
// App 前台亮屏时长的系统记录表。PowerLog 自己就按 App 记了 ScreenOnTime，
// 比 SpringBoard 每 5 秒轮询 isFrontmost 更准，也不受私有属性改名影响。
static NSString *gPLAppTimeTable = nil, *gPLAppTimeBundle = nil;
static NSString *gPLAppTimeScreenOn = nil, *gPLAppTimeStamp = nil;

// 某一列等于某个值的能量合计，用来试探屏幕到底记在哪个编号下。
// 只要表里有过非零行就说明这个编号认对了，不看当前时间窗口。
static double BCPowerLogSumEnergy(sqlite3 *db, NSString *table, NSString *energyCol,
                                  NSString *whereCol, long long value) {
    if (!table.length || !energyCol.length || !whereCol.length) return 0;
    // CAST 是为了兼容把编号存成 TEXT 的库版本：'10' = 10 在 TEXT 亲和性下为假。
    NSString *sql = [NSString stringWithFormat:
                     @"SELECT SUM(%@) FROM %@ WHERE CAST(%@ AS INTEGER) = ? AND %@ > 0",
                     BCQuotedIdentifier(energyCol), BCQuotedIdentifier(table),
                     BCQuotedIdentifier(whereCol), BCQuotedIdentifier(energyCol)];
    sqlite3_stmt *stmt = NULL;
    double sum = 0;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(stmt, 1, value);
        if (sqlite3_step(stmt) == SQLITE_ROW) sum = sqlite3_column_double(stmt, 0);
        sqlite3_finalize(stmt);
    }
    return sum;
}

// 节点表里名字像屏幕的行。硬件节点历史上叫 Display / Backlight / MainDisplay，
// 用 LIKE 兜住；返回每行的主键 ID、语义 NodeID 和名字。
static NSArray<NSDictionary *> *BCPowerLogDisplayNodes(sqlite3 *db, NSString *table,
                                                       NSString *pkCol, NSString *numCol,
                                                       NSString *nameCol) {
    if (!table.length || !pkCol.length || !nameCol.length) return @[];
    NSString *numSel = numCol.length ? BCQuotedIdentifier(numCol) : @"NULL";
    // 排除带点/冒号的名字：那些是 App / 守护进程节点（com.xxx.display 之类），
    // 不是硬件节点，误认成屏幕会把整个 App 的耗电都当成屏幕电。
    NSString *sql = [NSString stringWithFormat:
        @"SELECT %@, %@, %@ FROM %@ WHERE (lower(%@) LIKE '%%display%%' "
         "OR lower(%@) LIKE '%%backlight%%') AND instr(%@, '.') = 0 "
         "AND instr(%@, ':') = 0 LIMIT 12",
        BCQuotedIdentifier(pkCol), numSel, BCQuotedIdentifier(nameCol),
        BCQuotedIdentifier(table), BCQuotedIdentifier(nameCol), BCQuotedIdentifier(nameCol),
        BCQuotedIdentifier(nameCol), BCQuotedIdentifier(nameCol)];
    NSMutableArray *out = [NSMutableArray array];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            long long pk = sqlite3_column_int64(stmt, 0);
            long long num = (sqlite3_column_type(stmt, 1) == SQLITE_NULL)
                ? -1 : sqlite3_column_int64(stmt, 1);
            const unsigned char *n = sqlite3_column_text(stmt, 2);
            NSString *name = n ? [NSString stringWithUTF8String:(const char *)n] : @"";
            if (pk > 0) [out addObject:@{@"pk": @(pk), @"num": @(num), @"name": name ?: @""}];
        }
        sqlite3_finalize(stmt);
    }
    return out;
}

// 射频硬件节点在节点表里的名字，各机型 / 系统版本差异很大：
//   WiFi / WLAN / AppleBCMWLAN / Cellular / Baseband / BB / Modem / Radio /
//   Bluetooth / Telephony / LTE …
// 只能像屏幕那样按名字找。这里只认「明显是硬件」的名字：带域名、冒号、斜杠、
// 空格的是 App 或守护进程节点，一律排除；wifid、networkd、apsd 这类以 d 结尾
// 的短守护进程名也要排除，否则会把某个进程的全部耗电当成射频电。
static BOOL BCIsRadioHardwareName(NSString *name) {
    NSString *s = name.lowercaseString;
    if (!s.length || s.length > 40) return NO;
    if ([s containsString:@"."] || [s containsString:@":"] || [s containsString:@"/"] ||
        [s containsString:@" "]) return NO;
    if ([s hasPrefix:@"app"] || [s hasPrefix:@"daemon"] || [s hasPrefix:@"service"]) return NO;
    if ([s isEqualToString:@"bb"]) return YES;   // 基带常用缩写，精确认
    static NSArray *keys = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[@"wifi", @"wlan", @"cellular", @"baseband", @"modem",
                 @"radio", @"bluetooth", @"telephony", @"lte"];
    });
    BOOL hit = NO;
    for (NSString *k in keys) {
        if ([s containsString:k]) { hit = YES; break; }
    }
    if (!hit) return NO;
    // wifid / networkd / apsd：守护进程，不是硬件根节点。
    if ([s hasSuffix:@"d"] && s.length <= 10) return NO;
    return YES;
}

static NSArray<NSDictionary *> *BCPowerLogRadioNodes(sqlite3 *db, NSString *table,
                                                     NSString *pkCol, NSString *numCol,
                                                     NSString *nameCol) {
    if (!table.length || !pkCol.length || !nameCol.length) return @[];
    NSString *n = BCQuotedIdentifier(nameCol);
    NSString *numSel = numCol.length ? BCQuotedIdentifier(numCol) : @"NULL";
    NSArray *keys = @[@"wifi", @"wlan", @"cellular", @"baseband", @"modem",
                      @"radio", @"bluetooth", @"telephony", @"lte"];
    NSMutableArray *conds = [NSMutableArray array];
    for (NSString *k in keys) {
        [conds addObject:[NSString stringWithFormat:@"lower(%@) LIKE '%%%@%%'", n, k]];
    }
    [conds addObject:[NSString stringWithFormat:@"lower(%@) = 'bb'", n]];
    NSString *sql = [NSString stringWithFormat:
        @"SELECT %@, %@, %@ FROM %@ WHERE (%@) "
         "AND instr(%@, '.') = 0 AND instr(%@, ':') = 0 AND instr(%@, '/') = 0 LIMIT 40",
        BCQuotedIdentifier(pkCol), numSel, n, BCQuotedIdentifier(table),
        [conds componentsJoinedByString:@" OR "], n, n, n];
    NSMutableArray *out = [NSMutableArray array];
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            long long pk = sqlite3_column_int64(stmt, 0);
            long long num = (sqlite3_column_type(stmt, 1) == SQLITE_NULL)
                ? -1 : sqlite3_column_int64(stmt, 1);
            const unsigned char *t = sqlite3_column_text(stmt, 2);
            NSString *name = t ? [NSString stringWithUTF8String:(const char *)t] : @"";
            if (pk > 0 && BCIsRadioHardwareName(name)) {
                [out addObject:@{@"pk": @(pk), @"num": @(num), @"name": name ?: @""}];
            }
        }
        sqlite3_finalize(stmt);
    }
    return out;
}

static BOOL BCDetectPowerLogSchema(sqlite3 *db) {
    NSTimeInterval now = [NSDate.date timeIntervalSince1970];
    if (gPLSchemaReady && now - gPLSchemaStamp < 300) return gPLSchemaValid;
    gPLSchemaReady = YES;
    gPLSchemaStamp = now;
    gPLSchemaValid = NO;
    gPLSchemaError = nil;
    gPLAppTimeTable = nil; gPLAppTimeBundle = nil;
    gPLAppTimeScreenOn = nil; gPLAppTimeStamp = nil;
    gPLRadioRootValues = nil; gPLRadioOwnNodes = nil;
    gPLRadioSource = nil; gPLRadioReason = nil; gPLRadioNames = nil;

    NSString *bestEnergyTable = nil, *bestEnergyCol = nil, *bestTimeCol = nil, *bestNodeFK = nil;
    NSString *bestNodeTable = nil, *bestNodePK = nil, *bestNameCol = nil, *bestRootCol = nil;
    NSString *bestNodeNumCol = nil;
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
        // 语义编号。老代码把 RootNodeID 当成它，实际两者可能一个是主键、
        // 一个是编号，探测屏幕时两个都要试。
        NSString *num = BCColumnExact(cols, @"NodeID");
        if (!num) num = BCColumnContaining(cols, @"nodeid", nil);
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
                bestNodeNumCol = num;
            }
        }

        // App 前台亮屏时长：表名历史上是 PLAppTimeService_Aggregate_AppRunTime，
        // 列是 BundleID / ScreenOnTime / timestamp。这是系统自己按 App 记的，
        // 比 SpringBoard 每 5 秒轮询 isFrontmost 更稳，用作分摊权重的兜底。
        if ([lower containsString:@"appruntime"] || [lower containsString:@"apptime"]) {
            NSString *bid = BCColumnExact(cols, @"BundleID");
            if (!bid) bid = BCColumnContaining(cols, @"bundleid", nil);
            NSString *son = BCColumnContaining(cols, @"screenon", nil);
            NSString *ats = BCColumnExact(cols, @"timestamp");
            if (bid && son && ats) {
                gPLAppTimeTable = t;
                gPLAppTimeBundle = bid;
                gPLAppTimeScreenOn = son;
                gPLAppTimeStamp = ats;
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
        gPLNodeNumCol = bestNodeNumCol;
        gPLDisplayReason = nil;
        gPLDisplayRootValue = -1;
        gPLDisplayOwnNode = -1;
        gPLDisplaySource = nil;

        // 先按名字找屏幕节点：RootNodeID 的编号各机型不一致，名字才是稳的。
        // 拿到节点后，分别用它的主键 ID 和语义 NodeID 去试 RootNodeID 列；
        // 都查不到能量，再看它自己是不是能量表里独立的一行。
        long long bestRoot = -1, bestOwn = -1;
        double bestRootSum = 0, bestOwnSum = 0;
        NSArray *displayNodes = BCPowerLogDisplayNodes(db, bestNodeTable, bestNodePK,
                                                       bestNodeNumCol, bestNameCol);
        for (NSDictionary *c in displayNodes) {
            long long pk = [c[@"pk"] longLongValue];
            long long num = [c[@"num"] longLongValue];
            if (bestRootCol.length) {
                double s = BCPowerLogSumEnergy(db, bestEnergyTable, bestEnergyCol,
                                               bestRootCol, pk);
                if (s > bestRootSum) { bestRootSum = s; bestRoot = pk; }
                if (num > 0 && num != pk) {
                    double s2 = BCPowerLogSumEnergy(db, bestEnergyTable, bestEnergyCol,
                                                    bestRootCol, num);
                    if (s2 > bestRootSum) { bestRootSum = s2; bestRoot = num; }
                }
            }
            double so = BCPowerLogSumEnergy(db, bestEnergyTable, bestEnergyCol,
                                            bestNodeFK, pk);
            long long soVal = pk;
            // 独立节点这一路，能量表的 NodeID 也可能存的是语义编号而不是主键。
            if (num > 0 && num != pk) {
                double so2 = BCPowerLogSumEnergy(db, bestEnergyTable, bestEnergyCol,
                                                 bestNodeFK, num);
                if (so2 > so) { so = so2; soVal = num; }
            }
            if (so > bestOwnSum) { bestOwnSum = so; bestOwn = soVal; }
        }
        if (bestRootSum > 0) {
            gPLDisplayRootValue = bestRoot;
            gPLDisplaySource = @"硬件维度";
        } else if (bestOwnSum > 0) {
            gPLDisplayOwnNode = bestOwn;
            gPLDisplaySource = @"Display 节点";
        } else if (bestRootCol.length &&
                   BCPowerLogSumEnergy(db, bestEnergyTable, bestEnergyCol,
                                       bestRootCol, BCPLRootNodeDisplay) > 0) {
            gPLDisplayRootValue = BCPLRootNodeDisplay;
            gPLDisplaySource = @"RootNodeID 10";
        }
        if (gPLDisplayRootValue < 0 && gPLDisplayOwnNode < 0) {
            if (displayNodes.count == 0) {
                gPLDisplayReason = bestRootCol.length
                    ? @"节点表里没有 Display 节点，RootNodeID 10 也没有数据"
                    : @"节点表里没有 Display 节点，也没有 RootNodeID 列";
            } else {
                // 名字找到了但能量为 0：系统还没往这一项写数，或这台机器根本不拆屏幕电。
                gPLDisplayReason = @"找到了 Display 节点，但能量表里没有它的记录";
            }
        }

        // 射频和屏幕共用这套探测：先按名字找节点，再分别拿主键 ID / 语义 NodeID
        // 去 RootNodeID 列（硬件维度）和 NodeID 列（独立节点）试能量。射频可能有
        // 多个节点（WiFi、Baseband 常常分开），所以结果存成集合，两种记法都保留。
        NSArray *radioNodes = BCPowerLogRadioNodes(db, bestNodeTable, bestNodePK,
                                                   bestNodeNumCol, bestNameCol);
        NSMutableSet<NSNumber *> *roots = [NSMutableSet set];
        NSMutableSet<NSNumber *> *owns = [NSMutableSet set];
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (NSDictionary *c in radioNodes) {
            NSString *nm = c[@"name"] ?: @"";
            long long pk = [c[@"pk"] longLongValue];
            long long num = [c[@"num"] longLongValue];
            BOOL got = NO;
            if (bestRootCol.length) {
                if (BCPowerLogSumEnergy(db, bestEnergyTable, bestEnergyCol,
                                        bestRootCol, pk) > 0) {
                    [roots addObject:@(pk)]; got = YES;
                }
                if (num > 0 && num != pk &&
                    BCPowerLogSumEnergy(db, bestEnergyTable, bestEnergyCol,
                                        bestRootCol, num) > 0) {
                    [roots addObject:@(num)]; got = YES;
                }
            }
            if (BCPowerLogSumEnergy(db, bestEnergyTable, bestEnergyCol,
                                    bestNodeFK, pk) > 0) {
                [owns addObject:@(pk)]; got = YES;
            }
            if (num > 0 && num != pk &&
                BCPowerLogSumEnergy(db, bestEnergyTable, bestEnergyCol,
                                    bestNodeFK, num) > 0) {
                [owns addObject:@(num)]; got = YES;
            }
            if (got && nm.length) [names addObject:nm];
        }
        if (roots.count) gPLRadioRootValues = roots;
        if (owns.count)  gPLRadioOwnNodes  = owns;
        if (roots.count && owns.count)      gPLRadioSource = @"硬件维度 + 独立节点";
        else if (roots.count)               gPLRadioSource = @"硬件维度";
        else if (owns.count)                gPLRadioSource = @"独立节点";
        else {
            gPLRadioReason = radioNodes.count
                ? @"找到了射频节点，但能量表里没有它的记录"
                : @"节点表里没有 Wi-Fi / 蜂窝 / 基带节点";
        }
        gPLRadioNames = names;
        gPLSchemaValid = YES;
    } else {
        gPLSchemaError = @"未找到能量表/节点表";
        gPLDisplayReason = gPLSchemaError;
        gPLRadioReason = gPLSchemaError;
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

// 读 PowerLog 里按 App 记的前台亮屏时长（秒）。窗口与本轮一致；
// 表是小时级聚合，本轮还没有行时退回最近 24 小时，再退回全表。
// 返回 bundle id -> 秒数。这张表读不到就返回空，调用方继续用 SpringBoard 的轮询值。
static NSDictionary<NSString *, NSNumber *> *BCReadAppScreenOnTime(sqlite3 *db,
                                                                  double start, double dayAgo) {
    if (!gPLAppTimeTable || !gPLAppTimeBundle || !gPLAppTimeScreenOn || !gPLAppTimeStamp) return @{};
    NSString *sql = [NSString stringWithFormat:
        @"SELECT %@, SUM(%@) FROM %@ WHERE %@ >= ? GROUP BY %@",
        BCQuotedIdentifier(gPLAppTimeBundle), BCQuotedIdentifier(gPLAppTimeScreenOn),
        BCQuotedIdentifier(gPLAppTimeTable), BCQuotedIdentifier(gPLAppTimeStamp),
        BCQuotedIdentifier(gPLAppTimeBundle)];
    NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
    for (NSNumber *ws in @[@(start), @(dayAgo), @(-1.0)]) {
        [out removeAllObjects];
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) != SQLITE_OK) return @{};
        sqlite3_bind_double(stmt, 1, ws.doubleValue);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            const unsigned char *text = sqlite3_column_text(stmt, 0);
            double sec = sqlite3_column_double(stmt, 1);
            if (!text || sec <= 0) continue;
            NSString *bid = [NSString stringWithUTF8String:(const char *)text];
            if (bid.length) out[bid] = @([out[bid] doubleValue] + sec);
        }
        sqlite3_finalize(stmt);
        if (out.count) break;
    }
    return out;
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

    // 屏幕能耗可能是「App × 硬件」的一列（RootNodeID），也可能是独立的一个
    // Display 节点（NodeID）。两种都查：多带一列 NodeID，RootNodeID 有就再带一列。
    BOOL hasRoot = (gPLRootCol.length > 0);
    NSString *rootSelect = hasRoot
        ? [NSString stringWithFormat:@", e.%@", BCQuotedIdentifier(gPLRootCol)] : @"";
    NSString *rootGroup = hasRoot
        ? [NSString stringWithFormat:@", e.%@", BCQuotedIdentifier(gPLRootCol)] : @"";
    NSString *sql = [NSString stringWithFormat:
        @"SELECT n.%@, e.%@%@, SUM(e.%@) FROM %@ e LEFT JOIN %@ n ON n.%@ = e.%@ "
         "WHERE e.%@ >= ? GROUP BY n.%@, e.%@%@",
        BCQuotedIdentifier(gPLNameCol), BCQuotedIdentifier(gPLNodeFK), rootSelect,
        BCQuotedIdentifier(gPLEnergyCol),
        BCQuotedIdentifier(gPLEnergyTable), BCQuotedIdentifier(gPLNodeTable),
        BCQuotedIdentifier(gPLNodePK), BCQuotedIdentifier(gPLNodeFK),
        BCQuotedIdentifier(gPLTimeCol), BCQuotedIdentifier(gPLNameCol),
        BCQuotedIdentifier(gPLNodeFK), rootGroup];

    double total = 0;
    NSInteger rows = 0;
    double displayEnergy = 0;      // 屏幕的总能耗（含已归到 App 的部分）
    double appDisplayEnergy = 0;   // 其中已经被系统归到具体 App 的部分
    double homeDisplayEnergy = 0;  // 归到 SpringBoard / backboardd 的部分（桌面、锁屏）
    double radioEnergy = 0;        // 射频（Wi-Fi / 蜂窝 / 基带 / 蓝牙）总能耗
    double appRadioEnergy = 0;     // 其中系统已经直接记到某个 App 名下的部分
    double homeRadioEnergy = 0;    // 其中算在 SpringBoard / backboardd 行里的部分
    NSMutableDictionary<NSString *, NSNumber *> *sums = [NSMutableDictionary dictionary];
    // App -> 系统直接记在它名下的屏幕电。iOS 17/18 上 PowerLog 会把前台 App
    // 的屏幕电按 RootNodeID=Display 直接写进这个 App 的能量行里（同一行，
    // 不是独立节点），所以它已经含在 sums 里、不需要再摊；但界面上得说得出
    // 「这行含屏」，否则用户只会看到未归类一大坨，以为屏幕电没分下去。
    NSMutableDictionary<NSString *, NSNumber *> *displayByApp = [NSMutableDictionary dictionary];
    // App -> 系统直接记在它名下的射频电。和屏幕一样，这部分已经在各 App 的能量
    // 行里，不需要二次分摊，但界面上得说得出「这行含网」。
    NSMutableDictionary<NSString *, NSNumber *> *radioByApp = [NSMutableDictionary dictionary];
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
        [displayByApp removeAllObjects];
        [radioByApp removeAllObjects];
        total = 0; rows = 0;
        displayEnergy = 0; appDisplayEnergy = 0; homeDisplayEnergy = 0;
        radioEnergy = 0; appRadioEnergy = 0; homeRadioEnergy = 0;
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_double(stmt, 1, ws.doubleValue);
            while (sqlite3_step(stmt) == SQLITE_ROW) {
                rows++;
                double energy = sqlite3_column_double(stmt, hasRoot ? 3 : 2);
                if (energy <= 0) continue;
                total += energy;
                const unsigned char *text = sqlite3_column_text(stmt, 0);
                NSString *nodeName = text ? [NSString stringWithUTF8String:(const char *)text] : nil;
                NSString *bid = BCBundleFromNode(nodeName);

                // 这一行是不是屏幕电：
                //   A. RootNodeID 等于探测到的屏幕编号 —— 行本身属于某个 App；
                //   B. 没有硬件维度时，NodeID 就是屏幕自己那一行。
                BOOL isDisplay = NO;
                if (hasRoot && gPLDisplayRootValue > 0 &&
                    sqlite3_column_int64(stmt, 2) == gPLDisplayRootValue) {
                    isDisplay = YES;
                }
                if (!isDisplay && gPLDisplayRootValue <= 0 && gPLDisplayOwnNode > 0 &&
                    sqlite3_column_int64(stmt, 1) == gPLDisplayOwnNode) {
                    isDisplay = YES;
                }
                if (isDisplay) {
                    displayEnergy += energy;
                    if (bid.length) {
                        appDisplayEnergy += energy;
                        displayByApp[bid] = @([displayByApp[bid] doubleValue] + energy);
                    } else if (nodeName.length) {
                        NSString *lower = nodeName.lowercaseString;
                        if ([lower containsString:@"springboard"] || [lower containsString:@"backboard"]) {
                            homeDisplayEnergy += energy;
                        } else {
                            // 独立屏幕节点既没有 bundle id，也不是 SpringBoard：
                            // 它不是进程，别写进 nodes，否则进程页会多出一行 Display。
                            continue;
                        }
                    }
                }
                // 这一行是不是射频电：和屏幕同一套判定，只是射频可能有多个编号，
                // 而且硬件维度（A）与独立节点（B）两种记法可能同时存在。
                // hasRoot 时列序是 0=Name, 1=NodeID, 2=RootNodeID, 3=Energy。
                BOOL isRadio = NO;
                if (hasRoot && gPLRadioRootValues.count &&
                    [gPLRadioRootValues containsObject:@(sqlite3_column_int64(stmt, 2))]) {
                    isRadio = YES;
                }
                if (!isRadio && gPLRadioOwnNodes.count &&
                    [gPLRadioOwnNodes containsObject:@(sqlite3_column_int64(stmt, 1))]) {
                    isRadio = YES;
                }
                if (isRadio) {
                    radioEnergy += energy;
                    if (bid.length) {
                        appRadioEnergy += energy;
                        radioByApp[bid] = @([radioByApp[bid] doubleValue] + energy);
                    } else if (nodeName.length) {
                        NSString *lower = nodeName.lowercaseString;
                        if ([lower containsString:@"springboard"] || [lower containsString:@"backboard"]) {
                            homeRadioEnergy += energy;
                        } else {
                            // 独立射频硬件节点不是进程，别写进 nodes，
                            // 否则进程页会多出一行 WiFi / Baseband。
                            continue;
                        }
                    }
                }
                if (nodeName.length) {
                    nodes[nodeName] = @([nodes[nodeName] doubleValue] + energy / 1000.0);
                }
                if (bid.length) sums[bid] = @([sums[bid] doubleValue] + energy);
            }
            sqlite3_finalize(stmt);
        } else {
            queryFailed = YES;
        }
        if (total > 0) break;
    }

    result[@"display"] = @(displayEnergy / 1000.0);
    result[@"appDisplay"] = @(appDisplayEnergy / 1000.0);
    {
        NSMutableDictionary *perApp = [NSMutableDictionary dictionary];
        for (NSString *bid in displayByApp) {
            perApp[bid] = @([displayByApp[bid] doubleValue] / 1000.0);
        }
        result[@"displayByApp"] = perApp;
    }
    result[@"homeDisplay"] = @(homeDisplayEnergy / 1000.0);
    result[@"radio"] = @(radioEnergy / 1000.0);
    result[@"appRadio"] = @(appRadioEnergy / 1000.0);
    result[@"homeRadio"] = @(homeRadioEnergy / 1000.0);
    {
        NSMutableDictionary *perApp = [NSMutableDictionary dictionary];
        for (NSString *bid in radioByApp) {
            perApp[bid] = @([radioByApp[bid] doubleValue] / 1000.0);
        }
        result[@"radioByApp"] = perApp;
    }
    result[@"radioKnown"] = @(radioEnergy > 0);
    result[@"radioSource"] = gPLRadioSource ?: @"";
    result[@"radioNames"] = gPLRadioNames ?: @[];
    if (gPLRadioSource.length && radioEnergy <= 0) {
        gPLRadioReason = [NSString stringWithFormat:
                          @"认出了 %@，但当前时间窗内没有射频记录", gPLRadioSource];
    }
    // 认出了屏幕节点、但当前时间窗里一条屏幕记录都没有：如实写进诊断，
    // 别让界面只显示「未接入」而看不出是「认出来了但没数据」。
    if (gPLDisplaySource.length && displayEnergy <= 0) {
        gPLDisplayReason = [NSString stringWithFormat:
                            @"认出了 %@，但当前时间窗内没有屏幕记录", gPLDisplaySource];
    }
    result[@"displayKnown"] = @(displayEnergy > 0);
    result[@"displaySource"] = gPLDisplaySource ?: @"";
    // 系统按 App 记的前台亮屏时长（秒）。SpringBoard 那边拿不到 isFrontmost
    // 时（系统改过私有属性），屏幕分摊还能靠这份数据继续工作。
    result[@"appScreenOn"] = BCReadAppScreenOnTime(db, start, dayAgo);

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

// 版本号从 bundle 的 Info.plist 读，别再手写——之前写死成 2.1，装到 2.7 上
// 顶部卡和诊断页都还显示 2.1。
static NSString *BCPluginVersion(void) {
    NSBundle *b = [NSBundle bundleForClass:NSClassFromString(@"BCHeroCard")];
    NSString *v = b.infoDictionary[@"CFBundleShortVersionString"];
    return v.length ? v : @"—";
}

@interface BCHeroCard : UIView
@property(nonatomic,strong) UIImageView *icon;
@property(nonatomic,strong) UILabel *name;
@property(nonatomic,strong) UILabel *meta;
@end

@implementation BCHeroCard

// 深浅切换时 CGColor 不会跟着 UIColor 变，得手动重设一次。
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    BCGlassRefresh(self, BCRadiusCard);
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    BCGlassApply(self, BCRadiusCard);
    BCGlassBlurAdd(self);

    _icon = [UIImageView new];
    _icon.layer.cornerRadius = BCSize16;
    _icon.layer.cornerCurve = kCACornerCurveContinuous;
    _icon.clipsToBounds = YES;
    _icon.contentMode = UIViewContentModeScaleAspectFill;
    [self addSubview:_icon];

    _name = [UILabel new];
    _name.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
    _name.textAlignment = NSTextAlignmentCenter;
    _name.text = @"电池周期";
    [self addSubview:_name];

    _meta = [UILabel new];
    _meta.font = [UIFont systemFontOfSize:13];
    _meta.textColor = [UIColor secondaryLabelColor];
    _meta.textAlignment = NSTextAlignmentCenter;
    _meta.text = [NSString stringWithFormat:@"版本 %@ · 作者 Ntonia", BCPluginVersion()];
    [self addSubview:_meta];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    BCGlassBlurLayout(self);
    BCGlassShadowPath(self);
    CGFloat w = self.bounds.size.width;
    self.icon.frame = CGRectMake((w - BCHeroIcon) / 2.0, BCSpace16, BCHeroIcon, BCHeroIcon);
    self.name.frame = CGRectMake(BCInset, BCSpace16 + BCHeroIcon + BCSpace8,
                                 w - 2 * BCInset, BCSize24);
    self.meta.frame = CGRectMake(BCInset, BCSpace16 + BCHeroIcon + BCSpace8 + BCSize24 + BCSpace4,
                                 w - 2 * BCInset, BCSize16);
}

@end

// 页面底部的说明卡：正文 + 加粗署名 + 「查看完整说明」入口。
// 「关于 → 说明」那一行已经并进这张卡，不再单独占一个分组。
@interface BCDescCard : UIView
@property(nonatomic,strong) UILabel *body;
@property(nonatomic,strong) UILabel *sign;
@property(nonatomic,strong) UILabel *detail;
@property(nonatomic,copy) void (^onTapDetail)(void);
@end

@implementation BCDescCard

// 深浅切换时 CGColor 不会跟着 UIColor 变，得手动重设一次。
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    BCGlassRefresh(self, BCRadiusCard);
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    BCGlassApply(self, BCRadiusCard);
    BCGlassBlurAdd(self);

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

    // 完整规则页（统计口径、诊断说明）的入口。以前它是「关于」分组里单独的一行，
    // 和这张卡讲的是同一件事，合并后少一次上下跳。
    _detail = [UILabel new];
    _detail.numberOfLines = 1;
    _detail.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    _detail.textColor = [UIColor systemBlueColor];
    _detail.textAlignment = NSTextAlignmentRight;
    _detail.text = @"查看完整说明 ›";
    _detail.userInteractionEnabled = YES;
    [_detail addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(handleDetailTap)]];
    [self addSubview:_detail];

    return self;
}

- (void)handleDetailTap {
    if (self.onTapDetail) self.onTapDetail();
}

- (void)layoutSubviews {
    [super layoutSubviews];
    BCGlassBlurLayout(self);
    BCGlassShadowPath(self);
    CGFloat w = self.bounds.size.width;
    CGFloat textW = w - 2 * BCInset;
    CGSize bodySize = [self.body sizeThatFits:CGSizeMake(textW, CGFLOAT_MAX)];
    self.body.frame = CGRectMake(BCInset, BCSpace16, textW, bodySize.height);
    self.sign.frame = CGRectMake(BCInset, BCSpace16 + bodySize.height + BCSpace8,
                                 textW, BCSpace24);
    self.detail.frame = CGRectMake(BCInset,
                                   BCSpace16 + bodySize.height + BCSpace8 + BCSpace24 + BCSpace4,
                                   textW, BCSpace24);
}

@end

#pragma mark - 顶部短进度条

// 亮屏 / 息屏占比条（4.1）：
//   ☀ 62%  ▰▰▰▰▰▰▰▱▱▱  38% ☾
// 两段各自是横向渐变胶囊，中间留 2pt 缝；两端补百分比文字，
// 光看颜色和长度就能读出比例，不用回头再对上面的时长。
@interface BCRingsView : UIView
@property(nonatomic,strong) UIImageView *leftIcon;
@property(nonatomic,strong) UIImageView *rightIcon;
@property(nonatomic,strong) UILabel *onLabel;
@property(nonatomic,strong) UILabel *offLabel;
@property(nonatomic,strong) UIView *barTrack;
@property(nonatomic,strong) UIView *barOn;
@property(nonatomic,strong) UIView *barOff;
- (void)updateOnFraction:(double)onFrac;
@end

// 尺寸写在文件作用域，@implementation 里不声明 C 变量。
static const CGFloat BCRingIconSize = 20.0;
static const CGFloat BCRingLabelW   = 34.0;
static const CGFloat BCRingBarH     = 10.0;

@implementation BCRingsView {
    double _fraction;
    CAGradientLayer *_onGrad;
    CAGradientLayer *_offGrad;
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

    UIFont *pctFont = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightMedium];
    _onLabel = [UILabel new];
    _onLabel.font = pctFont;
    _onLabel.textColor = [UIColor secondaryLabelColor];
    [self addSubview:_onLabel];

    _offLabel = [UILabel new];
    _offLabel.font = pctFont;
    _offLabel.textColor = [UIColor secondaryLabelColor];
    _offLabel.textAlignment = NSTextAlignmentRight;
    [self addSubview:_offLabel];

    _barTrack = [UIView new];
    _barTrack.backgroundColor = [UIColor clearColor];
    _barTrack.clipsToBounds = NO;
    [self addSubview:_barTrack];

    _barOn = [UIView new];
    _barOn.clipsToBounds = YES;
    _barOn.layer.cornerCurve = kCACornerCurveContinuous;
    [_barTrack addSubview:_barOn];

    _barOff = [UIView new];
    _barOff.clipsToBounds = YES;
    _barOff.layer.cornerCurve = kCACornerCurveContinuous;
    [_barTrack addSubview:_barOff];

    // 渐变方向固定从左到右：亮屏由浅金到琥珀，息屏由亮蓝到靛蓝，
    // 两段一暖一冷，缩小到 200pt 宽也能一眼分开。
    _onGrad = [CAGradientLayer layer];
    _onGrad.startPoint = CGPointMake(0, 0.5);
    _onGrad.endPoint   = CGPointMake(1, 0.5);
    [_barOn.layer insertSublayer:_onGrad atIndex:0];

    _offGrad = [CAGradientLayer layer];
    _offGrad.startPoint = CGPointMake(0, 0.5);
    _offGrad.endPoint   = CGPointMake(1, 0.5);
    [_barOff.layer insertSublayer:_offGrad atIndex:0];

    [self bcApplyColors];
    return self;
}

// 深浅色切换时重设渐变（CGColor 不会自己跟着 traitCollection 走）。
- (void)bcApplyColors {
    BOOL dark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    UIColor *sunA  = dark ? [UIColor colorWithRed:1.00 green:0.86 blue:0.35 alpha:1]
                          : [UIColor colorWithRed:1.00 green:0.78 blue:0.20 alpha:1];
    UIColor *sunB  = dark ? [UIColor colorWithRed:1.00 green:0.66 blue:0.05 alpha:1]
                          : [UIColor colorWithRed:0.96 green:0.56 blue:0.00 alpha:1];
    UIColor *nightA = dark ? [UIColor colorWithRed:0.55 green:0.70 blue:1.00 alpha:1]
                           : [UIColor colorWithRed:0.36 green:0.52 blue:0.96 alpha:1];
    UIColor *nightB = dark ? [UIColor colorWithRed:0.30 green:0.45 blue:0.95 alpha:1]
                           : [UIColor colorWithRed:0.16 green:0.29 blue:0.78 alpha:1];
    _onGrad.colors  = @[(id)sunA.CGColor, (id)sunB.CGColor];
    _offGrad.colors = @[(id)nightA.CGColor, (id)nightB.CGColor];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    [self bcApplyColors];
}

// init 时 traitCollection 还是默认值，等挂到窗口上再取一次真实外观。
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self bcApplyColors];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat icon = BCRingIconSize;
    CGFloat edge = BCSpace4;

    self.leftIcon.frame  = CGRectMake(0, (h - icon) / 2.0, icon, icon);
    self.rightIcon.frame = CGRectMake(w - icon, (h - icon) / 2.0, icon, icon);

    self.onLabel.frame  = CGRectMake(icon + edge, 0, BCRingLabelW, h);
    self.offLabel.frame = CGRectMake(w - icon - edge - BCRingLabelW, 0, BCRingLabelW, h);

    CGFloat barX = icon + edge + BCRingLabelW + BCSpace8;
    CGFloat barW = MAX(0, w - 2 * barX);
    self.barTrack.frame = CGRectMake(barX, (h - BCRingBarH) / 2.0, barW, BCRingBarH);
    [self bcRefreshBar];
}

- (void)bcRefreshBar {
    CGFloat w = self.barTrack.bounds.size.width;
    if (w <= 0) return;
    double f = MAX(0.0, MIN(1.0, _fraction));
    CGFloat h = self.barTrack.bounds.size.height;
    CGFloat r = h / 2.0;
    self.barOn.layer.cornerRadius = r;
    self.barOff.layer.cornerRadius = r;
    CGFloat gap = 2.0;   // 两段之间留缝，黄蓝不直接相接
    CGFloat onW = w * f;
    if (onW <= 0.5) {
        self.barOn.frame = CGRectZero;
        self.barOff.frame = CGRectMake(0, 0, w, h);
    } else if (onW >= w - 0.5) {
        self.barOn.frame = CGRectMake(0, 0, w, h);
        self.barOff.frame = CGRectZero;
    } else {
        onW = MIN(onW, w - gap);
        self.barOn.frame = CGRectMake(0, 0, onW, h);
        self.barOff.frame = CGRectMake(onW + gap, 0, MAX(0, w - onW - gap), h);
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _onGrad.frame  = self.barOn.bounds;
    _offGrad.frame = self.barOff.bounds;
    [CATransaction commit];

    self.onLabel.text  = [NSString stringWithFormat:@"%.0f%%", f * 100];
    self.offLabel.text = [NSString stringWithFormat:@"%.0f%%", (1.0 - f) * 100];
}

- (void)updateOnFraction:(double)onFrac {
    _fraction = MAX(0.0, MIN(1.0, onFrac));
    [self bcRefreshBar];
}

@end

#pragma mark - 顶部统计卡（亮屏/息屏/合计 + 短进度条 + 状态行）

// 三行（亮屏 / 息屏 / 合计）与短进度条、状态信息并进同一张卡片。
static const CGFloat BCHeaderStatRowHeight = 48.0;   // 46 → 48（4 的倍数）
static const CGFloat BCHeaderRingHeight   = 28.0;   // 28 合规
static const CGFloat BCHeaderRowHeight    = 36.0;   // 34 → 36（4 的倍数）

@interface BCHeaderView : UIView
@property(nonatomic,strong) BCRingsView *rings;
@property(nonatomic,strong) UIView *separator;
@property(nonatomic,strong) NSMutableArray<UILabel *> *titles;
@property(nonatomic,strong) NSMutableArray<UILabel *> *values;
@property(nonatomic,strong) NSMutableArray<UIView *> *statBoxes;
@property(nonatomic,strong) NSMutableArray<UILabel *> *statNames;
@property(nonatomic,strong) NSMutableArray<UILabel *> *statVals;
@property(nonatomic,copy) void (^onOpenCharges)(void);   // 最后一行「充电记录」入口
- (void)updateRows:(NSArray<NSDictionary *> *)rows;
- (void)updateStats:(NSArray<NSDictionary *> *)stats;
@end

@implementation BCHeaderView {
    UILabel *_chargesTitle;
    UILabel *_chargesValue;
    UIButton *_chargesButton;
    NSMutableArray<UIView *> *_rowSeps;   // 状态行之间的细分隔线
}

// 深浅切换时 CGColor 不会跟着 UIColor 变，得手动重设一次。
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    BCGlassRefresh(self, BCRadiusCard);
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    BCGlassApply(self, BCRadiusCard);
    BCGlassBlurAdd(self);

    _statBoxes = [NSMutableArray array];
    _statNames = [NSMutableArray array];
    _statVals  = [NSMutableArray array];
    for (NSInteger i = 0; i < 3; i++) {
        UIView *box = [UIView new];
        box.layer.cornerRadius = BCRadiusChip;
        box.layer.cornerCurve = kCACornerCurveContinuous;
        UIImageView *iv = [UIImageView new];
        iv.tag = 7701;
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.tintColor = [UIColor whiteColor];
        [box addSubview:iv];
        [self addSubview:box];
        [_statBoxes addObject:box];

        UILabel *n = [UILabel new];
        n.font = [UIFont systemFontOfSize:17];
        n.textColor = [UIColor labelColor];
        [self addSubview:n];
        [_statNames addObject:n];

        UILabel *v = [UILabel new];
        v.font = [UIFont monospacedDigitSystemFontOfSize:17 weight:UIFontWeightRegular];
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
    _rowSeps = [NSMutableArray array];
    for (NSInteger i = 0; i < 6; i++) {
        UILabel *t = [UILabel new];
        t.font = [UIFont systemFontOfSize:15];
        t.textColor = [UIColor labelColor];
        [self addSubview:t];
        [_titles addObject:t];

        UILabel *v = [UILabel new];
        v.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightRegular];
        v.textColor = [UIColor secondaryLabelColor];
        v.textAlignment = NSTextAlignmentRight;
        v.adjustsFontSizeToFitWidth = YES;
        v.minimumScaleFactor = 0.75;
        [self addSubview:v];
        [_values addObject:v];
    }

    // 最后一行是充电记录入口：它和「本轮结束」在同一张卡里，
    // 不再单独占一个分组，省掉一段分组标题和一张孤零零的行。
    _chargesTitle = [UILabel new];
    _chargesTitle.font = [UIFont systemFontOfSize:15];
    _chargesTitle.textColor = [UIColor labelColor];
    _chargesTitle.text = @"充电记录";
    [self addSubview:_chargesTitle];

    _chargesValue = [UILabel new];
    _chargesValue.font = [UIFont systemFontOfSize:14];
    _chargesValue.textColor = [UIColor systemBlueColor];
    _chargesValue.textAlignment = NSTextAlignmentRight;
    _chargesValue.text = @"点击查看记录 ›";
    [self addSubview:_chargesValue];

    _chargesButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [_chargesButton addTarget:self action:@selector(handleChargesTap)
             forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_chargesButton];

    return self;
}

- (void)handleChargesTap {
    if (self.onOpenCharges) self.onOpenCharges();
}

// 行间细分隔线：苹果设置里每一行之间都有一条，从文字左侧 16pt 开始。
- (void)placeRowSep:(NSInteger)idx top:(CGFloat)y width:(CGFloat)w {
    while ((NSInteger)_rowSeps.count <= idx) {
        UIView *s = [UIView new];
        s.userInteractionEnabled = NO;
        s.backgroundColor = [UIColor separatorColor];
        [self addSubview:s];
        [_rowSeps addObject:s];
    }
    UIView *s = _rowSeps[idx];
    s.hidden = NO;
    s.frame = CGRectMake(BCInset, y - 0.5, w - 2 * BCInset, 0.5);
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
    BCGlassBlurLayout(self);
    BCGlassShadowPath(self);
    CGFloat w = self.bounds.size.width;
    CGFloat y = BCSpace8;

    // 三行统计
    for (NSInteger i = 0; i < (NSInteger)self.statBoxes.count; i++) {
        UIView *box = self.statBoxes[i];
        UILabel *n = self.statNames[i];
        UILabel *v = self.statVals[i];
        if (box.hidden) continue;
        // 图标容器统一 24，垂直居中于 48 高行；文字左对齐线固定 BCTextLeft=48。
        box.frame = CGRectMake(BCInset, y + (BCHeaderStatRowHeight - BCSize24) / 2,
                               BCSize24, BCSize24);
        UIImageView *iv = [box viewWithTag:7701];
        iv.frame = CGRectInset(box.bounds, BCSpace4, BCSpace4);
        CGSize vs = [v sizeThatFits:CGSizeMake(w * 0.5, BCHeaderStatRowHeight)];
        CGFloat vw = MIN(vs.width, w * 0.5);
        CGFloat vLeft = w - BCInset - vw;
        n.frame = CGRectMake(BCTextLeft, y, vLeft - BCTextLeft - BCSpace8, BCHeaderStatRowHeight);
        v.frame = CGRectMake(vLeft, y, vw, BCHeaderStatRowHeight);
        y += BCHeaderStatRowHeight;
    }

    // 短进度条
    self.rings.frame = CGRectMake(BCInset, y, w - 2 * BCInset, BCHeaderRingHeight);
    y += BCHeaderRingHeight + BCSpace4;

    self.separator.frame = CGRectMake(BCInset, y, w - 2 * BCInset, 0.5);
    y += BCSpace8;

    // 状态行
    CGFloat nameW = MIN(132.0, w * 0.44);
    NSInteger sepIdx = 0;
    for (NSInteger i = 0; i < (NSInteger)self.titles.count; i++) {
        UILabel *t = self.titles[i];
        UILabel *v = self.values[i];
        if (t.hidden) continue;
        t.frame = CGRectMake(BCInset, y, nameW, BCHeaderRowHeight);
        v.frame = CGRectMake(BCInset + nameW + BCSpace8, y,
                             w - 2 * BCInset - nameW - BCSpace8, BCHeaderRowHeight);
        y += BCHeaderRowHeight;
        [self placeRowSep:sepIdx++ top:y width:w];
    }
    for (NSInteger i = sepIdx; i < (NSInteger)_rowSeps.count; i++) _rowSeps[i].hidden = YES;

    // 充电记录：贴着「本轮结束」下方，整行可点
    CGFloat linkW = 120.0;   // 118 → 120（8 的倍数）
    _chargesTitle.frame = CGRectMake(BCInset, y, w - 2 * BCInset - linkW - BCSpace8, BCHeaderRowHeight);
    _chargesValue.frame = CGRectMake(w - BCInset - linkW, y, linkW, BCHeaderRowHeight);
    _chargesButton.frame = CGRectMake(0, y, w, BCHeaderRowHeight);
}

@end

#pragma mark - 顶部整体（信息卡 + 统计卡）

// tableHeaderView 的内容：置顶图标卡（图标 / 名字 / 版本 / 作者）+ 本轮统计卡。
// 说明文字不再挂在这里——它跟数字无关，放在整页最底部（tableFooterView），
// 顶部只留一张信息卡，一进页面就能看到时间。
@interface BCTopHeaderView : UIView
@property(nonatomic,strong) BCHeroCard *hero;
@property(nonatomic,strong) BCHeaderView *stat;
@property(nonatomic) CGFloat insetX;
- (void)setIconImage:(UIImage *)img;
- (CGFloat)contentHeight;
@end

@implementation BCTopHeaderView {
    CGFloat _heroH;
    CGFloat _statH;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor clearColor];

    _heroH = 152.0;   // 16 + 64 + 8 + 24 + 4 + 16 + 20，全是 4/8 档位
    // 6 行状态 + 最后一行「充电记录」入口
    _statH = BCSpace8 + 3 * BCHeaderStatRowHeight + BCHeaderRingHeight + BCSpace4
             + 0.5 + BCSpace8 + 7 * BCHeaderRowHeight + BCSpace8;

    _hero = [[BCHeroCard alloc] initWithFrame:CGRectZero];
    [self addSubview:_hero];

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
    return _heroH + BCSpace8 + _statH;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat x = self.insetX;
    CGFloat cw = w - x * 2;

    self.hero.frame = CGRectMake(x, 0, cw, _heroH);
    self.stat.frame = CGRectMake(x, _heroH + BCSpace8, cw, _statH);
}

@end

#pragma mark - 说明页

// 统计规则和诊断口径单独成页，主页面只留数字，不再被大段说明撑长。
// 0.4.6：原来把所有段落塞进一个 UILabel，多行文本在滚动视图里算不出高度，
// 每段只显示一行就被截断成「…」。现在一段一个 label，竖着堆，逐段换行。
static NSArray<NSDictionary *> *BCInfoBlocks(void) {
    return @[
        @{@"h": @"统计规则", @"b": @[
            @"① 拔掉充电器即开始一轮计时，起点就是当时的电量（首次安装也一样，不需要先充满）。想从 100% 开始更整齐，充到 100% 再拔即可。",
            @"② 亮屏、息屏按实测的屏幕状态分别累加，两者之和就是本轮合计。",
            @"③ 一旦接上充电器，本轮立即冻结并记录结束时间，数值保留；下次拔线从 0 开始新的一轮。",
            @"④ 屏幕状态每 5 秒实测一次，本页每秒刷新，并把最近几秒补上，所以秒数连续跳动。",
            @"⑤ 应用时长按进程存活累计，每秒刷新；只要进程还在跑就算，不看前台后台 —— 锁屏听歌、后台下载、分屏双开都照常累计。这段时长独立于亮屏与息屏，不从屏幕时间里扣。",
            @"⑥ 本轮放电量 = 拔线时的电量 − 当前电量，再乘电池容量；掉电不到 1% 的那一段用库仑计残量差补足。库仑计残量会随温度校准上下漂，所以只用来补这一小段，不用它当主口径 —— 否则数字会来回跳。",
            @"⑦ 注销、重启不会重置本轮，只有接上充电器才会结束本轮。插件停机超过 2 分钟的空档不补记，避免把停机时间算进结果。"
        ]},
        @{@"h": @"充电记录", @"b": @[
            @"插上充电器后自动开始记录，每秒采一个点（电量、温度、功率），拔线后保存，最多保留 100 条。",
            @"曲线里橙色实线是电量，红色虚线是电池温度，两者各用各的比例尺；红点标的是这次充电电池温度的最高点。",
            @"「充入」按电流每秒积分（和功率同一来源）；电池原始容量刷新慢，只在明显更大时用来校正，避免数值偏小。",
            @"「平均」= 充入电量 ÷ 用时。手机在充电时会边充边耗，实际进入电池的能量会比充电器输出略低，属正常。",
            @"功率有三种口径，别混着比：「输入」是充电口实测（电压×电流），代表充电器此刻给了多少；「电池」是充电 IC 真正加到电芯上的；两者之差既含转换损耗，也含亮屏时整机直接从充电器取走的电，所以底部那条叫「充入」不叫效率。两组电流都是传感器实测，只是量的位置不同：输入 1.8A 是从充电口进来的，电池 3.0A 是往电芯里灌的（电芯只有 4.2V，功率反而更小）；充电器卡上的「3.00A 档」是这一档 PD 的额定电流，不是此刻的流量。",
            @"电池温度高时系统会把充电电流压到几十 mA，这时「输入」只有一两瓦、「电池」接近 0，是正常的保护行为，不是测错了。电池电压前出现「≈」表示这一帧两条读数都掉到了保护板输出侧，电压是按电量估的（误差约 2%）。",
            @"「温度」这一块（电池 / 充电 IC / 闪存 / 其他）只要页面在屏幕上就每秒读一次，插不插电都一样；离开这个页面或 App 退到后台会自动停表，不在你看不见的时候空转。",
            @"充到 100% 后停表，之后插着的涓流时间不计入；只统计「插电 → 拔电」的完整过程，中途重启也不会丢（每 15 秒落一次盘，内存里保留完整曲线，落盘时抽稀成 600 点）。"
        ]},
        @{@"h": @"应用耗电怎么来的", @"b": @[
            @"每个应用的耗电百分比，和苹果「设置-电池」里看到的是同一份数据，都来自系统自带的耗电数据库。",
            @"这份数据把屏幕、CPU、网络等耗电都记到「当时正在用的那个应用」头上。屏幕是其中最大的一块：亮着屏刷两小时微信，这两小时的屏幕电就记在微信名下，和苹果「设置-电池」的口径一致，不是只算 CPU。",
            @"本插件多算一步：把系统给的「比例」换成 mAh，用「该应用占比 × 本轮实际放电量」。占比与 mAh 同源，加起来正好等于本轮放电，不会一边写百分比一边写另一个口径的 mAh。",
            @"系统这张表按小时落行，刚拔线还不到一小时时没有本轮数据，会先按「最近 24 小时的使用结构」分摊本轮电量 —— 所以刚拔线时各应用的 mAh 偏小，占比也只是近似，等系统写进第一行才完全属于本轮；这段期间一行都还没有时直接显示「—」，不拿 24 小时的占比冒充本轮。",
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
            @"射频（Wi-Fi / 蜂窝 / 基带 / 蓝牙）和屏幕一样按硬件维度拆：系统已经把某个 App 用的网络电直接记在它名下的，行尾标「含网」，不重复算；独立射频节点、桌面锁屏、息屏后台流量这些没主人的，按各 App「非屏幕实测能耗」占比摊回去，标「含网(估)」。不用前台亮屏时长——后台下载、息屏推送的流量跟前台时长完全不成比例。",
            @"内核 / kernel_task 是系统开销（内核线程、驱动、中断、内存与文件系统、后台守护），跟哪个 App 在前台关系很弱，所以不摊给 App：硬按占比分只会把误差放大，数字看着更精细其实更假。这部分现在在进程排行里拆成一条条独立行显示——PowerLog 里认得出的系统服务守护进程各占一行（实测），剩下的按息屏待机、内核 / 其他分开列。顶部「合计」= 各进程 + 这些明细行，正好等于本轮放电量。",
            @"以 root 运行的系统守护进程读不到 CPU，只显示运行时长，耗电列显示「—」。"
        ]},
        @{@"h": @"诊断说明", @"b": @[
            @"这一组用于反馈问题。CPU 采集显示 rusage4 / taskinfo，说明应用 CPU 可读；后面的三个数字依次是成功 / 失败 / 受限次数，这份数据只用于耗电兜底折算。",
            @"电池容量 / 剩余：容量由设置包从 IOKit 读取，百分比是本轮最后一次采样值。",
            @"PowerLog：显示「已连接」说明读到了苹果自带的耗电数据库，应用耗电百分比就是从这里来的；后面的数字是读到的能量记录条数。",
            @"屏幕分摊：系统对屏幕能耗有两种记法，插件两种都试——① 按硬件维度拆（RootNodeID），② 屏幕作为独立的 Display 节点。认出哪一种都会在诊断里写出来源，并按「屏幕占系统记录总能耗的比例 × 本轮实际放电量」折算后列出：屏幕约多少、系统已直接记到各 App 名下多少、桌面锁屏多少、还剩多少待摊。PowerLog 的原始能量值量纲不固定、窗口还可能是最近 24 小时，所以不直接写成 mAh。系统已经记到 App 名下的那部分不重复摊，行尾照样标「含屏」；剩下没归属的，按你前台亮屏使用各应用的时间摊回去。显示「未接入」时会带上原因，这时屏幕电继续留在明细行里，不会乱摊。",
            @"射频分摊：与屏幕同一张能量表、同一套探测，只是节点名不固定（WiFi / WLAN / Cellular / Baseband / Modem / Radio / Bluetooth / Telephony / BB），而且常常不止一个，所以「RootNodeID 硬件维度」与「独立射频节点」两种记法都认、编号存成集合。诊断里写出认出的节点名与来源，并按本轮放电量折算后列出射频总量、系统已记给 App 多少、还剩多少待摊。没接入时会带上原因，这时射频电继续留在明细行里，不会乱摊。",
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
    BCThemeInstall(self);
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
    self.backgroundColor = [UIColor clearColor];
    if ([self respondsToSelector:@selector(textLabel)]) self.textLabel.hidden = YES;
    if ([self respondsToSelector:@selector(detailTextLabel)]) self.detailTextLabel.hidden = YES;

    _appIcon = [UIImageView new];
    _appIcon.layer.cornerRadius = BCRadiusChip;
    _appIcon.layer.cornerCurve = kCACornerCurveContinuous;
    _appIcon.clipsToBounds = YES;
    _appIcon.userInteractionEnabled = NO;
    [self.contentView addSubview:_appIcon];

    _appName = [UILabel new];
    _appName.font = [UIFont systemFontOfSize:17];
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
    _barTrack.layer.cornerRadius = BCSpace4;
    _barTrack.backgroundColor = [UIColor tertiarySystemFillColor];
    _barTrack.userInteractionEnabled = NO;
    [self.contentView addSubview:_barTrack];

    _barFill = [UIView new];
    _barFill.layer.cornerRadius = BCSpace4;
    _barFill.userInteractionEnabled = NO;
    [self.contentView addSubview:_barFill];

    _barTrackOff = [UIView new];
    _barTrackOff.layer.cornerRadius = BCSpace4;
    _barTrackOff.backgroundColor = [UIColor tertiarySystemFillColor];
    _barTrackOff.userInteractionEnabled = NO;
    [self.contentView addSubview:_barTrackOff];

    _barFillOff = [UIView new];
    _barFillOff.layer.cornerRadius = BCSpace4;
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
        // 本轮耗电一律以 mAh 为主、占比在后：占比是 mAh ÷ 本轮放电量算的，
        // 两个数同源，不会出现「系统记录是 24 小时、页面写着本轮」的错位。
        // 没掉电就没有分母，宁可显示「—」也不拿 24 小时占比冒充本轮。
        NSString *m = (mah >= 0 && mah < 10) ? [NSString stringWithFormat:@"%.1fmAh", mah]
                    : (mah >= 0) ? [NSString stringWithFormat:@"%.0fmAh", mah] : nil;
        if (m && pct >= 0) {
            text = [NSString stringWithFormat:@"%@ · %.0f%%", m, pct * 100.0];
        } else if (m) {
            text = m;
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
        // 图标统一 24 容器，垂直中心与文字首行对齐（都落在 8~32）。
        self.appIcon.frame = CGRectMake(BCSpace16, BCSpace8, BCSize24, BCSize24);
        self.appName.frame = CGRectMake(BCTextLeft, BCSpace8,
                                        MAX(40, self.appValue.frame.origin.x - BCTextLeft - BCSpace8), BCSize24);
        self.appValue.frame = CGRectMake(valueRight - vw, BCSpace8, vw, BCSize24);

        CGFloat trackX = BCTextLeft + 80;   // 时长标签占 48~128，右侧留 4pt 到轨道
        CGFloat barWidth = MAX(0, right - trackX);
        CGFloat fracOn = (CGFloat)self.barFill.tag / 10000.0;
        CGFloat fracOff = (CGFloat)self.barFillOff.tag / 10000.0;
        CGFloat onW = (fracOn > 0) ? MAX(3, barWidth * fracOn) : 0;
        CGFloat offW = (fracOff > 0) ? MAX(3, barWidth * fracOff) : 0;

        self.onLabel.frame = CGRectMake(BCTextLeft, 44, 76, BCSpace12);
        self.offLabel.frame = CGRectMake(BCTextLeft, 64, 76, BCSpace12);
        self.barTrack.frame = CGRectMake(trackX, 48, barWidth, BCSpace4);
        self.barFill.frame = CGRectMake(trackX, 48, onW, BCSpace4);
        self.barTrackOff.frame = CGRectMake(trackX, 64, barWidth, BCSpace4);
        self.barFillOff.frame = CGRectMake(trackX, 64, offW, BCSpace4);
    } else {
        // 单条（耗电占比），「其他进程」无条时 barTrack 已 hidden，这里统一兜底。
        self.appIcon.frame = CGRectMake(BCSpace16, (H - BCSize24) / 2.0, BCSize24, BCSize24);
        self.appName.frame = CGRectMake(BCTextLeft, (H - BCSize24) / 2.0,
                                        MAX(40, self.appValue.frame.origin.x - BCTextLeft - BCSpace8), BCSize24);
        self.appValue.frame = CGRectMake(valueRight - vw, (H - BCSize24) / 2.0, vw, BCSize24);

        CGFloat barWidth = MAX(0, right - BCTextLeft);
        self.barTrack.frame = CGRectMake(BCTextLeft, H - BCSpace12, barWidth, BCSpace4);
        CGFloat fracOn = (CGFloat)self.barFill.tag / 10000.0;
        CGFloat onW = (fracOn > 0) ? MAX(BCSpace4, barWidth * fracOn) : 0;
        self.barFill.frame = CGRectMake(BCTextLeft, H - BCSpace12, onW, BCSpace4);
    }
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
@property(nonatomic) double powerRadioMah;        // 射频硬件节点的总能耗（换算前）
@property(nonatomic) double powerAppRadioMah;     // 其中系统已直接记到 App 的部分
@property(nonatomic) double powerHomeRadioMah;    // 其中算在 SpringBoard/backboardd 的部分
@property(nonatomic) BOOL powerRadioKnown;
@property(nonatomic) BOOL powerLoading;
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *appMahMap;
// App -> 系统已经直接记在它名下的屏幕电（中间值，×logScale 才是 mAh）。
// 这部分不走二次分摊，但要在行尾标「含屏」——否则页面上看着像屏幕电没分给 App。
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *appDisplayMap;
// App -> 系统已经直接记在它名下的射频电，同样只标「含网」、不重复摊。
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *appRadioMap;
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *nodeMahMap;
// PowerLog 按 App 记的前台亮屏秒数，屏幕分摊在 SpringBoard 采不到时用它兜底。
@property(nonatomic,strong) NSDictionary<NSString *, NSNumber *> *appScreenOnMap;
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

// 进程排行统一用它排序，系统服务明细也走同一套规则，切「按时长 / 按耗电」整页都会跟着动。
// 时长模式：有运行时长的一律在前（系统服务节点没有时长，沉到底部）；
// 耗电模式：有 mAh 的在前，没有的用 CPU 时间兜底。
static NSComparisonResult BCProcRowCompare(NSDictionary *a, NSDictionary *b, NSInteger mode) {
    double ma = [a[@"mah"] doubleValue], mb = [b[@"mah"] doubleValue];
    double ra = [a[@"run"] doubleValue], rb = [b[@"run"] doubleValue];
    double ca = [a[@"cpu"] doubleValue], cb = [b[@"cpu"] doubleValue];
    if (mode == 1) {
        // 本轮还没掉电时（刚拔线 / 充电中）mAh 一律算不出来，只有 PowerLog 的
        // 原始能耗可用。以前这种情况「按耗电」会退化成按 CPU 排，看着跟按时间
        // 差不多、像没生效；现在按「mAh > 原始能耗 > CPU」三档排。
        double ea = [a[@"raw"] doubleValue], eb = [b[@"raw"] doubleValue];
        NSInteger ta = (ma >= 0) ? 2 : (ea > 0 ? 1 : 0);
        NSInteger tb = (mb >= 0) ? 2 : (eb > 0 ? 1 : 0);
        if (ta != tb) return ta > tb ? NSOrderedAscending : NSOrderedDescending;
        double va = (ta == 2) ? ma : (ta == 1 ? ea : -1);
        double vb = (tb == 2) ? mb : (tb == 1 ? eb : -1);
        if (va != vb) return va > vb ? NSOrderedAscending : NSOrderedDescending;
        if (ca != cb) return ca > cb ? NSOrderedAscending : NSOrderedDescending;
        if (ra != rb) return ra > rb ? NSOrderedAscending : NSOrderedDescending;
    } else {
        // 按时长：没有运行时长的一律垫底（系统服务节点就是这样），
        // 它们内部再按耗电、CPU 排。
        BOOL hasA = (ra >= 0), hasB = (rb >= 0);
        if (hasA != hasB) return hasA ? NSOrderedAscending : NSOrderedDescending;
        if (ra != rb) return ra > rb ? NSOrderedAscending : NSOrderedDescending;
        if (ma != mb) return ma > mb ? NSOrderedAscending : NSOrderedDescending;
        if (ca != cb) return ca > cb ? NSOrderedAscending : NSOrderedDescending;
    }
    return [a[@"name"] localizedCompare:b[@"name"]];
}

#pragma mark - 系统服务节点（未归类明细）

// PowerLog 节点表里没有对应应用行的守护进程节点，以前全被合并进「未归类」一行。
// 进程排行改为「拆开一个个显示」：一个节点一行，剩下没独立节点的再单列。
static NSString *BCServiceTailName(NSString *name) {
    NSString *s = name ?: @"";
    NSRange colon = [s rangeOfString:@":" options:NSBackwardsSearch];
    if (colon.location != NSNotFound && colon.location + 1 < s.length)
        s = [s substringFromIndex:colon.location + 1];
    NSRange dot = [s rangeOfString:@"." options:NSBackwardsSearch];
    if (dot.location != NSNotFound && dot.location + 1 < s.length)
        s = [s substringFromIndex:dot.location + 1];
    return s.length ? s : (name ?: @"");
}

// 排除：本轮真正在用的 App、屏幕 / 射频硬件节点（已走各自的分摊）、
// 桌面 SpringBoard / backboardd（已有自己的账目）。只认明显的守护进程名。
static BOOL BCIsServiceNode(NSString *name, NSDictionary *appRun) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    NSString *s = name.lowercaseString;
    if ([s hasPrefix:@"rootnode"] || [s hasPrefix:@"node"]) return NO;
    if ([s containsString:@"display"] || [s containsString:@"backlight"]) return NO;
    if (BCIsRadioHardwareName(name)) return NO;
    if ([s containsString:@"springboard"] || [s containsString:@"backboard"]) return NO;
    NSString *bid = BCBundleFromNode(name);
    if (bid.length && appRun[bid]) return NO;
    NSString *tail = BCServiceTailName(name).lowercaseString;
    BOOL daemon = [s hasPrefix:@"daemon:"] || [s containsString:@"daemon"] ||
                  [s containsString:@"service"] ||
                  (tail.length >= 3 && tail.length <= 20 && [tail hasSuffix:@"d"]);
    return daemon;
}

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
        if ([logged isKindOfClass:NSNumber.class] && logged.doubleValue >= 0 && totalMah > 0) {
            mah = MIN(totalMah, logged.doubleValue * logScale);
            measured = YES;
        } else if (cpuOK && cpu > 0 && cpuTotal > 0.001 && totalMah > 0) {
            mah = cpu / cpuTotal * totalMah;
        }
        NSString *name = [appNames[bid] isKindOfClass:NSString.class] ? appNames[bid] : bid;
        // 系统可能已经把这块屏幕电直接写进这个 App 的能量行（RootNodeID 维度），
        // 那它已经在 mah 里了，只是要记下来给行尾标「含屏」用。
        double sysScreen = 0;
        if (mah >= 0) {
            NSNumber *sd = self.appDisplayMap[bid];
            if ([sd isKindOfClass:NSNumber.class]) sysScreen = sd.doubleValue * logScale;
            sysScreen = MIN(sysScreen, mah);
        }
        // 同一行的射频电：系统按 RootNodeID=WiFi/Baseband 直接记在 App 名下的
        // 那部分，已经在 mah 里了，只是要标「含网」。屏幕与射频是这一行的两个
        // 不同组成，两者相加不能超过 mah。
        double sysRadio = 0;
        if (mah >= 0) {
            NSNumber *rd = self.appRadioMap[bid];
            if ([rd isKindOfClass:NSNumber.class]) sysRadio = rd.doubleValue * logScale;
            sysRadio = MIN(sysRadio, MAX(0.0, mah - sysScreen));
        }
        [list addObject:@{@"key": [@"app:" stringByAppendingString:bid],
                          @"name": name,
                          @"run": @(run),
                          @"cpu": @(cpuOK ? cpu : -1),
                          @"raw": ([logged isKindOfClass:NSNumber.class] ? logged : @(-1)),
                          @"mah": @(mah),
                          @"screen": @(sysScreen),
                          @"radio": @(sysRadio),
                          @"radioEst": @NO,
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
        if ([noded isKindOfClass:NSNumber.class] && noded.doubleValue > 0 && totalMah > 0) {
            mah = MIN(totalMah, noded.doubleValue * logScale);
        } else if (cpuOK && cpu > 0 && cpuTotal > 0.001 && totalMah > 0) {
            mah = cpu / cpuTotal * totalMah;
        }
        [list addObject:@{@"key": [@"proc:" stringByAppendingString:name],
                          @"name": name,
                          @"run": @(run),
                          @"cpu": @(cpuOK ? cpu : -1),
                          @"mah": @(mah),
                          @"raw": ([noded isKindOfClass:NSNumber.class] ? noded : @(-1)),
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
        // PowerLog 自己按 App 记的前台亮屏时长。只有 SpringBoard 这一路
        // 完全采不到（isFrontmost 改名 / 拿不到应用列表）时才整份启用，
        // 避免一部分 App 用本轮秒数、另一部分用 24 小时秒数，比例失真。
        NSDictionary *plFront = [self.appScreenOnMap isKindOfClass:NSDictionary.class]
            ? self.appScreenOnMap : @{};
        double frontTotal = 0;
        for (NSNumber *v in front.allValues) {
            if ([v isKindOfClass:NSNumber.class]) frontTotal += v.doubleValue;
        }
        BOOL usePLFront = (frontTotal < 5.0 && plFront.count > 0);
        NSMutableDictionary<NSString *, NSNumber *> *weights = [NSMutableDictionary dictionary];
        double weightSum = 0;
        for (NSDictionary *row in list) {
            if (![row[@"app"] boolValue]) continue;
            NSString *bid = [row[@"key"] hasPrefix:@"app:"] ? [row[@"key"] substringFromIndex:4] : nil;
            if (!bid.length) continue;
            // 优先用前台亮屏时长（真正的「在用」），没有这项数据再退回亮屏运行时长。
            double w = usePLFront ? [plFront[bid] doubleValue] : [front[bid] doubleValue];
            if (w <= 0) w = [onMap[bid] doubleValue];
            if (w <= 0) continue;
            weights[bid] = @(w);
            weightSum += w;
        }
        if (rest > 0.5 && weightSum > 0) {
            // 只摊「亮屏时间里确实在用 App」的那一段：桌面、锁屏上滑来滑去的时间
            // 没有对应 App，那部分屏幕电仍然留在「未归类」。
            // 用 PowerLog 的 24 小时结构兜底时，分子分母不是同一个时间窗，
            // 不能再按本轮亮屏秒数缩放，直接归一化分摊。
            double screenOnSec = [d[@"screenOnSeconds"] doubleValue];
            if (!usePLFront && screenOnSec > 1.0) rest *= MIN(1.0, weightSum / screenOnSec);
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
                    m[@"screen"] = @([row[@"screen"] doubleValue] + share);
                    [adjusted addObject:m];
                } else {
                    [adjusted addObject:row];
                }
            }
            list = adjusted;
        }
    }

    // 射频（Wi-Fi / 蜂窝 / 基带 / 蓝牙）分摊：系统已经直接按 App 记账的那部分
    // 已经含在各行 mah 里，行尾标「含网」即可；剩下没有主人的（独立射频节点、
    // 桌面锁屏、息屏后台流量）按「各 App 非屏幕实测能耗」的占比摊回。
    // 这里刻意不用前台亮屏时长：后台下载、息屏推送、微信常驻收消息的流量跟
    // 前台时长完全不成比例，用实测能耗当权重更贴近「谁在用这块电」，但仍只是
    // 估算，行尾标「含网(估)」，诊断页也会把「待摊」单列出来。
    // 摊出去的钱从「未归类」里出，账目仍然闭合。
    if (self.powerRadioKnown && self.powerRadioMah > 0 && totalMah > 0 && list.count) {
        double restRadio = MAX(0.0, self.powerRadioMah - self.powerAppRadioMah -
                                    self.powerHomeRadioMah) * logScale;
        double accountedPre = 0;
        for (NSDictionary *row in list) {
            double m = [row[@"mah"] doubleValue];
            if (m >= 0) accountedPre += m;
        }
        restRadio = MIN(restRadio, MAX(0.0, totalMah - accountedPre));
        if (restRadio > 0.5) {
            NSMutableDictionary<NSString *, NSNumber *> *w = [NSMutableDictionary dictionary];
            double wSum = 0;
            for (NSDictionary *row in list) {
                if (![row[@"app"] boolValue]) continue;
                NSString *bid = [row[@"key"] substringFromIndex:4];
                double e = [self.appMahMap[bid] doubleValue];
                double s = [self.appDisplayMap[bid] doubleValue];
                // 去掉屏幕电，剩下的主要是 CPU + 网络 + 其他，用它当射频权重。
                double base = MAX(0.0, e - s);
                if (base <= 0) base = e * 0.3;   // 能耗几乎全是屏幕的 App 给个小权重
                if (base <= 0) continue;
                w[bid] = @(base);
                wSum += base;
            }
            if (wSum > 0) {
                NSMutableArray *adjusted = [NSMutableArray arrayWithCapacity:list.count];
                for (NSDictionary *row in list) {
                    NSString *bid = [row[@"key"] hasPrefix:@"app:"]
                        ? [row[@"key"] substringFromIndex:4] : nil;
                    double ww = bid ? [w[bid] doubleValue] : 0;
                    if (ww > 0) {
                        NSMutableDictionary *m = [row mutableCopy];
                        double share = restRadio * ww / wSum;
                        m[@"mah"] = @([row[@"mah"] doubleValue] + share);
                        m[@"radio"] = @([row[@"radio"] doubleValue] + share);
                        if (share > 0.5) m[@"radioEst"] = @YES;
                        [adjusted addObject:m];
                    } else {
                        [adjusted addObject:row];
                    }
                }
                list = adjusted;
            }
        }
    }

    [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return BCProcRowCompare(a, b, self.mode);
    }];
    // 账目闭合：先用「全部进程」算未归类耗电，再做 300 行截断。这样按耗电排序时，
    // 被截断丢掉的尾部小进程不会被错当成「未归类」，这一行在两种排序下数值一致。
    double accountedMah = 0;
    for (NSDictionary *row in list) {
        double m = [row[@"mah"] doubleValue];
        if (m >= 0) accountedMah += m;
    }
    double unaccountedMah = totalMah > 0 ? MAX(0.0, totalMah - accountedMah) : 0;

    if (list.count > 300) [list removeObjectsInRange:NSMakeRange(300, list.count - 300)];

    // 「未归类」不再合成一行：把 PowerLog 里没有归到应用 / 进程的系统服务节点
    // 一个个列出来，剩下没有独立节点的再按息屏 / 内核单列。屏幕分摊、射频分摊
    // 照旧摊给 App，这里只拆「没主人的那部分」，不动那两套账。
    // 全部明细行加起来仍等于 unaccountedMah，所以「合计」依旧闭合。
    if (totalMah > 0) {
        NSMutableArray<NSDictionary *> *sysRows = [NSMutableArray array];
        double sysUsed = 0;

        // 已被进程行认领的名字，避免同一个守护进程出现两行。
        NSMutableSet<NSString *> *claimed = [NSMutableSet set];
        for (NSDictionary *r in list) {
            NSString *k = [r[@"key"] isKindOfClass:NSString.class] ? r[@"key"] : @"";
            if ([k hasPrefix:@"proc:"]) [claimed addObject:[k substringFromIndex:5].lowercaseString];
        }

        // 同一守护进程可能有多个节点名（Daemon:apsd / com.apple.apsd），
        // 合并成一行，避免生成重复的 BatteryCycleKey。
        NSMutableDictionary<NSString *, NSNumber *> *byName = [NSMutableDictionary dictionary];
        for (NSString *node in self.nodeMahMap) {
            NSNumber *v = self.nodeMahMap[node];
            if (![v isKindOfClass:NSNumber.class] || v.doubleValue <= 0) continue;
            if (!BCIsServiceNode(node, appRun)) continue;
            NSString *tail = BCServiceTailName(node);
            if (!tail.length || [claimed containsObject:tail.lowercaseString]) continue;
            double m = v.doubleValue * logScale;
            if (m < 0.05) continue;
            byName[tail] = @([byName[tail] doubleValue] + m);
        }
        NSMutableArray<NSDictionary *> *svc = [NSMutableArray array];
        for (NSString *tailName in byName) {
            [svc addObject:@{@"name": tailName, @"mah": byName[tailName]}];
        }
        [svc sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            double ma = [a[@"mah"] doubleValue], mb = [b[@"mah"] doubleValue];
            if (ma != mb) return ma > mb ? NSOrderedAscending : NSOrderedDescending;
            return [a[@"name"] localizedCompare:b[@"name"]];
        }];

        // 系统服务最多吃掉未归类的 70%，给息屏 / 内核留位置；也避免实测节点
        // 与屏幕 / 射频账目有重叠时把这一整块撑满。
        double svcSum = 0;
        for (NSDictionary *s in svc) svcSum += [s[@"mah"] doubleValue];
        double cap = unaccountedMah * 0.7;
        double shrink = (svcSum > cap && svcSum > 0) ? cap / svcSum : 1.0;
        for (NSDictionary *s in svc) {
            NSString *svcName = s[@"name"];
            double m = [s[@"mah"] doubleValue] * shrink;
            if (m < 0.05) continue;
            sysUsed += m;
            [sysRows addObject:@{@"key": [@"sys:" stringByAppendingString:svcName],
                                 @"name": svcName,
                                 @"run": @(-1),
                                 @"cpu": @(-1),
                                 @"mah": @(m),
                                 @"sub": @"系统服务 · PowerLog 实测节点",
                                 @"measured": @NO,
                                 @"app": @NO,
                                 @"unaccounted": @YES}];
        }

        // 没有独立节点的待机与内核开销，按本轮息屏 / 亮屏时长拆成两行。
        double rest = MAX(0.0, unaccountedMah - sysUsed);
        double onSec = [d[@"screenOnSeconds"] doubleValue];
        double offSec = [d[@"screenOffSeconds"] doubleValue];
        double idleRatio = (onSec + offSec > 1.0) ? offSec / (onSec + offSec) : 0.6;
        idleRatio = MIN(0.9, MAX(0.1, idleRatio));
        double idleMah = rest * idleRatio;
        double kernelMah = MAX(0.0, rest - idleMah);
        [sysRows addObject:@{@"key": @"sys:idle",
                             @"name": @"息屏待机",
                             @"run": @(-1),
                             @"cpu": @(-1),
                             @"mah": @(idleMah),
                             @"sub": @"息屏后台唤醒 / 全天候显示 / 待机基线",
                             @"measured": @NO,
                             @"app": @NO,
                             @"unaccounted": @YES}];
        [sysRows addObject:@{@"key": @"sys:kernel",
                             @"name": @"内核 / 其他",
                             @"run": @(-1),
                             @"cpu": @(-1),
                             @"mah": @(kernelMah),
                             @"sub": @"kernel_task、驱动与中断、量纲与读数残差",
                             @"measured": @NO,
                             @"app": @NO,
                             @"unaccounted": @YES}];

        // 明细行并进排行里一起排：按耗电时按 mAh 插进各进程之间，按时长时
        // （系统服务没有时长）落到列表末尾。以前是「永远置顶且固定按耗电」，
        // 系统服务多的时候首屏全是它们，切排序整页看不出变化。
        [list addObjectsFromArray:sysRows];
        [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return BCProcRowCompare(a, b, self.mode);
        }];
        // 顶部「合计」：各进程 + 上面每一条明细 = 本轮放电，用户不用自己一行行加。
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
                      @"「实测·含屏」= 这行电里含屏幕耗电：系统直接记在它名下的，或按你亮屏使用它的时长摊进来的。\n"
                      @"「含网」= 这行里含 Wi-Fi / 蜂窝电，系统按硬件维度直接记在 App 名下的实测部分；「含网(估)」= 独立射频节点 / 息屏后台那部分没主人的电，按各 App 非屏幕实测能耗占比摊回来的估算。\n"
                      @"置顶的「合计」下面，没归到进程的耗电拆成一条条独立行：系统服务是 PowerLog 里认出的守护进程节点（实测），息屏待机与内核 / 其他按本轮息屏、亮屏时长折算；这些行加起来 = 合计 − 各进程。\n"
                      @"屏幕分摊与射频分摊照旧摊给各 App，不会在这些行里重复记一笔。\n"
                      @"以 root 运行的系统守护进程，SpringBoard 读不到 CPU，进程行只能显示运行时长，耗电列是「—」。"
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
    BCThemeInstallTable(self.table);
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
            strongSelf.appDisplayMap = [info[@"displayByApp"] isKindOfClass:NSDictionary.class]
                ? info[@"displayByApp"] : @{};
            strongSelf.nodeMahMap = [info[@"nodes"] isKindOfClass:NSDictionary.class] ? info[@"nodes"] : @{};
            strongSelf.powerLogTotal = [info[@"totalMah"] doubleValue];
            strongSelf.powerDisplayMah = [info[@"display"] doubleValue];
            strongSelf.powerAppDisplayMah = [info[@"appDisplay"] doubleValue];
            strongSelf.powerHomeDisplayMah = [info[@"homeDisplay"] doubleValue];
            strongSelf.powerDisplayKnown = [info[@"displayKnown"] boolValue];
            strongSelf.appRadioMap = [info[@"radioByApp"] isKindOfClass:NSDictionary.class]
                ? info[@"radioByApp"] : @{};
            strongSelf.powerRadioMah = [info[@"radio"] doubleValue];
            strongSelf.powerAppRadioMah = [info[@"appRadio"] doubleValue];
            strongSelf.powerHomeRadioMah = [info[@"homeRadio"] doubleValue];
            strongSelf.powerRadioKnown = [info[@"radioKnown"] boolValue];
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
    BCStyleGlassCell(cell);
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
        ![key hasPrefix:@"sys:"] &&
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
        // 顶部合计：各进程 + 下面每一条明细，正好等于本轮放电量，省得自己加。
        sub.text = @"各进程 + 各条明细 = 本轮放电（含息屏待机）";
        value.text = mah >= 0 ? [NSString stringWithFormat:@"%.0fmAh", mah] : @"—";
        value.textColor = [UIColor labelColor];
    } else if (unaccounted) {
        // 拆开后每一行写自己的口径，不再共用「未归类」那一句笼统副标题。
        NSString *custom = row[@"sub"];
        sub.text = ([custom isKindOfClass:NSString.class] && custom.length)
            ? custom
            : (self.powerRadioKnown
                ? @"内核、系统服务、息屏待机等没有归到进程的耗电（射频已标记 / 分摊）"
                : @"桌面、锁屏、息屏待机、射频、内核等没有归到进程的耗电");
        value.text = mah >= 0
            ? (mah < 10 ? [NSString stringWithFormat:@"%.1fmAh", mah]
                        : [NSString stringWithFormat:@"%.0fmAh", mah])
            : @"—";
        value.textColor = [UIColor labelColor];
    } else {
        NSString *cpuText = cpuOK ? [NSString stringWithFormat:@"CPU %@", BCClock(cpu)] : @"CPU 不可读";
        NSString *sourceText = measured ? @"实测" : @"估算";
        // 「含屏」= 这行 mAh 里已经按亮屏使用时长摊进了屏幕耗电。
        if ([row[@"screen"] doubleValue] > 0.5) {
            sourceText = [sourceText stringByAppendingString:@"·含屏"];
        }
        // 「含网」= 这行里含 Wi-Fi / 蜂窝电。系统直接记账的是实测量，
        // 按非屏幕能耗占比摊回来的是估算，后缀 (估) 区分，不混为一谈。
        if ([row[@"radio"] doubleValue] > 0.5) {
            sourceText = [sourceText stringByAppendingString:
                          [row[@"radioEst"] boolValue] ? @"·含网(估)" : @"·含网"];
        }
        if (self.mode == 1) {
            if (mah >= 0) {
                double share = self.totalMah > 0 ? MIN(100.0, mah / self.totalMah * 100.0) : 0;
                sub.text = [NSString stringWithFormat:@"%@ · 占比 %.0f%% · %@", cpuText, share, sourceText];
            } else {
                // 本轮放电量还是 0（刚拔线、库仑计还没动），没有分母可分
                sub.text = [NSString stringWithFormat:@"%@ · 本轮还没掉电", cpuText];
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
@property(nonatomic,strong) BCDescCard *descCard;      // 页面最底部的说明卡
@property(nonatomic,strong) UIView *descFooter;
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
    // 充电记录入口也并进了那张统计卡的最后一行（「本轮结束」下方），
    // 不再单独占一个「充电」分组。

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

    // 「关于 → 说明」不再单独成组：完整规则页的入口已经并进页面最底部那张
    // 说明卡（「查看完整说明 ›」），和正文、署名放在一起。

    PSSpecifier *diag = [PSSpecifier groupSpecifierWithName:@"诊断"];
    [diag setProperty:@"用于反馈问题，各项含义见页面底部的说明。" forKey:@"footerText"];
    [items addObject:diag];
    for (NSArray *row in @[@[@"diagVersion", @"插件版本"],
                           @[@"diagRestart", @"本轮启动"],
                           @[@"diagHeartbeat", @"最近心跳"],
                           @[@"diagCPU", @"CPU 采集"],
                           @[@"diagProc", @"进程识别"],
                           @[@"diagBattery", @"电池容量 / 剩余"],
                           @[@"diagPowerLog", @"PowerLog"],
                           @[@"diagScreen", @"屏幕分摊"],
                           @[@"diagRadio", @"射频分摊"],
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
    [self buildTableFooter];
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
    __weak typeof(self) weakSelf = self;
    top.stat.onOpenCharges = ^{ [weakSelf openChargeHistory]; };
    self.topHeader = top;
    self.headerView = top.stat;

    CGFloat headerH = top.contentHeight + BCSpace16;   // 卡片投影余量
    top.frame = CGRectMake(0, 0, width, headerH);
    self.table.tableHeaderView = top;
}

// 统计卡里的「充电记录」没有 specifier，直接 push 独立页。
- (void)openChargeHistory {
    BCChargeController *vc = [[BCChargeController alloc] init];
    [self.navigationController pushViewController:vc animated:YES];
}

// 底部说明卡里的「查看完整说明」
- (void)openInfoPage {
    BCInfoController *vc = [[BCInfoController alloc] init];
    [self.navigationController pushViewController:vc animated:YES];
}

// 说明卡放在整页最底部：它跟上面的数字无关，挂在顶部会挡着「亮屏 / 息屏」，
// 也让第一次打开的人得先读一段话才看到数据。
- (void)buildTableFooter {
    CGFloat width = self.table.bounds.size.width;
    if (width <= 0) width = [UIScreen mainScreen].bounds.size.width;
    CGRect group = [self bcGroupCardFrame];

    BCDescCard *card = [[BCDescCard alloc] initWithFrame:CGRectZero];
    card.body.text = @"此插件主要的作用是停止充电后记录亮屏与息屏的时间，便于查看续航与app耗电是否有正常。";
    card.sign.text = @"Ntonia —— 如其无用，卸之可也";
    __weak typeof(self) weakSelf = self;
    card.onTapDetail = ^{ [weakSelf openInfoPage]; };

    CGFloat cw = group.size.width > 0 ? group.size.width : width - 32;
    CGSize bodySize = [card.body sizeThatFits:CGSizeMake(cw - 2 * BCInset, CGFLOAT_MAX)];
    CGFloat h = BCSpace16 + bodySize.height + BCSpace8 + BCSpace24 + BCSpace4 + BCSpace24 + BCSpace16;
    card.frame = CGRectMake(group.origin.x, BCSpace8, cw, h);

    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, h + BCSpace32)];
    wrap.backgroundColor = [UIColor clearColor];
    [wrap addSubview:card];

    self.descCard = card;
    self.descFooter = wrap;
    self.table.tableFooterView = wrap;
}

// 宽度变化（旋转、分屏、第一次布局）后重算，尺寸没变就不重设，
// 免得设置 tableFooterView 反过来又触发一次布局。
- (void)layoutTableFooter {
    if (!self.descCard || !self.descFooter) return;
    CGFloat width = self.table.bounds.size.width;
    if (width <= 0) return;
    CGRect group = [self bcGroupCardFrame];
    CGFloat cw = group.size.width > 120 ? group.size.width : width - 32;
    BCDescCard *card = self.descCard;
    CGSize bodySize = [card.body sizeThatFits:CGSizeMake(cw - 2 * BCInset, CGFLOAT_MAX)];
    CGFloat h = BCSpace16 + bodySize.height + BCSpace8 + BCSpace24 + BCSpace4 + BCSpace24 + BCSpace16;

    if (fabs(card.frame.size.width - cw) < 0.5 &&
        fabs(card.frame.size.height - h) < 0.5 &&
        fabs(card.frame.origin.x - group.origin.x) < 0.5) {
        return;
    }
    card.frame = CGRectMake(group.origin.x, BCSpace8, cw, h);
    self.descFooter.frame = CGRectMake(0, 0, width, h + BCSpace32);
    self.table.tableFooterView = self.descFooter;
}

// grouped 样式里，分组标题自己占 30pt 上下，再加一段空 footer，两张卡之间就空出
// 50pt 以上。这里把标题压到 20、空 footer 压到 4；最后一个分组（诊断）带说明文字，
// 保留自适应高度，不能压。
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return 20.0;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    NSInteger last = (NSInteger)self.table.numberOfSections - 1;
    if (section >= last) return UITableViewAutomaticDimension;
    return 4.0;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutTableFooter];
    BCTopHeaderView *top = self.topHeader;
    CGFloat width = self.table.bounds.size.width;
    if (!top || width <= 0) return;

    CGRect group = [self bcGroupCardFrame];
    top.insetX = group.origin.x;
    CGFloat headerH = top.contentHeight + BCSpace16;   // 卡片投影余量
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
    BCThemeInstallTable(self.table);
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

// 本轮累计放电量（mAh）。主口径是「电量百分比差 × 电池容量」：百分比是系统
// 公布、单调不回跳的量，容量由设置包从 IOKit 读（4393mAh 这种）；掉电不到 1%
// 的那一段才用库仑计残量差补（见 BCDischargeMah）。
// 不用 MobileGestalt 的 BatteryCurrentCapacity —— 它给的是百分比，
// 当 mAh 差值用会算出「剩余 49mAh」「放电 3139mAh」这种错数。
- (double)totalDischargeMah:(NSDictionary *)d {
    // PowerLog 的 totalMah 是整个查询窗口（最长 24 小时）的能耗总和，绝不拿来当本轮总量。
    return MAX(0, BCTotalDischargeMah(d));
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
        // PowerLog 的 shares 可能来自「本轮窗口」，也可能是 24 小时兜底窗口——
        // 后者放进「本轮」页面里会变成「我明明只用了 3 小时，它按一天算占比」。
        // 所以这里只用它推 mAh，占比统一由 mAh ÷ 本轮放电量算，两个数永远自洽。
        NSNumber *fromLog = [power[bid] isKindOfClass:NSNumber.class] ? power[bid] : nil;

        // 绝对 mAh 只在「本轮确实掉了电」时才算。还没掉电（totalMah=0）时
        // PowerLog 的原始能耗值没有分母可校准，直接显示会变成几万 mAh。
        double mah = -1;
        NSNumber *logMah = [powerMah[bid] isKindOfClass:NSNumber.class] ? powerMah[bid] : nil;
        if (totalMah > 0) {
            if (logMah && logMah.doubleValue >= 0) {
                mah = MIN(totalMah, logMah.doubleValue * logScale);
            } else if (fromLog) {
                mah = MIN(totalMah, fromLog.doubleValue * totalMah);
            } else if (cpuTotal > 0.001) {
                // PowerLog 读不到时按累计 CPU 时间折算；cpuTotal 是整轮累计。
                mah = MIN(totalMah, [cpus[bid] doubleValue] / cpuTotal * totalMah);
            }
        }
        if (mah >= 0 && totalMah > 0) pct = MIN(1.0, mah / totalMah);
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
    // 这一行是该页所有进程的合计，给百分比没有意义（永远是 100%），只显示 mAh；
    // 没掉电时连 mAh 都给不出，显示「—」。
    double otherPct = -1;
    double otherMah = totalMah > 0 ? totalMah : -1;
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
        status = @"尚未开始 · 拔线后自动计时";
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

    // 与列表、总耗电用同一套口径。括号里的说明必须和数字同源：数值走百分比
    // 就写「掉电 x% × 容量」，走库仑计就写起止残量，不能混着写。
    BCDischargeSource src = BCDischargeNone;
    double cycleMah = BCDischargeMah(d, &src);
    double startMahHere = [d[@"cycleStartMah"] doubleValue];
    double lastMahHere = [d[@"lastRemainingMah"] doubleValue];
    double startPctHere = [d[@"cycleStartPercent"] doubleValue];
    NSString *mahText = [d[@"active"] boolValue] ? @"还没掉电" : @"暂无记录";
    if (cycleMah > 0) {
        if (src == BCDischargeGauge) {
            mahText = [NSString stringWithFormat:@"%.0fmAh（库仑计 %.0f → %.0fmAh）",
                       cycleMah, startMahHere, lastMahHere];
        } else if (src == BCDischargePercent) {
            mahText = [NSString stringWithFormat:@"%.0fmAh（掉电 %.0f%% × %.0fmAh）",
                       cycleMah, startPctHere - pct, cap];
        } else {
            mahText = [NSString stringWithFormat:@"%.0fmAh", cycleMah];
        }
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
    // 没接入时把具体原因写出来（没有 RootNodeID 列 / 10 号没数据），
    // 不再只给一句「未找到屏幕节点」让人无从下手。
    NSString *screenText = @"—";
    if (self.powerInfo) {
        if ([self.powerInfo[@"displayKnown"] boolValue]) {
            NSString *src = [self.powerInfo[@"displaySource"] isKindOfClass:NSString.class]
                ? self.powerInfo[@"displaySource"] : @"";
            // PowerLog 的能量值量纲不固定（1/1000 mAh 或其他），而且查询窗口在本轮
            // 没数据时回落到「最近 24 小时」。直接把原始值写成 mAh 会得到一个远大于
            // 电池容量的数（有人看到过 22927 mAh）。这里用「屏幕占该窗口总能耗的比例
            // × 本轮实际放电量」折算：比例与量纲无关，结果天然被本轮放电量夹住。
            // 充电中 / 刚拔线还没掉电时没有分母，只报比例，绝不拿原始量纲冒充 mAh。
            double cycleMah = [self totalDischargeMah:d];
            double logTotal = self.powerLogTotalMah;
            NSString *head = src.length ? [NSString stringWithFormat:@"已接入 · %@", src]
                                        : @"已接入";
            double s = (cycleMah > 0 && logTotal > 0) ? cycleMah / logTotal : 0;
            if (!(s > 0.0001 && s < 100.0)) {
                double dRaw = [self.powerInfo[@"display"] doubleValue];
                double pct = logTotal > 0 ? MIN(100.0, dRaw / logTotal * 100.0) : 0;
                screenText = (pct > 0.5)
                    ? [NSString stringWithFormat:
                       @"%@ · 屏幕占窗口能耗 %.0f%% · 本轮还没放电，拔线后折算 mAh", head, pct]
                    : [NSString stringWithFormat:@"%@ · 本轮还没放电，拔线后折算 mAh", head];
            } else {
                double dm = [self.powerInfo[@"display"] doubleValue] * s;
                double adm = [self.powerInfo[@"appDisplay"] doubleValue] * s;
                double hdm = [self.powerInfo[@"homeDisplay"] doubleValue] * s;
                dm = MIN(dm, cycleMah);
                adm = MIN(adm, dm);
                hdm = MIN(hdm, MAX(0.0, dm - adm));
                double restm = MAX(0.0, dm - adm - hdm);
                NSString *account;
                if (restm < 1.0 && adm > 0.5) {
                    account = [NSString stringWithFormat:
                               @"屏幕约 %.0f mAh 全部记到各 App 名下（按本轮折算）", dm];
                } else {
                    account = [NSString stringWithFormat:
                               @"屏幕约 %.0f mAh：系统记给 App %.0f · 桌面锁屏 %.0f · 待摊 %.0f（按本轮折算）",
                               dm, adm, hdm, restm];
                }
                screenText = [NSString stringWithFormat:@"%@ · %@", head, account];
            }
        } else {
            screenText = gPLDisplayReason.length
                ? [NSString stringWithFormat:@"未接入 · %@", gPLDisplayReason]
                : @"未接入";
        }
    }

    // 射频分摊状态：和屏幕用同一套折算（比例 × 本轮放电量），不直接写原始量纲。
    // 另外把「认出了哪些节点名」也写出来，方便判断是不是把守护进程误认成硬件。
    NSString *radioText = @"—";
    if (self.powerInfo) {
        if ([self.powerInfo[@"radioKnown"] boolValue]) {
            NSString *src = [self.powerInfo[@"radioSource"] isKindOfClass:NSString.class]
                ? self.powerInfo[@"radioSource"] : @"";
            NSArray *names = [self.powerInfo[@"radioNames"] isKindOfClass:NSArray.class]
                ? self.powerInfo[@"radioNames"] : @[];
            NSString *namePart = @"";
            if (names.count) {
                NSArray *show = names.count > 3
                    ? [names subarrayWithRange:NSMakeRange(0, 3)] : names;
                namePart = [NSString stringWithFormat:@" [%@]",
                            [show componentsJoinedByString:@", "]];
            }
            double cycleMah = [self totalDischargeMah:d];
            double logTotal = self.powerLogTotalMah;
            NSString *head = src.length
                ? [NSString stringWithFormat:@"已接入 · %@", src] : @"已接入";
            double s = (cycleMah > 0 && logTotal > 0) ? cycleMah / logTotal : 0;
            if (!(s > 0.0001 && s < 100.0)) {
                // 同屏幕：充电中 / 本轮没放电时只报比例，不写原始量纲。
                double rRaw = [self.powerInfo[@"radio"] doubleValue];
                double pct = logTotal > 0 ? MIN(100.0, rRaw / logTotal * 100.0) : 0;
                radioText = (pct > 0.5)
                    ? [NSString stringWithFormat:
                       @"%@%@ · 射频占窗口能耗 %.0f%% · 本轮还没放电，拔线后折算 mAh",
                       head, namePart, pct]
                    : [NSString stringWithFormat:@"%@%@ · 本轮还没放电，拔线后折算 mAh",
                       head, namePart];
            } else {
                double rm  = [self.powerInfo[@"radio"] doubleValue] * s;
                double arm = [self.powerInfo[@"appRadio"] doubleValue] * s;
                double hrm = [self.powerInfo[@"homeRadio"] doubleValue] * s;
                rm = MIN(rm, cycleMah);
                arm = MIN(arm, rm);
                hrm = MIN(hrm, MAX(0.0, rm - arm));
                double restm = MAX(0.0, rm - arm - hrm);
                NSString *account = [NSString stringWithFormat:
                    @"射频约 %.0f mAh：系统记给 App %.0f · 桌面锁屏 %.0f · 待摊 %.0f（按本轮折算）",
                    rm, arm, hrm, restm];
                radioText = [NSString stringWithFormat:@"%@%@ · %@", head, namePart, account];
            }
        } else {
            radioText = gPLRadioReason.length
                ? [NSString stringWithFormat:@"未接入 · %@", gPLRadioReason]
                : @"未接入";
        }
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
        @"diagVersion": @{@"t": @"插件版本", @"v": BCPluginVersion(), @"c": [UIColor secondaryLabelColor]},
        @"diagRestart": @{@"t": @"本轮启动", @"v": restartText, @"c": [UIColor secondaryLabelColor]},
        @"diagHeartbeat": @{@"t": @"最近心跳", @"v": hbText, @"c": [UIColor secondaryLabelColor]},
        @"diagCPU": @{@"t": @"CPU 采集", @"v": cpuText, @"c": [UIColor secondaryLabelColor]},
        @"diagProc": @{@"t": @"进程识别", @"v": procText, @"c": [UIColor secondaryLabelColor]},
        @"diagBattery": @{@"t": @"电池容量 / 剩余", @"v": batText, @"c": [UIColor secondaryLabelColor]},
        @"diagPowerLog": @{@"t": @"PowerLog", @"v": plText, @"c": [UIColor secondaryLabelColor]},
        @"diagScreen": @{@"t": @"屏幕分摊", @"v": screenText, @"c": [UIColor secondaryLabelColor]},
        @"diagRadio": @{@"t": @"射频分摊", @"v": radioText, @"c": [UIColor secondaryLabelColor]},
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
    BCStyleGlassCell(cell);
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
        vc.appDisplayMap = [self.powerInfo[@"displayByApp"] isKindOfClass:NSDictionary.class]
                           ? self.powerInfo[@"displayByApp"] : @{};
        vc.nodeMahMap = [self.powerInfo[@"nodes"] isKindOfClass:NSDictionary.class]
                        ? self.powerInfo[@"nodes"] : @{};
        vc.powerLogTotal = self.powerLogTotalMah;
        vc.powerDisplayMah = [self.powerInfo[@"display"] doubleValue];
        vc.powerAppDisplayMah = [self.powerInfo[@"appDisplay"] doubleValue];
        vc.powerHomeDisplayMah = [self.powerInfo[@"homeDisplay"] doubleValue];
        vc.powerDisplayKnown = [self.powerInfo[@"displayKnown"] boolValue];
        vc.appRadioMap = [self.powerInfo[@"radioByApp"] isKindOfClass:NSDictionary.class]
                         ? self.powerInfo[@"radioByApp"] : @{};
        vc.powerRadioMah = [self.powerInfo[@"radio"] doubleValue];
        vc.powerAppRadioMah = [self.powerInfo[@"appRadio"] doubleValue];
        vc.powerHomeRadioMah = [self.powerInfo[@"homeRadio"] doubleValue];
        vc.powerRadioKnown = [self.powerInfo[@"radioKnown"] boolValue];
        vc.appScreenOnMap = [self.powerInfo[@"appScreenOn"] isKindOfClass:NSDictionary.class]
                            ? self.powerInfo[@"appScreenOn"] : @{};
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
            iconBox.layer.cornerRadius = BCRadiusChip;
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
