//
//  BCCModuleSettingsController.m
//  BatteryCycleTime 控制中心模块设置
//
//  通过 CCSupport 的 CCSPreferencesRootListController 挂到「设置 → 控制中心 →
//  电池周期」：点击模块打开这个 PSListController，用来调磁贴太阳旋转速度。
//  偏好写在 com.netskao.batterycycletime.cc，BCCPanel.m 在 SpringBoard 里读同一份。
//
//  编译进 BatteryCycleTimeCC.bundle（和 BCCPanel.m 同一个 bundle），沿用
//  -undefined dynamic_lookup，PSListController / PSSpecifier 运行时再解析，
//  与 SettingsController.m 同一套路。
//
//  4.5.x 修复：开关 / 滑块的 set:/get: 不能传 NULL——那会让 cell 只显示、
//  不响应点击。这里给每个控件配自定义读写方法，用 CFPreferences 直接读写，
//  与 BCCPanel.m 里的读取逻辑共用同一个偏好域和 key。
//

#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <CoreFoundation/CoreFoundation.h>

static NSString * const BCCPrefsDomain = @"com.netskao.batterycycletime.cc";
static NSString * const BCCSpinEnabledKey = @"CCSunSpinEnabled";
static NSString * const BCCSpinSecondsKey = @"CCSunSpinSeconds";
static const NSInteger BCCSpinDefaultSeconds = 12;
static const NSInteger BCCSpinMinSeconds = 0;
static const NSInteger BCCSpinMaxSeconds = 20;

static void BCCPrefsSetValue(NSString *key, CFPropertyListRef value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key, value, (__bridge CFStringRef)BCCPrefsDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)BCCPrefsDomain);
}

static CFPropertyListRef BCCPrefsGetValue(NSString *key) {
    return CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)BCCPrefsDomain);
}

@interface BCCModuleSettingsController : PSListController
@end

@implementation BCCModuleSettingsController

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;

    NSMutableArray *items = [NSMutableArray array];

    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:@"磁贴太阳旋转"];
    [group setProperty:@"太阳图标会单独顺时针旋转，月牙静止。单位是「秒/圈」，改完重新打开控制中心生效。"
                forKey:@"footerText"];
    [items addObject:group];

    // 开关：开启/关闭太阳旋转。
    PSSpecifier *enabled = [PSSpecifier preferenceSpecifierNamed:@"开启旋转"
                                                          target:self
                                                             set:@selector(setSpinEnabled:forSpecifier:)
                                                             get:@selector(spinEnabledForSpecifier:)
                                                          detail:Nil
                                                            cell:PSSwitchCell
                                                            edit:Nil];
    [items addObject:enabled];

    // 滑块：0–20 秒/圈，默认 12；0 表示不转。
    PSSpecifier *speed = [PSSpecifier preferenceSpecifierNamed:@"旋转速度"
                                                        target:self
                                                           set:@selector(setSpinSeconds:forSpecifier:)
                                                           get:@selector(spinSecondsForSpecifier:)
                                                        detail:Nil
                                                          cell:PSSliderCell
                                                          edit:Nil];
    [speed setProperty:@(BCCSpinMinSeconds) forKey:@"min"];
    [speed setProperty:@(BCCSpinMaxSeconds) forKey:@"max"];
    [speed setProperty:@YES forKey:@"showValue"];
    [speed setProperty:@YES forKey:@"isContinuous"];
    [items addObject:speed];

    _specifiers = [items copy];
    return _specifiers;
}

#pragma mark 偏好读写

- (void)setSpinEnabled:(id)value forSpecifier:(PSSpecifier *)specifier {
    BOOL on = [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : YES;
    BCCPrefsSetValue(BCCSpinEnabledKey, on ? kCFBooleanTrue : kCFBooleanFalse);
}

- (id)spinEnabledForSpecifier:(PSSpecifier *)specifier {
    BOOL on = YES;
    CFPropertyListRef ref = BCCPrefsGetValue(BCCSpinEnabledKey);
    if (ref) {
        if (CFGetTypeID(ref) == CFBooleanGetTypeID()) on = CFBooleanGetValue(ref);
        CFRelease(ref);
    }
    return @(on);
}

- (void)setSpinSeconds:(id)value forSpecifier:(PSSpecifier *)specifier {
    double seconds = [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : BCCSpinDefaultSeconds;
    if (seconds < BCCSpinMinSeconds) seconds = BCCSpinMinSeconds;
    if (seconds > BCCSpinMaxSeconds) seconds = BCCSpinMaxSeconds;
    BCCPrefsSetValue(BCCSpinSecondsKey, (__bridge CFNumberRef)@(seconds));
}

- (id)spinSecondsForSpecifier:(PSSpecifier *)specifier {
    double seconds = BCCSpinDefaultSeconds;
    CFPropertyListRef ref = BCCPrefsGetValue(BCCSpinSecondsKey);
    if (ref) {
        if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
            double value = 0;
            if (CFNumberGetValue(ref, kCFNumberDoubleType, &value)) seconds = value;
        }
        CFRelease(ref);
    }
    if (seconds < BCCSpinMinSeconds) seconds = BCCSpinMinSeconds;
    if (seconds > BCCSpinMaxSeconds) seconds = BCCSpinMaxSeconds;
    return @(seconds);
}

@end
