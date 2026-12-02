#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const PGPreferencesDomain;
FOUNDATION_EXPORT NSString *const PGPreferencesChangedNotification;

@interface PerfectGrabberPreferences : NSObject

@property (nonatomic, readonly, getter=isEnabled) BOOL enabled;
@property (nonatomic, readonly) BOOL vibrationFeedback;
@property (nonatomic, readonly) BOOL disable24Hour;
@property (nonatomic, readonly) CGFloat fontSize;
@property (nonatomic, readonly) UIColor *textColor;
/// 卡片底色（hex 字符串解析后的 UIColor）。
@property (nonatomic, readonly) UIColor *cardBackgroundColor;
@property (nonatomic, readonly) CGFloat cardWidth;
@property (nonatomic, readonly) CGFloat cardScale;
@property (nonatomic, readonly) CGFloat cardHeightScale;
@property (nonatomic, readonly) CGFloat fontWeight;
@property (nonatomic, readonly) BOOL longPressControls;
@property (nonatomic, readonly) BOOL lyricsLookupEnabled;
@property (nonatomic, readonly) CGFloat cardBlur;
@property (nonatomic, readonly) CGFloat cardOpacity;
@property (nonatomic, readonly) CGFloat cardCornerRadius;
/// 0 = 统一圆角（其它值已废弃，恒按统一圆角处理）。
@property (nonatomic, readonly) NSInteger cornerStyle;
@property (nonatomic, readonly) NSInteger backgroundMode;
/// 卡片贴边显示：按呼出位置落在屏幕左半/右半，贴住对应侧的屏幕边缘。
@property (nonatomic, readonly) BOOL edgeSnap;
/// 进度条流体主色（键 ProgressColor，默认 #0D6BF2 深蓝）。
@property (nonatomic, readonly) UIColor *progressColor;
/// 进度条外观样式（键 ProgressStyle，0 流体光带 / 1 极简细线 / 2 霓虹灯管）。
@property (nonatomic, readonly) NSInteger progressStyle;

+ (instancetype)sharedPreferences;
+ (UIColor *)colorFromHexString:(NSString *)value fallback:(UIColor *)fallback;
- (void)reload;

@end

NS_ASSUME_NONNULL_END
