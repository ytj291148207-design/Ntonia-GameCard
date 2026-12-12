#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>

@class STScreenshotOverlayWindow;
static const CFStringRef kSTChanged = CFSTR("com.netskao.screenshottools.settingschanged");
static BOOL gSTPreviewActive;

static BOOL STOverlayEnabled(void) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(CFSTR("STSideBySideEnabled"), CFSTR("com.netskao.screenshottools"));
    if (!value) return YES;
    BOOL enabled = CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)value);
    CFRelease(value);
    return enabled;
}

static void STOverlayNotification(CFNotificationCenterRef center,void *observer,CFStringRef name,const void *object,CFDictionaryRef userInfo);

static STScreenshotOverlayWindow *gSTWindow;
@interface STScreenshotOverlayWindow : UIWindow
@property (nonatomic, weak) UIButton *actionButton;
@end
@implementation STScreenshotOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit || !self.actionButton || ![hit isDescendantOfView:self.actionButton]) return nil;
    return hit;
}
@end

@interface STScreenshotOverlayController : UIViewController
@property (nonatomic, strong) UIButton *actionButton;
@end
@implementation STScreenshotOverlayController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    self.view.userInteractionEnabled = YES;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    self.actionButton = button;
    button.accessibilityIdentifier = @"com.netskao.screenshottools.sidebyside";
    button.accessibilityLabel = @"左右拼图并保存到照片";
    button.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    [button setTitle:@"左右拼图" forState:UIControlStateNormal];
    [button setTitleColor:UIColor.blackColor forState:UIControlStateNormal];
    button.backgroundColor = [UIColor colorWithWhite:1 alpha:0.98];
    button.layer.cornerRadius = 24;
    button.layer.borderWidth = 0.5;
    button.layer.borderColor = [UIColor colorWithWhite:0.15 alpha:0.25].CGColor;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.24;
    button.layer.shadowRadius = 8;
    button.layer.shadowOffset = CGSizeMake(0, 3);
    [button addTarget:self action:@selector(pressed) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:button];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = CGRectGetWidth(self.view.bounds), height = CGRectGetHeight(self.view.bounds);
    CGFloat safeBottom = self.view.safeAreaInsets.bottom;
    CGFloat x = MIN(152, width - 174);
    CGFloat y = height - safeBottom - 174;
    self.actionButton.frame = CGRectMake(MAX(132, x), MAX(80, y), 164, 48);
}
- (void)pressed {
    self.actionButton.enabled = NO;
    [self.actionButton setTitle:@"拼接中…" forState:UIControlStateNormal];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR("com.netskao.screenshottools.action.sidebyside"), NULL, NULL, YES);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.actionButton.enabled = YES;
        [self.actionButton setTitle:@"左右拼图" forState:UIControlStateNormal];
    });
}
@end

static void STHideOverlay(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        gSTWindow.hidden = YES;
        gSTWindow.rootViewController = nil;
        gSTWindow = nil;
        NSLog(@"[ScreenshotTools] screenshot preview overlay hidden");
    });
}

static void STShowOverlay(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gSTPreviewActive || !STOverlayEnabled()) {
            gSTWindow.hidden = YES;
            return;
        }
        if (!gSTWindow) {
            UIWindowScene *scene = nil;
            for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
                if ([candidate isKindOfClass:UIWindowScene.class] && candidate.activationState == UISceneActivationStateForegroundActive) {
                    scene = (UIWindowScene *)candidate; break;
                }
            }
            if (scene) gSTWindow = [[STScreenshotOverlayWindow alloc] initWithWindowScene:scene];
            else gSTWindow = [[STScreenshotOverlayWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
            gSTWindow.frame = UIScreen.mainScreen.bounds;
            gSTWindow.backgroundColor = UIColor.clearColor;
            gSTWindow.opaque = NO;
            gSTWindow.windowLevel = UIWindowLevelStatusBar + 1.0;
            STScreenshotOverlayController *controller = [STScreenshotOverlayController new];
            gSTWindow.rootViewController = controller;
            [controller loadViewIfNeeded];
            gSTWindow.actionButton = controller.actionButton;
            gSTWindow.hidden = NO;
            NSLog(@"[ScreenshotTools] interactive button shown beside lower-left screenshot preview");
        } else {
            gSTWindow.hidden = NO;
        }
    });
}

static void STOverlayNotification(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    if (CFEqual(name, CFSTR("com.netskao.screenshottools.overlay.show"))) {
        gSTPreviewActive = YES;
        STShowOverlay();
    } else if (CFEqual(name, CFSTR("com.netskao.screenshottools.overlay.hide"))) {
        gSTPreviewActive = NO;
        STHideOverlay();
    } else if (CFEqual(name, kSTChanged)) {
        if (gSTPreviewActive && STOverlayEnabled()) STShowOverlay();
        else STHideOverlay();
    }
}

void STInstallSpringBoardOverlayObservers(void) {
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, STOverlayNotification, CFSTR("com.netskao.screenshottools.overlay.show"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, STOverlayNotification, CFSTR("com.netskao.screenshottools.overlay.hide"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, STOverlayNotification, kSTChanged, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    NSLog(@"[ScreenshotTools] SpringBoard overlay observers installed");
}
