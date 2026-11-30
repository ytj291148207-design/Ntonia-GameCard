#ifndef CCLightTime_CCUIContentModuleContentViewController_h
#define CCLightTime_CCUIContentModuleContentViewController_h

#import <UIKit/UIKit.h>

// Minimal private-API surface used by this module. Only used so the bundle can
// be compiled on CI machines that do not ship ControlCenterUIKit headers.
@protocol CCUIContentModuleContentViewController <NSObject>
@property (nonatomic, readonly) CGFloat preferredExpandedContentHeight;
@property (nonatomic, readonly) CGFloat preferredExpandedContentWidth;
@property (nonatomic, readonly) BOOL providesOwnPlatter;
- (BOOL)shouldBeginTransitionToExpandedContentModule;
- (BOOL)shouldFinishTransitionToExpandedContentModule;
- (BOOL)canDismissPresentedContent;
- (void)didTransitionToExpandedContentMode:(BOOL)didTransition;
@optional
- (void)willTransitionToExpandedContentMode:(BOOL)willTransition;
@end

#endif
