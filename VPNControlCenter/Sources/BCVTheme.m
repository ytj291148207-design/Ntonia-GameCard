#import "BCVTheme.h"
#import <dlfcn.h>

UIColor *BCVColor(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:alpha];
}

UIColor *BCVInkColor(void)      { return BCVColor(0x101A2C, 1.0); }
UIColor *BCVAccentColor(void)   { return BCVColor(0x0A6CFF, 1.0); }
UIColor *BCVAccentBrightColor(void) { return BCVColor(0x54A8FF, 1.0); }
UIColor *BCVSuccessColor(void)  { return BCVColor(0x32D74B, 1.0); }
UIColor *BCVDangerColor(void)   { return BCVColor(0xFF453A, 1.0); }
UIColor *BCVPanelTopColor(void) { return BCVColor(0x0C1526, 1.0); }
UIColor *BCVPanelBottomColor(void) { return BCVColor(0x05080F, 1.0); }

// 展开面板依赖系统那层随壁纸变色的毛玻璃，文字/行卡按系统深色玻璃观感：
// 主文字白、次要文字白 0.7，行卡用低透明度黑玻璃（透出壁纸但不脏），
// 选中蓝、已连接绿都用系统亮色，保证在任意壁纸下都清晰。
UIColor *BCVGlassTextColor(void)          { return [UIColor colorWithWhite:1.0 alpha:0.96]; }
UIColor *BCVGlassSecondaryTextColor(void) { return [UIColor colorWithWhite:1.0 alpha:0.68]; }
UIColor *BCVGlassTertiaryTextColor(void)  { return [UIColor colorWithWhite:1.0 alpha:0.52]; }
UIColor *BCVGlassRowColor(void)           { return [UIColor colorWithWhite:0.0 alpha:0.20]; }
UIColor *BCVGlassRowPressedColor(void)    { return [UIColor colorWithWhite:0.0 alpha:0.32]; }
UIColor *BCVGlassBorderColor(void)        { return [UIColor colorWithWhite:1.0 alpha:0.10]; }
UIColor *BCVGlassGreenTextColor(void)     { return BCVColor(0x5BE07A, 1.0); }
UIColor *BCVGlassBlueTextColor(void)      { return BCVColor(0x5EB0FF, 1.0); }
UIColor *BCVGlassGrayTextColor(void)      { return [UIColor colorWithWhite:1.0 alpha:0.55]; }

CGFloat BCVPanelCornerRadius(void) {
    static CGFloat cached = -1.0;
    static BOOL resolved = NO;
    if (!resolved) {
        resolved = YES;
        CGFloat (*function)(void) = (CGFloat (*)(void))dlsym(RTLD_DEFAULT, "CCUIExpandedModuleContinuousCornerRadius");
        if (function) {
            @try { cached = function(); } @catch (NSException *exception) { cached = 0.0; }
        }
        if (cached < 1.0) cached = 27.0;
    }
    return cached;
}

BOOL BCVReduceMotionEnabled(void) {
    return UIAccessibilityIsReduceMotionEnabled();
}

BOOL BCVAnimationsAllowed(void) {
    return !BCVReduceMotionEnabled();
}

void BCVHapticImpact(UIImpactFeedbackStyle style) {
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
    [generator prepare];
    [generator impactOccurred];
}

void BCVHapticNotify(UINotificationFeedbackType type) {
    UINotificationFeedbackGenerator *generator = [[UINotificationFeedbackGenerator alloc] init];
    [generator prepare];
    [generator notificationOccurred:type];
}

void BCVHapticSelection(void) {
    UISelectionFeedbackGenerator *generator = [[UISelectionFeedbackGenerator alloc] init];
    [generator prepare];
    [generator selectionChanged];
}
