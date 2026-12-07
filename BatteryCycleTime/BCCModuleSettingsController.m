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

#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>

static NSString * const BCCPrefsDomain = @"com.netskao.batterycycletime.cc";
static NSString * const BCCSpinEnabledKey = @"CCSunSpinEnabled";
static NSString * const BCCSpinSecondsKey = @"CCSunSpinSeconds";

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
                                                             set:NULL
                                                             get:NULL
                                                          detail:Nil
                                                            cell:PSSwitchCell
                                                            edit:Nil];
    [enabled setProperty:BCCPrefsDomain forKey:@"defaults"];
    [enabled setProperty:BCCSpinEnabledKey forKey:@"key"];
    [enabled setProperty:@YES forKey:@"default"];
    [items addObject:enabled];

    // 滑块：3–60 秒/圈，默认 12。
    PSSpecifier *speed = [PSSpecifier preferenceSpecifierNamed:@"旋转速度"
                                                        target:self
                                                           set:NULL
                                                           get:NULL
                                                        detail:Nil
                                                          cell:PSSliderCell
                                                          edit:Nil];
    [speed setProperty:BCCPrefsDomain forKey:@"defaults"];
    [speed setProperty:BCCSpinSecondsKey forKey:@"key"];
    [speed setProperty:@12 forKey:@"default"];
    [speed setProperty:@3 forKey:@"min"];
    [speed setProperty:@60 forKey:@"max"];
    [speed setProperty:@YES forKey:@"showValue"];
    [speed setProperty:@YES forKey:@"isContinuous"];
    [items addObject:speed];

    _specifiers = [items copy];
    return _specifiers;
}

@end
