#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 进度条外观样式（设置页「进度条样式」循环切换）。
typedef NS_ENUM(NSInteger, PGProgressStyle) {
    /// 0 流体光带：渐变填充 + 流动噪声 + 发光圆点（默认）。
    PGProgressStyleFluid = 0,
    /// 1 极简细线：3pt 细轨、纯色填充、无把手无光晕。
    PGProgressStyleHairline = 1,
    /// 2 霓虹灯管：加粗轨道、外发光、末端一根竖立灯条。
    PGProgressStyleNeon = 2,
};

/// 光感流动进度条：渐变填充 + 循环扫过的高光带 + 发光圆点。
/// 替代系统 UISlider，避免默认滑轨的“死板”观感，同时保留拖动 seek。
@interface PGGlowProgressView : UIControl

/// 外观样式，默认 PGProgressStyleFluid。切换时会重建/让位图层，不影响当前进度。
@property (nonatomic, assign) PGProgressStyle style;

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
