#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
// Settings and the SpringBoard module use the same CurrentUser/AnyHost CFPreferences domain.
FOUNDATION_EXPORT NSString * const BCVAppearanceDomain;
FOUNDATION_EXPORT NSString * const BCVAppearanceDidChangeNotification;
FOUNDATION_EXPORT NSString * const BCVCometSizeKey;
FOUNDATION_EXPORT NSString * const BCVCometColorKey;
FOUNDATION_EXPORT NSString * const BCVRippleSizeKey;
FOUNDATION_EXPORT NSString * const BCVRippleColorKey;
FOUNDATION_EXPORT NSString * const BCVGlyphSizeKey;
FOUNDATION_EXPORT NSString * const BCVGlyphOnColorKey;
FOUNDATION_EXPORT NSString * const BCVGlyphOffColorKey;
FOUNDATION_EXPORT NSString * const BCVVectorSizeKey;
FOUNDATION_EXPORT NSString * const BCVVectorOnColorKey;
FOUNDATION_EXPORT NSString * const BCVVectorOffColorKey;
// Scales: comet/ripple 0.5...2.0, PNG/vector globe 0.5...1.5, default 1.0.
// Colors: "default", #RRGGBB or #RRGGBBAA. Values are sanitized immutable snapshots.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *BCVAppearanceValues(void);
// Reload when shown; a Darwin notification also reloads and posts the local notification on main.
FOUNDATION_EXPORT void BCVAppearanceReload(void);
// YES only if a supported, valid value is synchronized. On failure, rollback is best-effort;
// neither the attempted value nor restored disk state can be guaranteed when synchronization fails.
FOUNDATION_EXPORT BOOL BCVAppearanceSetValue(NSString *key, id value);
// 批量写入：校验全部键后只同步一次、只发一次变更通知。图标主体的矢量与
// PNG 两套键就靠它在同一事务里保持一致。
FOUNDATION_EXPORT BOOL BCVAppearanceSetValues(NSDictionary<NSString *, id> *values);
FOUNDATION_EXPORT BOOL BCVAppearanceReset(void);
FOUNDATION_EXPORT UIColor *BCVAppearanceColor(NSString *encoded, UIColor *fallback);
FOUNDATION_EXPORT NSString *BCVAppearanceHexFromColor(UIColor *color);
NS_ASSUME_NONNULL_END
