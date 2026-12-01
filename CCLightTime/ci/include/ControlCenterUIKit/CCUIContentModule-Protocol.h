#ifndef CCLIGHTTIME_CCUI_CONTENT_MODULE_PROTOCOL_H
#define CCLIGHTTIME_CCUI_CONTENT_MODULE_PROTOCOL_H

#import <UIKit/UIKit.h>
#import <ControlCenterUIKit/CCUIContentModuleContentViewController-Protocol.h>

@protocol CCUIContentModule <NSObject>
@property (nonatomic, readonly) UIViewController<CCUIContentModuleContentViewController> *contentViewController;
@property (nonatomic, readonly) UIViewController *backgroundViewController;
@optional
- (void)setContentModuleContext:(id)context;
@required
- (UIViewController<CCUIContentModuleContentViewController> *)contentViewController;
@end

#endif
