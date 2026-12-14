#import "STShared.h"
#import "STFrame.h"
#import "SquarePreview.h"
#import <Photos/Photos.h>
#include <errno.h>

@interface SSSScreenshot : NSObject
@property (nonatomic, readonly) UIImage *backingImage;
- (void)requestImageInTransition:(BOOL)transition withBlock:(void (^)(id value))block;
@end
@interface SSSScreenshotsViewController : UIViewController
@property (nonatomic, readonly) NSArray<SSSScreenshot *> *visibleScreenshots;
@property (nonatomic, readonly) SSSScreenshot *currentScreenshot;
@end

// UIKit properties and operation state are confined to the main queue.
@interface STScreenshotManager : NSObject
@property (nonatomic, weak) SSSScreenshotsViewController *editor;
@property (nonatomic) NSUInteger job;
@property (nonatomic) BOOL busy;
@property (nonatomic) STFrameKind frameKind;
+ (instancetype)shared;
- (void)performFrame:(BOOL)frame;
- (UIImage *)compose:(UIImage *)a with:(UIImage *)b;
- (UIImage *)deviceFrame:(UIImage *)image;
- (void)save:(UIImage *)image job:(NSUInteger)job;
@end

static UIImage *STOriginal(id value) {
    if ([value isKindOfClass:NSData.class]) value = [UIImage imageWithData:value scale:1];
    return [value isKindOfClass:UIImage.class] && [(UIImage *)value CGImage] ? value : nil;
}

static void STRequest(SSSScreenshot *shot, void (^finish)(UIImage *)) {
    UIImage *backing = [shot respondsToSelector:@selector(backingImage)] ? STOriginal(shot.backingImage) : nil;
    if (backing || ![shot respondsToSelector:@selector(requestImageInTransition:withBlock:)]) {
        finish(backing);
        return;
    }
    // OS versions can return either the image or encoded data. Never assume NSData.
    __block BOOL delivered = NO;
    [shot requestImageInTransition:NO withBlock:^(id value) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (delivered) return;
            delivered = YES;
            UIImage *image = STOriginal(value);
            if (!image && [shot respondsToSelector:@selector(backingImage)]) image = STOriginal(shot.backingImage);
            finish(image);
        });
    }];
}

