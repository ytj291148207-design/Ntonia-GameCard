#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>

@interface ScreenshotToolsSettingsController : PSListController
@end

@implementation ScreenshotToolsSettingsController
- (void)viewDidLoad {
    [super viewDidLoad];
    NSArray *loaded=[super specifiers];
    if (loaded.count==0) {
        NSMutableArray *fromPlist=[self loadSpecifiersFromPlistName:@"Root" target:self];
        if (fromPlist.count) {
            [self setSpecifiers:fromPlist];
            [self reloadSpecifiers];
        }
    }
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
