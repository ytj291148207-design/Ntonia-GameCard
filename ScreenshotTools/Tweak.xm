#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <stdlib.h>
#import <stdint.h>
#import <math.h>

static const NSInteger kSTToolbarTag = 0x53545442;
static const void *kSTBarWidthConstraintKey=&kSTBarWidthConstraintKey;
static const void *kSTBarHeightConstraintKey=&kSTBarHeightConstraintKey;
static void STInstallToolbar(UIViewController *controller);
static BOOL STIsScreenshotEditor(UIViewController *controller) {
    if (!controller) return NO;
    Class target=NSClassFromString(@"SSSScreenshotsViewController");
    if (target && [controller isKindOfClass:target]) return YES;
    return [controller respondsToSelector:NSSelectorFromString(@"visibleScreenshots")] &&
           [controller respondsToSelector:NSSelectorFromString(@"currentScreenshot")];
}
static void STSettingsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    UIViewController *controller=(__bridge UIViewController *)observer;
    dispatch_async(dispatch_get_main_queue(),^{ STInstallToolbar(controller); });
}

static UIImage *STThumbnail(NSData *data, size_t maxPixel) {
    if (!data.length) return nil;
    CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)data,NULL);
    if (!source) return nil;
    NSDictionary *options=@{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(maxPixel)
    };
    CGImageRef cg=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!cg) return nil;
    UIImage *image=[UIImage imageWithCGImage:cg scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(cg);
    return image;
}

static UIImage *STScreenshotCompatibleImage(UIImage *image) {
    if (!image) return nil;
    static id (*convertImage)(id)=NULL;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        void *handle=dlopen("/System/Library/PrivateFrameworks/ScreenshotServices.framework/ScreenshotServices",RTLD_LAZY|RTLD_LOCAL);
        if (handle) convertImage=(id(*)(id))dlsym(handle,"SSCGImageBackedImageFromImage");
    });
    return convertImage?convertImage(image):image;
}

@interface SSSScreenshot : NSObject
@property (nonatomic, readonly) UIImage *backingImage;
- (void)requestImageInTransition:(BOOL)transition withBlock:(void (^)(NSData *imageData))block;
@end

@interface SSSScreenshotsViewController : UIViewController
@property (nonatomic, readonly) NSArray<SSSScreenshot *> *visibleScreenshots;
@property (nonatomic, readonly) SSSScreenshot *currentScreenshot;
@end

@interface SSScreenshotAssetManagerRegistrationOptions : NSObject
- (void)setSaveLocation:(NSUInteger)location;
- (void)setApplicationBundleID:(NSString *)bundleID;
@end

static id STPref(NSString *key, id fallback) {
    CFPropertyListRef value=CFPreferencesCopyAppValue((__bridge CFStringRef)key,CFSTR("com.netskao.screenshottools"));
    return CFBridgingRelease(value) ?: fallback;
}


@interface STScreenshotToolCoordinator : NSObject
@property (nonatomic, weak) UIViewController *host;
+ (instancetype)shared;
- (void)bindHost:(UIViewController *)host;
- (void)buttonPressed:(UIButton *)sender;
- (UIImage *)stitch:(NSArray<UIImage *> *)images;
- (UIImage *)collage:(NSArray<UIImage *> *)images;
- (UIImage *)image:(UIImage *)image croppingTopPercent:(CGFloat)topPercent bottomPercent:(CGFloat)bottomPercent;
- (UIImage *)normalizedImage:(UIImage *)image maxWidth:(CGFloat)maxWidth;
- (CGFloat)overlapBetween:(UIImage *)top bottom:(UIImage *)bottom;
- (void)saveImageToPhotos:(UIImage *)image host:(UIViewController *)host title:(NSString *)title;
- (void)showMessage:(NSString *)message host:(UIViewController *)host;
@end

@implementation STScreenshotToolCoordinator
+ (instancetype)shared {
    static STScreenshotToolCoordinator *coordinator;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ coordinator = [STScreenshotToolCoordinator new]; });
    return coordinator;
}

- (void)bindHost:(UIViewController *)host { self.host = host; }

