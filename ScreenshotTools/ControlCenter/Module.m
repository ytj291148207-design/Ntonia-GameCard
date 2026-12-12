#import <UIKit/UIKit.h>
#import <ControlCenterUIKit/CCUIContentModule-Protocol.h>
#import <ControlCenterUIKit/CCUIContentModuleContentViewController-Protocol.h>
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>

static void STCCPreferencesChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                   const void *object, CFDictionaryRef userInfo);

static CFStringRef const kSTDomain = CFSTR("com.netskao.screenshottools");
static CFStringRef const kSTEnabledKey = CFSTR("STSideBySideEnabled");
static CFStringRef const kSTChanged = CFSTR("com.netskao.screenshottools.settingschanged");

@interface CCUIButtonModuleViewController : UIViewController <CCUIContentModuleContentViewController>
@property (nonatomic, getter=isSelected) BOOL selected;
@property (nonatomic, retain) UIImage *glyphImage;
@property (nonatomic, retain) UIImage *selectedGlyphImage;
@property (nonatomic, retain) UIColor *glyphColor;
@property (nonatomic, retain) UIColor *selectedGlyphColor;
- (void)buttonTapped:(id)button forEvent:(id)event;
@end

@interface STScreenshotToolsCCButtonController : CCUIButtonModuleViewController
@end

@interface STScreenshotToolsCCModule : NSObject <CCUIContentModule> {
    STScreenshotToolsCCButtonController *_buttonController;
}
@end

static BOOL STReadEnabled(void) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(kSTEnabledKey, kSTDomain);
    if (!value) return YES;
    BOOL enabled = CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)value);
    CFRelease(value);
    return enabled;
}

static void STWriteEnabled(BOOL enabled) {
    CFPreferencesSetAppValue(kSTEnabledKey, enabled ? kCFBooleanTrue : kCFBooleanFalse, kSTDomain);
    CFPreferencesAppSynchronize(kSTDomain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), kSTChanged, NULL, NULL, YES);
}

static UIImage *STTileGlyph(void) {
    UIImage *symbol = [UIImage systemImageNamed:@"rectangle.split.2x1"];
    if (symbol) return [symbol imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(48, 48)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef c = context.CGContext;
        CGContextSetStrokeColorWithColor(c, UIColor.whiteColor.CGColor);
        CGContextSetLineWidth(c, 3.0);
        CGRect rect = CGRectMake(5, 7, 38, 34);
        CGFloat minX = CGRectGetMinX(rect), minY = CGRectGetMinY(rect);
        CGFloat maxX = CGRectGetMaxX(rect), maxY = CGRectGetMaxY(rect), r = 5.0;
        CGMutablePathRef path = CGPathCreateMutable();
        CGPathMoveToPoint(path, NULL, minX + r, minY);
        CGPathAddLineToPoint(path, NULL, maxX - r, minY);
        CGPathAddQuadCurveToPoint(path, NULL, maxX, minY, maxX, minY + r);
        CGPathAddLineToPoint(path, NULL, maxX, maxY - r);
        CGPathAddQuadCurveToPoint(path, NULL, maxX, maxY, maxX - r, maxY);
        CGPathAddLineToPoint(path, NULL, minX + r, maxY);
        CGPathAddQuadCurveToPoint(path, NULL, minX, maxY, minX, maxY - r);
        CGPathAddLineToPoint(path, NULL, minX, minY + r);
        CGPathAddQuadCurveToPoint(path, NULL, minX, minY, minX + r, minY);
        CGContextAddPath(c, path); CGContextStrokePath(c); CGPathRelease(path);
        CGContextMoveToPoint(c, 24, 8); CGContextAddLineToPoint(c, 24, 40); CGContextStrokePath(c);
    }];
}

@implementation STScreenshotToolsCCButtonController
- (void)viewDidLoad {
    [super viewDidLoad];
    UIImage *glyph = STTileGlyph();
    self.glyphImage = glyph;
    self.selectedGlyphImage = glyph;
    self.glyphColor = UIColor.whiteColor;
    self.selectedGlyphColor = UIColor.whiteColor;
    self.selected = STReadEnabled();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge const void *)self,
                                    (CFNotificationCallback)STCCPreferencesChanged,
                                    kSTChanged, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
}

- (void)buttonTapped:(id)button forEvent:(id)event {
    BOOL enabled = !STReadEnabled();
    STWriteEnabled(enabled);
    self.selected = enabled;
}

- (void)dealloc {
    CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge const void *)self, NULL, NULL);
}
@end

static void STCCPreferencesChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                   const void *object, CFDictionaryRef userInfo) {
    STScreenshotToolsCCButtonController *controller = (__bridge STScreenshotToolsCCButtonController *)observer;
    dispatch_async(dispatch_get_main_queue(), ^{ controller.selected = STReadEnabled(); });
}

@implementation STScreenshotToolsCCModule
- (UIViewController<CCUIContentModuleContentViewController> *)contentViewController {
    if (!_buttonController) _buttonController = [STScreenshotToolsCCButtonController new];
    return _buttonController;
}
- (UIViewController *)backgroundViewController { return nil; }
@end
