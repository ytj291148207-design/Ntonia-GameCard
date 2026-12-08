#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// 展开面板容器：背景透明，完全露出 ControlCenterUIKit 画的
// 随壁纸变色的原生毛玻璃 platter；这里只负责把内容裁成系统圆角。
@interface BCVPanelView : UIView
@property (nonatomic, assign) CGFloat cornerRadius;
@end

NS_ASSUME_NONNULL_END