- (void)buttonPressed:(UIButton *)sender {
    UIViewController *host=self.host;
    if (!STIsScreenshotEditor(host)) return;
    SSSScreenshotsViewController *editor=(SSSScreenshotsViewController *)host;
    NSArray<SSSScreenshot *> *queue=editor.visibleScreenshots;
    NSUInteger limit=MAX(2,MIN(10,[STPref(@"STMaxScreenshots",@10) unsignedIntegerValue]));
    if (queue.count>limit) queue=[queue subarrayWithRange:NSMakeRange(queue.count-limit,limit)];
    BOOL collageMode=(sender.tag==8001);
    if (queue.count==0 && editor.currentScreenshot) queue=@[editor.currentScreenshot];
    if (queue.count<2) {
        [self showMessage:@"截图预览队列里不足两张。请先连续截取多张，再从系统截图预览中点击长截图或拼图。" host:host];
        return;
    }
    NSString *mode=collageMode?@"拼图":@"长截图";
    NSMutableArray *slots=[NSMutableArray arrayWithCapacity:queue.count];
    for (NSUInteger i=0;i<queue.count;i++) [slots addObject:NSNull.null];
    dispatch_group_t group=dispatch_group_create();
    [queue enumerateObjectsUsingBlock:^(SSSScreenshot *shot, NSUInteger idx, BOOL *stop) {
        dispatch_group_enter(group);
        [shot requestImageInTransition:NO withBlock:^(NSData *data) {
            @autoreleasepool {
                UIImage *image=STThumbnail(data,1400);
                if (!image) image=shot.backingImage;
                if (image) @synchronized(slots) { slots[idx]=image; }
            }
            dispatch_group_leave(group);
        }];
    }];
    dispatch_group_notify(group,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSMutableArray<UIImage *> *images=[NSMutableArray array];
        for (id value in slots) if ([value isKindOfClass:UIImage.class]) [images addObject:value];
        if (images.count<2) {
            dispatch_async(dispatch_get_main_queue(),^{ [self showMessage:@"没有取到预览截图，请重试。" host:host]; });
            return;
        }
        CGFloat topCrop=[STPref(@"STTopCropPercent",@5.0) doubleValue];
        CGFloat bottomCrop=[STPref(@"STBottomCropPercent",@0.0) doubleValue];
        NSMutableArray<UIImage *> *prepared=[NSMutableArray array];
        for (UIImage *source in images) {
            UIImage *normalized=[self normalizedImage:source maxWidth:2000];
            UIImage *cropped=normalized?[self image:normalized croppingTopPercent:topCrop bottomPercent:bottomCrop]:nil;
            if (cropped) [prepared addObject:cropped];
        }
        UIImage *output=collageMode?[self collage:prepared]:[self stitch:prepared];
        dispatch_async(dispatch_get_main_queue(),^{
            if (!output) { [self showMessage:@"处理失败：请确认截图方向和重叠内容一致。" host:host]; return; }
            if ([STPref(@"STAutoSave",@YES) boolValue]) [self saveImageToPhotos:output host:host title:mode];
            else [self shareImage:output host:host];
        });
    });
}

- (UIImage *)image:(UIImage *)image croppingTopPercent:(CGFloat)topPercent bottomPercent:(CGFloat)bottomPercent {
    if (!image.CGImage) return nil;
    UIImage *upright=[self normalizedImage:image maxWidth:2000];
    if (!upright) return nil;
    CGFloat width=upright.size.width,height=upright.size.height;
    CGFloat top=floor(height*MAX(0.0,MIN(0.14,topPercent/100.0)));
    CGFloat bottom=floor(height*MAX(0.0,MIN(0.16,bottomPercent/100.0)));
    if (top+bottom>=height) return nil;
    CGSize outputSize=CGSizeMake(width,height-top-bottom);
    UIGraphicsImageRendererFormat *format=[UIGraphicsImageRendererFormat defaultFormat];
    format.scale=1.0;format.opaque=YES;
    UIGraphicsImageRenderer *renderer=[[UIGraphicsImageRenderer alloc] initWithSize:outputSize format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIColor whiteColor] setFill];
        CGContextFillRect(context.CGContext,(CGRect){CGPointZero,outputSize});
        [upright drawInRect:CGRectMake(0,-top,width,height)];
    }];
}