@implementation STScreenshotManager
+ (instancetype)shared {
    static STScreenshotManager *manager;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ manager = [STScreenshotManager new]; });
    return manager;
}
- (void)finish:(NSUInteger)job result:(CFStringRef)result {
    if (job != self.job || !self.busy) return;
    self.busy = NO;
    STPost(result);
}
- (void)performFrame:(BOOL)frame {
    if (self.busy) { STPost(ST_BUSY); return; }
    CFPreferencesAppSynchronize(ST_DOMAIN);
    if (!STEnabled(frame ? ST_FRAME_KEY : ST_PAIR_KEY)) return;
    SSSScreenshotsViewController *editor = self.editor;
    if (!editor || !editor.viewIfLoaded.window) { STPost(ST_NO_IMAGE); return; }
    NSArray *shots = [editor respondsToSelector:@selector(visibleScreenshots)] ? [editor.visibleScreenshots copy] : nil;
    if (![shots isKindOfClass:NSArray.class]) shots = nil;
    if (frame) {
        id current = [editor respondsToSelector:@selector(currentScreenshot)] ? editor.currentScreenshot : nil;
        if (!current) current = shots.lastObject;
        if (!current) { STPost(ST_NO_IMAGE); return; }
        shots = @[current];
    } else {
        if (shots.count < 2) { STPost(ST_NEED_TWO); return; }
        shots = [shots subarrayWithRange:NSMakeRange(shots.count - 2, 2)];
    }
    // Pin one complete snapshot at tap time. Never infer a built-in request
    // from a missing preference, an unreadable library, or failed decoding.
    STActiveFrame *selection = nil;
    if (frame) {
        NSError *error = nil;
        selection = [STActiveFrame openWithError:&error];
        if (!selection) {
            NSLog(@"[ScreenshotTools] Cannot open active frame: %ld", (long)error.code);
            STPost(error.code == ENOENT ? ST_NO_FRAME : error.code == EBADMSG ? ST_BAD_FRAME : ST_FRAME_DENIED);
            return;
        }
    }
    self.busy = YES;
    self.frameKind = selection.kind;
    NSUInteger job = ++self.job;
    __block NSUInteger remaining = shots.count;
    NSMutableArray *images = [NSMutableArray arrayWithObjects:NSNull.null, NSNull.null, nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (remaining) [self finish:job result:ST_NO_IMAGE];
    });
    for (NSUInteger i = 0; i < shots.count; i++) {
        STRequest(shots[i], ^(UIImage *image) {
            if (job != self.job || !self.busy) return;
            if (!image) { [self finish:job result:ST_NO_IMAGE]; return; }
            images[i] = image;
            if (--remaining) return;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                @autoreleasepool {
                    UIImage *output = nil;
                    if (!frame) output = [self compose:images[0] with:images[1]];
                    else if (selection.kind == STFrameCustom) output = [selection applyOnce:images[0]];
                    else if (selection.kind == STFrameBuiltin) output = [self deviceFrame:images[0]];
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (!output) [self finish:job result:selection ? ST_BAD_FRAME : ST_FAILED];
                        else [self save:output job:job];
                    });
                }
            });
        });
    }
}
- (UIImage *)compose:(UIImage *)a with:(UIImage *)b {
    if (!a.CGImage || !b.CGImage) return nil;
    CGFloat scaleA = MAX(a.scale, 1), scaleB = MAX(b.scale, 1);
    CGFloat heightA = a.size.height * scaleA, heightB = b.size.height * scaleB;
    CGFloat ratioA = a.size.width / MAX(a.size.height, 1), ratioB = b.size.width / MAX(b.size.height, 1);
    CGFloat widthA = heightA * ratioA, widthB = heightB * ratioB, width = widthA + widthB, height = MAX(heightA, heightB);
    if (width <= 0 || height <= 0 || width * height > 24000000 || width > 16000 || height > 16000) return nil;
    CGSize size = CGSizeMake(ceil(width), ceil(height));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    format.scale = 1; format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [[UIColor whiteColor] setFill]; CGContextFillRect(context.CGContext, (CGRect){CGPointZero, size});
        [a drawInRect:CGRectMake(0, (height-heightA)/2, widthA, heightA)];
        [b drawInRect:CGRectMake(widthA, (height-heightB)/2, widthB, heightB)];
    }];
}
- (UIImage *)deviceFrame:(UIImage *)image {
    if (!image.CGImage) return nil;
    UIImage *source = [UIImage imageWithCGImage:image.CGImage scale:1 orientation:image.imageOrientation];
    CGFloat w = source.size.width, h = source.size.height;
    if (w <= 0 || h <= 0) return nil;
    CGFloat unit = MIN(w,h) / 390.0;
    CGFloat bezel = ceil(unit * 13), gap = ceil(unit * 29), inset = bezel + gap;
    CGSize size = CGSizeMake(w + 2 * inset, h + 2 * inset);
    if (size.width * size.height > 24000000 || MAX(size.width,size.height) > 16000) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef cg = context.CGContext;
        [[UIColor colorWithRed:0.93 green:0.94 blue:0.96 alpha:1] setFill];
        CGContextFillRect(cg, (CGRect){CGPointZero,size});
        CGRect screen = CGRectMake(inset, inset, w, h);
        CGRect body = CGRectInset(screen, -bezel, -bezel);
        CGFloat radius = 38 * unit;
        UIBezierPath *rim = [UIBezierPath bezierPathWithRoundedRect:body cornerRadius:radius + bezel];
        CGContextSaveGState(cg);
        CGContextSetShadowWithColor(cg, CGSizeMake(0,unit*8), unit*15, [UIColor colorWithWhite:0 alpha:0.27].CGColor);
        [[UIColor colorWithWhite:0.16 alpha:1] setFill];
        [rim fill];
        CGContextRestoreGState(cg);
        // Design the side buttons and speaker in portrait coordinates, then rotate
        // just the hardware for a landscape screenshot. Keep screen pixels upright.
        CGContextSaveGState(cg);
        if (w > h) {
            CGContextTranslateCTM(cg, 0, size.height);
            CGContextRotateCTM(cg, -M_PI_2);
        }
        CGFloat outerWidth = MIN(size.width,size.height), length = MAX(w,h);
        CGFloat offsets[] = {0.16, 0.25, 0.34, 0.27};
        CGFloat lengths[] = {0.045, 0.072, 0.072, 0.11};
        [[UIColor colorWithWhite:0.24 alpha:1] setFill];
        for (int i=0; i<4; i++) {
            CGFloat x = i == 3 ? outerWidth-gap-unit : gap-3*unit;
            CGRect key = CGRectMake(x, inset+offsets[i]*length, 4*unit, lengths[i]*length);
            [[UIBezierPath bezierPathWithRoundedRect:key cornerRadius:unit*1.6] fill];
        }
        CGContextRestoreGState(cg);
        for (int i=1; i<=3; i++) {
            CGFloat d = unit*i;
            [[UIColor colorWithWhite:i==1 ? 0.60 : (i==2 ? 0.32 : 0.035) alpha:1] setFill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectInset(body,d,d) cornerRadius:radius+bezel-d] fill];
        }
        CGRect speaker = w > h ? CGRectMake(gap+unit*5, size.height/2-26*unit, 2*unit, 52*unit)
                               : CGRectMake(size.width/2-26*unit, gap+unit*5, 52*unit, 2*unit);
        [[UIColor colorWithWhite:0.22 alpha:1] setFill];
        [[UIBezierPath bezierPathWithRoundedRect:speaker cornerRadius:unit] fill];
        [[UIBezierPath bezierPathWithRoundedRect:screen cornerRadius:radius] addClip];
        [source drawInRect:screen];
    }];
}
- (void)save:(UIImage *)image job:(NSUInteger)job {
    // Save a new asset, never modify the system screenshot. Do not pass a UIImage
    // to registerImageForPersistable: (it expects a screenshot model, not pixels).
    PHAuthorizationStatus status = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelAddOnly];
    if (status == PHAuthorizationStatusNotDetermined &&
        [[NSBundle.mainBundle objectForInfoDictionaryKey:@"NSPhotoLibraryAddUsageDescription"] length]) {
        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus choice) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (choice == PHAuthorizationStatusAuthorized || choice == PHAuthorizationStatusLimited) {
                    [self writeAsset:image job:job];
                } else [self finish:job result:ST_NO_ACCESS];
            });
        }];
    } else if (status == PHAuthorizationStatusAuthorized || status == PHAuthorizationStatusLimited) {
        [self writeAsset:image job:job];
    } else [self finish:job result:ST_NO_ACCESS];
}
- (void)writeAsset:(UIImage *)image job:(NSUInteger)job {
    [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
        [PHAssetChangeRequest creationRequestForAssetFromImage:image];
    } completionHandler:^(BOOL success, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!success) NSLog(@"[ScreenshotTools] PhotoKit %@ %ld", error.domain, (long)error.code);
            CFStringRef saved = self.frameKind == STFrameCustom ? ST_CUSTOM_SAVED :
                                self.frameKind == STFrameBuiltin ? ST_BUILTIN_SAVED : ST_SAVED;
            [self finish:job result:success ? saved : ST_FAILED];
        });
    }];
}
@end

