#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 双指长按卡片后弹出的快速调节面板：把设置页里的每个滑块搬进卡片，直接拖。
@interface PGQuickPanel : UIView

@property (nonatomic, copy, nullable) void (^onClose)(void);

- (void)applyTextColor:(UIColor *)color scale:(CGFloat)scale;
- (void)reloadValues;

@end

NS_ASSUME_NONNULL_END