- (void)saveImageToPhotos:(UIImage *)image host:(UIViewController *)host title:(NSString *)title {
    Class manager=NSClassFromString(@"SSScreenshotAssetManager");
    Class optionsClass=NSClassFromString(@"SSScreenshotAssetManagerRegistrationOptions");
    SEL shared=NSSelectorFromString(@"sharedAssetManager");
    SEL registerSel=NSSelectorFromString(@"registerImageForPersistable:options:withRegistrationBlock:");
    if (!manager || !optionsClass || ![manager respondsToSelector:shared]) {
        [self showMessage:@"系统照片保存接口不可用，未保存图片。" host:host]; return;
    }
    id opts=[[optionsClass alloc] init];
    SEL saveLocation=NSSelectorFromString(@"setSaveLocation:");
    if ([opts respondsToSelector:saveLocation]) ((void(*)(id,SEL,NSUInteger))objc_msgSend)(opts,saveLocation,0);
    id asset=((id(*)(id,SEL))objc_msgSend)(manager,shared);
    void (^completion)(NSString *,NSError *)=^(NSString *identifier,NSError *error) {
        BOOL success=(identifier!=nil && error==nil);
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *message=success?@"已保存到照片图库。":@"照片图库保存失败，请检查系统照片权限。";
            [self showMessage:message host:host];
        });
    };
    ((void(*)(id,SEL,id,id,id))objc_msgSend)(asset,registerSel,STScreenshotCompatibleImage(image),opts,completion);
}

- (void)showMessage:(NSString *)message host:(UIViewController *)host {
    if (!host || !host.view.window || host.presentedViewController) return;
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"截图工具" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [host presentViewController:alert animated:YES completion:nil];
}

- (UIImage *)normalizedImage:(UIImage *)image maxWidth:(CGFloat)maxWidth {
    if (!image.CGImage) return nil;
    CGSize size = CGSizeMake(image.size.width * image.scale, image.size.height * image.scale);
    if (size.width <= 0 || size.height <= 0) return nil;
    CGFloat scale = MIN(1.0, MIN(maxWidth / size.width, 12000.0 / size.height));
    CGSize target = CGSizeMake(MAX(1, floor(size.width * scale)), MAX(1, floor(size.height * scale)));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:target format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIColor whiteColor] setFill];
        CGContextFillRect(ctx.CGContext, (CGRect){CGPointZero, target});
        [image drawInRect:(CGRect){CGPointZero, target}];
    }];
}

