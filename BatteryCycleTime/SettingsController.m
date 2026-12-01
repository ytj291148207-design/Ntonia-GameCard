#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>

static NSString * const BCStatePath       = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static NSString * const BCLegacyStatePath = @"/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist";

static NSDictionary *BCReadState(void) {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:BCStatePath];
    if (![dict isKindOfClass:NSDictionary.class]) {
        dict = [NSDictionary dictionaryWithContentsOfFile:BCLegacyStatePath];
    }
    return [dict isKindOfClass:NSDictionary.class] ? dict : @{};
}

@interface BatteryCycleTimeSettingsController : PSListController
@property(nonatomic,strong) NSTimer *refreshTimer;
@property(nonatomic,strong) NSArray<PSSpecifier *> *statRows;
@end

@implementation BatteryCycleTimeSettingsController
- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    NSMutableArray *items = [NSMutableArray array];
    [items addObject:[PSSpecifier groupSpecifierWithName:@"上次充电后的屏幕时间"]];
    NSMutableArray *rows = [NSMutableArray array];
    NSArray *keys = @[@"screenOnSeconds", @"screenOffSeconds", @"totalSeconds", @"active", @"screenState",
                      @"lastCharging", @"cycleStart", @"cycleEnd"];
    NSDictionary *names = @{
        @"screenOnSeconds": @"屏幕亮屏",
        @"screenOffSeconds": @"屏幕熄屏",
        @"totalSeconds": @"本轮合计",
        @"active": @"统计状态",
        @"screenState": @"采样状态",
        @"lastCharging": @"电源状态",
        @"cycleStart": @"本轮开始",
        @"cycleEnd": @"本轮结束"
    };
    for (NSString *key in keys) {
        PSSpecifier *row = [PSSpecifier preferenceSpecifierNamed:names[key]
                                                          target:self
                                                             set:NULL
                                                             get:NULL
                                                          detail:Nil
                                                            cell:7
                                                            edit:Nil];
        [row setProperty:key forKey:@"BatteryCycleKey"];
        [rows addObject:row];
        [items addObject:row];
    }
    self.statRows = rows;
    PSSpecifier *help = [PSSpecifier groupSpecifierWithName:@"统计规则"];
    [help setProperty:@"0.2.1 起每 5 秒实测一次屏幕亮/灭状态（背光控制器 → displayStatus → 锁屏状态），不再只依赖熄屏/亮屏通知；本页按 1 秒刷新，并按最近一次采样向前外推，所以秒数会连续跳动。首次安装需观察到充满至 100% 后拔线才开始统计；统计期间接入充电器会结束本轮并保留数值，下一次拔线重新开始。" forKey:@"footerText"];
    [items addObject:help];
    _specifiers = [items copy];
    return _specifiers;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"电池周期-屏幕使用情况统计";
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
// 统一显示成 时:分:秒，并在括号里给出总秒数，方便直接读数
- (NSString *)duration:(double)value {
    NSInteger seconds = MAX(0, (NSInteger)value);
    NSInteger hours = seconds / 3600;
    NSInteger minutes = (seconds % 3600) / 60;
    NSInteger secs = seconds % 60;
    return [NSString stringWithFormat:@"%ld:%02ld:%02ld（%ld 秒）",
            (long)hours, (long)minutes, (long)secs, (long)seconds];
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
    if (active) {
        status = live ? @"正在统计" : @"统计中（插件未上报，数据已停滞）";
    } else if ([d[@"hasStarted"] boolValue]) {
        status = @"本轮已结束，等待拔线开始下一轮";
    } else {
        status = @"等待充满至 100% 后拔线";
    }

    NSString *level = percent >= 0 ? [NSString stringWithFormat:@"%ld%%", (long)percent] : @"未知";
    NSString *screen = @"未知";
    if ([d[@"screenOnNow"] respondsToSelector:@selector(boolValue)]) {
        BOOL onNow = [d[@"screenOnNow"] boolValue];
        NSString *source = [d[@"screenSource"] isKindOfClass:NSString.class] ? d[@"screenSource"] : @"unknown";
        screen = [NSString stringWithFormat:@"屏幕%@（来源 %@）", onNow ? @"亮着" : @"熄灭", source];
    }
    NSString *cycleEnd = [self stringForDate:d[@"cycleEnd"]];

    NSDictionary *values = @{
        @"screenOnSeconds": [NSString stringWithFormat:@"屏幕亮屏：%@", [self duration:on]],
        @"screenOffSeconds": [NSString stringWithFormat:@"屏幕熄屏：%@", [self duration:off]],
        @"totalSeconds": [NSString stringWithFormat:@"本轮合计：%@", [self duration:on + off]],
        @"active": [NSString stringWithFormat:@"统计状态：%@", status],
        @"screenState": [NSString stringWithFormat:@"采样状态：%@", screen],
        @"lastCharging": [NSString stringWithFormat:@"电源状态：%@（%@）", charging ? @"充电中" : @"未充电", level],
        @"cycleStart": [NSString stringWithFormat:@"本轮开始：%@", [self stringForDate:d[@"cycleStart"]]],
        @"cycleEnd": [NSString stringWithFormat:@"本轮结束：%@", cycleEnd]
    };
    for (PSSpecifier *row in self.statRows) {
        NSString *key = [row propertyForKey:@"BatteryCycleKey"];
        NSString *value = values[key];
        if (value.length) row.name = value;
    }
    [self.table reloadData];
}
@end
