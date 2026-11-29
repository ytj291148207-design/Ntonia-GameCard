#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 卡片上的控制中心面板：亮度 + 音量两条滑杆，直接驱动系统亮度与媒体音量。
@interface PGControlDeckView : UIView

/// 用户开始/结束拖动时回调，便于上层给触感反馈。
@property (nonatomic, copy, nullable) void (^onInteract)(BOOL began);
/// 数值变化回调（0–1），用于上层刷新其它 UI。
@property (nonatomic, copy, nullable) void (^onValueChanged)(void);

/// 从系统读取当前亮度/音量，重设滑杆与数字。
- (void)refreshValues;
/// 外部每次布局/字体变化时调用，保证文字与卡片缩放一致。
- (void)applyTextColor:(UIColor *)color scale:(CGFloat)scale;

@end

NS_ASSUME_NONNULL_END