- (CGFloat)overlapBetween:(UIImage *)top bottom:(UIImage *)bottom {
    CGImageRef a = top.CGImage, b = bottom.CGImage;
    size_t w = MIN(CGImageGetWidth(a), CGImageGetWidth(b));
    size_t ah = CGImageGetHeight(a), bh = CGImageGetHeight(b);
    if (w < 20 || ah < 40 || bh < 40) return 0;
    size_t sampleW = MIN((size_t)96, w);
    size_t maxOverlap = MIN(MIN(ah, bh) * 72 / 100, MIN(ah, bh) - 1);
    size_t minOverlap = MAX((size_t)24, MIN(ah, bh) * 7 / 100);
    if (maxOverlap <= minOverlap) return 0;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    size_t rowBytes = sampleW;
    uint8_t *bufA = (uint8_t *)calloc(ah * rowBytes, 1);
    uint8_t *bufB = (uint8_t *)calloc(bh * rowBytes, 1);
    if (!bufA || !bufB) { free(bufA); free(bufB); CGColorSpaceRelease(cs); return 0; }
    CGContextRef ca = CGBitmapContextCreate(bufA, sampleW, ah, 8, rowBytes, cs, kCGImageAlphaNone);
    CGContextRef cb = CGBitmapContextCreate(bufB, sampleW, bh, 8, rowBytes, cs, kCGImageAlphaNone);
    CGColorSpaceRelease(cs);
    if (!ca || !cb) {
        if (ca) CGContextRelease(ca); if (cb) CGContextRelease(cb);
        free(bufA); free(bufB); return 0;
    }
    CGContextSetInterpolationQuality(ca, kCGInterpolationLow);
    CGContextSetInterpolationQuality(cb, kCGInterpolationLow);
    CGContextTranslateCTM(ca, 0, ah); CGContextScaleCTM(ca, 1, -1);
    CGContextTranslateCTM(cb, 0, bh); CGContextScaleCTM(cb, 1, -1);
    CGContextDrawImage(ca, CGRectMake(0, 0, sampleW, ah), a);
    CGContextDrawImage(cb, CGRectMake(0, 0, sampleW, bh), b);
    CGFloat bestScore = CGFLOAT_MAX; size_t best = 0;
    size_t step = MAX((size_t)1, (maxOverlap - minOverlap) / 100);
    for (size_t overlap = minOverlap; overlap <= maxOverlap; overlap += step) {
        uint64_t error = 0; size_t samples = 0, texturedRows = 0;
        size_t rowStep = MAX((size_t)1, overlap / 40);
        size_t colStep = MAX((size_t)1, sampleW / 48);
        for (size_t r = 0; r < overlap; r += rowStep) {
            const uint8_t *ra = bufA + (ah - overlap + r) * rowBytes;
            const uint8_t *rb = bufB + r * rowBytes;
            double meanA=0,meanB=0,meanSqA=0,meanSqB=0; size_t n=0;
            for (size_t x=0;x<sampleW;x+=colStep) {
                double va=ra[x],vb=rb[x]; meanA+=va;meanB+=vb;meanSqA+=va*va;meanSqB+=vb*vb;n++;
            }
            if (!n) continue;
            meanA/=n; meanB/=n;
            double varianceA=meanSqA/n-meanA*meanA, varianceB=meanSqB/n-meanB*meanB;
            // Flat rows (status/nav bars and blank gutters) are weak evidence: don't let them
            // dominate overlap selection. If there isn't textured evidence, join without overlap.
            if (MAX(varianceA,varianceB)<64.0) continue;
            texturedRows++;
            for (size_t x=0;x<sampleW;x+=colStep) { error+=(uint64_t)abs((int)ra[x]-(int)rb[x]); samples++; }
        }
        if (texturedRows < 5 || !samples) continue;
        CGFloat score=(CGFloat)error/(CGFloat)samples;
        if (score<bestScore) { bestScore=score; best=overlap; }
    }
    CGContextRelease(ca); CGContextRelease(cb); free(bufA); free(bufB);
    if (!best || bestScore > 34.0) return 0;
    return (CGFloat)best / (CGFloat)ah;
}

- (UIImage *)stitch:(NSArray<UIImage *> *)images {
    NSMutableArray<UIImage *> *scaled = [NSMutableArray array];
    for (UIImage *image in images) {
        UIImage *item = [self normalizedImage:image maxWidth:1600];
        if (item) [scaled addObject:item];
    }
    if (scaled.count < 2) return nil;
    CGFloat width = CGImageGetWidth(scaled.firstObject.CGImage);
    NSMutableArray<NSNumber *> *starts = [NSMutableArray arrayWithObject:@0];
    CGFloat totalHeight = CGImageGetHeight(scaled.firstObject.CGImage);
    for (NSUInteger i = 1; i < scaled.count; i++) {
        UIImage *previous = scaled[i-1], *current = scaled[i];
        if (fabs(CGImageGetWidth(current.CGImage) - width) > width * 0.08) return nil;
        CGFloat ratio = [self overlapBetween:previous bottom:current];
        CGFloat overlap = ratio > 0 ? floor(CGImageGetHeight(previous.CGImage) * ratio) : 0;
        CGFloat y = totalHeight - overlap;
        [starts addObject:@(y)];
        totalHeight = y + CGImageGetHeight(current.CGImage);
        if (totalHeight > 22000 || width * totalHeight > 28000000) return nil;
    }
    CGSize outSize = CGSizeMake(width, totalHeight);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0; format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:outSize format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIColor whiteColor] setFill]; CGContextFillRect(ctx.CGContext, (CGRect){CGPointZero, outSize});
        for (NSUInteger i = 0; i < scaled.count; i++) {
            UIImage *image = scaled[i]; CGFloat y = starts[i].doubleValue;
            [image drawInRect:CGRectMake(0, y, width, CGImageGetHeight(image.CGImage))];
        }
    }];
}