static void STAction(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    BOOL frame = CFEqual(name, ST_FRAME);
    dispatch_async(dispatch_get_main_queue(), ^{ [[STScreenshotManager shared] performFrame:frame]; });
}

static void STBind(SSSScreenshotsViewController *editor) {
    [STScreenshotManager shared].editor = editor;
    STPreviewBegin(editor);
    STPost(ST_SHOW);
}

%group ScreenshotEditorHooks
%hook SSSScreenshotsViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    STBind(self);
}
- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    if ([STScreenshotManager shared].editor == self) {
        STPreviewEnd(self);
        [STScreenshotManager shared].editor = nil;
        STPost(ST_HIDE);
    }
}
%end
%end

%group ScreenshotAddedHooks
%hook SSSScreenshotsViewController
- (void)parentScreenshotView:(id)view animated:(BOOL)animated {
    %orig;
    STBind(self);
}
%end
%end

// These selectors vary across iOS versions. Install independently, in the
// screenshot service only. Never change the screenshot's model or crop rect.
%group SquareLayoutHooks
%hook SSSScreenshotsView
- (void)layoutSubviews { %orig; STPreviewRefresh(); }
%end
%end

%group SquareTransformHooks
%hook SSSContainerViewController
- (void)_updateScreenshotsViewTransform { %orig; STPreviewRefresh(); }
%end
%end

