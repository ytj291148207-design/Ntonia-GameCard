#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// 单一配色入口：以后换主题只改这里。
UIColor *BCVColor(uint32_t rgb, CGFloat alpha);
UIColor *BCVInkColor(void);          // 未连接：深海军蓝
UIColor *BCVAccentColor(void);       // 已连接：系统蓝
UIColor *BCVAccentBrightColor(void); // 轨道高光
UIColor *BCVSuccessColor(void);
UIColor *BCVDangerColor(void);
UIColor *BCVPanelTopColor(void);
UIColor *BCVPanelBottomColor(void);

CGFloat BCVPanelCornerRadius(void);  // 跟随系统展开模块圆角
BOOL BCVReduceMotionEnabled(void);
BOOL BCVAnimationsAllowed(void);

void BCVHapticImpact(UIImpactFeedbackStyle style);
void BCVHapticNotify(UINotificationFeedbackType type);
void BCVHapticSelection(void);

NS_ASSUME_NONNULL_END
