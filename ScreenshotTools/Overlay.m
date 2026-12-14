#import "STShared.h"

@interface STOverlayController : UIViewController
@property(nonatomic, strong) UIButton *frameButton;
@property(nonatomic, strong) UIButton *pairButton;
@property(nonatomic, strong) UILabel *status;
@property(nonatomic) BOOL active;
@property(nonatomic) BOOL busy;
@property(nonatomic) NSUInteger lifetime;
@property(nonatomic) NSUInteger operation;
- (void)update;
- (void)receive:(NSString *)message;
@end

// Only the two controls take touches; do not make the overlay a key window.
@interface STOverlayWindow : UIWindow
@end
@implementation STOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *view = [super hitTest:point withEvent:event];
    STOverlayController *controller = (STOverlayController *)self.rootViewController;
    if ([view isDescendantOfView:controller.frameButton] || [view isDescendantOfView:controller.pairButton]) return view;
    return nil;
}
@end

static STOverlayWindow *window;
static STOverlayController *controller;

@implementation STOverlayController
- (UIButton *)button:(NSString *)title icon:(NSString *)icon identifier:(NSString *)identifier {
    UIButtonConfiguration *style = [UIButtonConfiguration filledButtonConfiguration];
    style.title = title;
    style.image = [UIImage systemImageNamed:icon];
    style.imagePadding = 6;
    style.contentInsets = NSDirectionalEdgeInsetsMake(6, 8, 6, 8);
    style.baseForegroundColor = UIColor.labelColor;
    style.baseBackgroundColor = UIColor.systemBackgroundColor;
    style.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    UIButton *button = [UIButton buttonWithConfiguration:style primaryAction:nil];
    button.accessibilityIdentifier = [@"com.netskao.screenshottools." stringByAppendingString:identifier];
    button.accessibilityLabel = [title stringByAppendingString:@"并另存到照片"];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.75;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.23;
    button.layer.shadowRadius = 8;
    button.layer.shadowOffset = CGSizeMake(0, 3);
    [button addTarget:self action:@selector(pressed:) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:button];
    return button;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    self.frameButton = [self button:@"套壳" icon:@"iphone" identifier:@"deviceframe"];
    self.pairButton = [self button:@"左右拼图" icon:@"rectangle.split.2x1" identifier:@"sidebyside"];
    self.status = [UILabel new];
    self.status.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    self.status.textColor = UIColor.whiteColor;
    self.status.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.9];
    self.status.textAlignment = NSTextAlignmentCenter;
    self.status.layer.cornerRadius = 16;
    self.status.clipsToBounds = YES;
    self.status.hidden = YES;
    self.status.adjustsFontSizeToFitWidth = YES;
    [self.view addSubview:self.status];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect area = UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets);
    CGFloat width = MIN(142, CGRectGetWidth(area)-16);
    CGFloat x = MIN(CGRectGetMinX(area)+(area.size.width > area.size.height ? 188 : 132), CGRectGetMaxX(area)-width-8);
    CGFloat y = CGRectGetMaxY(area)-58;
    self.pairButton.frame = CGRectMake(x,y,width,46);
    self.frameButton.frame = CGRectMake(x,y-(self.pairButton.hidden ? 0 : 54),width,46);
    CGFloat statusWidth = MIN(220, CGRectGetWidth(area)-16);
    self.status.frame = CGRectMake(MIN(x,CGRectGetMaxX(area)-statusWidth-8), y-100, statusWidth, 38);
}
- (void)update {
    self.frameButton.hidden = !self.active || !STEnabled(ST_FRAME_KEY);
    self.pairButton.hidden = !self.active || !STEnabled(ST_PAIR_KEY);
    self.frameButton.enabled = self.pairButton.enabled = !self.busy;
    [self.view setNeedsLayout];
    window.hidden = self.frameButton.hidden && self.pairButton.hidden && self.status.hidden;
}
- (void)pressed:(UIButton *)button {
    if (self.busy || !self.active || button.hidden) return;
    self.busy = YES;
    NSUInteger op = ++self.operation;
    self.status.text = @"处理中…";
    self.status.hidden = NO;
    [self update];
    STPost(button == self.frameButton ? ST_FRAME : ST_PAIR);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 9*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self.busy && self.operation == op) [self receive:@"截图服务未响应，请检查相册"];
    });
}
- (void)receive:(NSString *)message {
    if (!self.busy) return;
    self.busy = NO;
    NSUInteger op = self.operation;
    self.status.text = message;
    self.status.hidden = NO;
    [self update];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self.operation == op) { self.status.hidden = YES; [self update]; }
    });
}
@end

