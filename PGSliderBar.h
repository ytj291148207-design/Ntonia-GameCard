#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 卡片快速调节面板与设置页共用的触觉反馈。
/// 两处调用的是同一份实现，保证"设置页滑块"和"双指长按卡片滑块"手感完全一致。
void PGSliderPrepareHaptic(void);
void PGSliderImpactHaptic(void);

/// 胶囊滑块：一整个圆角底板上放 「−  轨道  大圆点  ＋   数值」。
/// 快速调节面板和设置页共用同一个实现，保证两处手感与外观完全一致。
@interface PGSliderBar : UIView

@property (nonatomic, assign) double minimumValue;
@property (nonatomic, assign) double maximumValue;
/// 拖动时吸附到固定步进；百分比使用 0.01，其它数值使用 1.0。
@property (nonatomic, assign) double stepInterval;
@property (nonatomic, assign) double value;
/// YES 用百分比显示，NO 用 pt 显示。
@property (nonatomic, assign) BOOL showsPercent;
/// YES 深色卡片内使用（半透明白底板 + 白字），NO 用于设置页浅色列表。
@property (nonatomic, assign) BOOL darkStyle;
@property (nonatomic, assign) CGFloat contentScale;
/// YES 为紧凑版：隐藏左右 ± 按钮，把整行宽度让给轨道（快速调节面板用，
/// 那里一行只有 200pt 出头，按钮会把可拖动区域挤到几乎没有）。
@property (nonatomic, assign) BOOL compact;

@property (nonatomic, copy, nullable) void (^onValueChanged)(double value);
@property (nonatomic, copy, nullable) void (^onEditingChanged)(BOOL editing);

/// 只更新显示，不触发 onValueChanged。
- (void)setValue:(double)value;
- (void)setValue:(double)value animated:(BOOL)animated;

@end

NS_ASSUME_NONNULL_END
