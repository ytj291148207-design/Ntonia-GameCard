#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, BCVStatusPillState) {
    BCVStatusPillStateOff,
    BCVStatusPillStateOn,
    BCVStatusPillStateBusy,
};

@interface BCVStatusPill : UIView
- (void)setState:(BCVStatusPillState)state text:(NSString *)text animated:(BOOL)animated;
@end

NS_ASSUME_NONNULL_END
