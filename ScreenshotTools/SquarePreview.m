#import "SquarePreview.h"
#import "PreviewGeometry.h"
#import "STShared.h"
#import "STFrame.h"
#import <QuartzCore/QuartzCore.h>

// Only the screenshot service calls these functions, always on its main queue.
// No snapshot, image access, crop controller or gesture recognizer is involved.
@protocol STPreviewStack <NSObject>
- (UIView *)currentScreenshotView;
- (UIView *)activeScreenshotView;
- (UIView *)appearingScreenshotView;
- (BOOL)isPerformingFullscreenSetup;
@end
@protocol STPreviewEditor <NSObject>
- (UIView *)_screenshotsView;
@end

static __weak UIViewController *owner;
static __weak UIView *maskedView;
static CAShapeLayer *clipLayer, *rimLayer;
static BOOL enabled, refreshing;
static NSUInteger generation;

void STPreviewClear(void) {
    if (!clipLayer) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    UIView *host=maskedView;
    // Do not replace or remove a system mask installed during a transition.
    if (host.layer.mask==clipLayer) host.layer.mask=nil;
    [rimLayer removeFromSuperlayer];
    clipLayer=nil; rimLayer=nil; maskedView=nil;
    [CATransaction commit];
}

static UIView *STCurrentCard(UIView<STPreviewStack> *stack) {
    UIView *view=nil;
    if ([stack respondsToSelector:@selector(appearingScreenshotView)]) view=stack.appearingScreenshotView;
    if (!view.window && [stack respondsToSelector:@selector(currentScreenshotView)]) view=stack.currentScreenshotView;
    if (!view.window && [stack respondsToSelector:@selector(activeScreenshotView)]) view=stack.activeScreenshotView;
    return [view isKindOfClass:UIView.class] && [view isDescendantOfView:stack]?view:nil;
}

static BOOL STUpdateMask(void) {
    UIViewController<STPreviewEditor> *editor=(id)owner;
    if (!editor.viewIfLoaded.window) return NO;
    UIView<STPreviewStack> *stack=(id)editor.viewIfLoaded;
    if ([editor respondsToSelector:@selector(_screenshotsView)]) stack=(id)[editor _screenshotsView];
    if (![stack isKindOfClass:NSClassFromString(@"SSSScreenshotsView")] ||
        ([stack respondsToSelector:@selector(isPerformingFullscreenSetup)] && stack.isPerformingFullscreenSetup)) return NO;
    UIWindow *window=stack.window;
    UIView *card=STCurrentCard(stack);
    if (!window || !card || card.hidden || card.window!=window) return NO;
    CGRect shown=[card convertRect:card.bounds toView:window];
    CGSize win=window.bounds.size;
    if (!STMiniatureFootprint(shown.size.width,shown.size.height,win.width,win.height) ||
        !CGRectIntersectsRect(window.bounds,shown)) return NO;
    STSquare s=STCenterSquare(shown.origin.x,shown.origin.y,shown.size.width,shown.size.height);
    if (s.side<28) return NO;
    // Convert back after the stack's shrink transform. Clip the whole pile,
    // including its rectangular border and separate shadow, as a single tile.
    CGRect square=[stack convertRect:CGRectMake(s.x,s.y,s.side,s.side) fromView:window];
    if (CGRectIsEmpty(square) || !isfinite(square.size.width) || !isfinite(square.size.height) ||
        !CGRectIntersectsRect(stack.bounds,square)) return NO;
    if (stack!=maskedView) STPreviewClear();
    if (stack.layer.mask && stack.layer.mask!=clipLayer) return NO;
    CGFloat unit=square.size.width/s.side;
    CGFloat radius=MIN(9.0,s.side*0.12)*unit;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!clipLayer) {
        maskedView=stack;
        clipLayer=[CAShapeLayer layer];
        clipLayer.fillColor=UIColor.blackColor.CGColor;
        rimLayer=[CAShapeLayer layer];
        rimLayer.fillColor=nil;
        rimLayer.strokeColor=[UIColor colorWithWhite:1 alpha:0.96].CGColor;
        rimLayer.zPosition=1000;
        [stack.layer addSublayer:rimLayer];
    }
    CGRect bounds=stack.bounds;
    CGRect rect=CGRectOffset(square,-bounds.origin.x,-bounds.origin.y);
    clipLayer.frame=bounds;
    clipLayer.path=[UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius].CGPath;
    rimLayer.frame=bounds;
    rimLayer.lineWidth=2*unit;
    rimLayer.path=[UIBezierPath bezierPathWithRoundedRect:CGRectInset(rect,unit,unit)
                                          cornerRadius:MAX(0,radius-unit)].CGPath;
    if (stack.layer.mask!=clipLayer) stack.layer.mask=clipLayer;
    [CATransaction commit];
    return YES;
}

void STPreviewRefresh(void) {
    if (refreshing || !enabled) return;
    refreshing=YES;
    if (!STUpdateMask()) STPreviewClear();
    refreshing=NO;
}

void STPreviewBegin(UIViewController *editor) {
    if (editor!=owner) STPreviewClear();
    owner=editor;
    NSUInteger current=++generation;
    enabled=STSquarePreviewEnabled();
    if (!enabled) { STPreviewClear(); return; }
    STPreviewRefresh();
    // The remote view may still be unattached or full-screen on the first pass.
    for (NSNumber *delay in @[@0,@100,@350,@650]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,delay.longLongValue*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            if (generation==current) STPreviewRefresh();
        });
    }
}
void STPreviewEnd(UIViewController *editor) {
    if (owner!=editor) return;
    generation++; enabled=NO; owner=nil;
    STPreviewClear();
}
static void STPreviewChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                             const void *object, CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *editor=owner;
        if (editor) STPreviewBegin(editor);
    });
}
void STPreviewObserve(void) { STListen(ST_CHANGED,STPreviewChanged); }
