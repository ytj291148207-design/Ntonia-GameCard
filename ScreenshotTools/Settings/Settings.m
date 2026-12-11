#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>

@interface ScreenshotToolsSettingsController : PSListController
@end

@implementation ScreenshotToolsSettingsController {
    NSArray *_screenshotToolSpecifiers;
}
- (NSArray *)specifiers {
    if (_screenshotToolSpecifiers) return _screenshotToolSpecifiers;
    NSMutableArray *loaded=[self loadSpecifiersFromPlistName:@"Root" target:self];
    _screenshotToolSpecifiers=[loaded copy];
    return _screenshotToolSpecifiers ?: @[];
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    CFPropertyListRef v=CFPreferencesCopyAppValue((__bridge CFStringRef)[specifier propertyForKey:@"key"], CFSTR("com.netskao.screenshottools"));
    return CFBridgingRelease(v) ?: [specifier propertyForKey:@"default"];
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    CFPreferencesSetAppValue((__bridge CFStringRef)[specifier propertyForKey:@"key"], (__bridge CFPropertyListRef)value, CFSTR("com.netskao.screenshottools"));
    CFPreferencesAppSynchronize(CFSTR("com.netskao.screenshottools"));
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR("com.netskao.screenshottools.settingschanged"), NULL, NULL, YES);
}
@end
