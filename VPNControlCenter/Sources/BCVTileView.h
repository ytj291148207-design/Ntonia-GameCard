#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// 收起状态下的 1x1 磁贴。图形全部由 CAShapeLayer 绘制，
// 不依赖 PNG，换图标时只需要换这里的路径或提供自定义模板图。
@interface BCVTileView : UIView

@property (nonatomic, assign, readonly, getter=isConnected) BOOL connected;
@property (nonatomic, assign, readonly, getter=isBusy) BOOL busy;

- (void)setConnected:(BOOL)connected animated:(BOOL)animated;
- (void)setBusy:(BOOL)busy targetingOn:(BOOL)targetOn;
- (void)finishBusyWithConnected:(BOOL)connected success:(BOOL)success;

// 控制中心收起时停掉持续动画，重新出现时恢复。
- (void)setMotionEnabled:(BOOL)enabled;
- (void)playFailure;

@end

NS_ASSUME_NONNULL_END
