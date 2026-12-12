#import <UIKit/UIKit.h>
#import <objc/message.h>

#ifdef __cplusplus
extern "C" void STInstallSpringBoardOverlayObservers(void);
#else
void STInstallSpringBoardOverlayObservers(void);
#endif

static CFStringRef const kSTAction = CFSTR("com.netskao.screenshottools.action.sidebyside");
static CFStringRef const kSTShow = CFSTR("com.netskao.screenshottools.overlay.show");
static CFStringRef const kSTHide = CFSTR("com.netskao.screenshottools.overlay.hide");

@interface SSSScreenshot : NSObject
@property (nonatomic, readonly) UIImage *backingImage;
- (void)requestImageInTransition:(BOOL)transition withBlock:(void (^)(NSData *imageData))block;
@end
@interface SSSScreenshotsViewController : UIViewController
@property (nonatomic, readonly) NSArray<SSSScreenshot *> *visibleScreenshots;
@property (nonatomic, readonly) SSSScreenshot *currentScreenshot;
@end

@interface STScreenshotManager : NSObject
@property (nonatomic, weak) SSSScreenshotsViewController *editor;
+ (instancetype)shared;
- (void)bindEditor:(SSSScreenshotsViewController *)editor;
- (void)composeAndSave;
- (UIImage *)compose:(UIImage *)a with:(UIImage *)b;
- (void)save:(UIImage *)image;
- (void)message:(NSString *)text;
@end

@implementation STScreenshotManager
+ (instancetype)shared {
    static STScreenshotManager *manager;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ manager = [STScreenshotManager new]; });
    return manager;
}
- (void)bindEditor:(SSSScreenshotsViewController *)editor { if (editor) self.editor = editor; }

- (void)composeAndSave {
    SSSScreenshotsViewController *editor = self.editor;
    if (!editor) { [self message:@"截图预览尚未就绪，请重新截屏后再试。"]; return; }
    NSArray<SSSScreenshot *> *shots = editor.visibleScreenshots;
    if (!shots.count && editor.currentScreenshot) shots = @[editor.currentScreenshot];
    if (shots.count > 2) shots = [shots subarrayWithRange:NSMakeRange(shots.count - 2, 2)];
    if (shots.count < 2) { [self message:@"请先连续截取两张图片，再点击左右拼图。"]; return; }

    NSMutableArray *slots = [NSMutableArray arrayWithCapacity:2];
    [slots addObject:NSNull.null]; [slots addObject:NSNull.null];
    dispatch_group_t group = dispatch_group_create();
    [shots enumerateObjectsUsingBlock:^(SSSScreenshot *shot, NSUInteger index, BOOL *stop) {
        dispatch_group_enter(group);
        [shot requestImageInTransition:NO withBlock:^(NSData *data) {
            @autoreleasepool {
                UIImage *image = data.length ? [UIImage imageWithData:data scale:1.0] : nil;
                if (!image) image = shot.backingImage;
                if (image.CGImage) @synchronized (slots) { slots[index] = image; }
            }
            dispatch_group_leave(group);
        }];
    }];
    __weak typeof(self) weakSelf = self;
    dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<UIImage *> *images = [NSMutableArray array];
        for (id value in slots) if ([value isKindOfClass:UIImage.class]) [images addObject:value];
        if (images.count < 2) { dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf message:@"未能读取两张原始截图，请重试。"]; }); return; }
        UIImage *result = [weakSelf compose:images[0] with:images[1]];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!result) { [weakSelf message:@"图片尺寸超出拼接限制，未保存。"]; return; }
            [weakSelf save:result];
        });
    });
}

- (UIImage *)compose:(UIImage *)a with:(UIImage *)b {
    if (!a.CGImage || !b.CGImage) return nil;
    CGFloat scaleA = MAX(a.scale, 1), scaleB = MAX(b.scale, 1);
    CGFloat heightA = a.size.height * scaleA, heightB = b.size.height * scaleB;
    CGFloat ratioA = a.size.width / MAX(a.size.height, 1), ratioB = b.size.width / MAX(b.size.height, 1);
    CGFloat widthA = heightA * ratioA, widthB = heightB * ratioB;
    CGFloat width = widthA + widthB, height = MAX(heightA, heightB);
    if (width <= 0 || height <= 0 || width * height > 48000000 || width > 16000 || height > 16000) return nil;
    CGSize size = CGSizeMake(ceil(width), ceil(height));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1; format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIColor whiteColor] setFill]; CGContextFillRect(context.CGContext, (CGRect){CGPointZero, size});
        [a drawInRect:CGRectMake(0, (height-heightA)/2, widthA, heightA)];
        [b drawInRect:CGRectMake(widthA, (height-heightB)/2, widthB, heightB)];
    }];
}

- (void)save:(UIImage *)image {
    Class managerClass = NSClassFromString(@"SSScreenshotAssetManager");
    Class optionsClass = NSClassFromString(@"SSScreenshotAssetManagerRegistrationOptions");
    SEL shared = NSSelectorFromString(@"sharedAssetManager");
    SEL registerImage = NSSelectorFromString(@"registerImageForPersistable:options:withRegistrationBlock:");
    if (!managerClass || !optionsClass || ![managerClass respondsToSelector:shared]) { [self message:@"系统截图照片保存服务不可用。"]; return; }
    id options = [[optionsClass alloc] init];
    SEL location = NSSelectorFromString(@"setSaveLocation:");
    if ([options respondsToSelector:location]) ((void(*)(id,SEL,NSUInteger))objc_msgSend)(options, location, 0);
    id manager = ((id(*)(id,SEL))objc_msgSend)(managerClass, shared);
    if (![manager respondsToSelector:registerImage]) { [self message:@"系统照片保存接口不可用。"]; return; }
    __weak typeof(self) weakSelf = self;
    void (^completion)(BOOL, NSString *) = ^(BOOL success, NSString *identifier) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf message:success ? @"左右拼图已保存到系统照片。" : @"保存失败，请检查照片权限后重试。"];
        });
    };
    ((void(*)(id,SEL,id,id,id))objc_msgSend)(manager, registerImage, image, options, completion);
}

- (void)message:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        SSSScreenshotsViewController *editor = self.editor;
        if (!editor || !editor.view.window || editor.presentedViewController) { NSLog(@"[ScreenshotTools] %@", text); return; }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"左右拼图" message:text preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [editor presentViewController:alert animated:YES completion:nil];
    });
}
@end

static void STScreenshotAction(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    [[STScreenshotManager shared] composeAndSave];
}

%group ScreenshotServiceHooks
%hook SSSScreenshotsViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [[STScreenshotManager shared] bindEditor:self];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), kSTShow, NULL, NULL, YES);
}
- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), kSTHide, NULL, NULL, YES);
}
%end
%end

%ctor {
    @autoreleasepool {
        NSString *process = NSProcessInfo.processInfo.processName;
        if ([process isEqualToString:@"ScreenshotServicesService"]) {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, STScreenshotAction, kSTAction, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
            %init(ScreenshotServiceHooks);
            NSLog(@"[ScreenshotTools] ScreenshotServices hooks and action listener installed");
        } else if ([process isEqualToString:@"SpringBoard"]) {
            STInstallSpringBoardOverlayObservers();
        }
    }
}