- (UIImage *)collage:(NSArray<UIImage *> *)images {
    NSUInteger count = MIN(images.count, 10);
    NSUInteger columns = count <= 2 ? count : 2;
    NSUInteger rows = (count + columns - 1) / columns;
    CGFloat tileWidth = 640, tileHeight = 900, gutter = 12;
    CGSize size = CGSizeMake(columns * tileWidth + (columns + 1) * gutter,
                             rows * tileHeight + (rows + 1) * gutter);
    if (size.width * size.height > 28000000) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0; format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIColor colorWithWhite:0.94 alpha:1] setFill]; CGContextFillRect(ctx.CGContext, (CGRect){CGPointZero, size});
        for (NSUInteger i = 0; i < count; i++) {
            UIImage *image = [self normalizedImage:images[i] maxWidth:2000]; if (!image) continue;
            NSUInteger col = i % columns, row = i / columns;
            CGRect tile = CGRectMake(gutter + col * (tileWidth + gutter), gutter + row * (tileHeight + gutter), tileWidth, tileHeight);
            CGFloat scale = MIN(tile.size.width / image.size.width, tile.size.height / image.size.height);
            CGSize fitted = CGSizeMake(image.size.width * scale, image.size.height * scale);
            CGRect dst = CGRectMake(CGRectGetMidX(tile)-fitted.width/2, CGRectGetMidY(tile)-fitted.height/2, fitted.width, fitted.height);
            [image drawInRect:dst];
        }
    }];
}

- (void)shareImage:(UIImage *)image host:(UIViewController *)host {
    if (!host || !host.view.window) return;
    UIActivityViewController *activity = [[UIActivityViewController alloc] initWithActivityItems:@[image] applicationActivities:nil];
    UIPopoverPresentationController *popover = activity.popoverPresentationController;
    if (popover) { popover.sourceView = host.view; popover.sourceRect = CGRectMake(CGRectGetMidX(host.view.bounds), CGRectGetMidY(host.view.bounds), 1, 1); }
    [host presentViewController:activity animated:YES completion:nil];
}

@end

