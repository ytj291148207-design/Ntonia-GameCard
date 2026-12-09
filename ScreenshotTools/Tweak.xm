#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>
#import <ImageIO/ImageIO.h>
#import <stdlib.h>
#import <stdint.h>
#import <math.h>

static const NSInteger kSTToolbarTag = 0x53545442;

@interface STScreenshotToolCoordinator : NSObject <PHPickerViewControllerDelegate>
@property (nonatomic, weak) UIViewController *host;
@property (nonatomic, copy) NSString *mode;
+ (instancetype)shared;
- (void)bindHost:(UIViewController *)host;
- (void)presentPickerFrom:(UIViewController *)host mode:(NSString *)mode;
- (void)buttonPressed:(UIButton *)sender;
- (UIImage *)stitch:(NSArray<UIImage *> *)images;
- (UIImage *)collage:(NSArray<UIImage *> *)images;
@end

@implementation STScreenshotToolCoordinator
+ (instancetype)shared {
    static STScreenshotToolCoordinator *coordinator;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ coordinator = [STScreenshotToolCoordinator new]; });
    return coordinator;
}

- (UIViewController *)topPresenterFrom:(UIViewController *)controller {
    UIViewController *current = controller;
    while (current.presentedViewController && !current.presentedViewController.isBeingDismissed)
        current = current.presentedViewController;
    return current;
}

- (void)presentPickerFrom:(UIViewController *)host mode:(NSString *)mode {
    if (!host || !host.view.window || host.presentedViewController) return;
    self.host = host;
    self.mode = mode;
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 6;
    if (@available(iOS 15.0, *)) configuration.selection = PHPickerConfigurationSelectionOrdered;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    picker.modalPresentationStyle = UIModalPresentationFullScreen;
    [[self topPresenterFrom:host] presentViewController:picker animated:YES completion:nil];
}

- (void)buttonPressed:(UIButton *)sender {
    NSInteger index = sender.tag - 8000;
    NSString *mode = index == 1 ? @"collage" : @"stitch";
    UIViewController *host = self.host;
    if (host) [self presentPickerFrom:host mode:mode];
}

- (void)bindHost:(UIViewController *)host {
    self.host = host;
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    NSString *mode = [self.mode copy] ?: @"stitch";
    UIViewController *host = self.host;
    [picker dismissViewControllerAnimated:YES completion:^{
        if (results.count < 2) return;
        NSMutableArray *images = [NSMutableArray arrayWithCapacity:results.count];
        for (__unused PHPickerResult *result in results) [images addObject:NSNull.null];
        dispatch_group_t group = dispatch_group_create();
        [results enumerateObjectsUsingBlock:^(PHPickerResult *result, NSUInteger idx, BOOL *stop) {
            NSItemProvider *provider = result.itemProvider;
            if (![provider hasItemConformingToTypeIdentifier:@"public.image"]) return;
            dispatch_group_enter(group);
            [provider loadFileRepresentationForTypeIdentifier:@"public.image" completionHandler:^(NSURL *fileURL, NSError *error) {
                @autoreleasepool {
                    if (fileURL) {
                        CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)fileURL, NULL);
                        if (source) {
                            NSDictionary *options = @{
                                (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                                (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
                                (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @1600
                            };
                            CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
                            if (thumbnail) {
                                UIImage *image = [UIImage imageWithCGImage:thumbnail scale:1.0 orientation:UIImageOrientationUp];
                                @synchronized (images) { images[idx] = image; }
                                CGImageRelease(thumbnail);
                            }
                            CFRelease(source);
                        }
                    }
                }
                dispatch_group_leave(group);
            }];
        }];
        dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSMutableArray<UIImage *> *valid = [NSMutableArray array];
            for (id object in images) if ([object isKindOfClass:UIImage.class]) [valid addObject:object];
            if (valid.count < 2) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self showMessage:@"至少选择两张图片" host:host]; });
                return;
            }
            UIImage *result = [mode isEqualToString:@"collage"] ? [self collage:valid] : [self stitch:valid];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (result) [self shareImage:result host:host];
                else [self showMessage:@"图片处理失败，请换一组截图重试" host:host];
            });
        });
    }];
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
    size_t maxOverlap = MIN(MIN(ah, bh) * 58 / 100, MIN(ah, bh) - 1);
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
        uint64_t error = 0; size_t samples = 0;
        size_t rowStep = MAX((size_t)1, overlap / 40);
        for (size_t r = 0; r < overlap; r += rowStep) {
            const uint8_t *ra = bufA + (ah - overlap + r) * rowBytes;
            const uint8_t *rb = bufB + r * rowBytes;
            size_t colStep = MAX((size_t)1, sampleW / 48);
            for (size_t x = 0; x < sampleW; x += colStep) {
                error += (uint64_t)abs((int)ra[x] - (int)rb[x]); samples++;
            }
        }
        CGFloat score = samples ? (CGFloat)error / (CGFloat)samples : CGFLOAT_MAX;
        if (score < bestScore) { bestScore = score; best = overlap; }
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
    NSUInteger count = MIN(images.count, 6);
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
            UIImage *image = [self normalizedImage:images[i] maxWidth:1200]; if (!image) continue;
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

