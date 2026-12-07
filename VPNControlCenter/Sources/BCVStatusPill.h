#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, BCVStatusPillState) {
    BCVStatusPillStateOff,
    BCVStatusPillStateOn,
    BCVStatusPillStateBusy,
};

typedef NS_ENUM(NSInteger, BCVStatusPillStyle) {
    BCVStatusPillStyleCard = 0,   // 白色行卡片上：绿/蓝淡色胶囊
    BCVStatusPillStyleOverlay = 1 // 彩色展开底上：深色半透胶囊 + 白字
};

@interface BCVStatusPill : UIView
@property (nonatomic, assign) BCVStatusPillStyle style;
- (void)setState:(BCVStatusPillState)state text:(NSString *)text animated:(BOOL)animated;
@end

NS_ASSUME_NONNULL_END
