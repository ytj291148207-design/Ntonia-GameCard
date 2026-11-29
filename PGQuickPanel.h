#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 双指长按卡片后弹出的快速调节面板：把设置页里的每个滑块搬出来，直接拖。
/// 面板独立挂在卡片下面（不再覆盖播放卡片），所以是紧凑单行布局。
@interface PGQuickPanel : UIView

@property (nonatomic, copy, nullable) void (^onClose)(void);

- (void)applyTextColor:(UIColor *)color scale:(CGFloat)scale;
- (void)reloadValues;
/// 给定宽度下需要的紧凑高度（用于贴在卡片下方时算位置）。
- (CGFloat)preferredHeightForWidth:(CGFloat)width;

@end

NS_ASSUME_NONNULL_END
