#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 光感流动进度条：渐变填充 + 循环扫过的高光带 + 发光圆点。
/// 替代系统 UISlider，避免默认滑轨的“死板”观感，同时保留拖动 seek。
@interface PGGlowProgressView : UIControl

/// 0.0 – 1.0。
@property (nonatomic, assign) float progress;
/// 起始 / 拖动 / 结束回调，参数为 0.0 – 1.0。
@property (nonatomic, copy, nullable) void (^onSeekBegan)(float progress);
@property (nonatomic, copy, nullable) void (^onSeekChanged)(float progress);
@property (nonatomic, copy, nullable) void (^onSeekEnded)(float progress);
/// 触摸被系统/父视图取消（不是用户确认的跳转）。
@property (nonatomic, copy, nullable) void (^onSeekCancelled)(void);

- (void)setProgress:(float)progress animated:(BOOL)animated;

/// 流体主色（设置页「进度条颜色」）。传 nil 恢复默认蓝色。
- (void)setFluidColor:(UIColor *)color;
/// 从偏好重新读取进度条颜色（设置变更时调用）。
- (void)reloadFluidColorFromPreferences;

@end

NS_ASSUME_NONNULL_END