- (void)showMessage:(NSString *)message host:(UIViewController *)host {
    if (!host || !host.view.window) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"截图工具" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [host presentViewController:alert animated:YES completion:nil];
}
@end

static void STInstallToolbar(UIViewController *controller) {
    if (!controller.isViewLoaded || !controller.view.window || controller.view.bounds.size.width < 200) return;
    UIView *root = controller.view;
    UIView *existing = [root viewWithTag:kSTToolbarTag];
    if (existing) return;
    [[STScreenshotToolCoordinator shared] bindHost:controller];
    UIVisualEffectView *bar = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark]];
    bar.tag = kSTToolbarTag;
    bar.layer.cornerRadius = 22;
    bar.clipsToBounds = YES;
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.spacing = 8;
    stack.distribution = UIStackViewDistributionFillEqually;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    NSArray *titles = @[@"长截图", @"拼图"];
    for (NSUInteger i = 0; i < titles.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setTitle:titles[i] forState:UIControlStateNormal];
        [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        button.accessibilityLabel = titles[i];
        button.accessibilityHint = (i == 0 ? @"从相册按顺序选择连续截图并拼成长图" : @"从相册多选图片并排版为拼图");
        button.tag = 8000 + i;
        [button addTarget:[STScreenshotToolCoordinator shared] action:@selector(buttonPressed:) forControlEvents:UIControlEventTouchUpInside];
        [stack addArrangedSubview:button];
    }
    [bar.contentView addSubview:stack];
    [root addSubview:bar];
    UILayoutGuide *safe = root.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [bar.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [bar.topAnchor constraintEqualToAnchor:safe.topAnchor constant:54],
        [bar.widthAnchor constraintEqualToConstant:190],
        [bar.heightAnchor constraintEqualToConstant:44],
        [stack.leadingAnchor constraintEqualToAnchor:bar.contentView.leadingAnchor constant:6],
        [stack.trailingAnchor constraintEqualToAnchor:bar.contentView.trailingAnchor constant:-6],
        [stack.topAnchor constraintEqualToAnchor:bar.contentView.topAnchor constant:3],
        [stack.bottomAnchor constraintEqualToAnchor:bar.contentView.bottomAnchor constant:-3]
    ]];
}

%hook SSSScreenshotsViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    STInstallToolbar((UIViewController *)self);
}
- (void)viewDidLayoutSubviews {
    %orig;
    STInstallToolbar((UIViewController *)self);
}
%end


%ctor {
    @autoreleasepool {
        %init;
        NSLog(@"[ScreenshotTools] loaded in %@", NSProcessInfo.processInfo.processName);
    }
}