static void STShow(void) {
    CFPreferencesAppSynchronize(ST_DOMAIN);
    if (!STEnabled(ST_PAIR_KEY) && !STEnabled(ST_FRAME_KEY)) return;
    if (!window || (window.windowScene && window.windowScene.activationState == UISceneActivationStateUnattached)) {
        UIWindowScene *scene = nil;
        for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
            if (![candidate isKindOfClass:UIWindowScene.class]) continue;
            UIWindowScene *s = (UIWindowScene *)candidate;
            if (s.screen != UIScreen.mainScreen || s.activationState != UISceneActivationStateForegroundActive) continue;
            scene = s;
            if (s.keyWindow) break;
        }
        window = scene ? [[STOverlayWindow alloc] initWithWindowScene:scene] : [[STOverlayWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        window.frame = scene ? scene.coordinateSpace.bounds : UIScreen.mainScreen.bounds;
        window.backgroundColor = UIColor.clearColor;
        window.opaque = NO;
        window.windowLevel = UIWindowLevelAlert + 10000;
        controller = [STOverlayController new];
        window.rootViewController = controller;
        [controller loadViewIfNeeded];
    }
    controller.active = YES;
    [controller update];
    NSUInteger life = ++controller.lifetime;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 7*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (controller.lifetime == life) { controller.active = NO; [controller update]; }
    });
}
static void STNotify(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    NSString *event = [(__bridge NSString *)name copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        CFStringRef key = (__bridge CFStringRef)event;
        if (CFEqual(key, ST_SHOW)) STShow();
        else if (CFEqual(key, ST_HIDE)) { controller.active = NO; [controller update]; }
        else if (CFEqual(key, ST_CHANGED)) { CFPreferencesAppSynchronize(ST_DOMAIN); [controller update]; }
        else if (CFEqual(key, ST_SAVED)) [controller receive:@"已另存到照片"];
        else if (CFEqual(key, ST_NEED_TWO)) [controller receive:@"请连续截两张再拼图"];
        else if (CFEqual(key, ST_NO_IMAGE)) [controller receive:@"未读到原图，请重新截图"];
        else if (CFEqual(key, ST_NO_ACCESS)) [controller receive:@"截图服务没有照片写入权限"];
        else if (CFEqual(key, ST_BUSY)) [controller receive:@"上一张仍在处理中"];
        else if (CFEqual(key, ST_CUSTOM_SAVED)) [controller receive:@"自定义套壳已保存"];
        else if (CFEqual(key, ST_BUILTIN_SAVED)) [controller receive:@"内置套壳已保存"];
        else if (CFEqual(key, ST_NO_FRAME)) [controller receive:@"请到设置中重新点选套壳素材"];
        else if (CFEqual(key, ST_FRAME_DENIED)) [controller receive:@"截图服务无法打开共享素材"];
        else if (CFEqual(key, ST_BAD_FRAME)) [controller receive:@"套壳素材无法读取或合成，请重新选择"];
        else if (CFEqual(key, ST_FAILED)) [controller receive:@"处理或保存失败，请重试"];
    });
}
void STInstallScreenshotOverlayObservers(void) {
    CFStringRef names[] = {ST_SHOW, ST_HIDE, ST_CHANGED, ST_SAVED, ST_NEED_TWO, ST_NO_IMAGE, ST_NO_ACCESS, ST_BUSY, ST_FAILED, ST_BAD_FRAME, ST_NO_FRAME, ST_FRAME_DENIED, ST_CUSTOM_SAVED, ST_BUILTIN_SAVED};
    for (size_t i = 0; i < sizeof(names)/sizeof(names[0]); i++) STListen(names[i], STNotify);
}