%group SquareEditorHooks
%hook SSSScreenshotView
- (void)prepareForFullscreenExperience { STPreviewClear(); %orig; }
%end
%end

// The host window lives in SpringBoard. The separate remote editor owns the images.
%group ScreenshotWindowHooks
%hook SSScreenshotsWindowRootViewController
- (void)viewDidAppear:(BOOL)animated { %orig; STPost(ST_SHOW); }
- (void)viewWillDisappear:(BOOL)animated { %orig; STPost(ST_HIDE); }
%end
%end

%group CaptureHooks
%hook SSScreenCapturer
- (void)screenshotWindowWillBeDisplayed { %orig; STPost(ST_SHOW); }
- (void)screenshotWindowWasDismissed { %orig; STPost(ST_HIDE); }
%end
%end

static void STSetupHooks(void) {
    static BOOL editorInstalled, rootInstalled, captureInstalled;
    BOOL board = [NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"];
    Class editor = NSClassFromString(@"SSSScreenshotsViewController");
    if (!board && !editorInstalled && editor) {
        editorInstalled = YES;
        STPreviewObserve();
        STListen(ST_FRAME, STAction);
        STListen(ST_PAIR, STAction);
        %init(ScreenshotEditorHooks);
        if ([editor instancesRespondToSelector:@selector(parentScreenshotView:animated:)]) {
            %init(ScreenshotAddedHooks);
        }
        NSLog(@"[ScreenshotTools] preview editor ready");
    }
    if (!board) {
        static BOOL layout, transform, fullscreen;
        Class stack=NSClassFromString(@"SSSScreenshotsView");
        if (!layout && [stack isSubclassOfClass:UIView.class] && [stack instancesRespondToSelector:@selector(layoutSubviews)]) {
            layout=YES;
            %init(SquareLayoutHooks);
        }
        if (!transform && [NSClassFromString(@"SSSContainerViewController") instancesRespondToSelector:@selector(_updateScreenshotsViewTransform)]) {
            transform=YES;
            %init(SquareTransformHooks);
        }
        if (!fullscreen && [NSClassFromString(@"SSSScreenshotView") instancesRespondToSelector:@selector(prepareForFullscreenExperience)]) {
            fullscreen=YES;
            %init(SquareEditorHooks);
        }
    }
    if (board && !rootInstalled && NSClassFromString(@"SSScreenshotsWindowRootViewController")) {
        rootInstalled = YES;
        %init(ScreenshotWindowHooks);
    }
    Class capturer = NSClassFromString(@"SSScreenCapturer");
    if (board && !captureInstalled && [capturer instancesRespondToSelector:@selector(screenshotWindowWillBeDisplayed)] &&
        [capturer instancesRespondToSelector:@selector(screenshotWindowWasDismissed)]) {
        captureInstalled = YES;
        %init(CaptureHooks);
    }
}

%ctor {
    @autoreleasepool {
        NSString *process = NSProcessInfo.processInfo.processName;
        if ([process isEqualToString:@"SpringBoard"]) {
            STInstallScreenshotOverlayObservers();
        } else if (![process isEqualToString:@"ScreenshotServicesService"]) return;
        STSetupHooks();
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { STSetupHooks(); }];
    }
}
