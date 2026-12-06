#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <ControlCenterUIKit/CCUIContentModule-Protocol.h>
#import "BCVContentViewController.h"

NS_ASSUME_NONNULL_BEGIN

@interface BCVModule : NSObject <CCUIContentModule>
@property (nonatomic, readonly) BCVContentViewController *contentViewController;
@property (nonatomic, readonly, nullable) UIViewController *backgroundViewController;
@end

NS_ASSUME_NONNULL_END
