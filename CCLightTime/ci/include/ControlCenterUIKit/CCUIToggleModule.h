#ifndef CCLightTime_CCUIToggleModule_h
#define CCLightTime_CCUIToggleModule_h

#import <UIKit/UIKit.h>
#import <ControlCenterUIKit/CCUIContentModuleContentViewController-Protocol.h>

@class CCUIContentModuleContext;

// Minimal declaration of the ControlCenterUIKit base class. The real class is
// provided by SpringBoard at runtime; this header only exists so CI can compile
// without private framework headers.
@interface CCUIToggleModule : NSObject

@property (nonatomic, getter=isSelected) BOOL selected;

- (UIViewController<CCUIContentModuleContentViewController> *)contentViewController;
- (void)setSelected:(BOOL)selected;
- (UIImage *)iconGlyph;
- (UIImage *)selectedIconGlyph;
- (UIColor *)selectedColor;
- (NSString *)title;
- (void)reconfigureView;
- (void)refreshState;

@end

#endif
