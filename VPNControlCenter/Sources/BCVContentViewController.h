#import <UIKit/UIKit.h>
#import <ControlCenterUIKit/CCUIContentModuleContentViewController-Protocol.h>
#import <ControlCenterUIKit/CCUIButtonModuleViewController.h>

NS_ASSUME_NONNULL_BEGIN

// Q1=A：继承系统按钮模块基类，用 setSelected: 让系统画原生白色 platter。
@interface BCVContentViewController : CCUIButtonModuleViewController <CCUIContentModuleContentViewController>
@property (nonatomic, readonly) CGFloat preferredExpandedContentHeight;
@property (nonatomic, readonly) CGFloat preferredExpandedContentWidth;
@property (nonatomic, readonly) BOOL providesOwnPlatter;
- (void)refreshCollapsedAppearance;
@end

NS_ASSUME_NONNULL_END
