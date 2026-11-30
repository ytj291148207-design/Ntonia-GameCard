#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>

static NSString * const BCStatePath = @"/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist";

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
    NSDictionary *names = @{@"screenOnSeconds":@"屏幕亮屏：正在读取", @"screenOffSeconds":@"屏幕熄屏：正在读取", @"active":@"统计状态：正在读取", @"lastCharging":@"电源状态：正在读取", @"lastBatteryPercent":@"当前电量：正在读取", @"cycleStart":@"本轮开始：尚无记录"};
    for (NSString *key in @[@"screenOnSeconds", @"screenOffSeconds", @"active", @"lastCharging", @"lastBatteryPercent", @"cycleStart"]) {
        PSSpecifier *row = [PSSpecifier preferenceSpecifierNamed:names[key] target:self set:NULL get:NULL detail:Nil cell:7 edit:Nil];
        [row setProperty:key forKey:@"BatteryCycleKey"];
        [rows addObject:row];
        [items addObject:row];
    }
    self.statRows = rows;
    PSSpecifier *help = [PSSpecifier groupSpecifierWithName:@"统计规则"];
    [help setProperty:@"首次安装后需让插件观察到电池充满至 100%，再拔掉电源才开始统计。统计期间只要接入充电器，本轮会清零；拔线后开始新一轮。请保持插件已安装并正常加载。" forKey:@"footerText"];
    [items addObject:help];
    _specifiers = [items copy];
    return _specifiers;
}
- (void)viewDidLoad { [super viewDidLoad]; self.title = @"电池周期统计"; [self refreshValues]; }
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; [self.refreshTimer invalidate]; self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:2 target:self selector:@selector(refreshValues) userInfo:nil repeats:YES]; }
- (void)viewDidDisappear:(BOOL)animated { [super viewDidDisappear:animated]; [self.refreshTimer invalidate]; self.refreshTimer = nil; }
- (NSString *)duration:(double)value {
    NSInteger seconds = MAX(0, (NSInteger)value), hours = seconds / 3600, minutes = (seconds % 3600) / 60;
    return hours ? [NSString stringWithFormat:@"%ld 小时 %ld 分钟", (long)hours, (long)minutes] : [NSString stringWithFormat:@"%ld 分钟", (long)minutes];
}
- (void)refreshValues {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:BCStatePath];
    if (![d isKindOfClass:NSDictionary.class]) d = @{};
    BOOL active = [d[@"active"] boolValue], charging = [d[@"lastCharging"] boolValue];
    NSInteger percent = [d[@"lastBatteryPercent"] respondsToSelector:@selector(integerValue)] ? [d[@"lastBatteryPercent"] integerValue] : -1;
    double on = [d[@"screenOnSeconds"] doubleValue], off = [d[@"screenOffSeconds"] doubleValue];
    NSDate *lastTick = [d[@"lastTick"] isKindOfClass:NSDate.class] ? d[@"lastTick"] : nil;
    if (active && lastTick) {
        double delta = MAX(0, [NSDate.date timeIntervalSinceDate:lastTick]);
        if ([d[@"lastTickScreenOn"] boolValue]) on += delta; else off += delta;
    }
    NSString *status = active ? @"正在统计" : ([d[@"hasStarted"] boolValue] ? @"等待拔线开始下一轮" : @"等待充满至 100% 后拔线");
    NSDate *startDate = [d[@"cycleStart"] isKindOfClass:NSDate.class] ? d[@"cycleStart"] : nil;
    NSString *start = startDate ? [NSDateFormatter localizedStringFromDate:startDate dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle] : @"尚无统计起点";
    NSString *level = percent >= 0 ? [NSString stringWithFormat:@"%ld%%", (long)percent] : @"未知";
    NSDictionary *values = @{
        @"screenOnSeconds":[NSString stringWithFormat:@"屏幕亮屏：%@", [self duration:on]],
        @"screenOffSeconds":[NSString stringWithFormat:@"屏幕熄屏：%@", [self duration:off]],
        @"active":[NSString stringWithFormat:@"统计状态：%@", status],
        @"lastCharging":[NSString stringWithFormat:@"电源状态：%@（%@）", charging?@"充电中":@"未充电", level],
        @"lastBatteryPercent":[NSString stringWithFormat:@"当前电量：%@", level],
        @"cycleStart":[NSString stringWithFormat:@"本轮开始：%@", start]
    };
    for (PSSpecifier *row in self.statRows) {
        NSString *key = [row propertyForKey:@"BatteryCycleKey"];
        NSString *value = values[key];
        if (value.length) row.name = value;
    }
    [self.table reloadData];
}
@end
