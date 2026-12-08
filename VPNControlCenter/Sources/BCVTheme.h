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

// 展开面板改成白色半透玻璃后，文字/卡片统一用深色。
UIColor *BCVGlassTextColor(void);
UIColor *BCVGlassSecondaryTextColor(void);
UIColor *BCVGlassTertiaryTextColor(void);
UIColor *BCVGlassRowColor(void);
UIColor *BCVGlassRowPressedColor(void);
UIColor *BCVGlassBorderColor(void);
UIColor *BCVGlassGreenTextColor(void);
UIColor *BCVGlassBlueTextColor(void);
UIColor *BCVGlassGrayTextColor(void);

CGFloat BCVPanelCornerRadius(void);  // 跟随系统展开模块圆角
BOOL BCVReduceMotionEnabled(void);
BOOL BCVAnimationsAllowed(void);

void BCVHapticImpact(UIImpactFeedbackStyle style);
void BCVHapticNotify(UINotificationFeedbackType type);
void BCVHapticSelection(void);

NS_ASSUME_NONNULL_END
