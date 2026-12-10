#import <UIKit/UIKit.h>

static UIWindow *gSTWindow;
static const NSInteger kSTOverlayTag=0x53544F56;
static NSString *const kSTShow= @"com.netskao.screenshottools.overlay.show";
static NSString *const kSTHide= @"com.netskao.screenshottools.overlay.hide";
static NSString *const kSTSettings= @"com.netskao.screenshottools.settingschanged";
static NSString *const kSTStitch= @"com.netskao.screenshottools.action.stitch";
static NSString *const kSTCollage= @"com.netskao.screenshottools.action.collage";

static CGFloat STOverlayScale(void) {
    CFPropertyListRef value=CFPreferencesCopyAppValue(CFSTR("STButtonScale"),CFSTR("com.netskao.screenshottools"));
    id obj=CFBridgingRelease(value);
    CGFloat scale=obj?[obj doubleValue]:1.8;
    return MAX(1.5,MIN(2.8,scale));
}

@interface STOverlayPassthroughWindow : UIWindow
@end
@implementation STOverlayPassthroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit=[super hitTest:point withEvent:event];
    if (!hit || hit==self.rootViewController.view) return nil;
    return hit;
}
@end

@interface STOverlayController : UIViewController
@property(nonatomic,strong) UIStackView *actionStack;
@property(nonatomic,strong) NSLayoutConstraint *widthConstraint;
@property(nonatomic,strong) NSLayoutConstraint *heightConstraint;
- (void)applySettings;
@end

@implementation STOverlayController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor=UIColor.clearColor;
    self.view.userInteractionEnabled=YES;
    self.actionStack=[[UIStackView alloc] init];
    self.actionStack.tag=kSTOverlayTag;
    self.actionStack.axis=UILayoutConstraintAxisVertical;
    self.actionStack.spacing=10;
    self.actionStack.distribution=UIStackViewDistributionFillEqually;
    self.actionStack.translatesAutoresizingMaskIntoConstraints=NO;
    [self.view addSubview:self.actionStack];
    NSArray *titles=@[@"长截图",@"拼图"];
    NSArray *notes=@[kSTStitch,kSTCollage];
    for (NSUInteger i=0;i<2;i++) {
        UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem];
        button.tag=8000+i;
        button.backgroundColor=[UIColor colorWithWhite:1 alpha:0.98];
        button.layer.cornerRadius=31;
        button.layer.shadowColor=UIColor.blackColor.CGColor;
        button.layer.shadowOpacity=0.2;
        button.layer.shadowRadius=8;
        button.layer.shadowOffset=CGSizeMake(0,3);
        button.accessibilityLabel=titles[i];
        [button setTitle:titles[i] forState:UIControlStateNormal];
        [button setTitleColor:UIColor.blackColor forState:UIControlStateNormal];
        button.accessibilityHint=@"当前仅用于显示尺寸测试，尚未接入拼接动作。";
        button.userInteractionEnabled=NO;
        [self.actionStack addArrangedSubview:button];
    }
    UILayoutGuide *safe=self.view.safeAreaLayoutGuide;
    self.widthConstraint=[self.actionStack.widthAnchor constraintEqualToConstant:240];
    self.heightConstraint=[self.actionStack.heightAnchor constraintEqualToConstant:138];
    [NSLayoutConstraint activateConstraints:@[
        self.widthConstraint,self.heightConstraint,
        [self.actionStack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-18],
        [self.actionStack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-105]
    ]];
    [self applySettings];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self applySettings];
}
- (void)applySettings {
    CGFloat scale=STOverlayScale();
    CGFloat screenWidth=CGRectGetWidth(self.view.bounds);
    CGFloat width=MIN(300.0,MAX(185.0,screenWidth-154.0));
    CGFloat height=MIN(82.0,54.0*scale);
    self.widthConstraint.constant=width;
    self.heightConstraint.constant=2.0*height+10.0;
    for (UIView *view in self.actionStack.arrangedSubviews) {
        if (![view isKindOfClass:UIButton.class]) continue;
        UIButton *button=(UIButton *)view;
        button.layer.cornerRadius=height/2.0;
        button.titleLabel.font=[UIFont systemFontOfSize:MIN(31.0,22.0*scale) weight:UIFontWeightBold];
    }
    [self.view layoutIfNeeded];
}
@end

static void STHideOverlay(void) {
    dispatch_async(dispatch_get_main_queue(),^{
        gSTWindow.hidden=YES;
        gSTWindow.rootViewController=nil;
        gSTWindow=nil;
        NSLog(@"[ScreenshotTools] SpringBoard overlay hidden");
    });
}

static void STShowOverlay(void) {
    dispatch_async(dispatch_get_main_queue(),^{
        if (!gSTWindow) {
            UIWindowScene *scene=nil;
            for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
                if ([candidate isKindOfClass:UIWindowScene.class] && candidate.activationState==UISceneActivationStateForegroundActive) {
                    scene=(UIWindowScene *)candidate;break;
                }
            }
            if (scene) gSTWindow=[[STOverlayPassthroughWindow alloc] initWithWindowScene:scene];
            else gSTWindow=[[STOverlayPassthroughWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
            gSTWindow.frame=UIScreen.mainScreen.bounds;
            gSTWindow.backgroundColor=UIColor.clearColor;
            gSTWindow.opaque=NO;
            gSTWindow.windowLevel=UIWindowLevelStatusBar+1.0;
            gSTWindow.rootViewController=[STOverlayController new];
        } else {
            [(STOverlayController *)gSTWindow.rootViewController applySettings];
        }
        gSTWindow.hidden=NO;
        NSLog(@"[ScreenshotTools] full-size SpringBoard overlay shown");
    });
}

static void STOverlayNotification(CFNotificationCenterRef center,void *observer,CFStringRef name,const void *object,CFDictionaryRef userInfo) {
    if (CFEqual(name,(__bridge CFStringRef)kSTShow)) STShowOverlay();
    else if (CFEqual(name,(__bridge CFStringRef)kSTHide)) STHideOverlay();
    else if (CFEqual(name,(__bridge CFStringRef)kSTSettings)) STShowOverlay();
}

void STInstallSpringBoardOverlayObservers(void) {
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),NULL,STOverlayNotification,(__bridge CFStringRef)kSTShow,NULL,CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),NULL,STOverlayNotification,(__bridge CFStringRef)kSTHide,NULL,CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),NULL,STOverlayNotification,(__bridge CFStringRef)kSTSettings,NULL,CFNotificationSuspensionBehaviorDeliverImmediately);
    NSLog(@"[ScreenshotTools] SpringBoard overlay observers installed");
}
