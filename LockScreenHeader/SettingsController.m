#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>

static NSString * const LHDomain = @"com.netskao.lockscreenheader";
static NSString * const LHNotification = @"com.netskao.lockscreenheader/preferences.changed";

@interface LockScreenHeaderSettingsController : PSListController
@end

@implementation LockScreenHeaderSettingsController

- (NSArray *)specifiers {
    if (_specifiers) return _specifiers;
    NSMutableArray *items = [NSMutableArray array];
    [items addObject:[PSSpecifier groupSpecifierWithName:@"锁屏时间上方信息"]];
    PSSpecifier *toggle = [PSSpecifier preferenceSpecifierNamed:@"隐藏日期与天气信息"
                                                           target:self
                                                              set:@selector(setPreference:specifier:)
                                                              get:@selector(readPreference:)
                                                           detail:Nil
                                                             cell:PSSwitchCell
                                                             edit:Nil];
    [toggle setProperty:@"HideHeaderInfo" forKey:@"key"];
    [toggle setProperty:LHDomain forKey:@"defaults"];
    [toggle setProperty:@YES forKey:@"default"];
    [items addObject:toggle];

    PSSpecifier *note = [PSSpecifier groupSpecifierWithName:@"说明"];
    [note setProperty:@"隐藏锁屏时间上方的日期/副标题，以及附着在日期视图中的天气/内联组件；锁屏大号时间保留。重启 SpringBoard 后仍有效。iOS 15.0–17.3.1。"
                forKey:@"footerText"];
    [items addObject:note];
    _specifiers = [items copy];
    return _specifiers;
}

- (id)readPreference:(PSSpecifier *)specifier {
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("HideHeaderInfo"), (__bridge CFStringRef)LHDomain);
    if (!v) return @YES;
    BOOL b = CFGetTypeID(v) == CFBooleanGetTypeID() ? CFBooleanGetValue((CFBooleanRef)v) : [(__bridge id)v boolValue];
    CFRelease(v);
    return @(b);
}

- (void)setPreference:(id)value specifier:(PSSpecifier *)specifier {
    CFPreferencesSetAppValue(CFSTR("HideHeaderInfo"), (__bridge CFPropertyListRef)@([value boolValue]), (__bridge CFStringRef)LHDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)LHDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)LHNotification, NULL, NULL, true);
}

@end