static void STInstallToolbar(UIViewController *controller) {
    if (!controller.isViewLoaded || !controller.view.window || controller.view.bounds.size.width < 200) return;
    UIView *root=controller.view;
    UIView *existing=[root viewWithTag:kSTToolbarTag];
    if (existing) {
        CGFloat scale=MAX(1.0,MIN(2.8,[STPref(@"STButtonScale",@1.65) doubleValue]));
        CGFloat maxWidth=MAX(200.0,MIN(360.0,CGRectGetWidth(root.bounds)-20.0));
        NSLayoutConstraint *widthConstraint=objc_getAssociatedObject(existing,kSTBarWidthConstraintKey);
        NSLayoutConstraint *heightConstraint=objc_getAssociatedObject(existing,kSTBarHeightConstraintKey);
        CGFloat desiredWidth=MIN(maxWidth,280.0*scale),desiredHeight=MIN(84.0,52.0*scale);
        if (widthConstraint) widthConstraint.constant=desiredWidth;
        if (heightConstraint) heightConstraint.constant=desiredHeight;
        [existing.superview layoutIfNeeded];
        return;
    }
    [[STScreenshotToolCoordinator shared] bindHost:controller];
    UIVisualEffectView *bar = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark]];
    bar.tag = kSTToolbarTag;
    bar.layer.zPosition=10000.0;
    bar.layer.cornerRadius = 22;
    bar.clipsToBounds = YES;
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.spacing = 8;
    stack.distribution = UIStackViewDistributionFillEqually;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    NSArray *titles = @[@"长截图", @"拼图"];
    CGFloat scale=MAX(1.0,MIN(2.8,[STPref(@"STButtonScale",@1.65) doubleValue]));
    CGFloat maxWidth=MAX(200.0,MIN(360.0,CGRectGetWidth(root.bounds)-20.0));
    CGFloat barWidth=MIN(maxWidth,280.0*scale),barHeight=MIN(84.0,52.0*scale);
    for (NSUInteger i = 0; i < titles.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setTitle:titles[i] forState:UIControlStateNormal];
        [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:19 weight:UIFontWeightBold];
        button.accessibilityLabel = titles[i];
        button.accessibilityHint = (i == 0 ? @"直接拼接截图预览中的连续截图并保存到照片" : @"把截图预览中当前截图排成拼图并保存到照片");
        button.tag = 8000 + i;
        [button addTarget:[STScreenshotToolCoordinator shared] action:@selector(buttonPressed:) forControlEvents:UIControlEventTouchUpInside];
        [stack addArrangedSubview:button];
    }
    [bar.contentView addSubview:stack];
    [root addSubview:bar];
    [root bringSubviewToFront:bar];
    UILayoutGuide *safe = root.safeAreaLayoutGuide;
    NSLayoutConstraint *barWidthConstraint=[bar.widthAnchor constraintEqualToConstant:barWidth];
    NSLayoutConstraint *barHeightConstraint=[bar.heightAnchor constraintEqualToConstant:barHeight];
    objc_setAssociatedObject(bar,kSTBarWidthConstraintKey,barWidthConstraint,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bar,kSTBarHeightConstraintKey,barHeightConstraint,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [NSLayoutConstraint activateConstraints:@[
        [bar.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [bar.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-100],
        barWidthConstraint,
        barHeightConstraint,
        [stack.leadingAnchor constraintEqualToAnchor:bar.contentView.leadingAnchor constant:6],
        [stack.trailingAnchor constraintEqualToAnchor:bar.contentView.trailingAnchor constant:-6],
        [stack.topAnchor constraintEqualToAnchor:bar.contentView.topAnchor constant:3],
        [stack.bottomAnchor constraintEqualToAnchor:bar.contentView.bottomAnchor constant:-3]
    ]];
}

%hook SSSScreenshotsViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UIViewController *controller=(UIViewController *)self;
    NSLog(@"[ScreenshotTools] dedicated screenshot controller hook active");
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),(__bridge const void *)controller,STSettingsChanged,CFSTR("com.netskao.screenshottools.settingschanged"),NULL,CFNotificationSuspensionBehaviorCoalesce);
    STInstallToolbar(controller);
}
- (void)viewDidLayoutSubviews {
    %orig;
    UIViewController *controller=(UIViewController *)self;
    STInstallToolbar(controller);
    UIView *bar=[controller.view viewWithTag:kSTToolbarTag];
    if (bar) [controller.view bringSubviewToFront:bar];
}
- (void)viewWillDisappear:(BOOL)animated {
    CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(),(__bridge const void *)self,CFSTR("com.netskao.screenshottools.settingschanged"),NULL);
    %orig;
}
%end

%hook UIViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UIViewController *controller=(UIViewController *)self;
    if (STIsScreenshotEditor(controller)) {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),(__bridge const void *)controller,STSettingsChanged,CFSTR("com.netskao.screenshottools.settingschanged"),NULL,CFNotificationSuspensionBehaviorCoalesce);
        STInstallToolbar(controller);
    }
}
- (void)viewDidLayoutSubviews {
    %orig;
    UIViewController *controller=(UIViewController *)self;
    if (STIsScreenshotEditor(controller)) {
        STInstallToolbar(controller);
        UIView *bar=[controller.view viewWithTag:kSTToolbarTag];
        if (bar) [controller.view bringSubviewToFront:bar];
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    UIViewController *controller=(UIViewController *)self;
    if (STIsScreenshotEditor(controller)) CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(),(__bridge const void *)controller,CFSTR("com.netskao.screenshottools.settingschanged"),NULL);
    %orig;
}
%end
